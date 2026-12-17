import { readFileSync } from 'node:fs';
import { expect, test } from '../fixtures';

for (const side of ['keep this device', 'use backup']) {
  test('review a trained week and ' + side, async ({ page }) => {
    const { inputs: { backups: [first, second] } } = JSON.parse(
      readFileSync('fixtures/replication/restored-goals/v1/trained-siblings-stale.json', 'utf8'));
    const [log] = second.spaces[0].records.setLogs;
    first.spaces[0].records.setLogs.push({
      ...log, id: 'local-history', setPlanId: log.exerciseId + ':w4:s1', actualWeight: 60,
    });
    await page.goto('/');
    await page.getByRole('button', { name: 'account', exact: true }).click();
    const restore = async (file: unknown) => {
      await page.getByLabel('backup file').setInputFiles({
        name: 'training.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(file)),
      });
      await page.getByRole('dialog', { name: 'restore' }).getByRole('button', { name: 'restore', exact: true }).click();
    };
    await restore(first);
    await expect(page.getByRole('dialog')).toHaveCount(0);
    await restore(second);
    const review = page.getByRole('dialog', { name: 'review goals' });
    await expect(review.getByRole('radio', { name: /keep this device.*day 1.*exercise 1/i })).toBeVisible();
    await expect(review.getByRole('radio', { name: /use backup.*day 1.*exercise 1/i })).toBeVisible();
    await expect(review).toContainText('60 lb');
    await expect(review).toContainText('80 lb');
    const confirm = review.getByRole('button', { name: 'confirm choices and restore' });
    await expect(confirm).toBeDisabled();
    await review.getByRole('radio', { name: /keep this device/ }).check();
    await review.getByRole('button', { name: 'cancel' }).click();
    await expect(review).toHaveCount(0);
    await restore(second);
    await expect(confirm).toBeDisabled();
    await review.getByRole('radio', { name: new RegExp(side) }).check();
    await confirm.click();
    await expect(review).toHaveCount(0);
    await page.reload();
    await page.getByLabel('backup file').setInputFiles({
      name: 'repeat.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(second)),
    });
    await expect(page.getByRole('button', { name: 'nothing to restore' })).toBeDisabled();
    const saved = await page.evaluate(plan => new Promise((resolve, reject) => {
      const open = indexedDB.open('liftlog');
      open.onerror = () => reject(open.error);
      open.onsuccess = () => {
        const db = open.result;
        const tx = db.transaction(['setPlans', 'setLogs']);
        const goal = tx.objectStore('setPlans').get(plan);
        const logs = tx.objectStore('setLogs').getAll();
        tx.onabort = () => reject(tx.error);
        tx.oncomplete = () => resolve({
          override: goal.result?.override?.weight,
          weights: logs.result.map(l => l.actualWeight).sort(),
        });
        db.close();
      };
    }), log.exerciseId + ':w4:s1');
    expect(saved).toEqual({ override: side === 'keep this device' ? 60 : 80, weights: [45, 60] });
  });
}
