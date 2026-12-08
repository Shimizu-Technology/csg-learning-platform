import { test, expect, type Page } from '../../web/node_modules/@playwright/test/index.mjs'
import { appendFileSync, existsSync, mkdirSync, readFileSync } from 'node:fs'
import { checkedLifecycle } from './ownership.mjs'

// Hint helper conversations (p1.21) at 390×844 and 1280×800: the list, the
// list under each flag filter, a conversation with a blocked reply collapsed
// and expanded, the code card and Copy transcript, for staff and for the
// platform owner's alert route. Each view records its horizontal overflow and
// its smallest tap target; expanding and copying must not move the control
// tapped or scroll the page (UI-07). Needs study-helper-conversations-fixtures.rb
// and a harness started with ACTIVE_SCHOOL_SLUGS=csg PLATFORM_OWNER_USER_ID=1.
const session = process.env.DEV_LIFECYCLE_SESSION
if (!session) throw new Error('DEV_LIFECYCLE_SESSION is required')
const fixtureFile = new URL('../../.qa-local/study-helper-conversations.json', import.meta.url)
if (!existsSync(fixtureFile)) throw new Error('Run study-helper-conversations-fixtures.rb first')
const fixture = JSON.parse(readFileSync(fixtureFile, 'utf8')) as { conversation_id: number; worrying_flag_id: number; cohort_id: number }
const evidence = new URL('../../.qa-local/study-helper-conversations/', import.meta.url)
mkdirSync(evidence, { recursive: true })
const owners = new Map<object, string>()
const FILTERS = ['Flagged', 'Blocked reply', 'Reached the hand-off step', 'Repeated requests for the answer', 'Many new threads', 'Worrying message', 'Ask Leon']

test.setTimeout(180_000)
test.beforeEach(async ({ page }, info) => {
  const id = `p121-${info.project.name}-${info.title.replace(/[^a-z0-9]+/gi, '-')}`.slice(0, 120)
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
 * Horizontal overflow of the page, and every visible control in main under
 * 44px on either side. On a phone that is every control. At 1280 the shared
 * record header and the strip's scroll arrows keep the app's desktop pointer
 * size (lg:min-h-9; AGENTS.md sets 44px for mobile), so they are recorded as
 * shared and not failed (Copy transcript sits there beside Copy link, the
 * same size); this ticket's own controls must still be 44px.
 */
async function measure(page: Page, view: string, project: string) {
  await page.evaluate(() => document.fonts.ready)
  const desktop = page.viewportSize()!.width >= 1024
  const result = await page.evaluate((desktop) => {
    const overflow = document.documentElement.scrollWidth - document.documentElement.clientWidth
    const controls = [...document.querySelectorAll('main a[href], main button, main [role="button"], main textarea, main input, main select')]
      .filter((element) => {
        const box = element.getBoundingClientRect()
        const style = getComputedStyle(element)
        return box.width > 0 && box.height > 0 && style.visibility !== 'hidden'
      })
      .map((element) => {
        const box = element.getBoundingClientRect()
        const label = (element.getAttribute('aria-label') || element.textContent || '').trim().slice(0, 50)
        const shared = desktop && (Boolean(element.closest('[data-record-header]')) || label.startsWith('Scroll ') ||
          Boolean(element.closest('nav[aria-label="Cohort sections"]')))
        return { label, width: Math.round(box.width), height: Math.round(box.height), shared }
      })
    const under = controls.filter((control) => control.width < 44 || control.height < 44)
    const small = under.filter((control) => !control.shared)
    const sharedSmall = under.filter((control) => control.shared)
    const own = controls.filter((control) => !control.shared)
    const smallest = own.reduce((min, control) => Math.min(min, control.width, control.height), Infinity)
    return { overflow, controls: controls.length, smallest, small, sharedSmall }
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

for (const user of [1, 2]) {
  test(`staff ${user}: the list and each flag filter`, async ({ page }, info) => {
    const errors: string[] = []
    page.on('pageerror', (error) => errors.push(error.message))
    await page.goto(`/admin/cohorts/${fixture.cohort_id}?tab=hint-helper&qa_user=${user}`)
    await expect(page.getByRole('heading', { name: 'Hint helper conversations' })).toBeVisible({ timeout: 20_000 })
    await settled(page)
    const rows = page.getByRole('list', { name: 'Conversations' }).getByRole('listitem')
    await expect(rows).toHaveCount(25)
    await measure(page, `staff${user}-list`, info.project.name)

    const strip = page.getByRole('group', { name: 'Filter conversations' }).or(page.getByLabel('Filter conversations'))
    for (const label of FILTERS) {
      const chip = page.getByRole('button', { name: new RegExp(`^${label}`) })
      const before = await page.evaluate(() => window.scrollY)
      await chip.click()
      await expect(chip).toHaveAttribute('aria-pressed', 'true')
      await settled(page)
      expect(await page.evaluate(() => window.scrollY), `${label}: the page doesn't scroll on switch`).toBe(before)
      expect(await rows.count(), `${label}: shows its conversations`).toBeGreaterThan(0)
      await measure(page, `staff${user}-filter-${label.toLowerCase().replace(/[^a-z]+/g, '-')}`, info.project.name)
    }
    await expect(strip.first()).toBeVisible()
    await page.getByRole('button', { name: /^All/ }).click()
    await settled(page)
    await page.getByRole('button', { name: /^Next/ }).click()
    await settled(page)
    await expect(page.getByText(/^Page 2 of 2$/)).toBeVisible()
    await measure(page, `staff${user}-page-2`, info.project.name)
    expect(errors).toEqual([])
  })
}

async function conversationChecks(page: Page, project: string, prefix: string) {
  await settled(page)
  await expect(page.getByRole('heading', { level: 1, name: 'Ana' }).or(page.getByRole('heading', { level: 1 }))).toBeVisible()
  await expect(page.getByText('Blocked: never shown to the student').first()).toBeVisible()
  await expect(page.getByText('trays.each { |tray| total += tray }')).toHaveCount(0)
  await expect(page.getByText(/Code from the editor, as sent/)).toBeVisible()
  await measure(page, `${prefix}-collapsed`, project)

  const toggle = page.getByRole('button', { name: 'Show blocked reply' }).first()
  await toggle.scrollIntoViewIfNeeded()
  const before = { box: await toggle.boundingBox(), scroll: await page.evaluate(() => window.scrollY) }
  await toggle.click()
  const open = page.getByRole('button', { name: 'Hide blocked reply' }).first()
  await expect(open).toHaveAttribute('aria-expanded', 'true')
  const after = { box: await open.boundingBox(), scroll: await page.evaluate(() => window.scrollY) }
  expect(after.scroll, 'opening never scrolls the page').toBe(before.scroll)
  expect(after.box!.y, 'the toggle stays where it was tapped').toBe(before.box!.y)
  const body = page.getByText(/Change the loop to/)
  await expect(body).toBeVisible()
  expect((await body.boundingBox())!.y, 'the reply opens below its toggle').toBeGreaterThan(after.box!.y)
  await measure(page, `${prefix}-expanded`, project)
  await open.click()
  await expect(page.getByText(/Change the loop to/)).toHaveCount(0)
  expect(await page.evaluate(() => window.scrollY), 'closing never scrolls the page').toBe(before.scroll)

  const card = page.getByText(/Code from the editor, as sent/).locator('xpath=..')
  await card.scrollIntoViewIfNeeded()
  await measure(page, `${prefix}-code-card`, project)

  await page.evaluate(() => window.scrollTo(0, 0))
  const copy = page.getByRole('button', { name: 'Copy transcript' })
  const copyBefore = { box: await copy.boundingBox(), scroll: await page.evaluate(() => window.scrollY) }
  const transcript = page.waitForResponse((response) => /\/transcript$/.test(new URL(response.url()).pathname))
  await copy.click()
  const served = (await (await transcript).json()).transcript as string
  const status = page.getByRole('status').filter({ hasText: /Transcript copied|Copy the transcript below/ })
  await expect(status).toBeVisible()
  const copyAfter = { box: await copy.boundingBox(), scroll: await page.evaluate(() => window.scrollY) }
  expect(copyAfter.box, '"Copied" never moves the button').toEqual(copyBefore.box)
  expect(copyAfter.scroll).toBe(copyBefore.scroll)
  expect(served).not.toContain('Change the loop to')
  expect(served).not.toContain('Try adding a print inside the loop.')
  expect(served).not.toContain('{"reply": "Check the')
  expect(served).not.toContain('Still stuck on the total.')
  expect(served).toContain('My function prints 0 instead of 12.')
  const copied = (await status.textContent())?.startsWith('Transcript copied')
  if (copied && project.startsWith('chromium')) {
    expect(await page.evaluate(() => navigator.clipboard.readText()), 'the clipboard holds exactly the transcript').toBe(served)
  } else if (!copied) {
    await expect(page.getByRole('textbox', { name: 'Transcript' })).toHaveValue(served)
  }
  appendFileSync(new URL('measurements.jsonl', evidence), `${JSON.stringify({ project, view: `${prefix}-copy`, outcome: copied ? 'copied' : 'manual', characters: served.length })}\n`)
  await measure(page, `${prefix}-copied`, project)
}

test('staff: a conversation with a blocked reply, the code card and Copy transcript', async ({ page, context }, info) => {
  if (info.project.name.startsWith('chromium')) await context.grantPermissions(['clipboard-read', 'clipboard-write'])
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  await page.goto(`/admin/hint-helper/conversations/${fixture.conversation_id}?qa_user=2`)
  await conversationChecks(page, info.project.name, 'staff2-conversation')
  expect(errors).toEqual([])
})

test('owner: the alerted conversation through the alert route, read only', async ({ page, context }, info) => {
  if (info.project.name.startsWith('chromium')) await context.grantPermissions(['clipboard-read', 'clipboard-write'])
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  await page.goto(`/hint-helper/alerts/${fixture.worrying_flag_id}?qa_user=1`)
  await expect(page.getByText('Hint helper conversation · Read only')).toBeVisible({ timeout: 20_000 })
  await expect(page.getByText('Not delivered: email rejected', { exact: false })).toBeVisible()
  await conversationChecks(page, info.project.name, 'owner-alert')

  await page.goto(`/hint-helper/alerts/${fixture.worrying_flag_id}?qa_user=2`)
  await expect(page.getByText('Conversation unavailable')).toBeVisible({ timeout: 20_000 })
  expect(errors).toEqual([])
})
