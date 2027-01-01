import { defineConfig } from '@playwright/test'

const port = process.env.MOCK_E2E_PORT ?? '18879'
export default defineConfig({
  testDir: './e2e',
  testMatch: 'recording-links.mock.ts',
  workers: 1, timeout: 90_000,
  use: { baseURL: `http://127.0.0.1:${port}`, serviceWorkers: 'block' },
  projects: ['chromium', 'webkit'].map(name => ({ name, use: { browserName: name as 'chromium' | 'webkit' } })),
  webServer: {
    command: 'node e2e/observer/serve.mjs', env: { MOCK_E2E_PORT: port },
    url: `http://127.0.0.1:${port}`, reuseExistingServer: false,
  },
})
