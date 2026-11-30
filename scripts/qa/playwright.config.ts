import { defineConfig } from '../../web/node_modules/@playwright/test/index.mjs'
import { existsSync, readFileSync } from 'node:fs'
const stateFile = new URL('../../.qa-local/state.json', import.meta.url)
if (!existsSync(stateFile)) throw new Error('QA harness state is missing; run scripts/qa/run start first')
const state = JSON.parse(readFileSync(stateFile, 'utf8'))
export default defineConfig({
  // copy-for-cohort.spec.ts needs copy-fixtures.rb first: QA_SPEC=copy-for-cohort.spec.ts (README).
  testDir: '.', testMatch: process.env.QA_SPEC ? [process.env.QA_SPEC] : ['smoke.spec.ts', 'signin-destinations.spec.ts', 'theme.spec.ts', 'content-studio.spec.ts', 'safety-team.spec.ts', 'safety-paging.spec.ts', 'grading-workbench.spec.ts', 'updates-composer.spec.ts'], workers: 1,
  outputDir: '../../.qa-local/test-results', reporter: [['list'], ['json', { outputFile: '../../.qa-local/results.json' }]],
  use: { baseURL: `http://127.0.0.1:${state.web_port}`, trace: 'retain-on-failure' },
  projects: process.env.QA_SPEC === 'grading-composer.spec.ts'
    ? [
        ...(['chromium', 'webkit'] as const).flatMap(browserName => [
          { name: `${browserName}-1280`, use: { browserName, viewport: { width: 1280, height: 800 } } },
          { name: `${browserName}-390`, use: { browserName, viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true } },
        ]),
        { name: 'chromium-tall', use: { browserName: 'chromium', viewport: { width: 1280, height: 1000 } } },
      ]
    : (process.env.QA_SPEC === "recording-sections.spec.ts" ? [1280, 390, 430] : [1280, 390]).map(width => ({ name: `chromium-${width}`, use: { browserName: 'chromium', viewport: { width, height: 844 } } })),
})
