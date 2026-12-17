import { expect, stubGoogle, test } from './fixtures';
import type { Page } from '@playwright/test';
import { signIn, uniqueEmail } from './helpers';

/** The built-in template as it comes, made active, from the new-program screen (past programs are already there). */
async function newFromTemplate(page: Page) {
  await page.goto('/#/new');
  await page.getByRole('radio', { name: 'from a template' }).click();
  await page.getByRole('button', { name: /^strength \+ cardio, 5 days/ }).click();
  await page.getByRole('button', { name: 'next: start weights' }).click();
  await page.getByRole('button', { name: /^skip/ }).click();
  await page.getByRole('region', { name: 'create program' }).getByRole('button', { name: 'create program' }).click();
}

/** A synthetic export: one old program with back squat logged twice (205 × 3, then 185 × 5). */
function oldProgram(now: number) {
  const t = now - 30 * 86_400_000;
  const base = { createdAt: t, updatedAt: t };
  const plan = (id: string, week: number) => ({ ...base, id, programId: 'p', exerciseId: 'e', week, setNumber: 1, goalWeight: 185, goalReps: 5 });
  const log = (id: string, planId: string, week: number, daysAgo: number, weight: number, reps: number) => ({
    ...base,
    id,
    programId: 'p',
    exerciseId: 'e',
    setPlanId: planId,
    week,
    date: now - daysAgo * 86_400_000,
    done: true,
    actualWeight: weight,
    actualReps: reps,
  });
  return {
    format: 'liftlog',
    version: 1,
    exportedAt: new Date(now).toISOString(),
    program: { ...base, id: 'p', name: 'old block', weeks: 2, isTemplate: false },
    days: [{ ...base, id: 'd', programId: 'p', name: 'lower', order: 0, type: 'strength' }],
    exercises: [
      {
        ...base,
        id: 'e',
        programId: 'p',
        dayId: 'd',
        name: 'back squat',
        order: 0,
        metric: 'weight_reps',
        repRange: '3-5',
        defaultSets: 1,
        startWeight: 185,
        restSeconds: 120,
        weekSetCounts: {},
        activeFromWeek: 1,
        progression: { type: 'none', increment: 5, unit: 'lb' },
      },
    ],
    setPlans: [plan('s1', 1), plan('s2', 2)],
    setLogs: [log('l1', 's1', 1, 10, 205, 3), log('l2', 's2', 2, 3, 185, 5)],
  };
}

test("a trainer imports a client's old program into her space and writes the next one with her history beside it", async ({ browser }) => {
  const [trainerContext, clientContext] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(trainerContext);
  await stubGoogle(clientContext);
  const trainer = await trainerContext.newPage();
  const client = await clientContext.newPage();

  await signIn(trainer, uniqueEmail('coach'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('bea');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await expect(trainer.getByRole('button', { name: /showing bea \(client\)/ })).toBeVisible();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();

  // In bea's space, the trainer imports her old program: it goes into her space.
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await trainer
    .getByLabel('import file')
    .setInputFiles({ name: 'old block.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(oldProgram(Date.now()))) });
  await expect(trainer.getByRole('status')).toContainText('imported “old block”');

  // A new program for her; adding back squat to a day, her history is right there.
  await newFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();
  await trainer.getByRole('button', { name: 'program options' }).click();
  await trainer.getByRole('button', { name: 'edit program' }).click();
  await trainer.getByRole('button', { name: /^strength a/ }).click();
  await trainer.getByRole('button', { name: '+ add exercise' }).click();
  const add = trainer.getByRole('dialog', { name: 'add exercise' });
  await add.getByLabel('name').fill('back');
  const done = add.getByRole('list', { name: 'done before' });
  await expect(done).toContainText('back squat');
  await expect(done).toContainText('last 185 lb × 5');
  await done.getByRole('button', { name: /back squat/ }).click();
  await expect(add).toContainText('best 205 lb × 3');
  await add.getByRole('group', { name: 'start weight from history' }).getByRole('button', { name: 'best 205 × 3' }).click();
  await expect(add.getByLabel('start weight', { exact: true })).toHaveValue('205');
  await add.getByRole('button', { name: 'add exercise' }).click();

  // The day shows it beside the exercise...
  const row = trainer.getByRole('button', { name: /^back squat/ });
  await expect(row).toContainText('last 185 lb × 5');
  // ...the exercise has its records and sessions...
  await row.click();
  const card = trainer.getByRole('region', { name: 'exercise history' });
  await expect(card).toContainText("bea's history");
  await expect(card.getByRole('list', { name: 'back squat records' })).toContainText('205 lb × 3');
  await expect(card.getByRole('list', { name: 'back squat sessions' }).getByRole('listitem')).toHaveCount(2);
  // ...and a goal can be filled from it.
  await trainer
    .getByRole('button', { name: /^set 1/ })
    .first()
    .click();
  await trainer.getByRole('group', { name: 'fill from history' }).getByRole('button', { name: 'last 185 × 5' }).click();
  await expect(trainer.getByLabel('goal weight')).toHaveValue('185');
  await expect(trainer.getByLabel('goal reps')).toHaveValue('5');
  await trainer.keyboard.press('Escape');

  // Everything, in a sheet over the editor.
  await trainer.getByRole('button', { name: 'history', exact: true }).click();
  const sheet = trainer.getByRole('dialog', { name: "bea's history" });
  await expect(sheet).toContainText('last trained');
  await expect(sheet.getByRole('region', { name: 'back squat history' })).toContainText('2 sessions');
  await sheet.getByRole('button', { name: 'done' }).click();
  await trainer.goto('/#/sync');
  await expect(trainer.getByText('nothing waiting')).toBeVisible();

  // bea joins: the imported history is hers too.
  await signIn(client, uniqueEmail('bea'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  // Joined only once it says so: the space shows before its first sync is done.
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByRole('button', { name: /showing training with coach-/ })).toBeVisible();
  await expect(client.getByRole('button', { name: /^old block/ })).toBeVisible();
  await client.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(client.getByRole('button', { name: /back squat.*2 sessions/ })).toBeVisible();
});

test('on a wide screen the history sits beside the editor', async ({ page }) => {
  await page.setViewportSize({ width: 1400, height: 900 });
  await signIn(page, uniqueEmail('wide'));
  await page
    .getByLabel('import file')
    .setInputFiles({ name: 'old block.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(oldProgram(Date.now()))) });
  await expect(page.getByRole('status')).toContainText('imported “old block”');
  await newFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'edit program' }).click();

  const dock = page.getByRole('complementary', { name: 'your history' });
  await expect(dock).toBeVisible();
  await expect(page.getByRole('button', { name: 'history', exact: true })).toBeHidden();
  await expect(dock.getByRole('list', { name: 'exercises' })).toContainText('back squat');
  await dock.getByLabel('find an exercise').fill('bench');
  await expect(dock).toContainText('no exercise matches');
});
