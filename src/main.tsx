import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { App } from './App';
import { syncConfigured } from './sync/config';
import { watchForUpdates } from './ui/updates';
import './index.css';

watchForUpdates();

// Ask the browser not to evict IndexedDB under storage pressure (Safari is aggressive about this).
void navigator.storage?.persist?.();

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);

// Sync (and the Supabase client) load after first render, only in builds that have it.
if (syncConfigured()) void import('./sync/runner').then((m) => m.startSync());
