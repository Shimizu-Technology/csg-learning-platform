import { defineConfig } from '@playwright/test'

const port = 4197
const baseURL = `http://127.0.0.1:${port}`
export default defineConfig({
  testDir: './e2e/observer',
  testMatch: 'learner-export.mock.ts',
  workers: 1,
  use: { baseURL, serviceWorkers: 'block', acceptDownloads: true },
  projects: [
    { name: 'webkit', use: { browserName: 'webkit' } },
    { name: 'chromium', use: { browserName: 'chromium' } },
  ],
  webServer: {
    command: 'node e2e/observer/serve.mjs',
    env: { MOCK_E2E_PORT: String(port), MOCK_ARCHIVE_PORT: '4198' },
    url: baseURL,
    timeout: 90_000,
    reuseExistingServer: false,
  },
})
