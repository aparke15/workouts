import { useSyncExternalStore } from 'react';

export interface Toast {
  id: number;
  message: string;
  undo?: () => Promise<void>;
}

let current: Toast | null = null;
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

export function useToast(): Toast | null {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => current,
  );
}
