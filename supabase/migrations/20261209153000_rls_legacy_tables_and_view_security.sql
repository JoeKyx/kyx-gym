-- Security advisor clean-up (09.12.2026).
--
-- 1. RLS on the four legacy tables that were fully open to anon/authenticated
--    via PostgREST (read, write, delete). Policies keep what the app uses:
--    - friendrequests: SocialContext reads own pending requests (both sides,
--      plus realtime); send_friend_request/accept_friend/decline_friend are
--      SECURITY INVOKER and insert/delete as the calling user.
--    - news/feednews: no app code uses them; only public rows readable.
--    - required_xp: unused lookup (level-up uses experience_level); read-only.
-- 2. Stats views ran as their owner (SECURITY DEFINER) and exposed every
--    user's training stats to anon. security_invoker makes them respect the
--    RLS of workouts/sets/workout_items (own, friends, public profiles), which
--    is exactly what the stats pages query.
-- 3. Pin search_path on legacy functions (same value Supabase roles use by
--    default, so behaviour is unchanged).
begin;

alter table public.friendrequests enable row level security;
alter table public.news enable row level security;
alter table public.feednews enable row level security;
alter table public.required_xp enable row level security;

create policy friendrequests_select_own on public.friendrequests
  for select to authenticated
  using ((select auth.uid()) in (requesterid, requestedid));

create policy friendrequests_insert_own on public.friendrequests
  for insert to authenticated
  with check (requesterid = (select auth.uid()) and requestedid <> requesterid);

create policy friendrequests_delete_own on public.friendrequests
  for delete to authenticated
  using ((select auth.uid()) in (requesterid, requestedid));

create policy news_select_public on public.news
  for select to authenticated
  using (public = true);

create policy feednews_select_public on public.feednews
  for select to authenticated
  using (public = true);

create policy required_xp_select on public.required_xp
  for select to authenticated
  using (true);

alter view public.exercise_count set (security_invoker = on);
alter view public.exercise_history set (security_invoker = on);
alter view public.favorite_exercise set (security_invoker = on);
alter view public.muscles_count set (security_invoker = on);
alter view public.max_weight set (security_invoker = on);
alter view public.most_volume_set set (security_invoker = on);
alter view public.category_count set (security_invoker = on);
alter view public.unifiedfeed set (security_invoker = on);

do $$
declare
  fn regprocedure;
begin
  for fn in
    select p.oid::regprocedure
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.prokind = 'f'
      and not exists (
        select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%'
      )
      and not exists (
        select 1 from pg_depend d
        where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'
      )
  loop
    execute format('alter function %s set search_path = public, extensions, pg_temp', fn);
  end loop;
end $$;

commit;
