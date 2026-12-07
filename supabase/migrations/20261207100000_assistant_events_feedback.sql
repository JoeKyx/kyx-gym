begin;
set local lock_timeout = '3s';

-- Voice assistants (Kyx-Hub "Amy") ask "Wie war Gym?" right after a session.
-- Mood, energy and pain are optional, short and never interpreted medically.
alter table public.gym_workout_feedback
  add column mood smallint check (mood between 1 and 5),
  add column energy smallint check (energy between 1 and 5),
  add column pain text check (length(pain) <= 500),
  add column source text check (source in ('web','agent')),
  add column updated_at timestamptz not null default now();

-- Outbox of training events. Agents poll it via list_events; an optional
-- per-user webhook receives the same payload as a push.
create table public.gym_events (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id),
  type text not null check (type in ('workout_started','workout_finished')),
  workout_id bigint references public.workouts(id) on delete set null,
  payload jsonb not null,
  created_at timestamptz not null default now()
);
create index gym_events_owner on public.gym_events(user_id, id);

create table public.gym_webhooks (
  user_id uuid primary key references auth.users(id),
  url text not null check (length(url) <= 2048 and url ~ '^https://'),
  token text not null,
  enabled boolean not null default true,
  updated_at timestamptz not null default now()
);

do $$ declare t text; begin
 foreach t in array array['gym_events','gym_webhooks'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public, anon, authenticated',t);
  execute format('grant all on public.%I to service_role',t);
 end loop;
end $$;

-- pg_net is optional: without it events are only available through polling.
do $$ begin
  create extension if not exists pg_net with schema extensions;
exception when others then
  raise notice 'pg_net not available, webhooks disabled: %', sqlerrm;
end $$;

-- Summary of a finished workout so an assistant can praise without computing.
create function public.gym_workout_summary(wid bigint, uid uuid)
returns jsonb language sql stable set search_path = '' as $$
  with w as (
    select * from public.workouts where id = wid and userid = uid
  ), done as (
    select s.*, wi.exerciseid from public.sets s
    join public.workout_items wi on wi.id = s.workout_item_id
    where wi.workout = wid and s.userid = uid and s.is_finished
  ), best as (
    select d.exerciseid, max(d.weight) as weight,
      (select max(ps.weight) from public.sets ps
        join public.workout_items pwi on pwi.id = ps.workout_item_id
        join public.workouts pw on pw.id = pwi.workout
        where pw.userid = uid and pw.id <> wid and pw.status = 'finished'
          and ps.is_finished and ps.userid = uid
          and coalesce(pw.created_at, '-infinity'::timestamptz)
              < coalesce((select created_at from w), 'infinity'::timestamptz)
          and pwi.exerciseid in (select exercise_id from public.gym_exercise_family(d.exerciseid, uid))
      ) as previous
    from done d where d.weight is not null group by d.exerciseid
  )
  select jsonb_build_object(
    'workout_id', w.id,
    'name', w.name,
    'started_at', w.created_at,
    'finished_at', w.finished_at,
    'duration_minutes', case when w.finished_at is not null and w.created_at is not null
      then round(extract(epoch from (w.finished_at - w.created_at)) / 60) end,
    'plan_id', (select p.id from public.gym_plans p where p.workout_id = w.id and p.user_id = uid),
    'exercises', (select count(distinct exerciseid) from done),
    'completed_sets', (select count(*) from done),
    'volume', (select coalesce(sum(weight * reps), 0) from done where weight is not null and reps is not null),
    'records', (select coalesce(jsonb_agg(jsonb_build_object(
        'exercise_id', b.exerciseid, 'name', e.name, 'weight', b.weight, 'previous', b.previous)
        order by e.name), '[]'::jsonb)
      from best b join public.exercises e on e.id = b.exerciseid
      where b.previous is not null and b.weight > b.previous)
  ) from w;
$$;
revoke all on function public.gym_workout_summary(bigint,uuid) from public,anon,authenticated;
grant execute on function public.gym_workout_summary(bigint,uuid) to service_role;

create function public.gym_record_workout_event() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  kind text;
  body jsonb;
  hook public.gym_webhooks;
  event_id bigint;
begin
  if tg_op = 'INSERT' and new.status::text = 'active' then
    kind := 'workout_started';
    -- start_plan links the plan after this insert; list_events adds plan_id when read.
    body := jsonb_build_object('workout_id', new.id, 'name', new.name, 'started_at', new.created_at);
  elsif tg_op = 'UPDATE' and new.status::text = 'finished' and old.status::text is distinct from 'finished' then
    kind := 'workout_finished';
    body := public.gym_workout_summary(new.id, new.userid);
  else
    return null;
  end if;
  insert into public.gym_events(user_id, type, workout_id, payload)
    values (new.userid, kind, new.id, coalesce(body, '{}'::jsonb)) returning id into event_id;
  select * into hook from public.gym_webhooks where user_id = new.userid and enabled;
  if found and to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is not null then
    begin
      execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 5000)'
        using hook.url,
          jsonb_build_object('id', event_id, 'type', kind, 'source', 'kyx-gym',
            'created_at', now(), 'workout_id', new.id, 'payload', body),
          jsonb_build_object('Content-Type', 'application/json',
            'Authorization', 'Bearer ' || hook.token);
    exception when others then
      raise warning 'kyx-gym webhook failed: %', sqlerrm;
    end;
  end if;
  return null;
end $$;
revoke all on function public.gym_record_workout_event() from public,anon,authenticated;

-- "zz_" keeps this after the legacy cleanup trigger, so the summary sees final sets.
create trigger zz_gym_workout_started after insert on public.workouts
  for each row when (new.status::text = 'active') execute function public.gym_record_workout_event();
create trigger zz_gym_workout_finished after update of status on public.workouts
  for each row when (new.status::text = 'finished' and old.status::text is distinct from 'finished')
  execute function public.gym_record_workout_event();

create function public.gym_assistant_execute(op text, a jsonb, owner_id uuid default null, token_hash text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  uid uuid;
  required_scope text;
  grant_row public.gym_agent_grants;
  p public.gym_plans;
  wid bigint;
  fb public.gym_workout_feedback;
  result jsonb;
  lim integer := least(100, greatest(1, coalesce((a->>'limit')::integer, 20)));
begin
  if op not in ('get_next_session','log_workout_feedback','list_events','get_webhook','save_webhook') then
    raise exception 'unknown_operation';
  end if;
  if token_hash is not null then
    if op in ('get_webhook','save_webhook') then raise exception 'forbidden' using errcode = '42501'; end if;
    select g.* into grant_row from public.gym_agent_grants g
      join public.gym_agent_tokens t on t.grant_id = g.id
      where t.hash = token_hash and t.expires_at > now() and g.revoked_at is null
      for update of g;
    if not found then raise exception 'unauthorized' using errcode = '28000'; end if;
    uid := grant_row.user_id;
    required_scope := case when op = 'log_workout_feedback' then 'plans.write' else 'training.read' end;
    if not required_scope = any(grant_row.scopes) then
      raise exception 'forbidden' using errcode = '42501';
    end if;
    insert into public.gym_agent_rate_limits(bucket) values(grant_row.id::text)
      on conflict(bucket) do update set
      count = case when gym_agent_rate_limits.started_at < now() - interval '1 minute' then 1 else gym_agent_rate_limits.count + 1 end,
      started_at = case when gym_agent_rate_limits.started_at < now() - interval '1 minute' then now() else gym_agent_rate_limits.started_at end;
    if (select count from public.gym_agent_rate_limits where bucket = grant_row.id::text) > 120 then
      raise exception 'rate_limited' using errcode = 'P0001';
    end if;
  else
    uid := owner_id;
    if uid is null then raise exception 'unauthorized' using errcode = '28000'; end if;
  end if;

  if op = 'get_next_session' then
    -- Next not-yet-started plan: scheduled today or later (earliest first), else the
    -- newest unscheduled plan of the last 14 days. Older forgotten plans are ignored.
    select * into p from public.gym_plans gp
      where gp.user_id = uid and gp.workout_id is null and (
        ((gp.definition->>'scheduled_at') is not null
          and (gp.definition->>'scheduled_at')::timestamptz
            >= date_trunc('day', now() at time zone 'Europe/Berlin') at time zone 'Europe/Berlin')
        or ((gp.definition->>'scheduled_at') is null and gp.created_at >= now() - interval '14 days'))
      order by (gp.definition->>'scheduled_at') is null,
        (gp.definition->>'scheduled_at')::timestamptz asc nulls last,
        gp.created_at desc
      limit 1;
    result := jsonb_build_object(
      'plan', case when p.id is null then null else jsonb_build_object(
        'id', p.id, 'revision', p.revision, 'name', p.definition->>'name',
        'scheduled_at', p.definition->'scheduled_at',
        'overdue', coalesce((p.definition->>'scheduled_at')::timestamptz < now(), false),
        'rationale', p.definition->>'rationale',
        'items', (select coalesce(jsonb_agg(jsonb_build_object(
            'exercise_id', (item->>'exercise_id')::bigint,
            'name', (select e.name from public.exercises e where e.id = (item->>'exercise_id')::bigint and (e.public or e.userid = uid)),
            'sets', item->'sets') order by ord), '[]'::jsonb)
          from jsonb_array_elements(p.definition->'items') with ordinality as x(item, ord)),
        'created_at', p.created_at) end,
      'last_workout', (select jsonb_build_object('id', w.id, 'name', w.name, 'started_at', w.created_at,
            'finished_at', w.finished_at,
            'days_ago', (current_date - (w.created_at at time zone 'Europe/Berlin')::date))
          from public.workouts w where w.userid = uid and w.status::text = 'finished'
          order by w.created_at desc nulls last, w.id desc limit 1),
      'active_workout', (select jsonb_build_object('id', w.id, 'name', w.name, 'started_at', w.created_at)
          from public.workouts w where w.userid = uid and w.status::text = 'active'
          order by w.created_at desc nulls last, w.id desc limit 1));
  elsif op = 'log_workout_feedback' then
    if a ? 'workout_id' then
      wid := (a->>'workout_id')::bigint;
    else
      select w.id into wid from public.workouts w where w.userid = uid and w.status::text = 'finished'
        order by w.finished_at desc nulls last, w.id desc limit 1;
    end if;
    perform 1 from public.workouts where id = wid and userid = uid and status::text = 'finished' for update;
    if not found then raise exception 'finished_workout_required' using errcode = '42501'; end if;
    -- Given fields replace, omitted ones stay. A note is appended, so a later
    -- remark ("Schulter zwickt") does not erase what was written in the app.
    insert into public.gym_workout_feedback as f(workout_id, user_id, difficulty, note, mood, energy, pain, source)
      values (wid, uid, (a->>'difficulty')::int, coalesce(a->>'note', ''),
        (a->>'mood')::smallint, (a->>'energy')::smallint, nullif(a->>'pain', ''),
        case when token_hash is null then 'web' else 'agent' end)
    on conflict (workout_id) do update set
      difficulty = case when a ? 'difficulty' then excluded.difficulty else f.difficulty end,
      mood = case when a ? 'mood' then excluded.mood else f.mood end,
      energy = case when a ? 'energy' then excluded.energy else f.energy end,
      pain = case when a ? 'pain' then excluded.pain else f.pain end,
      note = case when coalesce(a->>'note', '') = '' or position(a->>'note' in f.note) > 0 then f.note
        when f.note = '' then a->>'note'
        else left(f.note || E'\n' || (a->>'note'), 2000) end,
      source = excluded.source, revision = f.revision + 1, updated_at = now()
    where f.user_id = uid
    returning * into fb;
    if fb.workout_id is null then raise exception 'forbidden' using errcode = '42501'; end if;
    result := to_jsonb(fb) - 'user_id' || jsonb_build_object('workout_name',
      (select name from public.workouts where id = wid));
  elsif op = 'list_events' then
    select coalesce(jsonb_agg(to_jsonb(x) order by x.id), '[]'::jsonb) into result from (
      select e.id, e.type, e.workout_id, e.created_at,
        case when e.type = 'workout_started' then e.payload || jsonb_build_object('plan_id',
          (select gp.id from public.gym_plans gp where gp.workout_id = e.workout_id and gp.user_id = uid))
          else e.payload end as payload
      from public.gym_events e
      where e.user_id = uid and e.id > coalesce((a->>'after')::bigint, 0)
        and (not (a ? 'type') or e.type = a->>'type')
      order by case when a ? 'after' then e.id end asc, e.id desc
      limit lim) x;
  elsif op = 'get_webhook' then
    select jsonb_build_object('url', h.url, 'token', h.token, 'enabled', h.enabled, 'updated_at', h.updated_at,
        'delivery', to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is not null)
      into result from public.gym_webhooks h where h.user_id = uid;
  else -- save_webhook (web session only)
    if coalesce(a->>'url', '') = '' then
      delete from public.gym_webhooks where user_id = uid;
      return null;
    end if;
    insert into public.gym_webhooks(user_id, url, token, enabled)
      values (uid, a->>'url', replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
        coalesce((a->>'enabled')::boolean, true))
    on conflict (user_id) do update set url = excluded.url, enabled = excluded.enabled,
      token = case when coalesce((a->>'rotate')::boolean, false) then excluded.token else gym_webhooks.token end,
      updated_at = now();
    select jsonb_build_object('url', h.url, 'token', h.token, 'enabled', h.enabled, 'updated_at', h.updated_at,
        'delivery', to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is not null)
      into result from public.gym_webhooks h where h.user_id = uid;
  end if;
  return result;
end $$;
revoke all on function public.gym_assistant_execute(text,jsonb,uuid,text) from public,anon,authenticated;
grant execute on function public.gym_assistant_execute(text,jsonb,uuid,text) to service_role;

notify pgrst, 'reload schema';
commit;
