import { expect, test, type Page } from '@playwright/test';
import { strToU8, zipSync } from 'fflate';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const out = process.env.TRAINING_WEB_DIR;
if (!out && !process.env.TRAINING_SMOKE) throw new Error('Set TRAINING_WEB_DIR to a fresh directory');
const events = ['set', 'history', 'settings', 'notice', 'interval', 'swap'] as const;
const settings = process.env.TRAINING_PREFERENCES === '1'
  ? ['preferences'] as const
  : ['account', 'chosen', 'calendar-emoji', 'calendar-color', 'review'] as const;
type Mode = 'dark' | 'light';

// The two-tab offline file used by the simulator's ProgramSheet.swift. Exercise the browser's
// XML reader and import action as well as the converter, without saving anything outside this test.
function trainingBlock() {
  const ns = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  const sheet = (cells: Record<string, string | number>) => strToU8(
    '<worksheet xmlns="' + ns + '"><sheetData><row r="1">' +
    Object.entries(cells).map(([ref, value]) => '<c r="' + ref + '"' + (typeof value === 'string'
      ? ' t="inlineStr"><is><t>' + value + '</t></is></c>' : '><v>' + value + '</v></c>')).join('') +
    '</row></sheetData></worksheet>');
  return Buffer.from(zipSync({
    'xl/workbook.xml': strToU8('<workbook xmlns="' + ns + '" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>' +
      '<sheet name="Lower (Mon)" sheetId="1" r:id="rId1"/><sheet name="Cardio (Thu)" sheetId="2" r:id="rId2"/></sheets></workbook>'),
    'xl/_rels/workbook.xml.rels': strToU8('<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
      '<Relationship Id="rId1" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Target="/xl/worksheets/sheet2.xml"/></Relationships>'),
    'xl/worksheets/sheet1.xml': sheet({
      D1: 'week 1', H1: 'week 2', D3: 'set', E3: 'goal', F3: 'actual', G3: 'reps',
      H3: 'set', I3: 'goal', J3: 'actual', K3: 'reps', A4: 'Goblet Squat', B4: 2, C4: '8-12',
      D4: 1, E4: 30, F4: 35, G4: 12, H4: 1, I4: 35, D5: 2, E5: 30, F5: 35, G5: 10, H5: 2, I5: 35,
    }),
    'xl/worksheets/sheet2.xml': sheet({
      C1: 'week 1', C2: 'move', D2: 'rest', B3: 'Jumping jacks', C3: '30s', D3: '15s', C4: 'repeat x2',
    }),
  }, { level: 0 }));
}

async function open(page: Page, baseURL: string | undefined, mode: Mode) {
  if (!baseURL) throw new Error('Missing local fixture URL');
  await page.route('**/*', route => route.request().url().startsWith(baseURL + '/') ? route.continue() : route.abort());
  await page.emulateMedia({ colorScheme: mode });
  await page.clock.setFixedTime(1800000000000);
  await page.goto('/');
  return mode === 'dark' ? 'midnight' : 'paper';
}

// Use the same compressed workbook and expected JSON as the Swift tests. The
// fixture generator runs in Node, where the real XML parser isn't available.
test('browser reads the iPhone workbook fixture and rejects the same damaged files', async ({ page, baseURL }) => {
  await open(page, baseURL, 'dark');
  const fixture = new URL('../WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/files-settings.json', import.meta.url);
  const { sheet } = JSON.parse(readFileSync(fixture, 'utf8')) as {
    sheet: { name: string; now: number; xlsx: string; rejected: Record<string, string>; sheets: unknown; program: unknown };
  };
  const result = await page.evaluate(async ({ name, now, xlsx, rejected }) => {
    const load = (path: string) => import(path);
    const { readXlsx } = await load('/src/import/xlsx.ts');
    const { sheetsToProgram } = await load('/src/import/sheetProgram.ts');
    const read = (file: string) => readXlsx(Uint8Array.from(atob(file), c => c.charCodeAt(0)));
    const sheets = read(xlsx);
    let id = 0;
    const program = sheetsToProgram(sheets, { name, now, newId: () => 'id' + ++id });
    const accepted = Object.keys(rejected).filter(key => {
      try { read(rejected[key]!); return true; }
      catch { return false; }
    });
    return { sheets, program, accepted };
  }, sheet);
  expect(result.accepted).toEqual([]);
  expect(result.sheets).toEqual(sheet.sheets);
  expect(result.program).toEqual(sheet.program);
});

async function capture(page: Page, group: string, state: string, mode: Mode) {
  for (const size of ['default', 'large']) {
    if (size === 'large') await page.addStyleTag({ content: 'html { font-size: 165% !important }' });
    await page.evaluate(async state => {
      await document.fonts.ready;
      await new Promise(resolve => requestAnimationFrame(resolve));
      const selector = {
        set: '[aria-label="set 1 logger"]', history: '[aria-label="set 1 logger"]', interval: '[aria-label="set 1 logger"]',
        account: '[aria-label="settings"]', chosen: '[aria-label="calendar mark"]',
        preferences: 'div:has(> [aria-label="get-ready countdown"])',
        review: 'main section:has([aria-label="add week"])',
      }[state];
      if (selector) {
        const anchor = document.querySelector(selector);
        if (!anchor) throw new Error('Missing capture target ' + selector);
        if (state === 'chosen') anchor.scrollIntoView({ block: 'center' });
        else {
          const header = document.querySelector('header')!.getBoundingClientRect();
          window.scrollBy(0, anchor.getBoundingClientRect().top - header.bottom - 12);
        }
      } else if (state === 'notice') {
        [...document.querySelectorAll('button')].find(node => node.textContent === '+ add set')?.scrollIntoView({ block: 'center' });
      } else window.scrollTo(0, 0);
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    }, state);
    if (out) await page.screenshot({ path: join(out, [group, state, mode, size].join('-') + '.png'), animations: 'disabled' });
  }
}

for (const mode of ['dark', 'light'] as const) {
  for (const state of events) {
    test('correction ' + state + ' ' + mode, async ({ page, baseURL }) => {
      const theme = await open(page, baseURL, mode);
      const logged = state === 'set' || state === 'history' || state === 'interval';
      await page.evaluate(async ({ logged, theme, state }) => {
        const load = (path: string) => import(path);
        const { updateAccountSettings } = await load('/src/db/account.ts');
        const { setActiveProgram, createProgram, addDay, addExercise, loadProgram, logSet, finishDay } = await load('/src/db/repo.ts');
        const { startWorkout, finishWorkout } = await load('/src/db/workout.ts');
        const { go } = await load('/src/ui/router.ts');
        await updateAccountSettings({ unit: 'kg', theme });
        const programId = await createProgram({ name: 'Timing', weeks: 6, isTemplate: false });
        await setActiveProgram(programId);
        const day = await addDay(programId, 'Pull', 'strength');
        const exerciseId = await addExercise(day, state === 'interval' ? {
          name: 'Morning circuit', metric: 'interval', defaultSets: 3, repRange: 'AMRAP 8 min', restSeconds: 0,
          timer: { repeat: 1, restBetween: 0, blocks: [{ kind: 'amrap', time: 480 }] },
          progression: { type: 'double_progression', unit: 'kg', increment: 2.5 },
        } : {
          name: state === 'swap' ? 'Lat pulldown' : 'Row',
          metric: 'weight_reps', defaultSets: 3, repRange: '8-12', startWeight: 20, restSeconds: 0,
          progression: { type: 'double_progression', unit: 'kg', increment: 2.5 },
        });
        if (state === 'swap') {
          const { quickSwap } = await load('/src/db/swap.ts');
          await startWorkout(programId, day, 1);
          const id = await quickSwap(exerciseId, 1, 'pull-up negatives', 30);
          const full = await loadProgram(programId);
          const first = full.plans.find((p: { exerciseId: string; setNumber: number }) => p.exerciseId === id && p.setNumber === 1);
          await logSet(first.id, { weight: 30, reps: 12 });
          await finishDay(programId, day, 1);
          if (!await finishWorkout()) throw new Error('Could not finish the first week');
          await startWorkout(programId, day, 2);
          go({ name: 'log', exerciseId, week: 2 });
        } else if (logged) {
          await startWorkout(programId, day, 1);
          const full = await loadProgram(programId);
          const first = full.plans.find((p: { week: number; setNumber: number }) => p.week === 1 && p.setNumber === 1);
          await logSet(first.id, state === 'interval' ? { rounds: 4, reps: 2 } : { weight: 20, reps: 12 });
          if (state === 'history') {
            await finishDay(programId, day, 1);
            if (!await finishWorkout()) throw new Error('Could not finish the workout');
          }
          go({ name: 'log', exerciseId, week: 1 });
        } else go({ name: 'editExercise', programId, exerciseId });
      }, { logged, theme, state });
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      if (state === 'swap') {
        await page.getByRole('button', { name: '↔ swap' }).click();
        const picker = page.getByRole('dialog', { name: 'swap for today' });
        const suggestion = picker.getByRole('button', { name: /^pull-up negatives/i });
        await expect(suggestion).toContainText('last 30 × 12');
      } else if (logged) {
        await page.getByRole('button', { name: 'set 1', exact: true }).click();
        const editor = page.getByRole('region', { name: 'set 1 logger' });
        if (state === 'interval') {
          await expect(editor.getByLabel('rounds', { exact: true })).toHaveValue('4');
          await expect(editor.getByLabel('extra reps', { exact: true })).toHaveValue('2');
        } else {
          await expect(editor.getByLabel('weight', { exact: true })).toHaveValue('20');
          await expect(editor.getByLabel('reps', { exact: true })).toHaveValue('12');
        }
        await expect(editor.getByRole('button', { name: 'clear', exact: true })).toBeVisible();
      } else {
        const add = page.getByRole('button', { name: '+ add set', exact: true });
        await expect(add).toBeAttached();
        if (state === 'notice') {
          await add.click();
          await page.getByRole('button', { name: 'week 1 only', exact: true }).click();
          await expect(page.getByText('set 4', { exact: true })).toBeAttached();
        }
      }
      await capture(page, 'correction', state, mode);
    });
  }

  for (const state of settings) {
    test('files ' + state + ' ' + mode, async ({ page, baseURL }) => {
      const theme = await open(page, baseURL, mode);
      const calendar = state.startsWith('calendar');
      await page.evaluate(async ({ calendar, theme, state }) => {
        const load = (path: string) => import(path);
        const { updateAccountSettings } = await load('/src/db/account.ts');
        const { go } = await load('/src/ui/router.ts');
        const { db } = await load('/src/db/db.ts');
        const { startOneOff } = await load('/src/db/oneOff.ts');
        const { addExercise, logSet } = await load('/src/db/repo.ts');
        const { finishWorkout } = await load('/src/db/workout.ts');
        const mark = state === 'calendar-color' ? { kind: 'color', color: 'blue' } : { kind: 'emoji', emoji: '🔥' };
        await updateAccountSettings(state === 'account' || state === 'preferences' ? { theme } : { theme, unit: 'kg', mark });
        if (state === 'preferences') {
          go({ name: 'account' });
          return;
        }
        if (state === 'review') return;
        const day = await startOneOff({ name: 'One-off workout' });
        const exercise = await addExercise(day, {
          name: 'Press', metric: 'weight_reps', defaultSets: 3, repRange: '8-12', startWeight: 20, restSeconds: 90,
          progression: { type: 'double_progression', unit: 'kg', increment: 2.5 },
        });
        const plans = await db.setPlans.where('exerciseId').equals(exercise).sortBy('setNumber');
        if (plans.length !== 3) throw new Error('Expected exactly three plans');
        for (const plan of plans) await logSet(plan.id, { weight: 20, reps: 12 });
        if (!await finishWorkout()) throw new Error('Could not finish the one-off workout');
        go({ name: calendar ? 'calendar' : 'account' });
      }, { calendar, theme, state });
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      if (state === 'preferences') {
        const countdown = page.getByRole('radiogroup', { name: 'get-ready countdown' });
        const workout = page.getByRole('radiogroup', { name: 'workout tab' });
        await expect(countdown.getByRole('radio', { name: '5s', exact: true })).toBeChecked();
        await expect(workout.getByRole('radio', { name: 'by program' })).toBeChecked();
        const ten = countdown.getByRole('radio', { name: '10s' });
        const combined = workout.getByRole('radio', { name: 'combined' });
        await ten.click();
        await expect(ten).toBeChecked();
        await combined.click();
        await expect(combined).toBeChecked();
        await expect(ten).toBeChecked();
      } else if (calendar) {
        await expect(page.getByText('1 workout this month')).toBeVisible();
        const mark = page.getByRole('img', { name: '1 workout', exact: true });
        if (state === 'calendar-emoji') await expect(mark).toHaveText('🔥');
        else await expect(mark).toHaveAttribute('style', /--dot-blue/);
      } else if (state === 'review') {
        await page.getByLabel('import file').setInputFiles({
          name: 'Training block.xlsx', buffer: trainingBlock(),
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        });
        await expect(page.getByText(/imported “Training block”/)).toBeVisible();
        // The web imports immediately. Show the imported program alongside the phone's pre-save review.
        await page.evaluate(async () => {
          const load = (path: string) => import(path);
          const { db } = await load('/src/db/db.ts');
          const { go } = await load('/src/ui/router.ts');
          const program = await db.programs.filter((p: { name: string }) => p.name === 'Training block').first();
          if (!program || program.weeks !== 2) throw new Error('Expected the two-week spreadsheet');
          go({ name: 'edit', programId: program.id });
        });
        await expect(page.getByRole('button', { name: /^lower strength · 1 exercise/i })).toBeVisible();
        await expect(page.getByRole('button', { name: /^cardio cardio · 1 exercise/i })).toBeVisible();
        await expect(page.getByText(/imported “Training block”/)).toHaveCount(0, { timeout: 8000 });
      } else {
        await expect(page.getByRole('group', { name: 'calendar mark' })).toBeAttached();
        await expect(page.getByRole('button', { name: '🔥', exact: true })).toHaveAttribute('aria-pressed', String(state === 'chosen'));
      }
      await capture(page, 'files', state, mode);
    });
  }
}
