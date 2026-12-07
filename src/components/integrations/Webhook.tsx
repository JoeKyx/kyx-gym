'use client';
import { useEffect, useState } from 'react';

import { agentRequest } from '@/lib/integrations/client';

type Hook = {
  url: string;
  token: string;
  enabled: boolean;
  delivery: boolean;
} | null;

export default function Webhook() {
  const [hook, setHook] = useState<Hook>(null);
  const [url, setUrl] = useState('');
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const [loaded, setLoaded] = useState(false);
  useEffect(() => {
    let live = true;
    agentRequest<Hook>('get_webhook')
      .then((h) => {
        if (!live) return;
        setHook(h);
        setUrl(h?.url || '');
        setLoaded(true);
      })
      .catch((e) => live && setMessage(e.message));
    return () => {
      live = false;
    };
  }, []);
  async function save(input: { enabled?: boolean; rotate?: boolean } = {}) {
    setBusy(true);
    try {
      const h = await agentRequest<Hook>('save_webhook', {
        url: url.trim(),
        enabled: input.enabled ?? hook?.enabled ?? true,
        rotate: input.rotate ?? false,
      });
      setHook(h);
      setMessage(h ? 'Webhook gespeichert.' : 'Webhook entfernt.');
    } catch (e) {
      setMessage((e as Error).message);
    } finally {
      setBusy(false);
    }
  }
  return (
    <section className='space-y-3 rounded-xl border bg-white p-5'>
      <h2 className='text-xl font-semibold'>
        Webhook bei Trainingsbeginn/-ende
      </h2>
      <p>
        Kyx Gym schickt bei Start und Ende eines Workouts ein JSON per POST an
        diese HTTPS-Adresse, z. B. an deinen Sprachassistenten. Leer lassen und
        speichern entfernt den Webhook. Agenten können dieselben Ereignisse auch
        über das Tool <code>list_events</code> abfragen.
      </p>
      <input
        aria-label='Webhook-Adresse'
        className='w-full rounded border p-2'
        placeholder='https://…/api/event'
        value={url}
        onChange={(e) => setUrl(e.target.value)}
      />
      {hook && (
        <div className='space-y-1 text-sm'>
          <p>
            Header: <code>Authorization: Bearer {hook.token}</code>
          </p>
          {!hook.delivery && (
            <p className='text-amber-700'>
              Versand ist in der Datenbank noch nicht aktiv (pg_net fehlt).
            </p>
          )}
          <label className='flex items-center gap-2'>
            <input
              type='checkbox'
              checked={hook.enabled}
              disabled={busy}
              onChange={(e) => save({ enabled: e.target.checked })}
            />
            Aktiv
          </label>
        </div>
      )}
      <div className='flex flex-wrap gap-2'>
        <button
          className='rounded border p-2'
          disabled={!loaded || busy}
          onClick={() => save()}
        >
          Speichern
        </button>
        {hook && (
          <button
            className='rounded border p-2'
            disabled={busy}
            onClick={() => save({ rotate: true })}
          >
            Neuen Token erzeugen
          </button>
        )}
      </div>
      <p role='status'>{message}</p>
    </section>
  );
}
