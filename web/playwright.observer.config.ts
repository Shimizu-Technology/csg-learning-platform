import { defineConfig } from '@playwright/test'

const baseURL = 'http://127.0.0.1:4189'
export default defineConfig({
  testDir: './e2e/observer',
  testMatch: ['workspace.observer.ts', 'time-zones.observer.ts', 'quiet-window.mock.ts'],
  workers: 1,
  use: { baseURL, browserName: 'chromium', serviceWorkers: 'block' },
  webServer: { command: 'node e2e/observer/serve.mjs', url: baseURL, reuseExistingServer: false, timeout: 90_000 },
})
