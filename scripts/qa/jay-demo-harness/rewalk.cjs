// Dec 3 re-walk of scene-script-v2 on main d984d1f4 (merged into demo/jay-harness-20261202).
// Usage: node rewalk.cjs <phase>   phases: run1 (fresh default up.sh --offline), run2 (fresh up.sh --offline --queue-only --observer-accepted)
// Each scene records the exact on-screen text it relies on, a pass/fail per check, and screenshots.
const fs = require('node:fs')
const path = require('node:path')
const repo = path.resolve(__dirname, '../../wt-jay-harness')
const { chromium, expect } = require(path.join(repo, 'web/node_modules/@playwright/test'))
const local = path.join(repo, '.qa-local/jay')
const fixture = JSON.parse(fs.readFileSync(path.join(local, 'fixture.json')))
const runState = JSON.parse(fs.readFileSync(path.join(local, 'run.json')))
const baseURL = 'http://127.0.0.1:5177'
const out = path.join(__dirname, 'evidence/rewalk-20261203')
fs.mkdirSync(out, { recursive: true })
const phase = process.argv[2] || 'run1'
const only = new Set(process.argv.slice(3))
const lesson = `/lessons/${fixture.lesson}`
const cohort = `/admin/cohorts/${fixture.cohort}`
const timeout = 10000
const report = { phase, mode: runState.mode, observer_accepted: !!runState.observer_accepted, started: new Date().toISOString(), scenes: {} }
let current

const main = (page) => page.getByRole('main').first()
const button = (page, name) => page.getByRole('button', { name }).first()
const norm = (s) => (s || '').replace(/\s+/g, ' ').trim()

async function scene(id, persona, opts, work) {
  if (only.size && !only.has(id)) return
  current = report.scenes[id] = { persona, viewport: opts.phone ? '390x844' : '1280x800', checks: [], labels: {}, shots: [] }
  try {
    await session(persona, opts, work)
    current.status = current.checks.every(c => c.ok) ? 'pass' : 'mismatch'
  } catch (error) {
    current.status = 'fail'
    current.error = error.message.split('\n').slice(0, 8).join('\n')
  }
  console.log(id.padEnd(5), current.status, current.checks.filter(c => !c.ok).map(c => c.name).join(', '), current.error || '')
}

async function check(name, fn) {
  try { await fn(); current.checks.push({ name, ok: true }) } catch (e) { current.checks.push({ name, ok: false, why: e.message.split('\n')[0] }) }
}
async function label(name, locator) {
  try { current.labels[name] = norm(await locator.first().innerText({ timeout })) } catch (e) { current.labels[name] = `(not found: ${e.message.split('\n')[0]})` }
  return current.labels[name]
}
async function shot(page, name, opts = {}) {
  await page.waitForTimeout(350)
  const file = path.join(out, `${name}.png`)
  await page.screenshot({ path: file, animations: 'disabled', ...opts })
  current.shots.push(path.relative(path.resolve(__dirname, '..'), file))
}

let browser
async function session(persona, { phone = false } = {}, work) {
  const context = await browser.newContext({
    baseURL, timezoneId: persona === 'wren' ? 'America/Los_Angeles' : 'America/Chicago', acceptDownloads: true,
    serviceWorkers: 'block', reducedMotion: 'reduce',
    ...(phone ? { viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true, deviceScaleFactor: 2 } : { viewport: { width: 1280, height: 800 } }),
  })
  await context.route('**/*', route => new URL(route.request().url()).origin === baseURL ? route.continue() : route.abort())
  const page = await context.newPage()
  page.setDefaultTimeout(timeout)
  const subject = ({ admin1: 'admin', instructor1: 'instructor', observer1: 'observer' })[persona] || persona
  const part = obj => Buffer.from(JSON.stringify(obj)).toString('base64url')
  await context.addCookies([{ name: '__session', value: `${part({ alg: 'none' })}.${part({ sub: 'qa_demo_' + subject, exp: Date.now() / 1000 + 86400 })}.qa`, url: baseURL }])
  try {
    // D-01 warm-up, off camera: first load until the Actualize brand is in the title.
    await page.goto(`/dashboard?qa_user=${fixture.personas[persona].id}`)
    await expect(page).toHaveTitle(/Actualize/, { timeout })
    await page.waitForLoadState('networkidle')
    await work(page, context)
  } finally {
    await context.close()
  }
}

async function run1() {
  // ---------- Act 1: Wren, 1280, Pacific ----------
  await scene('1.1', 'wren', {}, async page => {
    await check('greeting', () => expect(main(page)).toContainText(/Good (morning|afternoon|evening), Wren/, { timeout }))
    await label('greeting', page.getByText(/Good (morning|afternoon|evening), Wren/))
    await label('document title', page.locator('title'))
    current.labels['document title'] = await page.title()
    await label('app header', page.locator('header').first())
    current.labels['header logo src'] = await page.locator('header img').first().getAttribute('src').catch(() => null)
    current.labels['--school-accent'] = await page.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--school-accent').trim())
    await check('accent #0b98d8', async () => { if (current.labels['--school-accent'] !== '#0b98d8') throw new Error(current.labels['--school-accent']) })
    await check('Next up', () => expect(main(page).getByText('Next up', { exact: true }).first()).toBeVisible())
    await check('lesson title', () => expect(main(page).getByText('Lesson 2: Sort a seedling list').first()).toBeVisible())
    await check('Fix your redo', () => expect(page.getByRole('link', { name: 'Fix your redo' })).toBeVisible())
    await check('Needs you', () => expect(main(page).getByText('Needs you', { exact: true }).first()).toBeVisible())
    await check('feedback quote', () => expect(main(page).getByText(/isn't sorted yet/).first()).toBeVisible())
    await label('hero', page.getByRole('link', { name: 'Fix your redo' }).locator('xpath=ancestor::section[1]'))
    await label('needs you', main(page).getByText('Needs you', { exact: true }).locator('xpath=ancestor::section[1]'))
    current.labels['main text'] = norm(await main(page).innerText()).slice(0, 1500)
    await shot(page, '1.1-today-wren-1280')
  })
  await scene('1.2', 'wren', {}, async page => {
    const due = main(page).getByText(/your time\s*·.*class time \(CT\)/).first()
    await check('two-time due line', () => expect(due).toBeVisible())
    await label('due line', due)
    await due.scrollIntoViewIfNeeded()
    await shot(page, '1.2-due-two-times')
    await shot(page, '1.2-due-two-times-zoom', { clip: await due.boundingBox().then(b => ({ x: Math.max(0, b.x - 40), y: Math.max(0, b.y - 30), width: Math.min(1200, b.width + 80), height: b.height + 60 })) })
  })

  // ---------- Act 5 (web 390 fallback) on fresh Wren (snapshot A) ----------
  await scene('5.1', 'wren', { phone: true }, async page => {
    await check('greeting', () => expect(main(page)).toContainText(/Good (morning|afternoon|evening), Wren/, { timeout }))
    await label('greeting', page.getByText(/Good (morning|afternoon|evening), Wren/))
    await check('Redo requested badge', () => expect(main(page).getByText('Redo requested').first()).toBeVisible())
    await label('header 390', page.locator('header').first())
    current.labels['main text 390'] = norm(await main(page).innerText()).slice(0, 900)
    await shot(page, '5.1-phone-today')
    await page.getByRole('link', { name: 'Fix your redo' }).tap()
    await page.waitForURL('**/lessons/**')
    await page.waitForLoadState('networkidle')
    await page.waitForTimeout(800)
    const list = page.getByText('Watch the parts that matter').first()
    await check('Watch the parts that matter', () => expect(list).toBeVisible())
    const recordingPart = page.locator(`#video-part-${fixture.recording}`)
    const fold = recordingPart.locator('details')
    if (await fold.count() && (await fold.getAttribute('open')) === null) await recordingPart.locator('summary').first().tap()
    await page.getByText('Watch the parts that matter').first().scrollIntoViewIfNeeded()
    await page.evaluate(() => window.scrollBy(0, 120))
    const finished = page.getByRole('button', { name: /section finished/i })
    await check('two Section finished rows', () => expect(finished).toHaveCount(2, { timeout }))
    await label('sections block 390', list.locator('xpath=ancestor::*[self::section or self::div][2]'))
    await check('no horizontal scroll', async () => { if (!(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1))) throw new Error('overflow') })
    await shot(page, '5.1-phone-sections-finished')
  })
  await scene('5.2', 'wren', { phone: true }, async page => {
    // Navigate as a phone user would: the bottom bar or More menu.
    await button(page, 'More navigation').tap()
    const dialog = page.getByRole('dialog', { name: 'Site navigation' })
    await dialog.getByRole('link', { name: /Updates/ }).first().tap()
    current.labels['updates entry'] = 'More -> Updates'
    await page.waitForURL('**/announcements**')
    await check('Updates heading', () => expect(page.getByRole('heading', { name: 'Updates', exact: true })).toBeVisible())
    await check('Notifications segment', () => expect(main(page).getByText(/^Notifications/).first()).toBeVisible())
    current.labels['updates page text'] = norm(await main(page).innerText()).slice(0, 400)
    current.labels['nav 390'] = norm(await page.locator('nav').last().innerText().catch(() => ''))
    await shot(page, '5.2-phone-updates-list')
    await page.getByText('Week 5 check-in', { exact: true }).first().tap()
    await check('update opens', () => expect(main(page)).toContainText('Bring your seedling list questions'))
    await check('Actualize in header', () => expect(page.locator('header').first()).toContainText('Actualize'))
    await shot(page, '5.2-phone-update-open')
  })
  await scene('5.3-path', 'wren', { phone: true }, async page => {
    await button(page, 'More navigation').tap()
    const dialog = page.getByRole('dialog', { name: 'Site navigation' })
    await check('More drawer', () => expect(dialog).toBeVisible())
    current.labels['More drawer'] = norm(await dialog.innerText())
    await shot(page, '5.3-phone-more-drawer')
    await dialog.locator('button[aria-haspopup="menu"]').tap()
    current.labels['account menu'] = norm(await page.getByRole('menu').innerText())
    await shot(page, '5.3-phone-account-menu')
    await page.getByRole('menuitem', { name: 'Profile and settings' }).tap()
    await page.waitForURL('**/profile')
    const archive = page.locator('#download-my-work')
    await archive.scrollIntoViewIfNeeded()
    await label('archive card (before)', archive)
    await shot(page, '5.3-phone-archive-card')
  })

  // ---------- Act 2: Wren, 1280 ----------
  await scene('2.1', 'wren', {}, async page => {
    await page.getByRole('link', { name: 'Fix your redo' }).click()
    await page.waitForURL('**/lessons/**')
    const parts = page.getByRole('navigation', { name: 'Lesson video parts' })
    await check('parts list', () => expect(parts).toBeVisible())
    await label('parts list', parts)
    await check('Watched check on part 1', () => expect(page.locator(`#video-part-${fixture.steps_videos[0]}`).getByRole('img', { name: 'Watched' })).toBeVisible())
    await shot(page, '2.1-lesson-parts-list')
    await check('Step 2 heading', () => expect(page.getByRole('heading', { name: 'Step 2: Sort and print' })).toBeVisible())
    await page.getByRole('heading', { name: 'Step 2: Sort and print' }).scrollIntoViewIfNeeded()
    const partB = page.locator(`#video-part-${fixture.recording}`)
    current.labels['video B open'] = String((await partB.locator('details').getAttribute('open')) !== null)
    await shot(page, '2.1-step2-video-b')
  })
  await scene('2.2', 'wren', {}, async page => { await section22(page) })
  await scene('2.3', 'wren', {}, async page => {
    await page.goto(`${lesson}#block-${fixture.exercise}`)
    const ex = page.locator(`#block-${fixture.exercise}`)
    await ex.scrollIntoViewIfNeeded()
    await check('Redo requested', () => expect(ex).toContainText('Redo requested'))
    await check('panel title', () => expect(ex).toContainText('Read the feedback, then resubmit below'))
    await label('exercise title', ex.getByRole('heading').first())
    await label('redo panel', ex.getByText(/Read the feedback, then resubmit below/).locator('xpath=ancestor::*[2]'))
    const input = page.getByLabel('Repository URL')
    await check('field empty', () => expect(input).toHaveValue(''))
    current.labels['field placeholder'] = await input.getAttribute('placeholder')
    await shot(page, '2.3-redo-feedback')
    await input.fill('https://git.example.com/wren/seedling-list')
    await button(page, 'Resubmit links').click()
    await check('attempt 2 shown (no reload)', () => expect(ex).toContainText(/Attempt 2/i))
    await label('after resubmit', ex)
    await shot(page, '2.3-after-resubmit')
    await page.reload()
    await check('View attempt 2 after reload', () => expect(page.locator('summary').getByText('View attempt 2', { exact: true }).first()).toBeVisible())
  })
  await scene('2.4', 'wren', {}, async page => {
    await page.goto(lesson)
    const optional = page.locator('summary').filter({ hasText: 'Optional: Sort by two fields' })
    await check('optional extra folded', () => expect(optional.locator('..')).not.toHaveAttribute('open', ''))
    await label('optional summary', optional)
    await optional.scrollIntoViewIfNeeded()
    await shot(page, '2.4-optional-extra')
  })

  // ---------- Act 3: Wren, 1280 ----------
  await scene('3.1', 'wren', {}, async page => {
    const nav = page.getByRole('link', { name: 'My meetings' }).first()
    await check('My meetings in nav', () => expect(nav).toBeVisible())
    await nav.click()
    await page.waitForURL('**/meetings**')
    await label('header', main(page).getByText(/Choose one meeting for each course week/).first())
    await label('week card', main(page).getByText(/times? available/).first().locator('xpath=ancestor::*[3]'))
    const slot = main(page).getByRole('button', { name: /Book/ }).first()
    await label('first slot', slot)
    current.labels['slot aria'] = await slot.getAttribute('aria-label')
    await shot(page, '3.1-meetings-open')
    await slot.click()
    const dialog = page.getByRole('dialog')
    await label('dialog', dialog)
    await shot(page, '3.1-book-dialog')
    await button(page, /^Book meeting$/).click()
    await check('toast', () => expect(page.getByText('Your meeting is booked.').first()).toBeVisible())
    await shot(page, '3.1-booked-toast')
  })
  await scene('3.2', 'wren', {}, async page => {
    await page.goto('/meetings')
    await check('Booked badge', () => expect(main(page).getByText('Booked', { exact: true }).first()).toBeVisible())
    const join = page.getByRole('link', { name: /Join meeting/ }).first()
    await check('Join meeting', () => expect(join).toBeVisible())
    current.labels['join href'] = await join.getAttribute('href')
    await check('Add to calendar', () => expect(button(page, 'Add to calendar')).toBeVisible())
    await label('booked card', join.locator('xpath=ancestor::*[4]'))
    await shot(page, '3.2-booked-card')
  })

  // ---------- Act 4: staff, 1280, Central ----------
  await scene('4.1', 'admin1', {}, async page => {
    const exchanges = []
    page.on('response', async response => {
      const req = response.request(); const p = new URL(response.url()).pathname
      if (req.method() === 'POST' && /\/api\/v1\/(users|cohorts\/\d+\/enrollments(\/bulk)?|enrollments)$/.test(p)) {
        exchanges.push({ path: p, status: response.status(), body: await response.json().catch(() => null) })
      }
    })
    await page.goto(cohort + '?tab=students')
    await label('tabs', page.getByRole('tablist').first())
    await button(page, /^Add student$/).click()
    const form = page.locator('form').filter({ has: page.getByLabel(/Email address/) })
    await label('form', form)
    await check('Send invite email checked', () => expect(form.getByLabel('Send invite email')).toBeChecked())
    await form.getByLabel(/Email address/).fill('invitee@example.com')
    await shot(page, '4.1-add-student-form')
    await form.getByRole('button', { name: /^Add student$/ }).click()
    const outcome = page.getByText(/invitee@example.com|School integration is unavailable|failed/i).last()
    await page.waitForTimeout(2500)
    current.labels['toasts'] = norm(await page.locator('[data-sonner-toast], [role="status"], [role="alert"]').allInnerTexts().then(a => a.join(' || ')))
    await check('no error', () => expect(page.getByText(/School integration is unavailable|enrollment failed/i)).toHaveCount(0))
    await shot(page, '4.1-add-student-result')
    const row = main(page).getByText('invitee@example.com').first()
    await check('invitee row', () => expect(row).toBeVisible())
    await label('invitee row', row.locator('xpath=ancestor::*[self::tr or self::li][1]'))
    current.labels['exchanges'] = exchanges
    await row.scrollIntoViewIfNeeded().catch(() => {})
    await shot(page, '4.1-invitee-row')
  })
  await scene('4.2', 'instructor1', {}, async page => {
    const nav = page.getByRole('link', { name: 'Grading' }).first()
    await nav.click()
    await page.waitForURL('**/admin/grading**')
    await label('tabs', page.getByRole('tablist').first())
    const scope = page.locator('select').filter({ has: page.getByRole('option', { name: 'Demo Cohort A' }) })
    current.labels['scope control'] = (await scope.count()) ? 'select' : 'other'
    if (await scope.count()) await scope.first().selectOption({ label: 'Demo Cohort A' })
    else { const b = page.getByRole('button', { name: /cohort|All cohorts/i }).first(); current.labels['scope control'] = norm(await b.innerText().catch(() => '')) }
    await page.waitForTimeout(600)
    await label('description', main(page).getByText(/waiting for review/).first())
    const rows = main(page).getByRole('button', { name: /Tamsin|Bram|Odette|Wren/ })
    current.labels['rows'] = (await rows.allInnerTexts()).map(norm)
    await shot(page, '4.2-grading-queue')
  })
  await scene('4.3', 'instructor1', {}, async page => {
    await page.setViewportSize({ width: 1280, height: 1000 })
    await page.goto('/admin/grading')
    await button(page, /Tamsin/).click()
    const editor = page.locator('[contenteditable="true"]').first()
    await editor.click()
    await editor.pressSequentially('Sorted correctly. One seedling per line.', { delay: 20 })
    await label('repository link', main(page).getByText(/Repository/).first().locator('xpath=..'))
    await page.waitForTimeout(1200)
    await page.reload()
    await check('restored banner', () => expect(main(page)).toContainText('Restored your unsaved review'))
    await label('restored banner', main(page).getByText(/Restored your unsaved review/).first())
    await check('draft text restored', () => expect(page.locator('[contenteditable="true"]').first()).toContainText('Sorted correctly'))
    await shot(page, '4.3-draft-restored')
    // Can Pass be chosen without rubric ratings?
    const pass = button(page, /^Pass$/)
    current.labels['Pass enabled before rubric'] = String(await pass.isEnabled())
    const results = await page.getByRole('group').allInnerTexts().catch(() => [])
    current.labels['groups'] = results.map(norm).slice(0, 6)
    for (const l of ['Sorts correctly', 'Output is readable']) await page.getByRole('group', { name: `Rating for ${l}` }).getByRole('button', { name: 'Meets', exact: true }).click()
    await pass.click()
    const save = button(page, /Save (grade|and next)/)
    current.labels['save button'] = norm(await save.innerText())
    await shot(page, '4.3-pass-chosen')
    const saved = page.waitForResponse(res => res.request().method() === 'PATCH' && /submissions\/\d+\/grade$/.test(res.url()))
    await save.click()
    await check('save ok', async () => { if (!(await saved).ok()) throw new Error('PATCH failed') })
    await page.waitForTimeout(800)
    await label('next learner', main(page).getByRole('heading').first())
    await shot(page, '4.3-next-learner')
  })
  await scene('4.4', 'instructor1', {}, async page => {
    await page.goto(cohort)
    const learning = page.getByRole('tab', { name: 'Learning' }).or(page.getByRole('link', { name: 'Learning', exact: true })).first()
    await check('Learning tab', () => expect(learning).toBeVisible())
    await label('cohort sections', page.getByRole('tablist').first())
    await learning.click()
    const csvButton = button(page, /Download grades/)
    await check('CSV button', () => expect(csvButton).toBeVisible())
    current.labels['csv button'] = norm(await csvButton.innerText())
    await csvButton.scrollIntoViewIfNeeded()
    await shot(page, '4.4-learning-tab-csv')
    const pending = page.waitForEvent('download')
    await csvButton.click()
    const dl = await pending
    current.labels['toast'] = norm(await page.getByText(/CSV downloaded/).first().innerText().catch(() => '(none)'))
    const csvPath = path.join(out, '4.4-instructor-grades.csv')
    await dl.saveAs(csvPath)
    const csv = fs.readFileSync(csvPath, 'utf8')
    current.labels['csv header'] = csv.split('\n')[0]
    current.labels['csv seedling rows'] = csv.split('\n').filter(l => /Seedling list project/.test(l))
    await check('Tamsin Pass in CSV', async () => { if (!/^Tamsin.*Seedling list project.*Pass/m.test(csv)) throw new Error('no Tamsin Pass row') })
    await shot(page, '4.4-after-download')
  })
  await scene('4.5', 'observer1', {}, async page => {
    await observerScene(page)
  })
}

async function section22(page) {
    await page.goto(lesson)
    const partB = page.locator(`#video-part-${fixture.recording}`)
    if ((await partB.locator('details').getAttribute('open')) === null) await partB.locator('summary').first().click()
    const head = page.getByText('Watch the parts that matter').first()
    await head.scrollIntoViewIfNeeded()
    await label('sections header', head.locator('xpath=..'))
    const rows = partB.getByRole('button', { name: /Play|section/i })
    current.labels['section rows'] = []
    for (const r of await rows.all()) current.labels['section rows'].push(norm(await r.innerText()) + ' | aria=' + (await r.getAttribute('aria-label')))
    await label('section list', head.locator('xpath=ancestor::*[.//button][1]'))
    await page.evaluate(() => window.scrollBy(0, 200))
    await shot(page, '2.2-sections-before')
    const third = button(page, /Play Sort and print the list/)
    await third.click()
    const video = partB.locator('video')
    await expect.poll(() => video.evaluate(el => el.currentTime), { timeout }).toBeGreaterThanOrEqual(52.9)
    current.labels['start position'] = await video.evaluate(el => el.currentTime.toFixed(2))
    await check('Playing this section', () => expect(partB.getByText(/Playing this section/i).first()).toBeVisible({ timeout: 3000 }))
    await shot(page, '2.2-playing-this-section')
    current.labels['samples'] = []
    for (let i = 0; i < 26; i++) {
      await page.waitForTimeout(500)
      const s = await video.evaluate(el => `${el.currentTime.toFixed(2)}${el.paused ? ' paused' : ''}${el.ended ? ' ended' : ''}`)
      const rowText = norm(await third.innerText().catch(() => ''))
      current.labels['samples'].push(`${(i + 1) / 2}s ${s} | ${rowText.replace('Sort and print the list ', '')}`)
      if (s.includes('paused') && /Section finished/.test(rowText)) break
    }
    await check('paused at end', () => expect.poll(() => video.evaluate(el => el.paused), { timeout: 5000 }).toBe(true))
    current.labels['stop position'] = await video.evaluate(el => el.currentTime.toFixed(2))
    await check('three Section finished', () => expect(partB.getByRole('button', { name: /section finished/i })).toHaveCount(3, { timeout }))
    current.labels['section rows after'] = []
    for (const r of await partB.getByRole('button', { name: /Play|section/i }).all()) current.labels['section rows after'].push(norm(await r.innerText()) + ' | aria=' + (await r.getAttribute('aria-label')))
    await shot(page, '2.2-section-finished')
  }

async function observerScene(page) {
  const gate = page.getByRole('heading', { name: 'Student records access' })
  const gated = await gate.isVisible().catch(() => false)
  current.labels['gate shown'] = String(gated)
  if (gated) {
    await label('gate', gate.locator('xpath=ancestor::section[1]'))
    await shot(page, '4.5-observer-ack-gate')
    await button(page, 'Agree and continue').click()
  }
  await check('School overview', () => expect(page.getByRole('heading', { name: 'School overview' })).toBeVisible())
  await check('View only', () => expect(page.locator('header').first()).toContainText('View only'))
  await label('header', page.locator('header').first())
  current.labels['overview text'] = norm(await main(page).innerText()).slice(0, 700)
  await shot(page, gated ? '4.5-observer-overview-after-gate' : '4.5-observer-overview')
  await page.getByRole('link', { name: /Demo Cohort A/ }).first().click()
  await label('cohort sections', page.getByRole('navigation').last())
  await page.getByRole('link', { name: 'Grading', exact: true }).click()
  await check('Seedling rows', () => expect(main(page)).toContainText('Seedling list project'))
  await check('Download grades CSV', () => expect(button(page, 'Download grades CSV')).toBeVisible())
  current.labels['grading text'] = norm(await main(page).innerText()).slice(0, 900)
  await shot(page, gated ? '4.5-observer-grading' : '4.5-observer-grading-accepted')
  const pending = page.waitForEvent('download')
  await button(page, 'Download grades CSV').click()
  const dl = await pending
  const csvPath = path.join(out, `4.5-observer-grades${gated ? '' : '-accepted'}.csv`)
  await dl.saveAs(csvPath)
  current.labels['observer csv rows'] = fs.readFileSync(csvPath, 'utf8').split('\n').filter(l => /Seedling list project/.test(l))
}

async function run2() {
  await scene('2.2', 'wren', {}, async page => { await section22(page) })
  await scene('4.3-norubric', 'instructor1', {}, async page => {
    await page.setViewportSize({ width: 1280, height: 1000 })
    await page.goto('/admin/grading')
    await button(page, /Tamsin/).click()
    const editor = page.locator('[contenteditable="true"]').first()
    await editor.click()
    await editor.pressSequentially('Sorted correctly. One seedling per line.', { delay: 10 })
    await button(page, /^Pass$/).click()
    const save = button(page, /Save (grade|and next)/)
    current.labels['save button'] = norm(await save.innerText())
    current.labels['save enabled without rubric'] = String(await save.isEnabled())
    await shot(page, '4.3-pass-without-rubric')
    const saved = page.waitForResponse(res => res.request().method() === 'PATCH' && /submissions\/\d+\/grade$/.test(res.url()), { timeout: 5000 }).catch(() => null)
    await save.click()
    const res = await saved
    current.labels['PATCH status'] = res ? String(res.status()) : 'no request'
    await page.waitForTimeout(800)
    current.labels['messages'] = norm((await page.locator('[data-sonner-toast], [role="alert"], [role="status"]').allInnerTexts()).join(' || '))
    await check('saved without rubric', async () => { if (!res || !res.ok()) throw new Error(current.labels['PATCH status']) })
    await shot(page, '4.3-after-save-without-rubric')
  })
  await scene('5.3', 'wren', { phone: true }, async page => {
    await button(page, 'More navigation').tap()
    await page.getByRole('dialog', { name: 'Site navigation' }).locator('button[aria-haspopup="menu"]').tap()
    await page.getByRole('menuitem', { name: 'Profile and settings' }).tap()
    await page.waitForURL('**/profile')
    const archive = page.locator('#download-my-work')
    await archive.scrollIntoViewIfNeeded()
    await label('archive card', archive)
    await button(page, 'Download my work').tap()
    await check('Check download', () => expect(button(page, 'Check download')).toBeVisible())
    await page.waitForTimeout(500)
    await label('archive card (queued)', archive)
    await check('no "in Learn"', () => expect(archive).not.toContainText('in Learn'))
    await shot(page, '5.3-phone-archive-queued')
  })
  await scene('4.5-accepted', 'observer1', {}, async page => {
    await observerScene(page)
  })
}

;(async () => {
  browser = await chromium.launch({ headless: true })
  try {
    if (phase === 'run1') await run1(); else await run2()
  } finally {
    await browser.close()
    report.finished = new Date().toISOString()
    const file = path.join(out, `report-${phase}${only.size ? '-' + [...only].join('-') : ''}.json`)
    fs.writeFileSync(file, JSON.stringify(report, null, 2))
    console.log('report', file)
  }
})()
