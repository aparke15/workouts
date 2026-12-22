import manifest from '../data/howtos/rig.json';
import { useCallback, useEffect, useRef, useState } from 'react';
import {
  clipForEntry,
  clipLabel,
  clipUrl,
  demoKeyFor,
  parseAnimationManifest,
  playButtonLabel,
  stillPosition,
  type ExerciseClip,
} from '../domain/exerciseAnimation';
import type { LibraryEntry, SharedEntry } from '../domain/library';
import { Button } from './components/ui';

/*
 * Opt-in animated exercise demo player (phase 40): lazily loaded when a built-in how-to opens.
 * Never fetches video bytes until the user taps "play demo". Populates Cache Storage
 * (`exercise-clips-v1`) with validated complete HTTP 200 MP4 responses and enforces a 40-clip /
 * 12 MB LRU ceiling so repeat playback and seeking work offline via Workbox range requests.
 */

export const CLIP_CACHE = 'exercise-clips-v1';
export const MAX_CLIP_CACHE_COUNT = 40;
export const MAX_CLIP_CACHE_BYTES = 12 * 1024 * 1024;
const LRU_STORAGE_KEY = 'workout-guy.clip-lru.v1';

interface LruEntry {
  url: string;
  bytes: number;
  usedAt: number;
}

let manifestPromise: Promise<Record<string, ExerciseClip>> | null = null;
let loadedManifest: Record<string, ExerciseClip> | null = null;
const inFlight = new Map<string, Promise<'cached' | 'online-only'>>();

/** Lazily loads animations.json, caching the parsed manifest for the session. */
export function loadAnimationManifest(): Promise<Record<string, ExerciseClip>> {
  if (loadedManifest) return Promise.resolve(loadedManifest);
  if (!manifestPromise) {
    manifestPromise = import('../data/howtos/animations.json')
      .then((mod) => {
        loadedManifest = parseAnimationManifest(mod.default);
        return loadedManifest;
      })
      .catch(() => {
        manifestPromise = null;
        return parseAnimationManifest(null);
      });
  }
  return manifestPromise;
}

function readLru(): LruEntry[] {
  try {
    const raw = localStorage.getItem(LRU_STORAGE_KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw) as unknown;
    if (!Array.isArray(parsed)) return [];
    return parsed.filter(
      (x): x is LruEntry =>
        typeof x === 'object' &&
        x !== null &&
        typeof (x as LruEntry).url === 'string' &&
        typeof (x as LruEntry).bytes === 'number' &&
        typeof (x as LruEntry).usedAt === 'number',
    );
  } catch {
    return [];
  }
}

function writeLru(entries: LruEntry[]): void {
  try {
    localStorage.setItem(LRU_STORAGE_KEY, JSON.stringify(entries));
  } catch {
    // Storage quota or private browsing; cache eviction is best-effort.
  }
}

async function touchAndEvict(cache: Cache, url: string, bytes: number): Promise<void> {
  const now = Date.now();
  const next = readLru().filter((e) => e.url !== url);
  next.push({ url, bytes, usedAt: now });
  next.sort((a, b) => a.usedAt - b.usedAt);

  let totalBytes = next.reduce((s, e) => s + e.bytes, 0);
  while (next.length > 1 && (next.length > MAX_CLIP_CACHE_COUNT || totalBytes > MAX_CLIP_CACHE_BYTES)) {
    const oldest = next.shift()!;
    totalBytes -= oldest.bytes;
    try {
      await cache.delete(oldest.url);
    } catch {
      // Ignore delete failures on already-evicted entries.
    }
  }
  writeLru(next);
}

/** True if a validated complete HTTP 200 response for `clip` is already in `exercise-clips-v1`. */
export async function isClipCached(clip: ExerciseClip): Promise<boolean> {
  if (typeof caches === 'undefined') return false;
  try {
    const cache = await caches.open(CLIP_CACHE);
    const match = await cache.match(clipUrl(clip));
    if (!match || match.status !== 200) return false;
    const len = Number(match.headers.get('content-length'));
    return !Number.isFinite(len) || len === 0 || len === clip.bytes;
  } catch {
    return false;
  }
}

/**
 * Ensures the complete MP4 for `clip` is fetched (without a Range header), validated against
 * status 200, `video/mp4` content-type, and exact byte length, and stored in `exercise-clips-v1`.
 * Deduplicates concurrent requests by URL. Throws on network/validation failure.
 */
export function ensureClipCached(clip: ExerciseClip): Promise<'cached' | 'online-only'> {
  const url = clipUrl(clip);
  const existing = inFlight.get(url);
  if (existing) return existing;

  const task = (async (): Promise<'cached' | 'online-only'> => {
    const hasCache = typeof caches !== 'undefined';
    if (hasCache) {
      try {
        const cache = await caches.open(CLIP_CACHE);
        const hit = await cache.match(url);
        if (hit && hit.status === 200) {
          const len = Number(hit.headers.get('content-length'));
          if (!Number.isFinite(len) || len === 0 || len === clip.bytes) {
            await touchAndEvict(cache, url, clip.bytes);
            return 'cached';
          }
          await cache.delete(url);
        }
      } catch {
        // Fall through to network fetch.
      }
    }

    const res = await fetch(url, { credentials: 'same-origin' });
    if (res.status !== 200) {
      throw new Error(`unexpected status ${res.status}`);
    }
    const contentType = (res.headers.get('content-type') ?? '').toLowerCase();
    if (!contentType.includes('video/mp4')) {
      throw new Error(`unexpected content-type ${contentType || 'missing'}`);
    }
    const buf = await res.arrayBuffer();
    if (buf.byteLength !== clip.bytes) {
      throw new Error(`unexpected clip size ${buf.byteLength} (expected ${clip.bytes})`);
    }

    if (!hasCache) return 'online-only';
    try {
      const cache = await caches.open(CLIP_CACHE);
      const complete = new Response(buf, {
        status: 200,
        headers: {
          'content-type': 'video/mp4',
          'content-length': String(buf.byteLength),
        },
      });
      await cache.put(url, complete);
      await touchAndEvict(cache, url, buf.byteLength);
      return 'cached';
    } catch {
      // Quota exceeded or Cache API blocked: play online without promising offline storage.
      return 'online-only';
    }
  })().finally(() => {
    inFlight.delete(url);
  });

  inFlight.set(url, task);
  return task;
}

type Phase = 'idle' | 'loading' | 'ready' | 'offline' | 'error';

function prefersReducedMotion(): boolean {
  return typeof window !== 'undefined' && typeof window.matchMedia === 'function' && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
}

/** Opt-in demo player rendered inside a built-in HowTo after the "do it" steps. */
export default function ExerciseAnimation({ entry }: { entry: LibraryEntry | SharedEntry }) {
  const [clips, setClips] = useState<Record<string, ExerciseClip> | null>(() => loadedManifest);
  const clip = clips ? clipForEntry(entry, clips) : undefined;
  const clipKey = clip ? `${entry.name}:${clip.file}` : '';

  const [phase, setPhase] = useState<Phase>('idle');
  const [savedOffline, setSavedOffline] = useState(false);
  const [videoOnly, setVideoOnly] = useState(false);
  const [needsReplay, setNeedsReplay] = useState(false);
  const videoRef = useRef<HTMLVideoElement | null>(null);
  // Time of the still pose while reduced motion has it on screen, before the first play.
  const stillRef = useRef<number | null>(null);
  const activeKeyRef = useRef(clipKey);
  activeKeyRef.current = clipKey;

  useEffect(() => {
    if (clips) return;
    let cancelled = false;
    void loadAnimationManifest().then((m) => {
      if (!cancelled) setClips(m);
    });
    return () => {
      cancelled = true;
    };
  }, [clips]);

  // Reset player state whenever the exercise or clip changes (prevents stale clips after swap).
  useEffect(() => {
    setVideoOnly(false);
    setPhase('idle');
    setNeedsReplay(false);
    setSavedOffline(false);
    if (!clip) return;
    let cancelled = false;
    void isClipCached(clip).then((cached) => {
      if (!cancelled) setSavedOffline(cached);
    });
    return () => {
      cancelled = true;
    };
  }, [clipKey, clip]);

  // Pause when backgrounded or unmounted (collapse, close, navigation).
  useEffect(() => {
    const pause = () => videoRef.current?.pause();
    const onVis = () => {
      if (document.hidden) pause();
    };
    document.addEventListener('visibilitychange', onVis);
    return () => {
      document.removeEventListener('visibilitychange', onVis);
      pause();
    };
  }, [clipKey]);

  // Trigger playback once the video element mounts in the ready state. Reduced motion waits
  // for the play control on a representative frame instead (see onLoadedMetadata).
  useEffect(() => {
    if (phase !== 'ready') return;
    const el = videoRef.current;
    if (!el) return;
    setNeedsReplay(false);
    stillRef.current = null;
    if (prefersReducedMotion()) return;
    const p = el.play();
    if (p && typeof p.catch === 'function') {
      p.catch(() => {
        if (activeKeyRef.current === clipKey) setNeedsReplay(true);
      });
    }
  }, [phase, clipKey]);

  // The 3D demo never depends on an MP4. Offer "use video" only when a clip exists.
  const key = demoKeyFor(entry, rig.demos);
  if (key && !videoOnly) {
    return <RigDemo key={key} name={entry.name} demo={rig.demos[key]!}
      fallback={clip ? () => setVideoOnly(true) : undefined} />;
  }
  if (!clip) return null;

  const url = clipUrl(clip);
  const reducedMotion = prefersReducedMotion();

  const start = async () => {
    const requestKey = clipKey;
    const alreadyCached = await isClipCached(clip);
    if (activeKeyRef.current !== requestKey) return;
    if (!alreadyCached && typeof navigator !== 'undefined' && navigator.onLine === false) {
      setPhase('offline');
      return;
    }
    setPhase('loading');
    try {
      const result = await ensureClipCached(clip);
      if (activeKeyRef.current !== requestKey) return;
      setSavedOffline(result === 'cached');
      setPhase('ready');
    } catch {
      if (activeKeyRef.current !== requestKey) return;
      setPhase(typeof navigator !== 'undefined' && navigator.onLine === false ? 'offline' : 'error');
    }
  };

  if (phase === 'idle') {
    return (
      <div className="flex flex-col gap-1">
        <Button
          size="md"
          className="flex w-full items-center justify-between"
          onClick={() => void start()}
        >
          <span>▶ {playButtonLabel(clip)}</span>
          {savedOffline && <span className="text-xs font-normal text-dim">saved offline</span>}
        </Button>
      </div>
    );
  }

  if (phase === 'loading') {
    return (
      <div className="flex aspect-square w-full max-w-[320px] items-center justify-center rounded-2xl border border-line bg-[#111113] text-sm text-dim">
        loading demo…
      </div>
    );
  }

  if (phase === 'offline') {
    return (
      <div className="flex items-center justify-between gap-2 rounded-xl border border-line px-3 py-2.5 text-sm text-dim">
        <span>demo unavailable offline</span>
        <Button size="sm" variant="ghost" onClick={() => void start()}>
          retry
        </Button>
      </div>
    );
  }

  if (phase === 'error') {
    return (
      <div className="flex items-center justify-between gap-2 rounded-xl border border-line px-3 py-2.5 text-sm text-dim">
        <span>couldn&apos;t load demo</span>
        <Button size="sm" variant="ghost" onClick={() => void start()}>
          retry
        </Button>
      </div>
    );
  }

  return (
    <div className="flex flex-col gap-1.5">
      <div className="relative aspect-square w-full max-w-[320px] overflow-hidden rounded-2xl border border-line bg-[#111113]">
        <video
          key={url}
          ref={videoRef}
          src={url}
          controls
          muted
          playsInline
          preload={reducedMotion ? 'auto' : 'none'}
          onLoadedMetadata={(e) => {
            const el = e.currentTarget;
            if (!prefersReducedMotion() || !el.paused) return;
            // Land inside the last frame. Some browsers paint nothing at the exact end.
            stillRef.current = Math.min(stillPosition(clip) * el.duration, el.duration - 0.025);
            el.currentTime = stillRef.current;
          }}
          onPlay={(e) => {
            // Play a hold, jump or carry from its setup, unless the lifter picked another position.
            const still = stillRef.current;
            stillRef.current = null;
            if (still !== null && clip.loop === false && Math.abs(e.currentTarget.currentTime - still) < 0.01) {
              e.currentTarget.currentTime = 0;
            }
          }}
          crossOrigin="anonymous"
          loop={!reducedMotion && clip.loop !== false}
          aria-label={clipLabel(entry.name, clip)}
          onError={() => {
            if (activeKeyRef.current === clipKey) {
              setPhase(typeof navigator !== 'undefined' && navigator.onLine === false ? 'offline' : 'error');
            }
          }}
          className="h-full w-full object-contain"
        />
      </div>
      <div className="flex items-center justify-between gap-2 text-xs text-dim">
        <span>{clip.variant ? `shown with ${clip.variant}` : 'illustrated demo'}</span>
        <div className="flex items-center gap-2">
          {savedOffline && <span>saved offline</span>}
          {needsReplay && (
            <Button
              size="sm"
              variant="ghost"
              onClick={() => {
                setNeedsReplay(false);
                void videoRef.current?.play().catch(() => setNeedsReplay(true));
              }}
            >
              replay demo
            </Button>
          )}
        </div>
      </div>
    </div>
  );
}

interface RigFiles {
  /** Equipment shown, for the button and caption. Bodyweight demos have none. */
  variant?: string;
  /** Keys into `props`: held equipment and furniture, possibly none. */
  props: string[];
  track: string;
  trackBytes: number;
  /** Key pose of a movement that plays once and ends elsewhere, from 0 to 1. */
  preview?: number;
}

const rig = manifest as {
  mannequin: string;
  mannequinBytes: number;
  props: Record<string, { file: string; bytes: number }>;
  demos: Record<string, RigFiles>;
};
const RIG_CACHE = 'exercise-3d-v1';
// This module's build hash changes with its dynamic imports. Only advertise offline
// playback if the corresponding renderer is still cached for this build.
const VIEWER_KEY = import.meta.url + '?viewer';
type Viewer = typeof import('./exerciseViewer');
type Loaded = { Viewer: Viewer['ExerciseViewer']; demo: Awaited<ReturnType<Viewer['loadDemo']>> };

function RigDemo({ name, demo: files, fallback }: { name: string; demo: RigFiles; fallback?: () => void }) {
  const [phase, setPhase] = useState<Phase>('idle');
  const [ready, setReady] = useState<Loaded>();
  const [saved, setSaved] = useState(false);
  const fail = useCallback(() => setPhase(navigator.onLine ? 'error' : 'offline'), []);
  useEffect(() => {
    const abort = new AbortController();
    const urls = [rig.mannequin, files.track, ...files.props.map((prop) => rig.props[prop]!.file)]
      .map((file) => '/exercise-media/' + file);
    async function load() {
      const cache = typeof caches === 'undefined' ? undefined : await caches.open(RIG_CACHE).catch(() => undefined);
      const hits = await Promise.all(urls.map((url) => cache?.match(url).catch(() => undefined)));
      if (abort.signal.aborted) return;
      if (phase === 'idle') {
        const marker = await cache?.match(VIEWER_KEY).catch(() => undefined);
        const viewer = await marker?.text();
        const script = viewer && await cache?.match(viewer, { ignoreVary: true }).catch(() => undefined);
        if (!abort.signal.aborted) setSaved(Boolean(script) && hits.every((hit) => hit?.status === 200));
        return;
      }
      if (!navigator.onLine && hits.some((hit) => !hit)) return fail();
      const [module, responses] = await Promise.all([
        import('./exerciseViewer'),
        Promise.all(urls.map((url, i) => hits[i] ?? fetch(url, { signal: abort.signal }))),
      ]);
      if (responses.some((res) => res.status !== 200)) throw new Error('Missing demo');
      const [body, motion, ...props] = await Promise.all(responses.map((res) => res.clone().arrayBuffer()));
      const demo = await module.loadDemo(body!, motion!, Object.fromEntries(files.props.map((prop, i) => [prop, props[i]!])));
      // The first page can be uncontrolled until reload. Populate the same CacheFirst
      // cache then too, and keep online playback working when storage is unavailable.
      let cached = false;
      if (cache) {
        try {
          await Promise.all(responses.map((res, i) => hits[i] ? undefined : cache.put(urls[i]!, res)));
          if (!(await cache.match(module.viewerUrl, { ignoreVary: true }))) await cache.add(module.viewerUrl);
          await cache.put(VIEWER_KEY, new Response(module.viewerUrl));
          cached = true;
        } catch { /* private browsing or quota */ }
      }
      if (abort.signal.aborted) return;
      setSaved(cached);
      setReady({ Viewer: module.ExerciseViewer, demo });
      setPhase('ready');
    }
    if (phase === 'idle' || phase === 'loading') void load().catch(() => {
      if (!abort.signal.aborted) fail();
    });
    return () => abort.abort();
  }, [files, phase, fail]);

  const start = () => setPhase('loading');
  if (phase === 'idle') return (
    <Button className="flex w-full items-center justify-between" onClick={start}>
      <span>▶ {playButtonLabel(files)}</span>
      {saved && <span className="text-xs font-normal text-dim">saved offline</span>}
    </Button>
  );
  if (phase === 'ready' && ready) return (
    <div className="flex flex-col gap-1.5">
      <ready.Viewer demo={ready.demo} preview={files.preview} label={clipLabel(name, files)} onError={fail} />
      <div className="flex justify-between text-xs text-dim">
        <span>{files.variant ? `shown with ${files.variant}` : 'illustrated demo'}</span>
        {saved && <span>saved offline</span>}
      </div>
    </div>
  );
  if (phase === 'loading') return <p className="py-3 text-dim" role="status">loading demo…</p>;
  return (
    <div className="flex flex-wrap items-center justify-between gap-2 text-sm text-dim">
      <span role="status">{phase === 'offline' ? 'demo unavailable offline' : 'couldn’t load 3D demo'}</span>
      <Button size="sm" onClick={start}>retry</Button>
      {fallback && <Button size="sm" variant="ghost" onClick={fallback}>use video</Button>}
    </div>
  );
}
