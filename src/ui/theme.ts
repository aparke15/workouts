import { useEffect } from 'react';
import { BUILT_IN_THEMES, customTokens, schemeOf, type BuiltInTheme, type CustomTheme, type ThemeName } from '../domain/theme';
import { useAccountSettings } from './hooks';

/*
 * Puts a theme on the page: `data-theme` picks a built-in set of tokens (src/index.css); a custom
 * theme sets each token on the root element instead. The last theme is kept in localStorage so
 * the next start paints in it right away, before the database has opened.
 */

const CACHE = 'theme';
const TOKENS = Object.keys(customTokens({ base: '#000000', ink: '#ffffff', accent: '#ffffff' }));

const prefersLight = () => typeof matchMedia === 'function' && matchMedia('(prefers-color-scheme: light)').matches;

/** The built-in theme "system" means right now. */
export const resolveSystem = (): BuiltInTheme => (prefersLight() ? 'paper' : 'midnight');

export function applyTheme(name: ThemeName, custom?: CustomTheme): void {
  const root = document.documentElement;
  for (const t of TOKENS) root.style.removeProperty(`--color-${t}`);
  let base: string;
  if (name === 'custom' && custom) {
    const tokens = customTokens(custom);
    for (const [t, v] of Object.entries(tokens)) root.style.setProperty(`--color-${t}`, v);
    root.dataset['theme'] = 'custom';
    root.dataset['scheme'] = schemeOf(custom.base);
    base = custom.base;
  } else {
    const id = name === 'system' || name === 'custom' ? resolveSystem() : name;
    const t = BUILT_IN_THEMES.find((x) => x.id === id)!;
    root.dataset['theme'] = t.id;
    root.dataset['scheme'] = t.scheme;
    base = t.base;
  }
  // The browser's own chrome (address bar, status bar) follows the page.
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', base);
}

/** At start: the theme this phone last showed. */
export function applyCachedTheme(): void {
  try {
    const c = JSON.parse(localStorage.getItem(CACHE) ?? 'null') as { name?: ThemeName; custom?: CustomTheme } | null;
    if (c?.name) applyTheme(c.name, c.custom);
  } catch {
    // No cache, or storage is off: the default theme it is.
  }
}

/** Keeps the page in the account's theme (and "system" in step with the phone). */
export function useTheme(): void {
  const s = useAccountSettings();
  const name = s?.theme;
  const custom = s?.customTheme;
  const key = JSON.stringify([name, custom]);
  useEffect(() => {
    if (!name) return;
    applyTheme(name, custom);
    try {
      localStorage.setItem(CACHE, JSON.stringify({ name, custom }));
    } catch {
      // Storage off: it just won't be remembered before the database opens.
    }
    if (name !== 'system' || typeof matchMedia !== 'function') return;
    const mq = matchMedia('(prefers-color-scheme: light)');
    const follow = () => applyTheme('system');
    mq.addEventListener('change', follow);
    return () => mq.removeEventListener('change', follow);
    // `key` stands for name and custom (an object, so compared by its JSON).
  }, [key]);
}
