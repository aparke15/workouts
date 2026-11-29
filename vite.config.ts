/// <reference types="vitest/config" />
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { defineConfig, loadEnv, type Plugin } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';
import { VitePWA } from 'vite-plugin-pwa';

/*
 * Security headers for Cloudflare Pages (written to dist/_headers). The content security policy
 * only lets the page talk to this site, the build's own Supabase project and Cloudflare's
 * CAPTCHA, so injected markup can't load scripts or send the session anywhere else.
 */
function securityHeaders(supabaseUrl: string | undefined): Plugin {
  const supabase = supabaseUrl ? new URL(supabaseUrl).origin : '';
  const turnstile = 'https://challenges.cloudflare.com';
  const csp = [
    "default-src 'self'",
    `script-src 'self' ${turnstile}`,
    "style-src 'self'",
    "img-src 'self' data: blob:",
    "font-src 'self'",
    `connect-src 'self'${supabase ? ` ${supabase} ${supabase.replace(/^http/, 'ws')}` : ''}`,
    `frame-src ${turnstile}`,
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
    '  Cross-Origin-Opener-Policy: same-origin',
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
      const rules = parseHeaders(readFileSync(resolve(server.config.root, server.config.build.outDir, '_headers'), 'utf8'));
      server.middlewares.use((req, res, next) => {
        const path = (req.url ?? '/').split('?')[0];
        for (const r of rules) if (r.path === '/*' || r.path === path) for (const [k, v] of r.headers) res.setHeader(k, v);
        next();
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

export default defineConfig(({ mode }) => ({
  plugins: [
    securityHeaders(loadEnv(mode, process.cwd(), 'VITE_').VITE_SUPABASE_URL),
    react(),
    tailwindcss(),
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
      workbox: { globPatterns: ['**/*.{js,css,html,svg,png,woff2}'] },
    }),
  ],
  test: {
    include: ['src/**/*.test.ts'],
    environment: 'node',
  },
}));
