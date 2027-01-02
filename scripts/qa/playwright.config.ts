import { defineConfig } from '../../web/node_modules/@playwright/test/index.mjs'
import { existsSync, readFileSync } from 'node:fs'
const stateFile = new URL('../../.qa-local/state.json', import.meta.url)
if (!existsSync(stateFile)) throw new Error('QA harness state is missing; run scripts/qa/run start first')
const state = JSON.parse(readFileSync(stateFile, 'utf8'))
const schoolSwitcher = process.env.QA_SPEC === 'school-switcher.spec.ts'
const pythonExercise = ['python-explanation.spec.ts', 'python-isolation.spec.ts', 'python-download.spec.ts'].includes(process.env.QA_SPEC ?? '')
const gradingComposer = process.env.QA_SPEC === 'grading-composer.spec.ts'
// p1.21, p1.23, p1.24 and p2.05 measure at 390×844 and 1280×800 in both engines.
const hintConversations = ['study-helper-conversations.spec.ts', 'study-helper-ask-leon.spec.ts', 'study-helper-ask-leon-self-paced.spec.ts', 'study-helper-pilot-eval-case.spec.ts'].includes(process.env.QA_SPEC ?? '')
// p1.22 measures the owner's weekly review at 390×844 and 1280×800.
const hintReview = process.env.QA_SPEC === 'study-helper-review.spec.ts'
const purchaseTerms = process.env.QA_SPEC === 'purchase-terms.spec.ts'
const browsers = pythonExercise || gradingComposer || ((schoolSwitcher || hintConversations) && process.env.QA_CHROMIUM_ONLY !== '1')
  ? ['chromium', 'webkit'] as const
  : ['chromium'] as const
const widths = process.env.QA_SPEC === 'recording-sections.spec.ts' ? [1280, 390, 430] : [1280, 390]
const chromiumPath = process.env.QA_CHROMIUM_PATH
const webkitPath = process.env.QA_WEBKIT_PATH
const projects = browsers.flatMap(browserName => widths.map(width => ({
  name: `${browserName}-${width}`,
  use: {
    browserName,
    viewport: { width, height: (schoolSwitcher || gradingComposer || hintConversations || hintReview || purchaseTerms) && width === 1280 ? 800 : 844 },
    ...(browserName === 'chromium' && chromiumPath ? { launchOptions: { executablePath: chromiumPath } } : {}),
    ...(browserName === 'webkit' && webkitPath ? { launchOptions: { executablePath: webkitPath } } : {}),
    ...((gradingComposer || pythonExercise) && width === 390 ? { hasTouch: true, isMobile: true } : {}),
  },
})))
if (gradingComposer) {
  projects.push({ name: 'chromium-tall', use: { browserName: 'chromium', viewport: { width: 1280, height: 1000 } } })
}
export default defineConfig({
  // copy-for-cohort.spec.ts needs copy-fixtures.rb first: QA_SPEC=copy-for-cohort.spec.ts (README).
  testDir: '.', testMatch: process.env.QA_SPEC ? [process.env.QA_SPEC] : ['smoke.spec.ts', 'signin-destinations.spec.ts', 'theme.spec.ts', 'content-studio.spec.ts', 'safety-team.spec.ts', 'safety-paging.spec.ts', 'grading-workbench.spec.ts', 'updates-composer.spec.ts'], workers: 1,
  outputDir: '../../.qa-local/test-results', reporter: [['list'], ['json', { outputFile: '../../.qa-local/results.json' }]],
  use: { baseURL: `http://127.0.0.1:${state.web_port}`, trace: 'retain-on-failure' },
  projects,
})
