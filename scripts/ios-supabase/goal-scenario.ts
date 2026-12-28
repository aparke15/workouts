import { isDeepStrictEqual } from 'node:util';
import type { Page } from '@playwright/test';
import { check, webBundle } from './browser.ts';
import type { LocalStack } from './stack.ts';

export async function prepareGoals(web: Page, other: Page, stack: LocalStack) {
  const target = await web.evaluate(() => window.goalPeer.seed());
  const { slot, space } = target;
  const read = () => web.evaluate(({ space, slot }) => window.goalPeer.snapshot(space, slot), target);
  const initial = await read();
  check(initial.weight === 60 && Object.keys(initial.state.tables).length === 9, 'Missing seed');
  await web.evaluate(({ space, slot }) => window.goalPeer.oldClient(space, slot), target);
  await other.evaluate(({ space, slot }) => window.goalPeer.outsider(space, slot), target);
  check(isDeepStrictEqual(await read(), initial), 'Incompatible request changed a row');
  console.log('Confirmed the release gate, legacy read and write refusals, account isolation and unchanged seed');

  async function compare(weight: number | null, swift?: string) {
    const current = await read();
    check(current.logRev === initial.logRev && current.weight === weight, 'Unexpected goal or modified training log');
    if (swift !== undefined) check(isDeepStrictEqual(JSON.parse(swift), current.state), 'SQLite, browser and server differ');
    return current;
  }

  async function reviewClear() {
    const inspect = async () => {
      await web.evaluate(key => window.goalPeer.review(key), slot);
      await web.getByRole('button', { name: 'review goals', exact: true }).click();
      const sheet = web.getByRole('dialog', { name: 'review goals' });
      const confirm = sheet.getByRole('button', { name: 'confirm choices and sync' });
      const local = sheet.getByRole('radio', { name: /keep this device.*manual 95 lb/ });
      const incoming = sheet.getByRole('radio', { name: /use server.*automatic progression/ });
      check(await confirm.isDisabled() && !await local.isChecked() && !await incoming.isChecked(), 'Choice was preselected');
      return { sheet, confirm, local, incoming };
    };
    const first = await inspect();
    await first.local.check();
    await first.sheet.getByRole('button', { name: 'cancel' }).click();
    // Recreate the app in the same browser storage. Neither the in-memory
    // receipt nor the discarded selection should survive the restart.
    await web.reload();
    await web.addScriptTag({ content: await webBundle(stack, 'goals') });
    const again = await inspect();
    await again.incoming.check();
    await again.confirm.click();
    await web.locator('main[data-phase="idle"]').waitFor({ state: 'attached' });
    check(await web.getByRole('dialog').count() === 0, 'Review stayed open after settlement');
    const settled = await compare(null);
    check(settled.manual > initial.manual && settled.rev > initial.rev, 'Clear was not recorded');
    console.log('Browser retained both choices through Cancel and reload, then confirmed the phone’s clear');
    return settled;
  }

  return { space, slot, initial, compare, reviewClear,
    change: (weight: number) => web.evaluate(([key, amount]) => window.goalPeer.change(key, amount), [slot, weight] as const),
    legacy: () => web.evaluate(key => window.goalPeer.legacy(key), slot),
  };
}
