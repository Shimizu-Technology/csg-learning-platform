// Dec 3 re-walk of scene-script-v3 (Jay CEO cut) against a fresh ./up.sh --offline --live-cohort --section3-start 56.
// Usage: node rewalk-v3.cjs [scene ...]. Writes labels, checks and screenshots to evidence/rewalk-v3-20261203/.
// Scenes run in the script's order and change the data as the video does (resubmit, booking, upload, grade, observer notice).
const fs = require('node:fs')
const path = require('node:path')
const repo = path.resolve(__dirname, '../../wt-jay-harness')
const { chromium, expect } = require(path.join(repo, 'web/node_modules/@playwright/test'))
const local = path.join(repo, '.qa-local/jay')
const fixture = JSON.parse(fs.readFileSync(path.join(local, 'fixture.json')))
const runState = JSON.parse(fs.readFileSync(path.join(local, 'run.json')))
const baseURL = 'http://127.0.0.1:5177'
const out = path.join(__dirname, 'evidence/rewalk-v3-20261203')
fs.mkdirSync(out, { recursive: true })
const only = new Set(process.argv.slice(2))
const lesson = `/lessons/${fixture.lesson}`
const live = fixture.live_cohort
const timeout = 10000
const report = { mode: runState.mode, live_cohort: !!runState.live_cohort, started: new Date().toISOString(), scenes: {} }
let current

const main = (page) => page.getByRole('main').first()
const button = (page, name) => page.getByRole('button', { name }).first()
const norm = (s) => (s || '').replace(/\s+/g, ' ').trim()

async function scene(id, persona, opts, work) {
  if (only.size && !only.has(id)) return
  current = report.scenes[id] = { persona, checks: [], labels: {}, shots: [] }
  try {
    await session(persona, opts, work)
    current.status = current.checks.every(c => c.ok) ? 'pass' : 'mismatch'
  } catch (error) {
    current.status = 'fail'
    current.error = error.message.split('\n').slice(0, 8).join('\n')
  }
  console.log(id.padEnd(5), current.status, current.checks.filter(c => !c.ok).map(c => `${c.name}: ${c.why}`).join(' | '), current.error || '')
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
  current.shots.push(path.basename(file))
}

let browser
async function session(persona, { height = 800 } = {}, work) {
  const context = await browser.newContext({
    baseURL, timezoneId: persona === 'wren' ? 'America/Los_Angeles' : 'America/Chicago', acceptDownloads: true,
    serviceWorkers: 'block', reducedMotion: 'reduce', viewport: { width: 1280, height },
  })
  await context.route('**/*', route => new URL(route.request().url()).origin === baseURL ? route.continue() : route.abort())
  const page = await context.newPage()
  page.setDefaultTimeout(timeout)
  try {
    await page.goto(`/dashboard?qa_user=${fixture.personas[persona].id}`)
    await expect(page).toHaveTitle(/Actualize/, { timeout })
    await page.waitForLoadState('networkidle')
    await work(page, context)
  } finally {
    await context.close()
  }
}

async function run() {
  // ---------- Act 1 ----------
  await scene('1.2', 'admin1', {}, async page => {
    await page.getByRole('link', { name: 'Cohorts', exact: true }).first().click()
    await page.waitForURL('**/admin/cohorts')
    await page.waitForLoadState('networkidle')
    for (const name of ['Demo Cohort A', 'Spring Cohort']) {
      const row = main(page).getByRole('link', { name: new RegExp(name) }).first()
      await check(`${name} row`, () => expect(row).toBeVisible())
      await label(`${name} row`, row)
    }
    await check('delivery label in list', async () => { if (!/Self-paced|Live program/i.test(await main(page).innerText())) throw new Error('no delivery label in the cohort list') })
    await label('shell brand', page.locator('aside, nav').first())
    await shot(page, '1.2-cohorts-list')
    for (const id of [fixture.cohort, live]) {
      await page.goto(`/admin/cohorts/${id}`)
      await page.waitForLoadState('networkidle')
      await label(`cohort ${id} kicker`, main(page).getByText(/^Cohort · /i))
    }
  })

  // ---------- Act 2: Wren ----------
  await scene('2.1', 'wren', {}, async page => {
    await check('Next up', () => expect(main(page).getByText('Next up', { exact: true }).first()).toBeVisible())
    await check('Needs you', () => expect(main(page).getByText('Needs you', { exact: true }).first()).toBeVisible())
    await check('feedback preview', () => expect(main(page).getByText(/isn't sorted yet/).first()).toBeVisible())
    const due = main(page).getByText(/your time\s*·.*class time \(CT\)/).first()
    await check('two-time due line', () => expect(due).toBeVisible())
    await label('greeting', main(page).getByText(/Good (morning|afternoon|evening), Wren/))
    await label('next up', main(page).getByText('Next up', { exact: true }).locator('xpath=ancestor::section[1]'))
    await label('needs you', main(page).getByText('Needs you', { exact: true }).locator('xpath=ancestor::section[1]'))
    await label('due line', due)
    await shot(page, '2.1-today')
  })
  await scene('2.2', 'wren', {}, async page => {
    await page.getByRole('link', { name: 'Fix your redo' }).click()
    await page.waitForURL('**/lessons/**')
    const parts = page.getByRole('navigation', { name: 'Lesson video parts' })
    await label('parts list', parts)
    const partB = page.locator(`#video-part-${fixture.recording}`)
    const head = page.getByText('Watch the parts that matter').first()
    await head.scrollIntoViewIfNeeded()
    const rows = partB.getByRole('button', { name: /Play|section/i })
    current.labels['section rows'] = []
    for (const r of await rows.all()) current.labels['section rows'].push(norm(await r.innerText()))
    const third = button(page, /Play Sort and print the list/)
    await third.click()
    const video = partB.locator('video')
    await expect.poll(() => video.evaluate(el => el.currentTime), { timeout }).toBeGreaterThanOrEqual(55.9)
    await check('paused at end', () => expect.poll(() => video.evaluate(el => el.paused && el.currentTime > 59), { timeout: 8000 }).toBe(true))
    await check('three Section finished', () => expect(partB.getByRole('button', { name: /section finished/i })).toHaveCount(3, { timeout }))
    current.labels['section rows after'] = []
    for (const r of await partB.getByRole('button', { name: /Play|section/i }).all()) current.labels['section rows after'].push(norm(await r.innerText()))
    await shot(page, '2.2-section-finished')
  })
  await scene('2.3', 'wren', {}, async page => {
    await page.goto(`${lesson}#block-${fixture.exercise}`)
    const ex = page.locator(`#block-${fixture.exercise}`)
    await ex.scrollIntoViewIfNeeded()
    await label('redo panel', ex.getByText(/Read the feedback, then resubmit below/).locator('xpath=ancestor::*[2]'))
    await check('Instructor 1 feedback', () => expect(ex).toContainText("isn't sorted yet"))
    await page.getByLabel('Repository URL').fill('https://git.example.com/wren/seedling-list')
    await button(page, 'Resubmit links').click()
    await check('attempt 2', () => expect(ex).toContainText(/Attempt 2/i))
    await label('after resubmit', ex.getByText(/attempt 2/i))
    await shot(page, '2.3-attempt-2')
  })
  await scene('2.4', 'wren', {}, async page => {
    await page.getByRole('link', { name: 'My meetings' }).first().click()
    await page.waitForURL('**/meetings**')
    await label('week card', main(page).getByText(/times? available/).first().locator('xpath=ancestor::*[3]'))
    await main(page).getByRole('button', { name: /Book/ }).first().click()
    await button(page, /^Book meeting$/).click()
    await check('toast', () => expect(page.getByText('Your meeting is booked.').first()).toBeVisible())
    const join = page.getByRole('link', { name: /Join meeting/ }).first()
    await check('Join meeting', () => expect(join).toBeVisible())
    await check('Add to calendar', () => expect(button(page, 'Add to calendar')).toBeVisible())
    current.labels['join href'] = await join.getAttribute('href')
    await label('booked card', join.locator('xpath=ancestor::*[4]'))
    await shot(page, '2.4-booked')
  })

  // ---------- Act 3: live cohort ----------
  await scene('3.1', 'mira', {}, async page => {
    const card = main(page).getByText('Next live class', { exact: true }).locator('xpath=ancestor::section[1]')
    await check('Next live class card', () => expect(card).toBeVisible())
    await label('next live class', card)
    const join = card.getByRole('link', { name: /Join/ })
    await check('Join link', () => expect(join).toBeVisible())
    current.labels['join label'] = norm(await join.innerText())
    current.labels['join href'] = await join.getAttribute('href')
    await label('greeting', main(page).getByText(/Good (morning|afternoon|evening), Mira/))
    await shot(page, '3.1-mira-today')
    await page.goto(`/cohorts/${live}`)
    await page.waitForLoadState('networkidle')
    current.labels['student cohort page'] = page.url()
    await check('student cohort page lists sessions', async () => { if (!/live class/i.test(await main(page).innerText())) throw new Error(`no sessions at ${page.url()}`) })
    await shot(page, '3.1-mira-cohort-page')
  })
  await scene('3.1-staff', 'instructor2', {}, async page => {
    await page.goto(`/admin/cohorts/${live}`)
    await page.waitForLoadState('networkidle')
    await label('schedule card', main(page).getByText('Coming up', { exact: true }).locator('xpath=ancestor::section[1]'))
    await page.goto(`/admin/cohorts/${live}?tab=schedule`)
    await page.waitForLoadState('networkidle')
    current.labels['schedule tab'] = norm(await main(page).innerText()).slice(0, 1200)
    await shot(page, '3.1-staff-schedule')
  })
  await scene('3.2', 'instructor2', { height: 1000 }, async page => {
    await page.goto(`/admin/cohorts/${live}?tab=recordings`)
    await page.waitForLoadState('networkidle')
    await check('Upload button', () => expect(button(page, /^Upload$/)).toBeVisible())
    await check('Add link button', () => expect(button(page, /^Add link$/)).toBeVisible())
    await button(page, /^Upload$/).click()
    await page.locator('input[type=file]').first().setInputFiles(fixture.class_clip)
    const title = page.getByLabel('Title *').first()
    current.labels['default title'] = await title.inputValue()
    await title.fill('Week 3 class: Arrays')
    const attach = main(page).getByText('Attach to lessons').first()
    await label('attach control', attach.locator('xpath=ancestor::*[2]'))
    await shot(page, '3.2-upload-draft')
    await main(page).locator('summary').filter({ hasText: 'Attach to lessons' }).first().click()
    await page.waitForTimeout(500)
    await label('attach options', main(page).locator('details').filter({ hasText: 'Attach to lessons' }).first())
    await shot(page, '3.2-attach-open')
    await main(page).getByRole('checkbox', { name: /Arrays/ }).first().check()
    const publish = page.getByLabel(/Publish immediately/).first()
    await publish.check()
    const go = main(page).getByRole('button', { name: /^Upload( and publish)?$|Upload and publish|Upload as draft/ }).first()
    current.labels['upload button'] = norm(await go.innerText())
    await shot(page, '3.2-ready')
    await go.click()
    const row = main(page).getByText('Week 3 class: Arrays').last()
    await check('published row', () => expect(main(page).getByText(/3 published|\(3 published\)/).first()).toBeVisible({ timeout: 20000 }))
    await page.waitForTimeout(800)
    await label('library header', main(page).getByText(/Recording library/).first().locator('xpath=..'))
    await label('new row', row.locator('xpath=ancestor::*[self::li or self::article or self::div][3]'))
    await shot(page, '3.2-published')
    await page.goto(`/admin/lessons/${fixture.live_lessons['3']}/edit`)
    await page.waitForLoadState('networkidle')
    await label('editor access line', main(page).getByText(/You can edit Spring Cohort/))
    const sections = main(page).getByText(/^Sections \(3\)$/).first()
    await check('Sections (3)', () => expect(sections).toBeVisible())
    await sections.click()
    await page.waitForTimeout(600)
    await label('recording sections editor', main(page).getByText('Recording sections').locator('xpath=ancestor::*[4]'))
    await shot(page, '3.2-recording-sections')
    await page.goto(`/lessons/${fixture.live_lessons['3']}`)
    await page.waitForLoadState('networkidle')
    current.labels['lesson page'] = norm(await main(page).innerText()).slice(0, 1500)
    await shot(page, '3.2-lesson-page-staff')
  })
  await scene('3.3', 'mira', {}, async page => {
    await page.getByRole('link', { name: 'Recordings' }).first().click()
    await page.waitForURL('**/recordings**')
    await page.waitForLoadState('networkidle')
    await main(page).getByText('Playlist', { exact: false }).first().waitFor()
    current.labels['recordings page'] = norm(await main(page).innerText()).slice(0, 900)
    const loops = main(page).getByRole('button', { name: /Week 2 class: Loops/ }).or(main(page).getByRole('link', { name: /Week 2 class: Loops/ })).first()
    await loops.click()
    await page.waitForTimeout(1500)
    const video = main(page).locator('video').first()
    current.labels['resume position'] = await video.evaluate(el => el.currentTime.toFixed(1))
    await check('resumes near 1:48', async () => { const t = Number(current.labels['resume position']); if (t < 100) throw new Error(`at ${t}`) })
    await label('selected recording', main(page).getByText('Week 2 class: Loops').first().locator('xpath=ancestor::*[3]'))
    await check('Arrays listed for students', () => expect(main(page).getByText('Week 3 class: Arrays').first()).toBeVisible())
    await shot(page, '3.3-mira-loops-resume')
  })
  await scene('3.3-staff', 'instructor2', {}, async page => {
    await page.goto(`/admin/cohorts/${live}/watch-progress`)
    await page.waitForLoadState('networkidle')
    current.labels['watch progress'] = norm(await main(page).innerText()).slice(0, 900)
    await check('four learners', async () => { const t = await main(page).innerText(); for (const n of ['Mira', 'Jonah', 'Priya', 'Teo']) if (!t.includes(n)) throw new Error(n) })
    await shot(page, '3.3-watch-progress')
  })
  await scene('3.4', 'mira', {}, async page => {
    await page.getByRole('link', { name: /^Messages/ }).filter({ visible: true }).first().click()
    await page.waitForURL('**/messages**')
    await page.waitForLoadState('networkidle')
    await main(page).getByText('Group chats').first().waitFor()
    current.labels['messages list'] = norm(await main(page).innerText()).slice(0, 600)
    await main(page).getByRole('link', { name: /Spring Cohort/ }).or(main(page).getByRole('button', { name: /Spring Cohort/ })).first().click()
    await page.waitForTimeout(1200)
    current.labels['channel'] = norm(await main(page).innerText()).slice(0, 1200)
    await check('channel messages', () => expect(main(page).getByText(/numbers print on one line/).first()).toBeVisible())
    await shot(page, '3.4-channel')
    await main(page).getByRole('link', { name: /^Instructor 2/ }).or(main(page).getByRole('button', { name: /^Instructor 2/ })).first().click()
    await page.waitForTimeout(1200)
    await check('DM', () => expect(main(page).getByText(/ten minutes late/).first()).toBeVisible())
    await shot(page, '3.4-dm')
    await page.getByRole('link', { name: /^Updates/ }).filter({ visible: true }).first().click()
    await page.waitForURL('**/announcements**')
    await page.waitForLoadState('networkidle')
    await main(page).getByText('Project 1 due Friday').first().waitFor()
    current.labels['updates'] = norm(await main(page).innerText()).slice(0, 600)
    await check('pinned announcement', () => expect(main(page).getByText('Pinned', { exact: true }).first()).toBeVisible())
    await shot(page, '3.4-updates')
    await main(page).getByText(/^Notifications/).first().click()
    await page.waitForTimeout(800)
    current.labels['notifications'] = norm(await main(page).innerText()).slice(0, 600)
    await shot(page, '3.4-notifications')
  })

  // ---------- Act 4: your view ----------
  await scene('4.1', 'instructor1', { height: 1000 }, async page => {
    await page.getByRole('link', { name: 'Grading' }).first().click()
    await page.waitForURL('**/admin/grading**')
    await page.waitForLoadState('networkidle')
    current.labels['queue'] = norm(await main(page).innerText()).slice(0, 700)
    await button(page, /Tamsin/).click()
    const editor = page.locator('[contenteditable="true"]').first()
    await editor.click()
    await editor.pressSequentially('Sorted correctly. One seedling per line.', { delay: 10 })
    for (const l of ['Sorts correctly', 'Output is readable']) await page.getByRole('group', { name: `Rating for ${l}` }).getByRole('button', { name: 'Meets', exact: true }).click()
    await button(page, /^Pass$/).click()
    const save = button(page, /Save (grade|and next)/)
    current.labels['save button'] = norm(await save.innerText())
    await check('Redo option present', () => expect(button(page, /^Redo$/)).toBeVisible())
    await shot(page, '4.1-pass-chosen')
    await save.click()
    await page.waitForTimeout(1200)
    current.labels['after save'] = norm(await page.locator('[data-sonner-toast], [role="status"]').allInnerTexts().then(a => a.join(' || ')))
    await label('next learner', main(page).getByRole('heading').first())
    await shot(page, '4.1-next-learner')
  })
  await scene('4.2', 'observer1', {}, async page => {
    const gate = page.getByRole('heading', { name: 'Student records access' })
    await check('gate shown', () => expect(gate).toBeVisible())
    await label('gate', gate.locator('xpath=ancestor::section[1]'))
    await shot(page, '4.2-gate')
    await button(page, 'Agree and continue').click()
    await check('School overview', () => expect(page.getByRole('heading', { name: 'School overview' })).toBeVisible())
    current.labels['overview'] = norm(await main(page).innerText()).slice(0, 900)
    await check('both cohorts listed', async () => { const t = await main(page).innerText(); for (const n of ['Demo Cohort A', 'Spring Cohort']) if (!t.includes(n)) throw new Error(n) })
    await label('header', page.locator('header').first())
    await shot(page, '4.2-overview')
    await page.getByRole('link', { name: /Spring Cohort/ }).first().click()
    await main(page).getByRole('link', { name: 'Roster', exact: true }).waitFor()
    current.labels['cohort'] = norm(await main(page).innerText()).slice(0, 900)
    await shot(page, '4.2-spring-cohort')
    await main(page).getByRole('link', { name: 'Roster', exact: true }).click()
    await main(page).getByText('Teo').first().waitFor()
    current.labels['roster'] = norm(await main(page).innerText()).slice(0, 900)
    await shot(page, '4.2-roster')
    await main(page).getByText('Teo', { exact: true }).first().click()
    await page.waitForTimeout(1200)
    current.labels['learner'] = norm(await main(page).innerText()).slice(0, 900)
    await shot(page, '4.2-learner-teo')
    await main(page).getByRole('link', { name: /Back to cohort overview/ }).first().click()
    await main(page).getByRole('link', { name: 'Grading', exact: true }).waitFor()
    await page.getByRole('link', { name: 'Grading', exact: true }).click()
    await page.waitForTimeout(1200)
    current.labels['grading'] = norm(await main(page).innerText()).slice(0, 900)
    await shot(page, '4.2-spring-grading')
    const pending = page.waitForEvent('download')
    await button(page, 'Download grades CSV').click()
    const csv = path.join(out, '4.3-observer-spring.csv')
    await (await pending).saveAs(csv)
  })
  await scene('4.3', 'observer1', {}, async page => {
    await page.getByRole('link', { name: /Demo Cohort A/ }).first().click()
    await page.getByRole('link', { name: 'Grading', exact: true }).click()
    await page.waitForTimeout(1000)
    const dl = button(page, 'Download grades CSV')
    await check('Download grades CSV', () => expect(dl).toBeVisible())
    await shot(page, '4.3-grading-download')
    const pending = page.waitForEvent('download')
    await dl.click()
    const file = path.join(out, '4.3-observer-demo-a.csv')
    await (await pending).saveAs(file)
    for (const [name, f] of [['demo-a', file], ['spring', path.join(out, '4.3-observer-spring.csv')]]) {
      if (!fs.existsSync(f)) continue
      const lines = fs.readFileSync(f, 'utf8').split('\n')
      const head = lines[0].split(',')
      const bi = head.findIndex(h => /^"?Behind"?$/.test(h)), wi = head.findIndex(h => /Weeks behind/.test(h))
      current.labels[`${name} header`] = lines[0]
      current.labels[`${name} behind`] = [...new Set(lines.slice(1).filter(Boolean).map(l => { const c = l.split(','); return `${c[0]}: behind=${c[bi]} weeks=${c[wi]}` }))]
    }
    await check('a learner behind in each cohort', async () => {
      for (const n of ['demo-a', 'spring']) if (!(current.labels[`${n} behind`] || []).some(x => /behind=Yes/.test(x))) throw new Error(`${n}: nobody behind`)
    })
    await check('Tamsin Pass', async () => { if (!/^"?Tamsin.*Seedling list project.*Pass/m.test(fs.readFileSync(file, 'utf8'))) throw new Error('no Tamsin Pass') })
  })
}

;(async () => {
  browser = await chromium.launch({ headless: true })
  try { await run() } finally {
    await browser.close()
    report.finished = new Date().toISOString()
    fs.writeFileSync(path.join(out, `report${only.size ? '-' + [...only].join('-') : ''}.json`), JSON.stringify(report, null, 2))
  }
})()
