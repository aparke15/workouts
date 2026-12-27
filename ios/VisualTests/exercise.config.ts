import { defineConfig } from '@playwright/test';
import controls from './playwright.config.ts';

export default defineConfig({ ...controls, testMatch: 'exercise.web.ts' });
