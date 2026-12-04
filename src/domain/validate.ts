import { KINDS, type AccountKind, type Kind, type RecordKind } from './kinds';
import { id, isObj, num, opt } from './checks';

/*
 * Checks a record that came from somewhere else (another device in the space, or an imported
 * file) before it's stored. Each kind's own rules live with the kind, in kinds.ts; anything
 * outside them is dropped.
 */

export { LIMITS, isMarkEmoji } from './checks';

/** True if `data` is a sane record of `kind`. Deletion markers only need their ids. */
function isValid(kind: Kind, data: unknown): boolean {
  if (!isObj(data) || !id(data['id']) || !num(data['updatedAt'], 0) || !opt(data['createdAt'], (v) => num(v, 0))) return false;
  if (data['deletedAt'] !== undefined && data['deletedAt'] !== null) return num(data['deletedAt'], 0);
  return KINDS[kind].check(data);
}

/** True if `data` is a sane space record of `kind`. Deletion markers only need their ids. */
export const isValidRecord: (kind: RecordKind, data: unknown) => boolean = isValid;

/** True if `data` is a sane account record of `kind` (body weight entry, settings, timer). */
export const isValidAccountRecord: (kind: AccountKind, data: unknown) => boolean = isValid;
