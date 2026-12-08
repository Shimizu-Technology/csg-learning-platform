import { test, expect, type Page } from '../../web/node_modules/@playwright/test/index.mjs'
import { appendFileSync, existsSync, mkdirSync, readFileSync } from 'node:fs'
import { checkedLifecycle } from './ownership.mjs'

// The platform owner's weekly review (p1.22) at 390×844 and 1280×800: this
// week's sample, the Problems backlog, marking a conversation with a note,
// and a sampled conversation with its mark. Each view records its horizontal
// overflow and its smallest tap target. Choosing a verdict opens the note in
// place below it, nothing scrolls the page, and "Saved" never moves the
// controls (UI-07). The gap under the page header matches a peer page
// (UI-08). Needs study-helper-review-fixtures.rb and a harness started with
// ACTIVE_SCHOOL_SLUGS=csg PLATFORM_OWNER_USER_ID=1. The tests mark
// conversations, so run the fixture again before each project
// (--project chromium-1280, then --project chromium-390).
const session = process.env.DEV_LIFECYCLE_SESSION
if (!session) throw new Error('DEV_LIFECYCLE_SESSION is required')
const fixtureFile = new URL('../../.qa-local/study-helper-review.json', import.meta.url)
if (!existsSync(fixtureFile)) throw new Error('Run study-helper-review-fixtures.rb first')
const fixture = JSON.parse(readFileSync(fixtureFile, 'utf8')) as { open_mark_id: number; problem_mark_id: number }
const evidence = new URL('../../.qa-local/study-helper-review/', import.meta.url)
mkdirSync(evidence, { recursive: true })
const owners = new Map<object, string>()

test.setTimeout(180_000)
test.beforeEach(async ({ page }, info) => {
  const id = `p122-${info.project.name}-${info.title.replace(/[^a-z0-9]+/gi, '-')}`.slice(0, 120)
  checkedLifecycle(session, 'claim', id)
  owners.set(page, id)
  await page.route('**/*', (route) =>
    ['127.0.0.1', 'localhost'].includes(new URL(route.request().url()).hostname) ? route.continue() : route.abort(),
  )
})
test.afterEach(async ({ page }) => {
  await page.close()
  const id = owners.get(page)
  if (id) checkedLifecycle(session, 'release', id)
  owners.delete(page)
})

/**
 * Horizontal overflow, and every visible control in main under 44px. On a
 * phone that is every control; at 1280 the shared record header keeps the
 * app's desktop pointer size (lg:min-h-9), recorded as shared, not failed.
 */
async function measure(page: Page, view: string, project: string) {
  await page.evaluate(() => document.fonts.ready)
  const desktop = page.viewportSize()!.width >= 1024
  const result = await page.evaluate((desktop) => {
    const overflow = document.documentElement.scrollWidth - document.documentElement.clientWidth
    const controls = [...document.querySelectorAll('main a[href], main button, main [role="button"], main textarea, main input, main select')]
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
  appendFileSync(new URL('measurements.jsonl', evidence), `${JSON.stringify({ project, view, ...result })}\n`)
  await page.screenshot({ path: new URL(`${project}-${view}.png`, evidence).pathname, fullPage: false })
  expect(result.overflow, `${view}: horizontal overflow`).toBe(0)
  expect(result.small, `${view}: tap targets under 44px`).toEqual([])
  return result
}

async function settled(page: Page) {
  await page.waitForLoadState('networkidle')
  await expect(page.getByRole('main').getByText(/^Loading/)).toHaveCount(0)
}

/** The gap between the page header's bottom and the first element under it. */
async function headerGap(page: Page) {
  return page.evaluate(() => {
    const header = document.querySelector('main [data-page-header]')!
    const next = header.nextElementSibling!
    return Math.round(next.getBoundingClientRect().top - header.getBoundingClientRect().bottom)
  })
}

test('owner: this week, the Problems backlog and the weekly counts', async ({ page }, info) => {
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  await page.goto('/admin/settings?qa_user=1')
  await expect(page.locator('main [data-page-header]')).toBeVisible({ timeout: 20_000 })
  await settled(page)
  const peerGap = await headerGap(page)

  await page.goto('/hint-helper/review?qa_user=1')
  await expect(page.getByRole('heading', { level: 1, name: 'Weekly review' })).toBeVisible({ timeout: 20_000 })
  await settled(page)
  const gap = await headerGap(page)
  appendFileSync(new URL('measurements.jsonl', evidence), `${JSON.stringify({ project: info.project.name, view: 'header-gap', review: gap, peer: peerGap })}\n`)
  expect(gap, 'UI-08: the gap under the header').toBeGreaterThan(0)
  expect(gap, 'UI-08: the same gap as a peer page').toBe(peerGap)

  const rows = page.getByRole('list', { name: 'Sampled conversations' }).getByRole('listitem')
  await expect(rows).toHaveCount(10)
  await expect(page.getByText('2 of 10 reviewed.', { exact: false })).toBeVisible()
  await expect(page.getByRole('heading', { name: 'Reviewed each week' })).toBeVisible()
  await measure(page, 'week', info.project.name)

  const before = await page.evaluate(() => window.scrollY)
  await page.getByRole('button', { name: /^Problems/ }).click()
  await settled(page)
  expect(await page.evaluate(() => window.scrollY), 'switching never scrolls the page').toBe(before)
  await expect(rows).toHaveCount(2)
  await expect(page.getByText(/^Week of /).first()).toBeVisible()
  await measure(page, 'problems', info.project.name)

  await page.getByRole('button', { name: /^This week/ }).click()
  await settled(page)
  // UI-07: a Sample result appears on its reserved line and never moves the
  // list below it. Twice: the first adds two, the second says ten are open.
  const sample = page.getByRole('button', { name: 'Sample 10' })
  const status = page.locator('[data-sample-status]')
  const list = page.getByRole('heading', { name: "This week's sample" })
  const line = page.locator('[data-review-status-line]')
  const place = async () => ({ list: (await list.boundingBox())!.y, line: (await line.boundingBox())!.height, scroll: await page.evaluate(() => window.scrollY) })
  const empty = await place()
  for (const expected of [/^Added 2 conversations\.$/, /^10 still open\. Mark them first\.$/]) {
    await sample.click()
    await expect(status).toHaveText(expected)
    const after = await place()
    appendFileSync(new URL('measurements.jsonl', evidence), `${JSON.stringify({ project: info.project.name, view: 'sample-ui07', message: await status.textContent(), empty, after })}\n`)
    expect(after, `${expected}: the list doesn't move`).toEqual(empty)
    expect(await status.evaluate((element) => element.scrollWidth <= element.clientWidth), 'the message fits on its line').toBe(true)
  }
  await measure(page, 'sampled', info.project.name)
  expect(errors).toEqual([])
})

async function markChecks(page: Page, project: string, prefix: string, row: ReturnType<Page['locator']>) {
  const problem = row.getByRole('button', { name: 'Problem', exact: true })
  await problem.scrollIntoViewIfNeeded()
  const status = row.getByRole('status')
  const before = { box: await problem.boundingBox(), scroll: await page.evaluate(() => window.scrollY), status: await status.boundingBox() }
  await problem.click()
  await expect(problem).toHaveAttribute('aria-pressed', 'true')
  const note = row.getByRole('textbox', { name: 'Note (optional)' })
  await expect(note).toBeVisible()
  const opened = { box: await problem.boundingBox(), scroll: await page.evaluate(() => window.scrollY) }
  expect(opened.scroll, 'opening the note never scrolls the page').toBe(before.scroll)
  expect(opened.box, 'the verdict stays where it was tapped').toEqual(before.box)
  expect((await note.boundingBox())!.y, 'the note opens below the choice').toBeGreaterThan(opened.box!.y)
  await note.fill('Hinted at the loop but named the variable to change.')
  await measure(page, `${prefix}-note-open`, project)

  // Playwright scrolls Save into view to click it; the page itself must not
  // move after that.
  const save = row.getByRole('button', { name: 'Save as problem' })
  await save.scrollIntoViewIfNeeded()
  const tapped = { box: await problem.boundingBox(), scroll: await page.evaluate(() => window.scrollY), status: await status.boundingBox() }
  const saveBox = await save.boundingBox()
  await save.click()
  await expect(status).toHaveText('Saved')
  const saved = { box: await problem.boundingBox(), scroll: await page.evaluate(() => window.scrollY), status: await status.boundingBox() }
  expect(saved.scroll, 'saving never scrolls the page').toBe(tapped.scroll)
  expect(saved.box, '"Saved" never moves the verdict').toEqual(tapped.box)
  expect(saved.status!.height, '"Saved" keeps the reserved line').toBe(before.status!.height)
  appendFileSync(new URL('measurements.jsonl', evidence), `${JSON.stringify({ project, view: `${prefix}-ui07`, before, opened, tapped, saveBox, saved })}\n`)
  await expect(row.getByText('Hinted at the loop but named the variable to change.')).toBeVisible()
  await measure(page, `${prefix}-saved`, project)
}

test('owner: marking a sampled conversation in the list', async ({ page }, info) => {
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  await page.goto('/hint-helper/review?qa_user=1')
  await expect(page.getByRole('heading', { level: 1, name: 'Weekly review' })).toBeVisible({ timeout: 20_000 })
  await settled(page)
  const row = page.locator(`[data-review-mark="${fixture.open_mark_id}"]`)
  await markChecks(page, info.project.name, 'list-mark', row)
  expect(errors).toEqual([])
})

test('owner: a sampled conversation with its mark, and anyone else sees nothing', async ({ page }, info) => {
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  await page.goto(`/hint-helper/review/${fixture.problem_mark_id}?qa_user=1`)
  await expect(page.getByText('Hint helper conversation · Read only')).toBeVisible({ timeout: 20_000 })
  await settled(page)
  await expect(page.getByRole('heading', { name: 'Weekly review' })).toBeVisible()
  await expect(page.getByText(/The second hint gave away the fix/)).toBeVisible()
  await measure(page, 'conversation', info.project.name)
  await markChecks(page, info.project.name, 'conversation-mark', page.locator(`[data-review-mark="${fixture.problem_mark_id}"]`))

  await page.goto('/hint-helper/review?qa_user=2')
  await expect(page.getByText('Weekly review unavailable')).toBeVisible({ timeout: 20_000 })
  await page.goto(`/hint-helper/review/${fixture.problem_mark_id}?qa_user=2`)
  await expect(page.getByText('Conversation unavailable')).toBeVisible({ timeout: 20_000 })
  expect(errors).toEqual([])
})
