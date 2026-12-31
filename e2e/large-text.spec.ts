import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

// The browser's own font size at 200%, which `rem` and media queries both follow.
test.use({ launchOptions: { args: ['--blink-settings=defaultFontSize=32'] } });

for (const [width, height] of [[393, 852], [375, 667], [320, 568]] as const) {
  test(`with text at 200% on a ${width} × ${height} screen, the log button can be scrolled clear, also while resting`, async ({ page }) => {
    await page.setViewportSize({ width, height });
    await signIn(page, uniqueEmail('lifter'));
    await createFromTemplate(page);
    await startWorkout(page, 'strength a');
    expect(await page.evaluate(() => getComputedStyle(document.documentElement).fontSize)).toBe('32px');
    await page.getByRole('button', { name: /dumbbell back squat/ }).click();
    await page.getByLabel('weight', { exact: true }).fill('65');
    const log = page.getByRole('button', { name: '✓ set complete' });
    const rest = page.getByRole('timer', { name: 'rest timer' });

    // Nothing is wider than the screen. If it were, the browser would lay out the whole page wider.
    const fits = () => expect.poll(() => page.evaluate(() => innerWidth)).toBe(width);
    await fits();
    for (const tab of ['workout', 'progress', 'calendar', 'account']) {
      const box = (await page.getByRole('navigation').getByRole('button', { name: tab }).boundingBox())!;
      expect(box.x + box.width, tab).toBeLessThanOrEqual(width + 0.5);
    }
    // The number between − and + can be read.
    const weight = page.getByLabel('weight', { exact: true });
    expect(await weight.evaluate((input: HTMLInputElement) => input.clientWidth - input.scrollWidth)).toBeGreaterThanOrEqual(0);
    expect((await weight.boundingBox())!.width).toBeGreaterThan(100);

    /** Somewhere on the page's scroll, every part of the button is on screen with nothing over it. */
    const clears = async () => {
      // Toasts pass on their own.
      await expect(page.getByRole('status')).toHaveCount(0);
      return log.evaluate((button) => {
        const step = 8;
        for (let y = 0; y <= document.documentElement.scrollHeight; y += step) {
          scrollTo(0, y);
          const box = button.getBoundingClientRect();
          const uncovered = [2, box.height / 2, box.height - 2].every((dy) =>
            [0.25, 0.5, 0.75].every((part) => button.contains(document.elementFromPoint(box.left + part * box.width, box.top + dy))));
          if (uncovered) return true;
        }
        return false;
      });
    };
    expect(await clears()).toBe(true);
    await log.click();
    await expect(rest).toBeVisible();
    await fits();
    expect(await clears()).toBe(true);
    // The rest timer's own buttons stay on screen too.
    for (const button of await rest.getByRole('button').all()) {
      const box = (await button.boundingBox())!;
      expect(box.x).toBeGreaterThanOrEqual(0);
      expect(box.x + box.width).toBeLessThanOrEqual(width);
    }
    await log.click();
    await expect(page.getByRole('region', { name: 'set 3 logger' })).toBeVisible();
  });
}
