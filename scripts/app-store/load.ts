/* Loads the TypeScript here through Vite, because src/ imports without file extensions, which plain node can't follow. */
import { fileURLToPath } from 'node:url';
import { createServer } from 'vite';

export async function load<T>(file: string): Promise<T> {
  const server = await createServer({
    root: fileURLToPath(new URL('../../', import.meta.url)),
    configFile: false, logLevel: 'error', appType: 'custom', server: { middlewareMode: true, ws: false, watch: null }, optimizeDeps: { noDiscovery: true },
  });
  try {
    return (await server.ssrLoadModule(`/scripts/app-store/${file}`)) as T;
  } finally {
    await server.close();
  }
}
