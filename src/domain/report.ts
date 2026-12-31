import type { LibraryEntry, SharedEntry } from './library';

/** Where reports go. */
const SUPPORT_EMAIL = 'support@integratedsoftware.dev';

/** An approved shared exercise that someone else suggested: the only kind with text a stranger wrote. */
export const canReport = (entry: LibraryEntry | SharedEntry | undefined): entry is SharedEntry =>
  entry !== undefined && 'status' in entry && entry.status === 'approved' && !entry.mine;

/**
 * The link that starts an email to us. About a shared exercise, it names the exercise and its id, so
 * a library admin can find it after a rename. Otherwise it carries nothing from the app.
 */
export function reportUrl(about?: Pick<SharedEntry, 'id' | 'name'>): string {
  const id = about && /^[A-Za-z0-9-]+$/.test(about.id) ? `library id: ${about.id}\n` : '';
  const body = `${about ? `exercise: ${about.name}\n${id}\n` : ''}what happened:\n\n`;
  return `mailto:${SUPPORT_EMAIL}?subject=${encodeURIComponent('workout guy: report a problem')}&body=${encodeURIComponent(body)}`;
}
