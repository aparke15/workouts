/*
 * The network between the phone and the server, for the measurements: an HTTP/2 proxy (like
 * Supabase's edge) in front of e2e/fake-supabase.ts that adds a round trip to every request,
 * gzips answers and sends them down one shared link of limited speed. It also logs every request.
 * The delays are made here rather than in the browser so they're the same in Chromium and WebKit,
 * and so CORS preflights pay for their round trip too.
 *
 * A second, plain one sits in front of the app's own files.
 */
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { createServer, request, type IncomingMessage, type ServerResponse } from 'node:http';
import { createSecureServer } from 'node:http2';
import { gzip } from 'node:zlib';
import { promisify } from 'node:util';

export interface Net {
  /** Round trip, ms. */
  rtt: number;
  /** Megabits a second, down and up. */
  down: number;
  up: number;
}
export const NETS = {
  none: { rtt: 0, down: 1e6, up: 1e6 },
  /** A good 4G/5G signal. */
  '4g': { rtt: 70, down: 15, up: 5 },
  /** A gym basement. */
  weak: { rtt: 200, down: 2, up: 0.75 },
} satisfies Record<string, Net>;

export interface Logged {
  at: number;
  method: string;
  path: string;
  /** Time in the stand-in server (PGlite), ms. */
  server: number;
  /** Time spent sending the answer down the link, ms. */
  transfer: number;
  /** As sent, gzipped, and before. */
  bytes: number;
  raw: number;
  end: number;
}

const gz = promisify(gzip);
const sleep = (ms: number) => (ms > 0 ? new Promise<void>((r) => setTimeout(r, ms)) : Promise.resolve());

export class Link {
  net: Net = NETS.none;
  log: Logged[] = [];
  private freeAt = 0;

  /** Waits for `bytes` to go down the link, after whatever else is on it. */
  async send(bytes: number): Promise<number> {
    const ms = (bytes * 8) / (this.net.down * 1000);
    const now = performance.now();
    this.freeAt = Math.max(now, this.freeAt) + ms;
    await sleep(this.freeAt - now);
    return ms;
  }
}

async function handle(link: Link, target: string, req: IncomingMessage, res: ServerResponse, api: boolean) {
  const at = performance.now();
  const chunks: Buffer[] = [];
  for await (const c of req) chunks.push(c as Buffer);
  const body = Buffer.concat(chunks);
  await sleep(link.net.rtt + (body.length * 8) / (link.net.up * 1000));
  const origin = (req.headers['origin'] as string | undefined) ?? '*';
  if (api && req.method === 'OPTIONS') {
    res.writeHead(204, { 'access-control-allow-origin': origin, 'access-control-allow-methods': 'GET,POST,OPTIONS', 'access-control-allow-headers': (req.headers['access-control-request-headers'] as string) ?? '*', 'access-control-max-age': '86400' });
    res.end();
    link.log.push({ at, method: 'OPTIONS', path: req.url ?? '', server: 0, transfer: 0, bytes: 0, raw: 0, end: performance.now() });
    return;
  }
  const s0 = performance.now();
  const headers: Record<string, string | string[]> = {};
  for (const [k, v] of Object.entries(req.headers)) if (!k.startsWith(':') && k !== 'host' && k !== 'accept-encoding' && v !== undefined) headers[k] = v;
  const { status, answer, out } = await new Promise<{ status: number; answer: Buffer; out: IncomingMessage['headers'] }>((resolve, reject) => {
    const r = request(target + (req.url ?? '/'), { method: req.method, headers }, (up) => {
      const parts: Buffer[] = [];
      up.on('data', (c: Buffer) => parts.push(c));
      up.on('end', () => resolve({ status: up.statusCode ?? 500, answer: Buffer.concat(parts), out: up.headers }));
    });
    r.on('error', reject);
    r.end(body.length ? body : undefined);
  });
  const server = performance.now() - s0;
  const text = /json|javascript|css|html|svg/.test(String(out['content-type'] ?? ''));
  const sent = text && answer.length > 500 ? await gz(answer) : answer;
  const transfer = await link.send(sent.length);
  const h: Record<string, string | string[]> = {};
  for (const [k, v] of Object.entries(out)) if (v !== undefined && !['connection', 'transfer-encoding', 'content-length', 'keep-alive', 'content-encoding', 'date'].includes(k)) h[k] = v;
  if (sent !== answer) h['content-encoding'] = 'gzip';
  res.writeHead(status, h);
  res.end(sent);
  link.log.push({ at, method: req.method ?? '', path: req.url ?? '', server, transfer, bytes: sent.length, raw: answer.length, end: performance.now() });
}

/** A throwaway certificate for localhost, so the browsers speak HTTP/2 as they do to Supabase. */
function cert(dir: string) {
  if (!existsSync(`${dir}/key.pem`)) {
    execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', `${dir}/key.pem`, '-out', `${dir}/cert.pem`, '-days', '365', '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost'], { stdio: 'ignore' });
  }
  return { key: readFileSync(`${dir}/key.pem`), cert: readFileSync(`${dir}/cert.pem`) };
}

export function apiProxy(link: Link, target: string, port: number, dir: string): Promise<() => void> {
  const s = createSecureServer({ ...cert(dir), allowHTTP1: true }, (req, res) => {
    handle(link, target, req as unknown as IncomingMessage, res as unknown as ServerResponse, true).catch((e: unknown) => {
      console.error('proxy', req.url, e);
      res.stream?.destroy();
    });
  });
  return new Promise((r) => s.listen(port, () => r(() => void s.close())));
}

export function appProxy(link: Link, target: string, port: number): Promise<() => void> {
  const s = createServer((req, res) => {
    handle(link, target, req, res, false).catch(() => res.destroy());
  });
  return new Promise((r) => s.listen(port, () => r(() => void s.close())));
}
