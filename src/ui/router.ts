import { useSyncExternalStore } from 'react';

export type Route =
  /** With a program: that program's `week` pinned, or one of its days (`dayId`) to look over. */
  | { name: 'today'; programId?: string; week?: number; dayId?: string }
  | { name: 'log'; exerciseId: string; week: number }
  | { name: 'edit'; programId?: string }
  | { name: 'editDay'; programId: string; dayId: string }
  | { name: 'editExercise'; programId: string; exerciseId: string }
  | { name: 'next'; programId: string }
  /** With a template: picking one, with this one picked (and what the program was going to be called). */
  | { name: 'new'; templateId?: string; programName?: string }
  /** After picking a built-in program template. */
  | { name: 'startWeights'; templateId: string; programName?: string }
  /** Workout templates, to start as a one-off. */
  | { name: 'workoutTemplates' }
  | { name: 'report'; programId: string }
  | { name: 'progress' }
  | { name: 'exercise'; key: string }
  | { name: 'calendar' }
  /** A finished workout, to fix its times. */
  | { name: 'workout'; id: string }
  | { name: 'clients' }
  | { name: 'timer' }
  /** `backup`: open the back-up sheet (from the backup nudge). */
  | { name: 'account'; backup?: boolean };

export function parseRoute(hash: string): Route {
  const parts = hash.replace(/^#\/?/, '').split('/').filter(Boolean).map(decodeURIComponent);
  const [head, a, b, c] = parts;
  switch (head) {
    case 'log':
      if (a && b) return { name: 'log', exerciseId: a, week: Number(b) };
      break;
    case 'today':
      // #/today/<program>/<week>[/<day>]. (Older links were #/today/<week>/<day>: just today.)
      return a && b && !/^\d+$/.test(a) ? { name: 'today', programId: a, week: Number(b), dayId: c } : { name: 'today' };
    case 'edit':
      if (a && b === 'day' && c) return { name: 'editDay', programId: a, dayId: c };
      if (a && b === 'ex' && c) return { name: 'editExercise', programId: a, exerciseId: c };
      return { name: 'edit', programId: a };
    case 'next':
      if (a) return { name: 'next', programId: a };
      break;
    case 'new':
      return a === 'template' && b ? { name: 'new', templateId: b, programName: c } : { name: 'new' };
    case 'start-weights':
      if (a) return { name: 'startWeights', templateId: a, programName: b };
      break;
    case 'workout-templates':
      return { name: 'workoutTemplates' };
    case 'report':
      if (a) return { name: 'report', programId: a };
      break;
    case 'progress':
      return a ? { name: 'exercise', key: a } : { name: 'progress' };
    case 'calendar':
      return { name: 'calendar' };
    case 'workout':
      if (a) return { name: 'workout', id: a };
      break;
    case 'clients':
      return { name: 'clients' };
    case 'timer':
      return { name: 'timer' };
    case 'account':
    case 'sync':
      return a === 'backup' ? { name: 'account', backup: true } : { name: 'account' };
  }
  return { name: 'today' };
}

export function href(r: Route): string {
  switch (r.name) {
    case 'today':
      return r.programId && r.week ? `#/today/${r.programId}/${r.week}${r.dayId ? `/${r.dayId}` : ''}` : '#/today';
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
      return r.templateId ? `#/new/template/${encodeURIComponent(r.templateId)}${r.programName ? `/${encodeURIComponent(r.programName)}` : ''}` : '#/new';
    case 'startWeights':
      return `#/start-weights/${encodeURIComponent(r.templateId)}${r.programName ? `/${encodeURIComponent(r.programName)}` : ''}`;
    case 'workoutTemplates':
      return '#/workout-templates';
    case 'report':
      return `#/report/${r.programId}`;
    case 'progress':
      return '#/progress';
    case 'exercise':
      return `#/progress/${encodeURIComponent(r.key)}`;
    case 'calendar':
      return '#/calendar';
    case 'workout':
      return `#/workout/${encodeURIComponent(r.id)}`;
    case 'clients':
      return '#/clients';
    case 'timer':
      return '#/timer';
    case 'account':
      return r.backup ? '#/account/backup' : '#/account';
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
