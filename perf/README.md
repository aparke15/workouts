# Speed measurements

Measures the production build against a local server that runs the real schema
(PGlite), with a simulated mobile connection and made-up data. It never contacts the
live project and never reads `local-assets/`.

    nvm use
    node perf/run.ts                                   # everything, about an hour
    node perf/run.ts --only switch --net 4g --reps 3   # the space switch only
    node perf/table.mjs perf/.out/<results>.json       # medians
    node perf/show.mjs perf/.out/<results>.json        # one result in detail

Options: `--browser chromium,webkit`, `--cpu 1,2,4` (Chromium only), `--net 4g,weak`,
`--reps 5`, `--only switch,overview,start,tabs,log,halfway`, `--no-build`,
`--out file`. `PERF_CLIENTS=50` changes the number of clients (default 15).
`PERF_WEBKIT` points at a WebKit to use instead of Playwright's own.

Ports: 54381, 54382, 4283, 4284. None are shared with the e2e tests.

## The setup

- **Data** (`seed.ts`): a trainer with 15 clients. Client 1 is new (435 records), most
  have 2,700–5,200, clients 14 and 15 have a year (about 11,500).
- **Network** (`server.ts`): `4g` is a 70 ms round trip at 15/5 Mbps; `weak` is 200 ms
  at 2/0.75 Mbps.
- **Split** (`probe.js`, `vite.config.ts`): each moment counts once, as network, writing,
  reading and computing, or rendering. Timers are added at build time, so `src/` is
  unchanged.
- **Noise** (`load.ts`): trials disturbed by other work on the machine are repeated.

## What it can't tell you

It is WebKit on a laptop, not an iPhone, and PGlite rather than Supabase's Postgres.
Compare results with each other rather than reading them as phone timings.

## `prototypes/`

Rough patches used to measure possible fixes (results in
[ADR 0005](../docs/adr/0005-speed-up-the-space-switch-before-keeping-spaces.md)). They are not
ready to merge. They were made on 0482793, and the first two must be applied in order:

1. `batch-writes.patch`
2. `overlap-requests-and-overview.patch`. Building with `VITE_PULL=20000` asks for a whole
   space in one response.
3. Then either `drop-unused-indexes.patch` or `database-per-space.patch`.

`half-pulled-edit.test.ts.txt` fails on 0482793: an edit made while a space is still loading
overwrites a goal set by hand. It became `src/sync/half-pulled-edit.test.ts` (#94), where such
an edit is refused.
