import { readFileSync } from 'node:fs';
import { expect, it } from 'vitest';

/*
 * A free Apple team can't sign the Sign in with Apple entitlement, and the app is installed on a real
 * phone with one. Only the AppStore configuration may carry it, together with the setting that shows
 * the button (ios/docs/apple-sign-in.md).
 */
const ios = (file: string) => readFileSync(new URL(`../../ios/${file}`, import.meta.url), 'utf8');

/** The app target's build settings, by configuration. */
const settings = Object.fromEntries(
  [...ios('WorkoutGuy.xcodeproj/project.pbxproj').matchAll(/\/\* WorkoutGuy (\w+) \*\/ = \{\s*isa = XCBuildConfiguration;\s*buildSettings = \{(.*?)\n\t\t\t\};/gs)].map(([, name, body]) => [
    name!,
    Object.fromEntries([...body!.matchAll(/^\t+(\w+) = (.*);$/gm)].map(([, key, value]) => [key!, value!])),
  ]),
);

it('keeps the Apple entitlement and button out of builds a free team signs', () => {
  expect(Object.keys(settings).sort()).toEqual(['AppStore', 'Debug', 'Release']);
  for (const name of ['Debug', 'Release']) {
    expect(settings[name]).not.toHaveProperty('CODE_SIGN_ENTITLEMENTS');
    expect(settings[name]).toMatchObject({ WORKOUT_APPLE_SIGN_IN: 'NO' });
  }
});

it('archives with the entitlement, and is otherwise the Release build', () => {
  const { CODE_SIGN_ENTITLEMENTS, ...rest } = settings['AppStore']!;
  expect(CODE_SIGN_ENTITLEMENTS).toBe('"WorkoutGuy-AppStore.entitlements"');
  expect(rest).toEqual({ ...settings['Release'], WORKOUT_APPLE_SIGN_IN: 'YES' });
  expect(ios('WorkoutGuy-AppStore.entitlements')).toContain('<key>com.apple.developer.applesignin</key>');
  expect(ios('WorkoutGuy-Info.plist')).toMatch(/<key>WorkoutSyncApple<\/key>\s*<string>\$\(WORKOUT_APPLE_SIGN_IN\)<\/string>/);
  const scheme = ios('WorkoutGuy.xcodeproj/xcshareddata/xcschemes/WorkoutGuy.xcscheme');
  expect(scheme).toContain('<ArchiveAction buildConfiguration="AppStore"');
  for (const action of ['TestAction', 'LaunchAction', 'ProfileAction']) expect(scheme).not.toContain(`<${action} buildConfiguration="AppStore"`);
});
