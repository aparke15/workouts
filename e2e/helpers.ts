import { expect, type Page } from '@playwright/test';

/** Signs in from the sign-in page with the stand-in server's fixed code, then picks the account type. */
export async function signIn(page: Page, email: string, type: 'individual' | 'trainer' = 'individual') {
  await page.goto('/');
  await expect(page.getByRole('heading', { name: 'workout guy' })).toBeVisible();
  await page.getByLabel('email').fill(email);
  await page.getByRole('button', { name: 'email me a code' }).click();
  await page.getByLabel('code from the email').fill('123456');
  await page.getByRole('button', { name: 'sign in' }).click();
  await expect(page.getByRole('heading', { name: 'how will you use workout guy?' })).toBeVisible();
  await page.getByRole('button', { name: type === 'trainer' ? /i'm a trainer/ : /for myself/ }).click();
  await expect(page.getByRole('heading', { name: 'how will you use workout guy?' })).toHaveCount(0);
}

/** From today's picker: open a workout and start it. */
export async function startWorkout(page: Page, day: string) {
  await page.getByRole('button', { name: new RegExp(`^${day}`) }).click();
  await page.getByRole('button', { name: '▶ start workout' }).click();
  await expect(page.getByRole('timer', { name: 'workout timer' })).toBeVisible();
}

/** From an empty screen: create a program from the built-in template, as it comes, and make it active. */
export async function createFromTemplate(page: Page) {
  await page.getByRole('button', { name: 'create a program' }).click();
  await page.getByRole('radio', { name: 'from a template' }).click();
  await page.getByRole('button', { name: /^strength \+ cardio, 5 days/ }).click();
  await page.getByRole('button', { name: 'next: start weights' }).click();
  await page.getByRole('button', { name: /^skip/ }).click();
  const create = page.getByRole('region', { name: 'create program' });
  await create.getByRole('button', { name: 'create program' }).click();
  // The editor stays up until the program is saved, and it has a button for each day too: a caller
  // that went straight on to startWorkout could tap that one, and never reach the workout.
  await expect(create).toHaveCount(0);
}

export const uniqueEmail = (who: string) => `${who}-${Date.now()}-${Math.floor(Math.random() * 1e6)}@example.test`;

/** Makes the page's session one that has to be renewed before anything can be asked of the server. */
export const expireSession = (page: Page) =>
  page.evaluate(() => {
    const key = Object.keys(localStorage).find((k) => k.endsWith('-auth-token'))!;
    const session = JSON.parse(localStorage.getItem(key)!) as { expires_at: number };
    localStorage.setItem(key, JSON.stringify({ ...session, expires_at: Math.floor(Date.now() / 1000) - 3600 }));
  });
