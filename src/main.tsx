import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { registerSW } from 'virtual:pwa-register';
import { App } from './App';
import { syncConfigured } from './sync/config';
import './index.css';

registerSW({ immediate: true });

// Ask the browser not to evict IndexedDB under storage pressure (Safari is aggressive about this).
void navigator.storage?.persist?.();

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);

// Sync (and the Supabase client) load after first render, only in builds that have it.
if (syncConfigured()) void import('./sync/runner').then((m) => m.startSync());
