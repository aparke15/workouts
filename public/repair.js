/*
 * When the app's code can't load (a broken saved copy), the page would stay blank, and the only way
 * out would be deleting the app and everything on the phone with it. This offers to fetch the app
 * again instead. It only removes the saved copy of the app: programs, logs and sign-in stay.
 * On its own, as plain JavaScript, so it works when the rest doesn't.
 */
(function () {
  function offer() {
    var box = document.createElement('div');
    box.setAttribute('role', 'alert');
    box.style.cssText = 'position:fixed;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:16px;padding:24px;text-align:center;font:17px system-ui,sans-serif;background:#000;color:#fff';
    var text = document.createElement('p');
    text.textContent = "workout guy didn't start. repair downloads the app again and keeps everything on this phone.";
    var button = document.createElement('button');
    button.type = 'button';
    button.textContent = 'repair';
    button.style.cssText = 'min-height:48px;padding:0 24px;border:0;border-radius:12px;font:inherit;font-weight:700;background:#fff;color:#000';
    button.onclick = function () {
      button.disabled = true;
      repair().catch(function () {
        button.disabled = false;
        text.textContent = "couldn't reach workout guy. check your connection, then repair again. everything on this phone is still here.";
      });
    };
    box.append(text, button);
    document.body.append(box);
  }

  async function repair() {
    // Never saved by the service worker, so this only works online: offline, keep what there is.
    var live = await fetch('/sw.js', { cache: 'no-store' });
    if (!live.ok) throw new Error('offline');
    var regs = await navigator.serviceWorker.getRegistrations();
    await Promise.all(regs.map((r) => r.unregister()));
    var names = await caches.keys();
    await Promise.all(names.map((n) => caches.delete(n)));
    location.reload();
  }

  // Scripts that fail to load don't bubble, so listen on the way down.
  addEventListener(
    'error',
    function (e) {
      if (!(e.target instanceof HTMLScriptElement) || e.target.type !== 'module') return;
      if (document.body) offer();
      else addEventListener('DOMContentLoaded', offer);
    },
    true,
  );
})();
