import { afterEach, expect, it, vi } from 'vitest';
import { runPhone } from './phone.ts';

// Only the per-run loopback coordinator is real here. Never run Swift,
// install an app or open an inbox from the desktop suite.
const execute = vi.hoisted(() => vi.fn());
vi.mock('node:child_process', async original => ({
  ...await original<typeof import('node:child_process')>(), execFile: execute,
}));

const stack = { api: 'http://127.0.0.1:51234', mail: 'http://127.0.0.1:51235', publicKey: 'public-fixture' };
const simulator = 'CA9A3452-D1AB-42A1-AF61-84734A4B4BB4';
const owner = 'owner@example.invalid';
const other = 'other@example.invalid';

afterEach(() => {
  execute.mockReset();
  vi.unstubAllEnvs();
});

it('fails on an empty simulator selection even when Xcode exits successfully', async () => {
  vi.stubEnv('SUPABASE_ACCESS_TOKEN', 'unrelated');
  vi.stubEnv('TEST_RUNNER_WORKOUT_TEST_DRIVER_PORT', '1');
  execute.mockImplementation((_file, _args, _options, done) => done(null, {}));
  const code = vi.fn();
  await expect(runPhone(stack, 'scratch', simulator, owner, other, { code }))
    .rejects.toThrow('Swift did not execute every expected checkpoint');
  expect(code).not.toHaveBeenCalled();
  const [tool, args, { env }] = execute.mock.calls[0]!;
  expect(tool).toBe('xcodebuild');
  expect(args).toContain('platform=iOS Simulator,id=' + simulator);
  expect(args).toContain('ios/IsolatedSync/IsolatedSync.xcodeproj');
  expect(args).toContain('DEVELOPMENT_TEAM=');
  expect(env.TEST_RUNNER_WORKOUT_TEST_DRIVER_PORT).not.toBe('1');
  expect(env.TEST_RUNNER_WORKOUT_TEST_PUBLIC_KEY).toBe(stack.publicKey);
  expect(env).not.toHaveProperty('SUPABASE_ACCESS_TOKEN');
});

it('only serves the requested steps once each, in order, for this run', async () => {
  const replies: number[] = [];
  execute.mockImplementation((_file, _args, { env }, done) => {
    async function post(step: string, token = env.WORKOUT_TEST_DRIVER_TOKEN) {
      const response = await fetch('http://127.0.0.1:' + env.WORKOUT_TEST_DRIVER_PORT + '/' + step, {
        method: 'POST', headers: { 'X-Workout-Test': token }, redirect: 'error',
      });
      replies.push(response.status);
      await response.text();
    }
    async function exercise() {
      await post('first', 'unrelated');
      await post('second');
      await post('first');
      await post('first');
      await post('second');
    }
    exercise().then(() => done(null, {}), done);
  });
  const first = vi.fn(async () => 'synthetic answer');
  const second = vi.fn(async () => {});
  await runPhone(stack, 'scratch', undefined, owner, other, { first, second });
  expect(replies).toEqual([403, 403, 200, 403, 200]);
  expect(first).toHaveBeenCalledTimes(1);
  expect(second).toHaveBeenCalledTimes(1);
});

it('only reports the failed stage and Swift locations when XCTest logs private data', async () => {
  execute.mockImplementation((_file, _args, _options, done) => done(Object.assign(new Error('private failure'), {
    stdout: 'IsolatedSupabaseTests.swift:89: error: private login details',
    stderr: 'private provider response',
  })));
  await expect(runPhone(stack, 'scratch', undefined, owner, other, { code: vi.fn() }))
    .rejects.toThrow(/^Isolated test failed at Swift before code IsolatedSupabaseTests\.swift:89: error:$/);
});

it("reads a simulator's failed lines from the result bundle, because Xcode's quiet output has none", async () => {
  // As xcresulttool of Xcode 27.3 gives it.
  const failure = (name: string, lineNumber?: number) => ({
    name, nodeType: 'Failure Message',
    ...(lineNumber && { sourceLocation: { filePath: '/private/IsolatedSessionTests.swift', lineNumber } }),
  });
  const tests = { testNodes: [{ name: 'IsolatedSync', nodeType: 'Test Plan', children: [{
    name: 'testSessionsTheServerEnds()', nodeType: 'Test Case', result: 'Failed',
    children: [failure('XCTAssertNil failed: "private account"', 317), failure('failed: caught error: "private reply"')],
  }] }] };
  execute.mockImplementation((file, _args, _options, done) => file === 'xcrun'
    ? done(null, { stdout: JSON.stringify(tests), stderr: '' })
    : done(Object.assign(new Error('private failure'), { stdout: 'Testing started', stderr: '' })));
  await expect(runPhone(stack, 'scratch', simulator, owner, other, { code: vi.fn() }))
    .rejects.toThrow(/^Isolated test failed at Swift before code IsolatedSessionTests\.swift:317: error: testSessionsTheServerEnds\(\) error:$/);
  expect(execute.mock.calls[1]![1]).toContain('scratch/Isolated.xcresult');
});

it("still names a compile error when the result bundle can't be read", async () => {
  execute.mockImplementation((file, _args, _options, done) => done(Object.assign(new Error('private failure'),
    file === 'xcrun' ? {} : { stdout: '/private/IsolatedSupabaseTests.swift:400:13: error: private', stderr: '' })));
  await expect(runPhone(stack, 'scratch', simulator, owner, other, { code: vi.fn() }))
    .rejects.toThrow(/^Isolated test failed at Swift before code IsolatedSupabaseTests\.swift:400:13: error:$/);
});
