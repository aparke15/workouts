import { readFileSync } from 'node:fs';
import { expect, it } from 'vitest';

/*
 * A free Apple team can't sign the Sign in with Apple entitlement, and the app is installed on a real
 * phone with one. Only the AppStore configuration may carry it, together with the setting that shows
 * the button (ios/docs/apple-sign-in.md).
 */
const ios = (file: string) => readFileSync(new URL(`../../ios/${file}`, import.meta.url), 'utf8');

/** Build settings by owner (the project, the app, its UI tests) and configuration, with the .xcconfig file each one includes. */
const configurations: Record<string, Record<string, Record<string, string>>> = {};
for (const [, owner, name, file, body] of ios('WorkoutGuy.xcodeproj/project.pbxproj').matchAll(
  /\/\* (\w+) (\w+) \*\/ = \{\s*isa = XCBuildConfiguration;\s*(?:baseConfigurationReference = \w+ \/\* (.*?) \*\/;\s*)?buildSettings = \{(.*?)\n\t\t\t\};/gs,
)) {
  (configurations[owner!] ??= {})[name!] = {
    ...(file && { baseConfigurationReference: file }),
    ...Object.fromEntries([...body!.matchAll(/^\t+(\w+) = (.*);$/gm)].map(([, key, value]) => [key!, value!])),
  };
}
const settings = configurations['WorkoutGuy']!;

it('keeps the Apple entitlement and button out of builds a free team signs', () => {
  expect(Object.keys(configurations).sort()).toEqual(['Project', 'WorkoutGuy', 'WorkoutGuyUITests']);
  for (const owner of Object.values(configurations)) expect(Object.keys(owner).sort()).toEqual(['AppStore', 'Debug', 'Release']);
  for (const name of ['Debug', 'Release']) {
    expect(settings[name]).not.toHaveProperty('CODE_SIGN_ENTITLEMENTS');
    expect(settings[name]).toMatchObject({ WORKOUT_APPLE_SIGN_IN: 'NO' });
  }
});

it('archives with the entitlement, and is otherwise the Release build', () => {
  const { CODE_SIGN_ENTITLEMENTS, ...rest } = settings['AppStore']!;
  expect(CODE_SIGN_ENTITLEMENTS).toBe('"WorkoutGuy-AppStore.entitlements"');
  expect(rest).toEqual({ ...settings['Release'], WORKOUT_APPLE_SIGN_IN: 'YES' });
  // The version number comes from an .xcconfig file on the project, so the project and the UI tests count too.
  for (const owner of ['Project', 'WorkoutGuyUITests']) expect(configurations[owner]!['AppStore']).toEqual(configurations[owner]!['Release']);
  expect(ios('WorkoutGuy-AppStore.entitlements')).toContain('<key>com.apple.developer.applesignin</key>');
  expect(ios('WorkoutGuy-Info.plist')).toMatch(/<key>WorkoutSyncApple<\/key>\s*<string>\$\(WORKOUT_APPLE_SIGN_IN\)<\/string>/);
  const scheme = ios('WorkoutGuy.xcodeproj/xcshareddata/xcschemes/WorkoutGuy.xcscheme');
  expect(scheme).toContain('<ArchiveAction buildConfiguration="AppStore"');
  for (const action of ['TestAction', 'LaunchAction', 'ProfileAction']) expect(scheme).not.toContain(`<${action} buildConfiguration="AppStore"`);
});

it('gives the production account settings to Release and AppStore builds only', () => {
  const files = Object.fromEntries(Object.entries(configurations['Project']!).map(([name, all]) => [name, all['baseConfigurationReference']]));
  expect(files).toEqual({ Debug: 'Version.xcconfig', Release: 'Release.xcconfig', AppStore: 'Release.xcconfig' });
  expect(ios('Version.xcconfig')).not.toContain('#include');
  // "?" lets simulator builds and GitHub do without the file. A build for a phone then fails in account_settings.py.
  expect(ios('Release.xcconfig')).toMatch(/^#include "Version.xcconfig"$[^]*^#include\? "Accounts.xcconfig"$/m);
  // Every setting has a place in the example and in the app, and none has a value in the project.
  const names = [...ios('Accounts.example.xcconfig').matchAll(/^(WORKOUT_SYNC_\w+) =/gm)].map(([, name]) => name!);
  expect(names).toHaveLength(6);
  for (const name of names) {
    expect(ios('WorkoutGuy-Info.plist')).toContain(`$(${name})`);
    expect(ios('WorkoutGuy.xcodeproj/project.pbxproj')).not.toContain(name);
  }
  // The values that say which project this is stay out of a public repository.
  for (const name of ['HOST', 'ANON_KEY', 'TURNSTILE_SITE_KEY']) expect(ios('Accounts.example.xcconfig')).toMatch(new RegExp(`^WORKOUT_SYNC_${name} =$`, 'm'));
});

it('lets a build change the ID of the app alone', () => {
  // A command line reaches every target. WorkoutKit's resource bundle has an ID too, so only the app reads this
  // setting (ios/docs/privacy-and-release.md).
  for (const app of Object.values(settings)) {
    expect(app).toMatchObject({ PRODUCT_BUNDLE_IDENTIFIER: '"$(WORKOUT_BUNDLE_ID)"', WORKOUT_BUNDLE_ID: 'dev.integratedsoftware.workoutguy' });
  }
  for (const owner of ['Project', 'WorkoutGuyUITests']) expect(JSON.stringify(configurations[owner])).not.toContain('WORKOUT_BUNDLE_ID');
});
