import { test, expect, type Locator, type Page } from '../../web/node_modules/@playwright/test/index.mjs'
import { appendFileSync, existsSync, mkdirSync, readFileSync } from 'node:fs'
import { checkedLifecycle } from './ownership.mjs'

// Still stuck? Ask Leon (p1.23) at 390×844 and 1280×800: the button in the
// hint helper panel (normal, and prominent at the hand-off step), the form it
// opens in place, Sent, the follow-up note, and the instructor's help request
// with a live and an expired linked conversation. Opening the form and
// sending must not scroll the page or move what was tapped (UI-07). Needs
// study-helper-ask-leon-fixtures.rb, rerun before each pass, and a harness
// started with ACTIVE_SCHOOL_SLUGS=csg.
const session = process.env.DEV_LIFECYCLE_SESSION
if (!session) throw new Error('DEV_LIFECYCLE_SESSION is required')
const fixtureFile = new URL('../../.qa-local/study-helper-ask-leon.json', import.meta.url)
if (!existsSync(fixtureFile)) throw new Error('Run study-helper-ask-leon-fixtures.rb first')
const fixture = JSON.parse(readFileSync(fixtureFile, 'utf8')) as { lesson_id: number; cohort_id: number; block_id: number; block_solution: string; help_request_id: number; handoff_thread_id: number }
const harness = JSON.parse(readFileSync(new URL('../../.qa-local/state.json', import.meta.url), 'utf8')) as { api_port: number }
const evidence = new URL('../../.qa-local/study-helper-ask-leon/', import.meta.url)
mkdirSync(evidence, { recursive: true })
const owners = new Map<object, string>()
// The lesson page's code editor loads from a CDN, which these checks block
// (only loopback requests go through), so its load can fail with an Event in
// WebKit. That error is the blocked CDN's, not this page's.
const pageErrors = (page: Page) => {
  const errors: string[] = []
  page.on('pageerror', (error) => { if (!/cdn\.jsdelivr\.net\/npm\/monaco-editor/.test(error.stack ?? '')) errors.push(error.message) })
  return errors
}
const lessonPath = (user: number) => `/lessons/${fixture.lesson_id}?cohort_id=${fixture.cohort_id}&qa_user=${user}`

test.setTimeout(120_000)
test.beforeEach(async ({ page }, info) => {
  const id = `p123-${info.project.name}-${info.title.replace(/[^a-z0-9]+/gi, '-')}`.slice(0, 120)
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

/** Horizontal overflow and the visible controls in `scope` under 44px. */
async function measure(page: Page, view: string, project: string, scope = 'main') {
  await page.evaluate(() => document.fonts.ready)
  const result = await page.evaluate((selector) => {
    const overflow = document.documentElement.scrollWidth - document.documentElement.clientWidth
    const root = document.querySelector(selector)
    const small = [...(root?.querySelectorAll('a[href], button, textarea') ?? [])]
      .filter((element) => {
        const box = element.getBoundingClientRect()
        return box.width > 0 && box.height > 0 && getComputedStyle(element).visibility !== 'hidden' && !element.closest('[data-record-header]')
      })
      .map((element) => {
        const box = element.getBoundingClientRect()
        return { label: (element.getAttribute('aria-label') || element.textContent || '').trim().slice(0, 50), width: Math.round(box.width), height: Math.round(box.height) }
      })
      .filter((control) => control.width < 44 || control.height < 44)
    return { overflow, small }
  }, scope)
  appendFileSync(new URL('measurements.jsonl', evidence), `${JSON.stringify({ project, view, ...result })}\n`)
  await page.screenshot({ path: new URL(`${project}-${view}.png`, evidence).pathname, fullPage: false })
  expect(result.overflow, `${view}: horizontal overflow`).toBe(0)
  expect(result.small, `${view}: tap targets under 44px`).toEqual([])
}

async function bounds(locator: Locator) {
  const box = (await locator.boundingBox())!
  return { top: Math.round(box.y), left: Math.round(box.x), height: Math.round(box.height) }
}

async function openPanel(page: Page, user: number) {
  await page.goto(lessonPath(user))
  const section = page.locator('[data-study-helper-ask-leon]')
  await expect(section).toBeVisible({ timeout: 20_000 })
  await section.scrollIntoViewIfNeeded()
  return section
}

test('a learner partway up the ladder: Ask Leon is there, quiet; the form opens in place and Sent keeps its place', async ({ page }, info) => {
  const errors = pageErrors(page)
  const section = await openPanel(page, 3)
  await expect(section).toHaveAttribute('data-study-helper-ask-leon', 'normal')
  await expect(section).toContainText('Still stuck? QA can help with this exercise.')
  await measure(page, 'learner-normal', info.project.name, '[data-study-helper-ask-leon]')

  const ask = section.getByRole('button', { name: 'Ask QA' })
  const before = { section: await bounds(section), scroll: await page.evaluate(() => window.scrollY) }
  await ask.click()
  const box = section.getByRole('textbox', { name: 'Message to QA' })
  await expect(box).toHaveValue("I'm still stuck on Reflect after the hints.")
  await expect(box).toBeFocused()
  // Focus can bring the box into view on a phone (the keyboard helper); the
  // section itself opens where the button was, never above it.
  const opened = { section: await bounds(section), scroll: await page.evaluate(() => window.scrollY) }
  expect(opened.section.top + opened.scroll, 'the form opens in place of the button').toBe(before.section.top + before.scroll)
  expect((await bounds(box)).top, 'the message box is inside the section').toBeGreaterThanOrEqual(opened.section.top)
  await measure(page, 'learner-form', info.project.name, '[data-study-helper-ask-leon]')

  await box.fill("I'm still stuck on Reflect after the hints. My total stays 0.")
  const send = section.getByRole('button', { name: 'Send' })
  // Clicking scrolls a control into view first; measure from there.
  await send.scrollIntoViewIfNeeded()
  const row = { send: await bounds(send), scroll: await page.evaluate(() => window.scrollY), box: await bounds(box) }
  await send.click()
  const sent = section.locator('[data-study-helper-ask-leon-sent]')
  await expect(sent).toHaveText('Sent. QA has your question.')
  const after = { sent: await bounds(sent), scroll: await page.evaluate(() => window.scrollY), box: await bounds(box) }
  expect(after.scroll, 'sending never scrolls the page').toBe(row.scroll)
  expect(after.box, 'the message stays where it was').toEqual(row.box)
  expect(Math.abs(after.sent.top + after.sent.height / 2 - (row.send.top + row.send.height / 2)), 'Sent sits in the row Send was in').toBeLessThanOrEqual(2)
  await measure(page, 'learner-sent', info.project.name, '[data-study-helper-ask-leon]')

  await section.getByRole('button', { name: 'Close' }).click()
  await section.getByRole('button', { name: 'Ask QA' }).click()
  await expect(section).toContainText('This adds to your open help request, with this conversation linked.')
  await measure(page, 'learner-follow-up-form', info.project.name, '[data-study-helper-ask-leon]')
  expect(errors).toEqual([])
})

test('a learner at the hand-off step: Ask Leon is prominent', async ({ page }, info) => {
  const section = await openPanel(page, 4)
  await expect(section).toHaveAttribute('data-study-helper-ask-leon', 'prominent')
  await expect(page.getByText('Still stuck? Ask your instructor.')).toBeVisible()
  await measure(page, 'learner-prominent', info.project.name, '[data-study-helper-ask-leon]')
  await section.getByRole('button', { name: 'Ask QA' }).click()
  await expect(section).toContainText('This adds to your open help request, with this conversation linked.')
  await measure(page, 'learner-prominent-form', info.project.name, '[data-study-helper-ask-leon]')
})

// The admin (persona 1) edits the exercise's solution, so its block check no
// longer matches and the helper closes for it, or puts the solution back.
async function editSolution(page: Page, solution: string) {
  const response = await page.request.patch(`http://127.0.0.1:${harness.api_port}/api/v1/content_blocks/${fixture.block_id}`, {
    headers: { Authorization: 'Bearer test_token_1', 'X-School-Slug': 'csg' }, data: { solution },
  })
  expect(response.status(), await response.text()).toBe(200)
}

test('when the helper closes mid-session, the closed card keeps Ask Leon, prominent', async ({ page }, info) => {
  const errors = pageErrors(page)
  await openPanel(page, 4)
  try {
    await editSolution(page, `${fixture.block_solution}\n# Edited while the learner works.`)
    const hint = page.getByRole('textbox', { name: 'Ask for a hint' })
    await hint.fill('Why is my total 0?')
    await page.locator('[data-study-helper-form]').filter({ has: hint }).getByRole('button', { name: 'Send' }).click()
    const card = page.locator('[data-study-helper-panel="unavailable"]').filter({ has: page.locator('[data-study-helper-ask-leon]') })
    await expect(card).toContainText("The hint helper isn't available for this exercise.", { timeout: 20_000 })
    const section = card.locator('[data-study-helper-ask-leon]')
    await expect(section).toHaveAttribute('data-study-helper-ask-leon', 'prominent')
    await expect(section.getByRole('button', { name: 'Ask QA' })).toBeVisible()
    await section.scrollIntoViewIfNeeded()
    await measure(page, 'learner-helper-closed', info.project.name, '[data-study-helper-panel="unavailable"]:has([data-study-helper-ask-leon])')
    await section.getByRole('button', { name: 'Ask QA' }).click()
    await expect(section.getByRole('textbox', { name: 'Message to QA' })).toHaveValue("I'm still stuck on Reflect after the hints.")
    await measure(page, 'learner-helper-closed-form', info.project.name, '[data-study-helper-panel="unavailable"]:has([data-study-helper-ask-leon])')
  } finally {
    await editSolution(page, fixture.block_solution)
  }
  expect(errors).toEqual([])
})

/** The gap between the record header's bottom and the first element below it (UI-08). */
async function headerGap(page: Page) {
  return page.evaluate(() => {
    const header = document.querySelector('[data-record-header]')!
    let next = header.nextElementSibling
    while (next && next.getBoundingClientRect().height === 0) next = next.nextElementSibling
    return Math.round(next!.getBoundingClientRect().top - header.getBoundingClientRect().bottom)
  })
}

test('the instructor opens the linked conversation from the request, and an expired one says so', async ({ page }, info) => {
  const errors = pageErrors(page)
  await page.goto(`/admin/help-requests/${fixture.help_request_id}?qa_user=2`)
  const links = page.getByRole('region', { name: 'Hint helper conversations' })
  await expect(links).toBeVisible({ timeout: 20_000 })
  await expect(links.getByText('Conversation expired')).toBeVisible()
  await expect(links.getByRole('link', { name: 'Open conversation' })).toHaveCount(1)
  await links.scrollIntoViewIfNeeded()
  await measure(page, 'staff-request', info.project.name, '[aria-labelledby="help-hint-conversations"]')

  await links.getByRole('link', { name: 'Open conversation' }).click()
  await expect(page.getByText('Still stuck? Ask your instructor.')).toBeVisible({ timeout: 20_000 })
  await expect(page.locator('[data-back-link]')).toContainText('Help request')
  const linkGap = await headerGap(page)
  await measure(page, 'staff-linked-conversation', info.project.name)

  await page.goto(`/admin/hint-helper/conversations/${fixture.handoff_thread_id}?qa_user=2`)
  await expect(page.getByText('Still stuck? Ask your instructor.')).toBeVisible({ timeout: 20_000 })
  const peerGap = await headerGap(page)
  appendFileSync(new URL('measurements.jsonl', evidence), `${JSON.stringify({ project: info.project.name, view: 'header-gap', linkGap, peerGap })}\n`)
  expect(linkGap, 'UI-08: a gap under the header').toBeGreaterThan(0)
  expect(linkGap, 'UI-08: the same gap as the conversation opened from the list').toBe(peerGap)
  expect(errors).toEqual([])
})
