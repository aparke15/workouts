import { useSyncExternalStore } from 'react';
import { undoable } from '../db/undo';

export interface Toast {
  id: number;
  message: string;
  undo?: () => Promise<void>;
  /** A button other than undo (e.g. "reload"). */
  action?: { label: string; run: () => void };
}

let current: Toast | null = null;
// A toast that stays until it's acted on. Passing toasts show over it, then it comes back.
let pinned: Toast | null = null;
let timer: ReturnType<typeof setTimeout> | undefined;
let seq = 0;
const listeners = new Set<() => void>();
const emit = () => listeners.forEach((l) => l());

export const TOAST_MS = 5000;

export function showToast(message: string, undo?: () => Promise<void>): void {
  clearTimeout(timer);
  current = { id: ++seq, message, undo };
  emit();
  timer = setTimeout(dismissToast, TOAST_MS);
}

export function dismissToast(): void {
  clearTimeout(timer);
  current = null;
  emit();
}

/** Shows a toast that doesn't time out, with one button. */
export function pinToast(message: string, action: { label: string; run: () => void }): void {
  pinned = { id: ++seq, message, action };
  emit();
}

export function unpinToast(): void {
  pinned = null;
  emit();
}

export function useToast(): Toast | null {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => current ?? pinned,
  );
}

/**
 * Runs a destructive database action and shows a toast that can undo it (see `undoable`).
 * Side effects that aren't database writes (timers, navigation) belong after it, not in `action`.
 */
export async function withUndo<T>(message: string, action: () => Promise<T>): Promise<T> {
  const { value, undo } = await undoable(action);
  showToast(message, undo);
  return value;
}
