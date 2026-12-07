'use client';
import { useEffect, useState } from 'react';

import { agentRequest } from '@/lib/integrations/client';

type Feedback = {
  difficulty: number | null;
  note: string;
  revision: number;
  mood?: number | null;
  energy?: number | null;
  pain?: string | null;
  source?: 'web' | 'agent' | null;
};
const scale = ['', 'sehr schlecht', 'schlecht', 'okay', 'gut', 'sehr gut'];
export default function WorkoutFeedback({ workoutId }: { workoutId: number }) {
  const [data, setData] = useState<Feedback>({
    difficulty: null,
    note: '',
    revision: 0,
  });
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const [loaded, setLoaded] = useState(false);
  useEffect(() => {
    let live = true;
    agentRequest<Feedback | null>('get_feedback', { workout_id: workoutId })
      .then((d) => {
        if (live) {
          if (d) setData(d);
          setLoaded(true);
        }
      })
      .catch((e) => {
        if (live) setMessage(e.message);
      });
    return () => {
      live = false;
    };
  }, [workoutId]);
  async function save() {
    setBusy(true);
    try {
      const d = await agentRequest<Feedback>('save_feedback', {
        workout_id: workoutId,
        ...data,
      });
      setData(d);
      setMessage('Feedback gespeichert.');
    } catch (e) {
      setMessage((e as Error).message);
    } finally {
      setBusy(false);
    }
  }
  return (
    <section className='space-y-3 rounded-xl border bg-white p-4'>
      <h2 className='text-xl font-semibold'>
        Wie war dein Workout? (freiwillig)
      </h2>
      <p>
        Dein Feedback hilft deinem Agenten, zukünftige Vorgaben einzuordnen.
      </p>
      {(data.mood || data.energy || data.pain) && (
        <dl className='grid grid-cols-[auto_1fr] gap-x-3 gap-y-1 rounded bg-gray-50 p-3 text-sm'>
          {data.mood ? (
            <>
              <dt className='font-medium'>Stimmung</dt>
              <dd>
                {data.mood}/5 – {scale[data.mood]}
              </dd>
            </>
          ) : null}
          {data.energy ? (
            <>
              <dt className='font-medium'>Energie</dt>
              <dd>
                {data.energy}/5 – {scale[data.energy]}
              </dd>
            </>
          ) : null}
          {data.pain ? (
            <>
              <dt className='font-medium'>Beschwerden</dt>
              <dd>{data.pain}</dd>
            </>
          ) : null}
          {data.source === 'agent' && (
            <dd className='col-span-2 text-gray-500'>
              Von deinem Assistenten erfasst.
            </dd>
          )}
        </dl>
      )}
      <label className='block'>
        Wie schwer war es?
        <select
          className='ml-2 rounded border p-2'
          value={data.difficulty ?? ''}
          onChange={(e) =>
            setData({
              ...data,
              difficulty: e.target.value ? Number(e.target.value) : null,
            })
          }
        >
          <option value=''>Keine Angabe</option>
          {Array.from({ length: 10 }, (_, i) => (
            <option key={i} value={i + 1}>
              {i + 1}
              {i === 0 ? ' – sehr leicht' : i === 9 ? ' – sehr schwer' : ''}
            </option>
          ))}
        </select>
      </label>
      <label className='block'>
        Hast du etwas angepasst? Warum?
        <textarea
          className='mt-1 block w-full rounded border p-2'
          maxLength={2000}
          placeholder='Zum Beispiel: weniger Zeit, Gerät belegt, heute weniger Energie.'
          value={data.note}
          onChange={(e) => setData({ ...data, note: e.target.value })}
        />
      </label>
      <button
        className='rounded border p-2'
        disabled={!loaded || busy}
        onClick={save}
      >
        Feedback speichern
      </button>
      <p role='status'>{message}</p>
    </section>
  );
}
