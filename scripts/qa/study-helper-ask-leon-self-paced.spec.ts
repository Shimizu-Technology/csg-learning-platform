import { test, expect, type Page } from '../../web/node_modules/@playwright/test/index.mjs'
import { appendFileSync, existsSync, mkdirSync, readFileSync } from 'node:fs'
import { checkedLifecycle } from './ownership.mjs'

// Still stuck? Ask Leon for self-paced courses & support-ended wording (p1.24)
// at 390×844 and 1280×800 in Chromium and WebKit.
const session = process.env.DEV_LIFECYCLE_SESSION
if (!session) throw new Error('DEV_LIFECYCLE_SESSION is required')
const fixtureFile = new URL('../../.qa-local/study-helper-ask-leon-self-paced.json', import.meta.url)
if (!existsSync(fixtureFile)) throw new Error('Run study-helper-ask-leon-self-paced-fixtures.rb first')
const fixture = JSON.parse(readFileSync(fixtureFile, 'utf8')) as {
  lesson_id: number
  cohort_id: number
  block_id: number
  active_thread_id: number
  ended_thread_id: number
}
const evidenceDir = process.env.QA_EVIDENCE_DIR
  ? new URL(`${process.env.QA_EVIDENCE_DIR.replace(/\/+$/, '')}/`, 'file:///')
  : new URL('../../.qa-local/study-helper-ask-leon-self-paced/', import.meta.url)
mkdirSync(evidenceDir, { recursive: true })
const owners = new Map<object, string>()
const pageErrors = (page: Page) => {
  const errors: string[] = []
  page.on('pageerror', (error) => { if (!/cdn\.jsdelivr\.net\/npm\/monaco-editor/.test(error.stack ?? '')) errors.push(error.message) })
  return errors
}
const lessonPath = (user: number) => `/lessons/${fixture.lesson_id}?cohort_id=${fixture.cohort_id}&qa_user=${user}`

test.setTimeout(120_000)
test.beforeEach(async ({ page }, info) => {
  const id = `p124-${info.project.name}-${info.title.replace(/[^a-z0-9]+/gi, '-')}`.slice(0, 120)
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
  appendFileSync(new URL('measurements.jsonl', evidenceDir), `${JSON.stringify({ project, view, ...result })}\n`)
  await page.screenshot({ path: new URL(`${project}-${view}.png`, evidenceDir).pathname, fullPage: false })
  expect(result.overflow, `${view}: horizontal overflow`).toBe(0)
  if (project.endsWith('-390')) {
    expect(result.small, `${view}: tap targets under 44px`).toEqual([])
  }
}

test('self-paced Ask Leon opens prefilled DM with conversation attached, sends, and opens card on both sides', async ({ page }, info) => {
  const errors = pageErrors(page)

  // 1. Self-paced learner (persona 6) sees prominent Ask QA on the exercise.
  await page.goto(lessonPath(6))
  const section = page.locator('[data-study-helper-ask-leon="prominent"][data-study-helper-ask-route="course_question"]')
  await expect(section).toBeVisible({ timeout: 20_000 })
  await section.scrollIntoViewIfNeeded()
  await measure(page, 'self-paced-ask-panel', info.project.name, '[data-study-helper-ask-leon]')

  // 2. Clicking Ask QA opens the DM composer prefilled with the exercise link, text, and attached hint conversation.
  await section.getByRole('button', { name: 'Ask QA' }).click()
  await page.waitForURL(/\/messages\/dm\/\d+/, { timeout: 20_000 })
  const attachedChip = page.locator('[data-composer-source="study_helper_thread"]')
  await expect(attachedChip).toBeVisible({ timeout: 20_000 })
  await expect(attachedChip).toContainText('Attached hint conversation: Reflect')
  await measure(page, 'self-paced-dm-draft', info.project.name, '[data-composer-source]')

  // 3. Learner sends the DM, waits for server 2xx with learner_path, and sees their own conversation card link.
  const sendButton = page.getByRole('button', { name: 'Send message' })
  await expect(sendButton).toBeEnabled({ timeout: 10_000 })
  const [sendResponse] = await Promise.all([
    page.waitForResponse((response) =>
      /\/api\/v1\/direct_conversations\/\d+\/messages$/.test(new URL(response.url()).pathname)
      && response.request().method() === 'POST',
    ),
    sendButton.click(),
  ])
  expect(sendResponse.status(), 'DM send should be accepted by the server').toBe(201)
  const sent = await sendResponse.json() as {
    message: { id: number; source: { type: string; id: number | null; learner_path: string | null } | null }
  }
  const sentMessageId = sent.message.id
  const expectedLearnerPath = `/lessons/${fixture.lesson_id}?cohort_id=${fixture.cohort_id}&thread=${fixture.active_thread_id}#block-${fixture.block_id}`
  expect(sent.message.source?.type).toBe('study_helper_thread')
  expect(sent.message.source?.id).toBe(fixture.active_thread_id)
  expect(sent.message.source?.learner_path).toBe(expectedLearnerPath)

  const learnerCard = page.locator(`div:has(> #message-${sentMessageId}) > [data-message-source]`)
  const learnerCardLink = learnerCard.locator('a')
  await expect(learnerCard).toBeVisible({ timeout: 20_000 })
  await expect(learnerCard).toContainText('About Reflect · your hint conversation')
  await expect(learnerCardLink).toHaveAttribute('href', expectedLearnerPath)
  await measure(page, 'self-paced-dm-learner-card', info.project.name, `div:has(> #message-${sentMessageId}) > [data-message-source]`)

  // Extract DM id so the instructor (persona 2) opens the same DM and clicks the exact card for sentMessageId.
  const dmMatch = page.url().match(/\/messages\/dm\/(\d+)/)
  expect(dmMatch).not.toBeNull()
  const dmId = dmMatch![1]

  await page.goto(`/messages/dm/${dmId}?cohort_id=${fixture.cohort_id}&qa_user=2`)
  const staffCardLink = page.locator(`[data-message-source] a[href*="/admin/hint-helper/dm-cards/${sentMessageId}"]`)
  await expect(staffCardLink).toBeVisible({ timeout: 20_000 })
  await expect(staffCardLink).toContainText('About Reflect · Hint helper conversation')
  await measure(page, 'self-paced-dm-staff-card', info.project.name, '[data-message-source]')

  await staffCardLink.click()
  await page.waitForURL(new RegExp(`/admin/hint-helper/dm-cards/${sentMessageId}\\b`), { timeout: 20_000 })
  await expect(page.getByText('Still stuck? Ask your instructor.')).toBeVisible({ timeout: 20_000 })
  await expect(page.locator('[data-back-link]')).toContainText('Back to conversation')
  await measure(page, 'self-paced-staff-conversation', info.project.name)

  expect(errors).toEqual([])
})

test('support-ended learner sees ended wording with access date, no Ask button, and helper stays on', async ({ page }, info) => {
  const errors = pageErrors(page)

  await page.goto(lessonPath(7))
  const status = page.locator('[data-study-helper-support-status="ended"]')
  await expect(status).toBeVisible({ timeout: 20_000 })
  await expect(status).toContainText('Instructor support for this course ended on')
  await expect(status).toContainText('You can keep using the hint helper until your access ends on')
  await expect(status).toContainText('The If you get stuck section below has other ways to get unstuck.')
  await expect(page.locator('[data-study-helper-ask-leon]')).toHaveCount(0)
  await expect(page.getByRole('textbox', { name: 'Ask for a hint' })).toBeEnabled()
  await status.scrollIntoViewIfNeeded()
  await measure(page, 'support-ended-panel', info.project.name, '[data-study-helper-support-status]')

  expect(errors).toEqual([])
})
