import { registerSW } from 'virtual:pwa-register';
import { pinToast } from './toast';

const CHECK_MS = 60 * 60 * 1000;

/**
 * Registers the service worker and offers new versions. A deploy is noticed when the app comes
 * back to the foreground (and hourly while it stays open); the new version then waits until the
 * user taps "reload". Nothing is lost by reloading: everything, including a workout in
 * progress, is saved on the device.
 */
export function watchForUpdates(): void {
  const update = registerSW({
    immediate: true,
    onNeedRefresh() {
      pinToast('a new version is available', { label: 'reload', run: () => void update(true) });
    },
    onRegisteredSW(_url, reg) {
      if (!reg) return;
      const check = () => {
        if (navigator.onLine !== false && !reg.installing) void reg.update().catch(() => undefined);
      };
      setInterval(check, CHECK_MS);
      document.addEventListener('visibilitychange', () => document.visibilityState === 'visible' && check());
    },
  });
}
