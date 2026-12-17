// Keep the existing in-tab queue. Across tabs, serialize the whole operation,
// including membership refresh and any clear between the server call and local commit.
export function acrossTabs<T>(fn: () => Promise<T>): Promise<T> {
  if (typeof navigator === 'undefined' || !navigator.locks) return fn();
  return navigator.locks.request('workout-guy:sync', fn);
}
