import { defineConfig } from '@playwright/test'

export default defineConfig({
  testDir: './e2e',
  testMatch: 'lesson-videos.mock.ts',
  use: {
    baseURL: `http://127.0.0.1:${process.env.MOCK_E2E_PORT || '18629'}`,
    browserName: 'chromium',
    headless: true,
  },
})
