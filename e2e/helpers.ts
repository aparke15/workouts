import { expect, type Page } from '@playwright/test';

/** Signs in from the sign-in page with the stand-in server's fixed code. */
export async function signIn(page: Page, email: string) {
  await page.goto('/');
  await expect(page.getByRole('heading', { name: 'lift log' })).toBeVisible();
  await page.getByLabel('email').fill(email);
  await page.getByRole('button', { name: 'email me a code' }).click();
  await page.getByLabel('code from the email').fill('123456');
  await page.getByRole('button', { name: 'sign in' }).click();
}

/** From an empty screen: create a program from the built-in template. */
export async function createFromTemplate(page: Page) {
  await page.getByRole('button', { name: 'create a program' }).click();
  await page.getByRole('radio', { name: 'from a template' }).click();
  await page.getByRole('button', { name: /strength \+ cardio, 5 days/ }).click();
  await page.getByRole('button', { name: 'create program' }).click();
}

export const uniqueEmail = (who: string) => `${who}-${Date.now()}-${Math.floor(Math.random() * 1e6)}@example.test`;
