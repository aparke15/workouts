import { useSyncExternalStore } from 'react';

export type Route =
  | { name: 'today'; week?: number; dayId?: string }
  | { name: 'log'; exerciseId: string; week: number }
  | { name: 'edit'; programId?: string }
  | { name: 'editDay'; programId: string; dayId: string }
  | { name: 'editExercise'; programId: string; exerciseId: string }
  | { name: 'next'; programId: string }
  | { name: 'new' }
  | { name: 'report'; programId: string }
  | { name: 'progress' }
  | { name: 'exercise'; key: string }
  | { name: 'calendar' }
  | { name: 'account' };

export function parseRoute(hash: string): Route {
  const parts = hash.replace(/^#\/?/, '').split('/').filter(Boolean).map(decodeURIComponent);
  const [head, a, b, c] = parts;
  switch (head) {
    case 'log':
      if (a && b) return { name: 'log', exerciseId: a, week: Number(b) };
      break;
    case 'today':
      return { name: 'today', week: a ? Number(a) : undefined, dayId: b };
    case 'edit':
      if (a && b === 'day' && c) return { name: 'editDay', programId: a, dayId: c };
      if (a && b === 'ex' && c) return { name: 'editExercise', programId: a, exerciseId: c };
      return { name: 'edit', programId: a };
    case 'next':
      if (a) return { name: 'next', programId: a };
      break;
    case 'new':
      return { name: 'new' };
    case 'report':
      if (a) return { name: 'report', programId: a };
      break;
    case 'progress':
      return a ? { name: 'exercise', key: a } : { name: 'progress' };
    case 'calendar':
      return { name: 'calendar' };
    case 'account':
    case 'sync':
      return { name: 'account' };
  }
  return { name: 'today' };
}

export function href(r: Route): string {
  switch (r.name) {
    case 'today':
      return r.week ? (r.dayId ? `#/today/${r.week}/${r.dayId}` : `#/today/${r.week}`) : '#/today';
    case 'log':
      return `#/log/${r.exerciseId}/${r.week}`;
    case 'edit':
      return r.programId ? `#/edit/${r.programId}` : '#/edit';
    case 'editDay':
      return `#/edit/${r.programId}/day/${r.dayId}`;
    case 'editExercise':
      return `#/edit/${r.programId}/ex/${r.exerciseId}`;
    case 'next':
      return `#/next/${r.programId}`;
    case 'new':
      return '#/new';
    case 'report':
      return `#/report/${r.programId}`;
    case 'progress':
      return '#/progress';
    case 'exercise':
      return `#/progress/${encodeURIComponent(r.key)}`;
    case 'calendar':
      return '#/calendar';
    case 'account':
      return '#/account';
  }
}

export function go(r: Route, replace = false): void {
  const h = href(r);
  if (replace) history.replaceState(null, '', h);
  else location.hash = h;
  if (replace) window.dispatchEvent(new HashChangeEvent('hashchange'));
}

export function back(fallback: Route): void {
  if (history.length > 1) history.back();
  else go(fallback, true);
}

export function useRoute(): Route {
  const hash = useSyncExternalStore(
    (l) => {
      window.addEventListener('hashchange', l);
      return () => window.removeEventListener('hashchange', l);
    },
    () => location.hash,
  );
  return parseRoute(hash);
}
