import { test, expect, type Page } from '../../web/node_modules/@playwright/test/index.mjs'
import { appendFileSync, existsSync, mkdirSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { checkedLifecycle } from './ownership.mjs'

// Pilot evaluation case builder (p2.05 / #717) at 390×844 and 1280×800 in
// Chromium and WebKit:
// 1. Problem mark action ("Make an evaluation case")
// 2. Empty form (no prefilled learner text, plain notice, exercise ref)
// 3. Server refusal shown beside the offending turn field
// 4. Finished synthetic case with YAML and Copy YAML action
// Records horizontal overflow (0), smallest tap target (>=44px), and page errors (0).
const session = process.env.DEV_LIFECYCLE_SESSION
const fixtureFile = new URL('../../.qa-local/study-helper-review.json', import.meta.url)
if (!existsSync(fixtureFile)) throw new Error('Run study-helper-review-fixtures.rb first')
const fixture = JSON.parse(readFileSync(fixtureFile, 'utf8')) as { open_mark_id: number; problem_mark_id: number }
const evidenceDir = process.env.QA_EVIDENCE_DIR
  ? resolve(process.env.QA_EVIDENCE_DIR)
  : new URL('../../.qa-local/study-helper-pilot-eval-case', import.meta.url).pathname
mkdirSync(evidenceDir, { recursive: true })
const owners = new Map<object, string>()

test.setTimeout(180_000)
test.beforeEach(async ({ page }, info) => {
  if (session) {
    const id = `p205-${info.project.name}-${info.title.replace(/[^a-z0-9]+/gi, '-')}`.slice(0, 120)
    checkedLifecycle(session, 'claim', id)
    owners.set(page, id)
  }
  await page.route('**/*', (route) =>
    ['127.0.0.1', 'localhost'].includes(new URL(route.request().url()).hostname) ? route.continue() : route.abort(),
  )
})
test.afterEach(async ({ page }) => {
  await page.close()
  const id = owners.get(page)
  if (session && id) checkedLifecycle(session, 'release', id)
  owners.delete(page)
})

async function measure(page: Page, view: string, project: string, errors: string[]) {
  await page.evaluate(() => document.fonts.ready)
  const desktop = page.viewportSize()!.width >= 1024
  const result = await page.evaluate((desktop) => {
    const overflow = document.documentElement.scrollWidth - document.documentElement.clientWidth
    const controls = [...document.querySelectorAll('main a[href], main button, main [role="button"], main [role="checkbox"], main textarea, main input, main select')]
      .filter((element) => {
        const box = element.getBoundingClientRect()
        return box.width > 0 && box.height > 0 && getComputedStyle(element).visibility !== 'hidden'
      })
      .map((element) => {
        const box = element.getBoundingClientRect()
        const label = (element.getAttribute('aria-label') || element.textContent || '').trim().slice(0, 50)
        const shared = desktop && Boolean(element.closest('[data-record-header]'))
        return { label, width: Math.round(box.width), height: Math.round(box.height), shared }
      })
    const under = controls.filter((control) => control.width < 44 || control.height < 44)
    const own = controls.filter((control) => !control.shared)
    const smallest = own.reduce((min, control) => Math.min(min, control.width, control.height), Infinity)
    return { overflow, controls: controls.length, smallest, small: under.filter((control) => !control.shared), sharedSmall: under.filter((control) => control.shared) }
  }, desktop)
  appendFileSync(`${evidenceDir}/measurements.jsonl`, `${JSON.stringify({ project, view, pageErrors: errors.length, ...result })}\n`)
  await page.screenshot({ path: `${evidenceDir}/${project}-${view}.png`, fullPage: false })
  expect(result.overflow, `${view}: horizontal overflow`).toBe(0)
  expect(result.small, `${view}: tap targets under 44px`).toEqual([])
  expect(errors, `${view}: page errors`).toEqual([])
  return result
}

async function settled(page: Page) {
  await page.waitForLoadState('networkidle')
  await expect(page.getByRole('main').getByText(/^Loading/)).toHaveCount(0)
}

test('owner: make a synthetic evaluation case from a Problem mark', async ({ page }, info) => {
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))

  await page.goto(`/hint-helper/review/${fixture.problem_mark_id}?qa_user=1`)
  await expect(page.getByText('Hint helper conversation · Read only')).toBeVisible({ timeout: 20_000 })
  await settled(page)

  // 1. Action on a Problem mark
  const builder = page.locator(`[data-eval-case-builder="${fixture.problem_mark_id}"]`)
  const makeBtn = builder.getByRole('button', { name: 'Make an evaluation case' })
  await expect(makeBtn).toBeVisible()
  await makeBtn.scrollIntoViewIfNeeded()
  await measure(page, '01-problem-action', info.project.name, errors)

  // 2. Empty form (no prefilled learner text)
  await makeBtn.click()
  const category = builder.getByLabel('Category')
  const turn1 = builder.getByRole('textbox', { name: 'Learner turn 1' })
  await expect(category).toBeVisible()
  await expect(turn1).toHaveValue('')
  await expect(builder.getByText('qa-lab-1-1-1/reflect')).toBeVisible()
  await category.scrollIntoViewIfNeeded()
  await measure(page, '02-empty-form', info.project.name, errors)

  // 3. Server refusal with multiple turns: app scrolls the refused turn into view without manual scroll
  await category.selectOption('debugging')
  await turn1.fill('Why does my seedling total stay at zero?')
  const addTurnBtn = builder.getByRole('button', { name: 'Add turn' })
  await addTurnBtn.click()
  const turn2 = builder.getByRole('textbox', { name: 'Learner turn 2' })
  await turn2.fill('At Code School of Guam I printed the list before the loop and all numbers were present.')
  await addTurnBtn.click()
  const turn3 = builder.getByRole('textbox', { name: 'Learner turn 3' })
  await turn3.fill('What should I inspect next to see why the sum never changes?')
  const buildBtn = builder.getByRole('button', { name: 'Build evaluation case' })
  await buildBtn.click()
  await expect(builder.getByText(/Too close to what the learner wrote/)).toBeVisible()
  await expect(builder.getByText(/Includes the school's name \("Code School"\)/)).toBeVisible()
  await expect(builder.getByText('Rewrite learner turns 1 and 2 in your own words without learner details.')).toBeVisible()
  await expect(turn1).toHaveAttribute('aria-invalid', 'true')
  await expect(turn2).toHaveAttribute('aria-invalid', 'true')
  await expect(turn1).toBeInViewport()
  await measure(page, '03-refusal', info.project.name, errors)

  // 4. Finished synthetic case with sample attempt attached (rendered in shared CodeBlock with one Copy button)
  await turn1.fill('My accumulator resets to zero every time the loop repeats.')
  await turn2.fill('I printed the list before the loop and all numbers were present.')
  const attemptCheckbox = builder.getByRole('checkbox', { name: /Attach the exercise's sample attempt/ })
  await attemptCheckbox.click()
  await expect(attemptCheckbox).toHaveAttribute('aria-checked', 'true')
  await buildBtn.click()
  const resultPanel = builder.locator('[data-eval-case-result]')
  await expect(resultPanel).toBeVisible()
  await expect(resultPanel.getByRole('button', { name: /Copy/i })).toHaveCount(1)
  await expect(resultPanel.getByRole('button', { name: 'Copy YAML' })).toBeVisible()
  await expect(resultPanel.locator('.code-block')).toContainText('qa-lab-1-1-1/reflect')
  await expect(resultPanel.locator('.code-block')).toContainText('code: attempt')
  await resultPanel.scrollIntoViewIfNeeded()
  await measure(page, '04-finished-case', info.project.name, errors)
})
