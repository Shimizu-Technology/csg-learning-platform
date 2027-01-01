import { defineConfig, devices } from '@playwright/test'

export default defineConfig({
  testDir: './analytics-e2e',
  outputDir: 'test-results/analytics',
  use: { serviceWorkers: 'block' },
  projects: (['chromium', 'webkit'] as const).flatMap(browserName =>
    [390, 1280].map(width => ({
      name: `${browserName}-${width}`,
      use: { browserName, userAgent: devices[browserName === 'chromium' ? 'Desktop Chrome' : 'Desktop Safari'].userAgent, viewport: { width, height: width === 390 ? 844 : 800 } },
    })),
  ),
})
