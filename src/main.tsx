import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { registerSW } from 'virtual:pwa-register';
import { App } from './App';
import { seedIfNeeded } from './db/seed';
import { syncConfigured } from './sync/config';
import './index.css';

registerSW({ immediate: true });

// Ask the browser not to evict IndexedDB under storage pressure (Safari is aggressive about this).
void navigator.storage?.persist?.();

const root = createRoot(document.getElementById('root')!);
seedIfNeeded()
  .catch((e: unknown) => console.error('seed failed', e))
  .finally(() =>
    root.render(
      <StrictMode>
        <App />
      </StrictMode>,
    ),
  )
  .then(() => {
    // Sync (and the Supabase client) load after first render, only in builds that have it.
    if (syncConfigured()) void import('./sync/runner').then((m) => m.startSync());
  });
