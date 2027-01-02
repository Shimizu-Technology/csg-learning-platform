import { defineConfig } from '@playwright/test'

const port = Number(process.env.PLAYWRIGHT_PORT || 4193)

// Real language runtimes in real opaque frames, served by the app's own Vite config.
export default defineConfig({
  testDir: './e2e/runtime',
  timeout: 120_000,
  workers: 1,
  use: { baseURL: `http://127.0.0.1:${port}`, headless: true, serviceWorkers: 'block' },
  projects: [
    { name: 'chromium', use: { browserName: 'chromium' } },
    { name: 'webkit', use: { browserName: 'webkit' } },
  ],
  webServer: {
    command: `npm run dev -- --host 127.0.0.1 --port ${port} --strictPort`,
    url: `http://127.0.0.1:${port}/src/runtime/sandboxController.ts`,
    reuseExistingServer: !process.env.CI,
  },
})
