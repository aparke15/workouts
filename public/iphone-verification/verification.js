// This page has no account session, app bundle or service worker. The
// iPhone supplies only the public site key and the selected appearance.
(() => {
  const bridge = window.webkit?.messageHandlers?.workoutVerification;
  if (window.top !== window || !bridge) return;

  let started = false;
  let finished = false;
  function finish(message) {
    if (finished) return;
    finished = true;
    bridge.postMessage(message);
  }
  function fail() {
    finish({ state: 'failed' });
    return true;
  }

  window.startWorkoutVerification = (sitekey, theme) => {
    if (started) return;
    started = true;
    const script = document.createElement('script');
    script.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
    script.onerror = fail;
    script.onload = () => {
      try {
        window.turnstile.render('#challenge', {
          sitekey,
          theme,
          size: 'compact',
          retry: 'never',
          'response-field': false,
          callback: (token) => finish({ state: 'verified', token }),
          'error-callback': fail,
          'expired-callback': fail,
          'timeout-callback': fail,
          'unsupported-callback': fail,
        });
        if (!finished) bridge.postMessage({ state: 'ready' });
      } catch {
        fail();
      }
    };
    document.head.append(script);
  };
})();
