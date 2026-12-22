import { isObj } from './checks';
import { BUILT_IN, findInLibrary, libraryKey, type LibraryEntry, type SharedEntry } from './library';

/*
 * Animated how-tos (phase 40): 3D tracks and optional MP4 clips share the same built-in
 * catalog lookup. The UI loads both manifests lazily to keep them out of the main bundle.
 */

export const ANIMATION_FORMAT = 'workout-guy/exercise-animations@1';
export const ANIMATION_MEDIA_DIR = '/exercise-media/';
export const SAFE_CLIP_FILE = /^[a-z0-9-]+\.[a-f0-9]{16}\.mp4$/;
export const MAX_CLIP_BYTES = 2_000_000;
export const MAX_CLIP_DURATION_MS = 30_000;

export interface ExerciseClip {
  file: string;
  /** Equipment or setup shown when the exercise admits multiple variants (e.g. "dumbbells"). */
  variant?: string;
  bytes: number;
  durationMs: number;
  /** Setup into a hold. Leave the last frame on screen until replayed. */
  loop?: false;
  /** Where a movement that plays once shows its key pose, from 0 to 1. Defaults to the last frame. */
  preview?: number;
}

export interface AnimationManifest {
  format: typeof ANIMATION_FORMAT;
  clips: Record<string, ExerciseClip>;
}

const CONTROL_CHAR = /[\x00-\x1f\x7f]/;

/** Validates a single clip entry from animations.json; rejects unsafe paths or out-of-range metadata. */
export function parseExerciseClip(raw: unknown): ExerciseClip | undefined {
  if (!isObj(raw)) return undefined;
  const { file, variant, bytes, durationMs, loop, preview } = raw;
  if (typeof file !== 'string' || !SAFE_CLIP_FILE.test(file)) return undefined;
  if (typeof bytes !== 'number' || !Number.isInteger(bytes) || bytes < 1 || bytes > MAX_CLIP_BYTES) return undefined;
  if (typeof durationMs !== 'number' || !Number.isInteger(durationMs) || durationMs < 100 || durationMs > MAX_CLIP_DURATION_MS) return undefined;
  if (loop !== undefined && loop !== false) return undefined;
  const clip: ExerciseClip = { file, bytes, durationMs };
  if (loop === false) clip.loop = false;
  if (preview !== undefined) {
    if (loop !== false || typeof preview !== 'number' || !(preview > 0 && preview < 1)) return undefined;
    clip.preview = preview;
  }
  if (variant !== undefined) {
    if (typeof variant !== 'string') return undefined;
    const trimmed = variant.trim();
    if (trimmed.length === 0 || trimmed.length > 40 || CONTROL_CHAR.test(trimmed)) return undefined;
    clip.variant = trimmed;
  }
  return clip;
}

/** Validates an animation manifest and returns a null-prototype map of canonical key → clip. */
export function parseAnimationManifest(raw: unknown): Record<string, ExerciseClip> {
  const out: Record<string, ExerciseClip> = Object.create(null) as Record<string, ExerciseClip>;
  if (!isObj(raw) || raw['format'] !== ANIMATION_FORMAT || !isObj(raw['clips'])) return out;
  for (const [key, value] of Object.entries(raw['clips'])) {
    const clip = parseExerciseClip(value);
    if (clip) out[key] = clip;
  }
  return out;
}

/**
 * Resolves a demo for a library entry. Rejects shared entries and uses an own-property lookup
 * on `libraryKey(entry.name)` so prototype properties or user text can never match.
 */
export function demoForEntry<T>(entry: LibraryEntry | SharedEntry, demos: Record<string, T>): T | undefined {
  if ('status' in entry) return undefined;
  const key = libraryKey(entry.name);
  return Object.hasOwn(demos, key) ? demos[key] : undefined;
}

/** Only canonical built-in names and aliases resolve. Related names and free text do not. */
export function demoForName<T>(name: string, demos: Record<string, T>) {
  const entry = findInLibrary(name, BUILT_IN);
  if (!entry) return undefined;
  const demo = demoForEntry(entry, demos);
  return demo ? { entry, demo } : undefined;
}

/**
 * Position (0 to 1) of the still pose shown under reduced motion: a quarter into a loop,
 * the end of a hold, or the key pose of a jump or carry that finishes standing.
 */
export const stillPosition = ({ loop, preview }: { loop?: boolean; preview?: number }): number =>
  loop === false ? preview ?? 1 : 0.25;

export const clipForEntry = demoForEntry<ExerciseClip>;

export function clipForName(name: string, clips: Record<string, ExerciseClip>): { entry: LibraryEntry; clip: ExerciseClip } | undefined {
  const match = demoForName(name, clips);
  return match && { entry: match.entry, clip: match.demo };
}

/**
 * Canonical key of a built-in entry that has a 3D demo in `rig.json`. Shared entries never
 * resolve, and the own-property lookup keeps prototype names and user text out.
 */
export function demoKeyFor(entry: LibraryEntry | SharedEntry, demos: Record<string, unknown>): string | undefined {
  if ('status' in entry) return undefined;
  const key = libraryKey(entry.name);
  return Object.prototype.hasOwnProperty.call(demos, key) ? key : undefined;
}

/** Same-origin hashed path for a validated clip. */
export function clipUrl(clip: ExerciseClip): string {
  if (!SAFE_CLIP_FILE.test(clip.file)) throw new Error(`unsafe clip file: ${clip.file}`);
  return `${ANIMATION_MEDIA_DIR}${clip.file}`;
}

/** Button copy for the opt-in play control inside HowTo, for a clip or a 3D demo. */
export const playButtonLabel = (demo?: { variant?: string }): string =>
  demo?.variant ? `play demo · ${demo.variant}` : 'play demo';

/** Accessible label naming the exercise and equipment shown. */
export const clipLabel = (entryName: string, demo?: { variant?: string }): string =>
  demo?.variant ? `${entryName} (${demo.variant}) demo` : `${entryName} demo`;
