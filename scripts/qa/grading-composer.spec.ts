import { expect, test, type Locator, type Page } from '../../web/node_modules/@playwright/test/index.mjs'
import { readFileSync } from 'node:fs'
import { checkedLifecycle } from './ownership.mjs'

/**
 * Load grading-composer-fixtures.rb into a fresh scripts/qa/run database.
 * Start with QA_SYNTHETIC_VIDEO=1 and provide .qa-local/synthetic.mp4 for playback.
 * QA_SPEC=grading-composer.spec.ts selects the WebKit and Chromium viewport matrix.
 */
const ids = JSON.parse(readFileSync(new URL('../../.qa-local/grading-composer.json', import.meta.url), 'utf8'))
const baseline = process.env.QA_COMPOSER_BASELINE === '1'
const draft = 'Please show one example with two fictional seedlings.'
const evidence = new URL('../../.qa-local/grading-composer/', import.meta.url).pathname
const screenshots = (page: Page, group: string) =>
  (step: string) => page.screenshot({ path: `${evidence}${group}/${step}.png` })

test.use({ colorScheme: 'light' })

test.beforeEach(async ({ page }, info) => {
  const session = process.env.DEV_LIFECYCLE_SESSION
  if (session) checkedLifecycle(session, 'claim', `grading-composer-${info.testId}`)
  await page.route('**/*', route => new URL(route.request().url()).hostname === '127.0.0.1' ? route.continue() : route.abort())
})

test.afterEach(async ({ page }, info) => {
  if (info.status !== info.expectedStatus && !page.isClosed()) {
    await page.screenshot({ path: `${evidence}${info.project.name}/failures/${info.title.replaceAll(/[^a-z0-9]+/gi, '-')}.png` })
  }
  await page.close()
  const session = process.env.DEV_LIFECYCLE_SESSION
  if (session) checkedLifecycle(session, 'release', `grading-composer-${info.testId}`)
})

async function scrollForReading(target: Locator, fraction = 0.72) {
  await target.evaluate((line, y) => {
    window.scrollBy({ top: line.getBoundingClientRect().top - window.innerHeight * y, behavior: 'instant' })
  }, fraction)
}

async function expectReadable(line: Locator) {
  await expect(line).toBeInViewport({ ratio: 1 })
  const clear = await line.evaluate((element) => {
    const range = new Range()
    range.selectNodeContents(element)
    return [...range.getClientRects()].every(({ left, right, top, bottom }) =>
      [top + 1, bottom - 1].every(y => element.contains(document.elementFromPoint((left + right) / 2, y))),
    )
  })
  expect(clear, 'Both edges of each rendered line are clear of the composer and app chrome').toBe(true)
}

for (const route of ['workbench', 'record']) {
  test(`${route}: submission and instructions scroll clear of the composer`, async ({ page }, info) => {
    const item = ids.cases[info.project.name]
    const path = route === 'workbench'
      ? `/admin/grading?cohort_id=${ids.cohort}&submission=${item.submission}&qa_user=2`
      : `/admin/submissions/${item.submission}?cohort_id=${ids.cohort}&qa_user=2`
    await page.goto(path)
    const heading = page.getByRole('heading', { name: 'Student submission' })
    const composer = page.locator('[data-grade-bar]')
    const instructions = page.getByText('This is the last line of the instructions.', { exact: true })
    const last = page.getByText('This is the last line of the submission.', { exact: true })
    const shot = screenshots(page, `${info.project.name}/${baseline ? 'before' : 'after'}-${route}`)
    await expect(composer).toBeVisible()
    if (!baseline) {
      const header = page.locator('[data-record-header]')
      const context = header.locator('[data-record-type] ~ div').filter({ hasText: /submitted/ }).first()
      const student = context.locator('[data-record-link="student"]')
      const cohort = context.locator('[data-record-link="cohort"]')
      await expect(student).toBeVisible()
      await expect(student).toHaveText('QA Program')
      await expect(cohort).toHaveText('QA Program')
      expect(await context.innerText()).not.toMatch(/·\s*(·|$)/)
      if (info.project.use.viewport!.width === 1280) {
        const breadcrumb = header.getByRole('navigation', { name: 'Breadcrumb' })
        const cohortPath = `/admin/cohorts/${ids.cohort}`
        await expect(breadcrumb.locator(`a[href="${cohortPath}"]`)).toHaveText('QA Program')
        await expect(breadcrumb.locator(`a[href="${cohortPath}/students/3/overview"]`)).toHaveText('QA Program')
      } else {
        await expect(cohort).toBeVisible()
      }
      await shot('review-header')
    }
    if (!(await instructions.isVisible())) await page.getByText('Exercise instructions', { exact: true }).click()

    await scrollForReading(heading, 0.84)
    await shot('heading')
    await scrollForReading(last, 0.84)
    await shot('last-submission-line')
    if (baseline) return

    await expectReadable(last)
    const [lineBox, composerBox] = await Promise.all([last.boundingBox(), composer.boundingBox()])
    expect(lineBox!.y + lineBox!.height).toBeLessThan(composerBox!.y)

    await scrollForReading(instructions)
    await expectReadable(instructions)
    await shot('last-instruction-line')
    await page.getByRole('button', { name: 'Jump to feedback' }).click()
    await expect(page.getByRole('textbox', { name: 'Overall feedback' })).toBeFocused()
    await expect(page.getByRole('button', { name: /^Save (grade|and next)$/ })).toBeInViewport()
    await shot('jump-to-feedback')
  })
}

test('default CSG branding and logo with school switch off', async ({ page }, info) => {
  test.skip(baseline || info.project.name.startsWith('chromium'))
  await page.goto('/dashboard?qa_user=3')
  await expect(page.getByRole('main').getByRole('heading', { level: 1, name: /QA/ })).toBeVisible()
  const logo = page.locator('a img[src="/CSG-Logo.png"]:visible').first()
  await expect(logo).toBeVisible()
  await expect.poll(() => logo.evaluate((img: HTMLImageElement) => img.naturalWidth)).toBeGreaterThan(0)
  await expect(page.getByRole('button', { name: /switch school/i })).toHaveCount(0)
  if (info.project.use.viewport!.width === 1280) await expect(page.getByText('CSG Learn', { exact: true }).filter({ visible: true }).first()).toBeVisible()
  await screenshots(page, `${info.project.name}/branding`)('branded-header')
})

test('instructor restores draft, chooses Redo and saves', async ({ page }, info) => {
  test.skip(baseline || info.project.name === 'chromium-tall')
  const item = ids.cases[info.project.name]
  await page.goto(`/admin/submissions/${item.submission}?cohort_id=${ids.cohort}&qa_user=2`)
  const shot = screenshots(page, `${info.project.name}/instructor`)
  const jump = page.getByRole('button', { name: 'Jump to feedback' })
  const feedback = page.getByRole('textbox', { name: 'Overall feedback' })
  const redo = page.locator('[data-grade-bar]').getByRole('button', { name: /^Redo/ })
  await jump.click()
  await feedback.fill(draft)
  await expect.poll(() => page.evaluate(id =>
    localStorage.getItem(`csg:grading-draft:v1:2:${id}`), item.submission)).toContain(draft)
  await shot('01-written-feedback')
  await page.reload()
  await jump.click()
  await expect(feedback).toHaveText(draft)
  await shot('02-restored-draft')
  if (info.project.use.viewport!.width === 1280) {
    await page.getByRole('region', { name: 'Submission review' }).focus()
    await page.keyboard.press('r')
  } else {
    await redo.click()
  }
  await expect(redo).toHaveAttribute('aria-pressed', 'true')
  await shot('03-redo-selected')
  if (info.project.use.viewport!.width === 1280) await page.keyboard.press('Control+Enter')
  else await page.getByRole('button', { name: 'Save grade' }).click()
  const saved = page.getByRole('heading', { name: /Saved feedback/ })
  await expect(saved).toBeVisible()
  await saved.scrollIntoViewIfNeeded()
  await expect(saved.locator('..').getByText(draft, { exact: true })).toBeVisible()
  await shot('04-redo-saved')
})

test('learner sees Redo, resubmits and sees the saved waiting state', async ({ page }, info) => {
  test.skip(baseline || info.project.name === 'chromium-tall')
  const item = ids.cases[info.project.name]
  await page.goto(`/lessons/${item.lesson}?cohort_id=${ids.cohort}&qa_user=3`)
  const shot = screenshots(page, `${info.project.name}/learner`)
  const block = page.locator(`#block-${item.exercise}`)
  await expect(page.getByRole('heading', { name: 'Redo requested' })).toBeVisible()
  await shot('01-redo-result')
  const answer = block.getByRole('textbox', { name: 'Your answer' })
  await answer.fill('Revised answer: two fictional seedlings add two to the counter.')
  await shot('02-revised-answer')
  await block.getByRole('button', { name: 'Resubmit', exact: true }).click()
  const waiting = block.getByText(/waiting for review\./i).first()
  await expect(waiting).toBeVisible()
  await expect(page.getByRole('heading', { name: 'Redo requested' })).toHaveCount(0)
  await waiting.scrollIntoViewIfNeeded()
  await shot('03-waiting-for-review')
  await page.reload()
  await expect(waiting).toBeVisible()
  await expect(page.getByRole('heading', { name: 'Redo requested' })).toHaveCount(0)
  await waiting.scrollIntoViewIfNeeded()
  await shot('04-waiting-after-reload')
})

test('lesson video speed applies during playback and survives reload', async ({ page }, info) => {
  test.skip(baseline || info.project.name.startsWith('chromium'))
  await page.goto(`/lessons/${ids.video}?cohort_id=${ids.cohort}&qa_user=3`)
  const shot = screenshots(page, `${info.project.name}/playback`)
  const video = page.locator('video')
  const speed = page.getByRole('combobox', { name: 'Playback speed' })
  const rate = () => video.evaluate((el: HTMLVideoElement) => el.playbackRate)
  await speed.scrollIntoViewIfNeeded()
  await expect(speed).toHaveValue('1')
  await shot('01-default-speed')
  await speed.selectOption('1.5')
  await expect.poll(rate).toBe(1.5)
  await page.getByRole('button', { name: 'Play', exact: true }).first().click()
  await expect.poll(() => video.evaluate((el: HTMLVideoElement) => el.currentTime)).toBeGreaterThan(0)
  await shot('02-playing-at-new-speed')
  await page.reload()
  await speed.scrollIntoViewIfNeeded()
  await expect(speed).toHaveValue('1.5')
  await expect.poll(rate).toBe(1.5)
  await shot('03-restored-speed')
})
