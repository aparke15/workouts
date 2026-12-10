/*
 * Runs in the page before the app: notes every request, database transaction, long task, tap and
 * change to what's on screen, on the page's own clock. Read back with window.__perf.
 */
(() => {
  const p = { net: [], tx: [], long: [], taps: [], screens: [], ops: 0 };
  window.__perf = p;
  performance.setResourceTimingBufferSize?.(5000);

  const realFetch = window.fetch;
  window.fetch = async function (input, init) {
    const url = typeof input === 'string' ? input : input.url ?? String(input);
    const e = { start: performance.now(), end: 0, url, method: init?.method ?? input.method ?? 'GET' };
    p.net.push(e);
    try {
      const res = await realFetch.call(this, input, init);
      // The body, too: supabase-js reads it with text().
      const text = res.text.bind(res);
      res.text = async () => {
        const t = await text();
        e.end = performance.now();
        e.chars = t.length;
        return t;
      };
      e.end = performance.now();
      return res;
    } catch (x) {
      e.end = performance.now();
      throw x;
    }
  };

  const open = IDBDatabase.prototype.transaction;
  IDBDatabase.prototype.transaction = function (stores, mode, opts) {
    const t = open.call(this, stores, mode, opts);
    const e = { start: performance.now(), end: 0, mode: mode ?? 'readonly', stores: typeof stores === 'string' ? stores : [...stores].join(',') };
    p.tx.push(e);
    const done = () => (e.end = performance.now());
    t.addEventListener('complete', done);
    t.addEventListener('abort', done);
    return t;
  };
  for (const m of ['get', 'getAll', 'put', 'add', 'openCursor', 'count', 'delete', 'clear']) {
    const f = IDBObjectStore.prototype[m];
    IDBObjectStore.prototype[m] = function (...a) {
      p.ops++;
      return f.apply(this, a);
    };
  }

  try {
    new PerformanceObserver((l) => l.getEntries().forEach((e) => p.long.push({ start: e.startTime, end: e.startTime + e.duration }))).observe({ type: 'longtask', buffered: true });
  } catch {
    /* not in WebKit */
  }
  addEventListener('click', (e) => p.taps.push(e.timeStamp), true);

  // What's on screen: the main content's text (not the sync badge or toasts), and its marks.
  let queued = false;
  const look = () => {
    queued = false;
    const mains = [...document.querySelectorAll('main')];
    const text = mains.map((m) => m.textContent).join('|') + `#${document.querySelectorAll('main [role=img]').length}`;
    if (p.screens.at(-1)?.text !== text) p.screens.push({ t: performance.now(), text });
  };
  new MutationObserver(() => {
    if (queued) return;
    queued = true;
    requestAnimationFrame(look);
  }).observe(document, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['aria-label', 'aria-pressed'] });
})();
