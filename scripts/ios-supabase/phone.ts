import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { basename, join } from 'node:path';
import { promisify, stripVTControlCharacters } from 'node:util';
import { check } from './browser.ts';
import { localOrigin, repo, TestFailure, type LocalStack } from './stack.ts';

const exec = promisify(execFile);

interface ResultNode {
  name?: string; nodeType?: string; children?: ResultNode[]; sourceLocation?: { filePath: string; lineNumber: number };
}

/**
 * `xcodebuild -quiet` names no failed assertion, but its result bundle does. A
 * thrown error can have no line there, so then this gives the test's name.
 */
async function bundleFailures(bundle: string): Promise<string[]> {
  const find = (node: ResultNode, test = ''): string[] => {
    if (node.nodeType === 'Failure Message') {
      const at = node.sourceLocation;
      return [(at ? basename(at.filePath) + ':' + at.lineNumber + ':' : test) + ' error:'];
    }
    return (node.children ?? []).flatMap(child => find(child, node.nodeType === 'Test Case' ? node.name : test));
  };
  try {
    const { stdout } = await exec('xcrun', ['xcresulttool', 'get', 'test-results', 'tests', '--path', bundle],
      { timeout: 60_000, maxBuffer: 16 * 1024 * 1024, encoding: 'utf8' });
    return (JSON.parse(stdout) as { testNodes: ResultNode[] }).testNodes.flatMap(node => find(node));
  } catch {
    return []; // A build that fails has no tests in its bundle. Its output names the lines.
  }
}

type Steps = Record<string, (body: string) => Promise<string | void>>;

// The Swift process asks for a fresh code or a specific action by its web
// peer. No database or mail credentials are needed by either client.
export async function runPhone(stack: LocalStack, scratch: string, simulator: string | undefined,
                               owner: string, other: string, steps: Steps) {
  const token = randomUUID();
  const sequence = Object.entries(steps);
  let next = 0;
  let active = false;
  let failure: string | undefined;
  const server = createServer(async (request, response) => {
    const step = sequence[next];
    if (active || failure || !step || request.method !== 'POST' || request.url !== '/' + step[0]
      || request.headers['x-workout-test'] !== token) {
      response.writeHead(403).end();
      return;
    }
    active = true;
    try {
      let input = '';
      request.setEncoding('utf8');
      for await (const chunk of request) {
        input += chunk;
        check(input.length <= 32_768, 'Unexpected data size');
      }
      const result = await step[1](input);
      next++;
      response.writeHead(200, { 'Cache-Control': 'no-store', 'Content-Type': 'text/plain' }).end(result ?? 'ok');
    } catch (error) {
      failure = step[0] + (error instanceof TestFailure ? ' (' + error.message + ')' : '');
      response.writeHead(500).end();
    } finally {
      active = false;
    }
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  try {
    const address = server.address();
    check(address && typeof address !== 'string', 'Missing local coordination port');
    const env: NodeJS.ProcessEnv = {
      PATH: process.env.PATH, HOME: process.env.HOME, TMPDIR: scratch, LANG: 'en_US.UTF-8',
      DEVELOPER_DIR: process.env.DEVELOPER_DIR,
    };
    const fixture = {
      WORKOUT_TEST_API_PORT: new URL(localOrigin(stack.api)).port,
      WORKOUT_TEST_PUBLIC_KEY: stack.publicKey,
      WORKOUT_TEST_DRIVER_PORT: String(address.port), WORKOUT_TEST_DRIVER_TOKEN: token,
      WORKOUT_TEST_OWNER: owner, WORKOUT_TEST_OTHER: other,
    };
    for (const [name, value] of Object.entries(fixture)) {
      env[(simulator ? 'TEST_RUNNER_' : '') + name] = value;
    }
    const build = join(scratch, 'build');
    const bundle = join(scratch, 'Isolated.xcresult');
    const args = simulator ? [
      'test', '-quiet', '-project', 'ios/IsolatedSync/IsolatedSync.xcodeproj', '-scheme', 'IsolatedSync',
      '-destination', 'platform=iOS Simulator,id=' + simulator, '-configuration', 'Debug',
      '-derivedDataPath', build, '-resultBundlePath', bundle,
      '-parallel-testing-enabled', 'NO', '-only-testing:IsolatedSyncTests/IsolatedSupabaseTests',
      'CODE_SIGN_IDENTITY=-', 'DEVELOPMENT_TEAM=',
    ] : [
      'test', '--package-path', 'ios/WorkoutKit', '--scratch-path', build,
      '-Xswiftc', '-DWORKOUT_ISOLATED_SUPABASE', '--filter', 'IsolatedSupabaseTests',
    ];
    try {
      await exec(simulator ? 'xcodebuild' : 'swift', args,
        { cwd: repo, env, timeout: 600_000, maxBuffer: 16 * 1024 * 1024, encoding: 'utf8' });
    } catch (error) {
      // Even XCTest output may contain provider errors. Show source locations only.
      const { stdout, stderr } = error as { stdout?: string; stderr?: string };
      const printed = stripVTControlCharacters(stdout + '\n' + stderr).match(/[\w+-]+\.swift:\d+(?::\d+)?: error:/g) ?? [];
      const locations = [...printed, ...(simulator ? await bundleFailures(bundle) : [])];
      const stage = failure ? 'web step ' + failure : 'Swift before ' + (sequence[next]?.[0] ?? 'completion');
      throw new TestFailure('Isolated test failed at ' + stage + ' ' + [...new Set(locations)].slice(0, 12).join(' '));
    }
    check(!failure && next === sequence.length, 'Swift did not execute every expected checkpoint');
  } finally {
    server.close();
    server.closeAllConnections();
    await once(server, 'close');
  }
}
