/// <reference types="vitest/config" />
import { readFileSync } from 'node:fs';
import { availableParallelism } from 'node:os';
import { resolve } from 'node:path';
import { defineConfig, loadEnv, type Plugin } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';
import { VitePWA } from 'vite-plugin-pwa';
import rig from './src/data/howtos/rig.json' with { type: 'json' };

// Runs in the service worker. Only activation retires the old release: while the
// reload prompt is up the waiting worker must leave the running app's files alone.
async function pruneExerciseCache(paths: string[]) {
  const name = 'exercise-3d-v1';
  if (!(await caches.has(name))) return;
  const cache = await caches.open(name);
  const current = new Set(paths);
  for (const request of await cache.keys()) {
    const { origin, pathname, search } = new URL(request.url);
    if (origin !== self.location.origin) continue;
    const marker = /^\/assets\/exerciseAnimation-[\w-]+\.js$/.test(pathname) && search === '?viewer';
    const asset = /^\/exercise-media\/[a-z0-9-]+\.[a-f0-9]{16}\.(glb|track)$/.test(pathname)
      || /^\/assets\/exerciseViewer-[\w-]+\.js$/.test(pathname);
    if ((marker || asset) && !current.has(marker ? pathname + search : pathname)) {
      await cache.delete(request, { ignoreVary: true });
    }
  }
}

// Pin the allowlist to the worker's own build, even if it activates offline.
// Workbox imports this hashed script without precaching any of the demos.
const swImports: string[] = [];
function exerciseCacheCleanup(): Plugin {
  return {
    name: 'exercise-cache-cleanup',
    generateBundle(_, bundle) {
      const files = Object.keys(bundle);
      const viewer = files.find((f) => /^assets\/exerciseViewer-[\w-]+\.js$/.test(f));
      const player = files.find((f) => /^assets\/exerciseAnimation-[\w-]+\.js$/.test(f));
      if (!viewer || !player) throw new Error('Missing exercise demo chunks');
      const media = new Set([
        rig.mannequin,
        ...Object.values(rig.props).map(({ file }) => file),
        ...Object.values(rig.demos).map(({ track }) => track),
      ]);
      const paths = ['/' + viewer, '/' + player + '?viewer', ...Array.from(media, (file) => '/exercise-media/' + file)];
      // Cache Storage failures must never block an app update.
      const source = `self.addEventListener('activate', event => {
        event.waitUntil((${pruneExerciseCache})(${JSON.stringify(paths)}).catch(() => {}));
      });`;
      const id = this.emitFile({ type: 'asset', name: 'exerciseCache.js', source });
      swImports[0] = this.getFileName(id);
    },
  };
}

/*
 * Security headers for Cloudflare Pages (written to dist/_headers). The content security policy
 * only lets the page talk to this site, the build's own Supabase project and Cloudflare's
 * CAPTCHA, so injected markup can't load scripts or send the session anywhere else.
 */
function securityHeaders(supabaseUrl: string | undefined, googleButton: boolean): Plugin {
  const supabase = supabaseUrl ? new URL(supabaseUrl).origin : '';
  const turnstile = 'https://challenges.cloudflare.com';
  // Google's sign-in button (only in builds with VITE_GOOGLE_CLIENT_ID), per Google's CSP guidance.
  const gsi = googleButton ? 'https://accounts.google.com/gsi/' : '';
  const csp = [
    "default-src 'self'",
    `script-src 'self' ${turnstile}${gsi ? ` ${gsi}client` : ''}`,
    // Google's button styles itself with inline <style> and style attributes. Allowing inline styles
    // is a small loosening: scripts stay locked down, and img-src/font-src/connect-src still keep
    // styles from loading or sending anything to other sites. (Hashes would break on Google's updates.)
    `style-src 'self'${gsi ? ` ${gsi}style 'unsafe-inline'` : ''}`,
    "img-src 'self' data: blob:",
    "media-src 'self'",
    "font-src 'self'",
    `connect-src 'self'${supabase ? ` ${supabase} ${supabase.replace(/^http/, 'ws')}` : ''}${gsi ? ` ${gsi}` : ''}`,
    `frame-src ${turnstile}${gsi ? ` ${gsi}` : ''}`,
    "worker-src 'self'",
    "manifest-src 'self'",
    "object-src 'none'",
    "base-uri 'none'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ].join('; ');
  const headers = [
    '/*',
    `  Content-Security-Policy: ${csp}`,
    '  X-Frame-Options: DENY',
    '  X-Content-Type-Options: nosniff',
    '  Referrer-Policy: no-referrer',
    '  Permissions-Policy: camera=(self), microphone=(), geolocation=(), payment=(), usb=()',
    // Google's sign-in pop-up has to report back to this page.
    `  Cross-Origin-Opener-Policy: ${googleButton ? 'same-origin-allow-popups' : 'same-origin'}`,
    '  Strict-Transport-Security: max-age=63072000; includeSubDomains',
    '/sw.js',
    '  Cache-Control: no-cache',
    '',
  ].join('\n');
  return {
    name: 'security-headers',
    generateBundle() {
      this.emitFile({ type: 'asset', fileName: '_headers', source: headers });
    },
    // `vite preview` (and so the e2e tests) serves the build under the headers it was built with.
    configurePreviewServer(server) {
      const file = resolve(server.config.root, server.config.build.outDir, '_headers');
      server.middlewares.use((req, res, next) => {
        // Read on every request, so a rebuild while the server runs takes effect.
        const rules = parseHeaders(readFileSync(file, 'utf8'));
        const path = (req.url ?? '/').split('?')[0];
        for (const r of rules) if (r.path === '/*' || r.path === path) for (const [k, v] of r.headers) res.setHeader(k, v);
        next();
      });
    },
  };
}

/*
 * The privacy policy: plain HTML at /privacy.html (works signed out, and for Google's brand
 * review). The contact address comes from VITE_CONTACT_EMAIL at build time, so it isn't committed.
 */
const PRIVACY_UPDATED = '26 December 2026';

function privacyPage(contact: string | undefined): Plugin {
  const escape = (t: string) => t.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
  const render = () => {
    const html = readFileSync(resolve(import.meta.dirname, 'src/legal/privacy.html'), 'utf8').replaceAll('%UPDATED%', PRIVACY_UPDATED);
    const email = contact?.trim();
    return email
      ? html.replaceAll('%CONTACT_EMAIL%', escape(email))
      : html.replace(/<a href="mailto:%CONTACT_EMAIL%">%CONTACT_EMAIL%<\/a>/, 'the developer (no contact address was set for this build)');
  };
  const css = () => readFileSync(resolve(import.meta.dirname, 'src/legal/privacy.css'), 'utf8');
  return {
    name: 'privacy-page',
    buildStart() {
      if (!contact?.trim()) this.warn('VITE_CONTACT_EMAIL is not set: the privacy policy will have no contact address.');
    },
    generateBundle() {
      this.emitFile({ type: 'asset', fileName: 'privacy.html', source: render() });
      this.emitFile({ type: 'asset', fileName: 'privacy.css', source: css() });
    },
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        const path = (req.url ?? '').split('?')[0];
        if (path !== '/privacy.html' && path !== '/privacy.css') return next();
        res.setHeader('content-type', path.endsWith('.css') ? 'text/css' : 'text/html');
        res.end(path.endsWith('.css') ? css() : render());
      });
    },
  };
}

/** Reads a Cloudflare Pages `_headers` file: a path line, then indented `Name: value` lines. */
function parseHeaders(text: string): { path: string; headers: [string, string][] }[] {
  const rules: { path: string; headers: [string, string][] }[] = [];
  for (const line of text.split('\n')) {
    if (!line.trim()) continue;
    if (!/^\s/.test(line)) rules.push({ path: line.trim(), headers: [] });
    else {
      const i = line.indexOf(':');
      rules.at(-1)?.headers.push([line.slice(0, i).trim(), line.slice(i + 1).trim()]);
    }
  }
  return rules;
}

const env = (mode: string) => loadEnv(mode, process.cwd(), 'VITE_');

export default defineConfig(({ mode }) => ({
  plugins: [
    securityHeaders(env(mode).VITE_SUPABASE_URL, Boolean(env(mode).VITE_GOOGLE_CLIENT_ID?.trim())),
    privacyPage(env(mode).VITE_CONTACT_EMAIL),
    react(),
    tailwindcss(),
    exerciseCacheCleanup(),
    VitePWA({
      // A new version waits until the user taps "reload" (see src/ui/updates.ts).
      registerType: 'prompt',
      includeAssets: ['icon.svg', 'apple-touch-icon.png'],
      manifest: {
        name: 'workout guy',
        short_name: 'workout guy',
        description: 'log sets fast, offline.',
        display: 'standalone',
        orientation: 'portrait',
        background_color: '#000000',
        theme_color: '#000000',
        start_url: '/',
        icons: [
          { src: 'icon-192.png', sizes: '192x192', type: 'image/png' },
          { src: 'icon-512.png', sizes: '512x512', type: 'image/png' },
          { src: 'icon-512.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
        ],
      },
      workbox: {
        importScripts: swImports,
        globPatterns: ['**/*.{js,css,html,svg,png,woff2}'],
        // Never require the online-only iPhone verification page to install the offline web app.
        // The host may also answer for 404.html with a 404, which would fail every install.
        globIgnores: ['404.html', 'iphone-verification/**', '**/exerciseViewer-*.js', '**/exerciseCache-*.js'],
        runtimeCaching: [
          {
            // Only fetch the renderer, geometry and motion on explicit play.
            urlPattern: ({ sameOrigin, url }) => sameOrigin && (
              /^\/exercise-media\/[a-z0-9-]+\.[a-f0-9]{16}\.(glb|track)$/.test(url.pathname) ||
              /^\/assets\/exerciseViewer-[\w-]+\.js$/.test(url.pathname)
            ),
            handler: 'CacheFirst',
            options: {
              cacheName: 'exercise-3d-v1',
              // Module and fetch requests can vary by Origin. These immutable URLs are same-origin only.
              matchOptions: { ignoreVary: true },
              cacheableResponse: { statuses: [200] },
            },
          },
          {
            // Serve cached complete MP4 demos offline with HTTP 206 range support for seeking.
            urlPattern: ({ sameOrigin, url }) => sameOrigin && /^\/exercise-media\/[a-z0-9-]+\.[a-f0-9]{16}\.mp4$/.test(url.pathname),
            handler: 'CacheFirst',
            options: {
              cacheName: 'exercise-clips-v1',
              cacheableResponse: { statuses: [200] },
              rangeRequests: true,
            },
          },
        ],
      },
    }),
  ],
  test: {
    include: [
      'src/**/*.test.ts',
      'scripts/**/*.test.ts',
      // These comparisons run offline without Xcode. The history replay also
      // checks Swift output when EXERCISE_PROGRESS_REPLAY_DIR is supplied.
      'ios/scripts/account-sync.test.ts',
      'ios/scripts/builtin-templates.test.ts',
      'ios/scripts/exercise-edits.test.ts',
      'ios/scripts/exercise-progress.test.ts',
      'ios/scripts/themes.test.ts',
      'ios/scripts/theme-presentation.test.ts',
      'ios/scripts/workout-corrections.test.ts',
    ],
    environment: 'node',
    // A process per core takes about 9 GB on a 32-thread desktop, where several agents often run the
    // suite at once. Eight take half that. Keep processes: threads ignore changes to process.env.TZ.
    maxWorkers: Math.min(8, Math.max(1, availableParallelism() - 1)),
    // Some tests take 1 to 3 s alone. With several agents or builds running, that passes the default 5 s
    // and fails a healthy suite.
    testTimeout: 20_000,
  },
}));
