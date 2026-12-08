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

// Without sync, this phone holds the only copy: ask the browser not to clear its storage
// (Safari is aggressive about this). With sync it's asked after each backup instead (Backup.tsx).
if (!syncConfigured()) void navigator.storage?.persist?.().catch(() => undefined);

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);

// Sync (and the Supabase client) load after first render, only in builds that have it.
if (syncConfigured()) void import('./sync/runner').then((m) => m.startSync());
