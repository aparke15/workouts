import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { App } from './App';
import { syncConfigured } from './sync/config';
import { watchForUpdates } from './ui/updates';
import { applyCachedTheme } from './ui/theme';
import './index.css';

watchForUpdates();
applyCachedTheme();

// Which program is active used to be saved per phone; it's synced with the space now.
void import('./db/repo').then((m) => m.migrateActiveSetting());

// Ask the browser not to evict IndexedDB under storage pressure (Safari is aggressive about this).
void navigator.storage?.persist?.();

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);

// Sync (and the Supabase client) load after first render, only in builds that have it.
if (syncConfigured()) void import('./sync/runner').then((m) => m.startSync());
