// v3: `node verify.cjs live-cohort [scene ...]` walks the live-cohort scenes (rewalk-v3.cjs) instead.
// v4: `node verify.cjs attendance [scene ...]` walks the attendance scenes (rewalk-v4.cjs) instead.
if (process.argv[2] === 'attendance') {
  process.argv.splice(2, 1)
  require('./rewalk-v4.cjs')
  return
}
if (process.argv[2] === 'live-cohort') {
  process.argv.splice(2, 1)
  require('./rewalk-v3.cjs')
  return
}
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const { execFileSync } = require('node:child_process')
const repo = path.resolve(__dirname, '../../wt-jay-harness')
const { chromium, expect } = require(path.join(repo, 'web/node_modules/@playwright/test'))
const local = path.join(repo, '.qa-local/jay')
const fixture = JSON.parse(fs.readFileSync(path.join(local, 'fixture.json')))
const run = JSON.parse(fs.readFileSync(path.join(local, 'run.json')))
const clerk = run.mode === 'clerk' ? JSON.parse(fs.readFileSync(path.join(local, 'clerk.json'))) : null
const baseURL = 'http://127.0.0.1:5177'
const evidence = path.join(__dirname, 'evidence')
const lesson = `/lessons/${fixture.lesson}`
const cohort = `/admin/cohorts/${fixture.cohort}`
const report = {}
const only = new Set(process.argv.slice(2))
const timeout = 9000

async function test(name, runCase) {
  if (only.size && !only.has(name)) return
  try {
    const details = await runCase()
    report[name] = { status: 'passed', details }
    console.log('PASS', name)
  } catch (error) {
    const message = clerk ? error.message.replaceAll(clerk.password, '[redacted]') : error.message
    report[name] = { status: 'failed', reason: message.split('\n').slice(0, 9).join('\n') }
    console.log('FAIL', name, report[name].reason)
  }
}

async function shot(page, name) {
  await page.waitForTimeout(300)
  return page.screenshot({ path: path.join(evidence, name + '.png'), animations: 'disabled' })
}
const visible = (locator) => expect(locator).toBeVisible({ timeout })
const contains = (locator, text) => expect(locator).toContainText(text, { timeout })
const main = (page) => page.getByRole('main').first()
const button = (page, name) => page.getByRole('button', { name }).first()

async function session(browser, persona, work, phone = false) {
  const context = await browser.newContext({
    baseURL, timezoneId: persona === 'wren' ? 'America/Los_Angeles' : 'America/Chicago', acceptDownloads: true, serviceWorkers: 'block', reducedMotion: 'reduce',
    ...(phone ? { viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true } :
      { viewport: { width: 1280, height: 800 } }),
  })
  await context.route('**/*', route => {
    const url = new URL(route.request().url())
    const hostname = url.hostname
    const allowed = url.origin === baseURL || (clerk && (url.origin === clerk.issuer ||
      hostname === 'clerk.com' || hostname.endsWith('.clerk.com') ||
      hostname === 'clerk.dev' || hostname.endsWith('.clerk.dev') ||
      hostname === 'challenges.cloudflare.com' || hostname === 'cdn.jsdelivr.net'))
    return allowed ? route.continue() : route.abort()
  })
  const page = await context.newPage()
  page.setDefaultTimeout(timeout)
  try {
    const person = fixture.personas[persona]
    if (clerk) {
      await page.goto('/sign-in')
      await page.locator('input[name="identifier"]').fill(person.email)
      const password = page.locator('input[name="password"]')
      const next = page.locator('form button[type="submit"]').first()
      if (!(await password.isVisible())) await next.click()
      await password.fill(clerk.password)
      await next.click()
      const code = page.locator('input[autocomplete="one-time-code"]').first()
      await Promise.race([page.waitForURL(url => !url.pathname.startsWith('/sign-in')), code.waitFor()])
      if (await code.isVisible()) await code.pressSequentially('424242')
    } else {
      const subject = ({ admin1: 'admin', instructor1: 'instructor', observer1: 'observer' })[persona] || persona
      const part = obj => Buffer.from(JSON.stringify(obj)).toString('base64url')
      const cookie = `${part({ alg: 'none' })}.${part({ sub: 'qa_demo_' + subject, exp: Date.now() / 1000 + 86400 })}.qa`
      await context.addCookies([{ name: '__session', value: cookie, url: baseURL }])
      await page.goto(`/dashboard?qa_user=${person.id}`)
    }
    // Warm up the brand hint and sign-in session off camera.
    await expect(page).toHaveTitle(/Actualize/, { timeout })
    return await work(page)
  } finally {
    await context.close()
  }
}

async function verify(browser) {
  await test('identity', () => session(browser, 'admin1', async page => {
    await page.goto('/admin/settings?tab=identity')
    await contains(main(page), /America\/Chicago/)
    await contains(main(page), 'Actualize via Hafa Class')
    const logo = page.locator('img[src*="actualize-logo.png"]:visible').first()
    await visible(logo)
    await expect.poll(() => logo.evaluate(el => el.naturalWidth)).toBe(500)
    assert.equal(await page.evaluate(() => document.documentElement.style.getPropertyValue('--school-accent')), '#0b98d8')
    await shot(page, 'admin-school-identity')
  }))
  await test('pending-invite', () => session(browser, 'admin1', async page => {
    await page.goto('/admin/team')
    await visible(page.getByText('instructor2@example.com', { exact: true }).first())
    await visible(button(page, /Delete invite/))
    await shot(page, 'admin-pending-invite')
  }))
  await test('observer', () => session(browser, 'observer1', async page => {
    await visible(page.getByRole('heading', { name: 'School overview' }))
    await contains(page.locator('header'), 'View only')
    await page.getByRole('link', { name: /Demo Cohort A/ }).first().click()
    await page.getByRole('link', { name: 'Roster', exact: true }).click()
    await contains(main(page), /Wren/)
    await expect(button(page, /grade submission|invite|edit/i)).toHaveCount(0)
    await shot(page, 'observer-read-only')
  }))
  await test('deadline-and-redo', () => session(browser, 'wren', async page => {
    const twoTimes = /your time\s*·\s*.*class time \(CT\)/i
    await contains(main(page), twoTimes)
    await shot(page, 'wren-today-two-time-deadline')
    await page.getByRole('link', { name: 'Fix your redo' }).click()
    await page.waitForURL('**/lessons/**')
    await visible(page.getByRole('heading', { name: 'Lesson 2: Sort a seedling list', exact: true }))
    await contains(main(page), twoTimes)
    await shot(page, 'wren-lesson-two-time-deadline')
    await page.goto(`${lesson}#block-${fixture.exercise}`)
    const feedback = page.getByText(/Your list prints, but it isn't sorted yet/).first()
    await visible(feedback)
    await feedback.scrollIntoViewIfNeeded()
    await contains(main(page), 'Redo requested')
    await shot(page, 'wren-redo-feedback')
  }))
  await test('with-the-steps', () => session(browser, 'wren', async page => {
    await page.goto(lesson)
    await visible(page.getByRole('navigation', { name: 'Lesson video parts' }))
    const headings = ['Step 1: Load the list', 'Step 2: Sort and print']
    const lengths = [40, 60]
    const media = [/clip=w4g-jay-load/, /clip=w4g-jay-sort/]
    const watched = page.locator(`#video-part-${fixture.steps_videos[0]}`)
    await expect(watched.locator('details')).not.toHaveAttribute('open', '')
    await visible(watched.getByRole('img', { name: 'Watched' }))
    await shot(page, 'wren-with-the-steps-folded-watched')
    for (let index = 0; index < fixture.steps_videos.length; index++) {
      const part = page.locator(`#video-part-${fixture.steps_videos[index]}`)
      await expect(part).toHaveCount(1)
      const placed = await part.evaluate((element, heading) => {
        let sibling = element.previousElementSibling
        while (sibling && !/^H[23]$/.test(sibling.tagName)) sibling = sibling.previousElementSibling
        return sibling?.textContent === heading
      }, headings[index])
      assert.ok(placed, `Player must follow the introduction under ${headings[index]}`)
      const summary = part.locator('summary')
      if ((await part.locator('details').getAttribute('open')) === null) await summary.click()
      const video = part.locator('video')
      await video.scrollIntoViewIfNeeded()
      await expect.poll(() => video.evaluate(el => el.duration), { timeout }).toBe(lengths[index])
      assert.match(await video.evaluate(el => el.currentSrc), media[index])
      await shot(page, `wren-with-the-steps-${index + 1}`)
    }
    const optional = page.locator('summary').filter({ hasText: 'Optional: Sort by two fields' })
    await visible(optional)
    await expect(optional.locator('..')).not.toHaveAttribute('open', '')
    await optional.scrollIntoViewIfNeeded()
    await shot(page, 'wren-optional-extra-folded')
    await optional.click()
    const extra = page.locator(`#block-${fixture.extra} video`)
    await expect.poll(() => extra.evaluate(el => el.duration), { timeout }).toBe(20)
  }))
  await test('recording-desktop', () => session(browser, 'wren', async page => {
    const streamPromise = page.waitForResponse(res => new URL(res.url()).pathname === `/api/v1/content_blocks/${fixture.recording}/video_stream` && res.ok())
    await page.goto(lesson)
    await contains(main(page), 'Optional: Sort by two fields')
    await contains(main(page), 'Core')
    const stream = await streamPromise
    const data = await stream.json()
    assert.match(data.stream_url, /qa-media\.mp4\?clip=w4g-jay-sort/)
    await expect.poll(() => page.locator(`#block-${fixture.recording} video`).evaluate(el => el.duration), { timeout }).toBe(60)
    await button(page, /Play Sort and print the list/).scrollIntoViewIfNeeded()
    await shot(page, 'wren-recording-core-optional')
    return { status: stream.status(), path: new URL(stream.url()).pathname }
  }))
  await test('notifications', () => session(browser, 'wren', async page => {
    const logged = page.waitForResponse(response => {
      const url = new URL(response.url())
      return url.pathname === '/api/v1/notifications' && url.searchParams.get('per_page') !== '1' && response.ok()
    })
    await page.goto('/announcements?tab=inbox')
    const data = await (await logged).json()
    const items = data.notifications.filter(item => ['announcement', 'redo', 'recording'].includes(item.notification_type))
    assert.equal(items.length, 3)
    assert.ok(items.every(item => item.school_slug === 'actualize-demo'))
    await contains(main(page), 'Seedling walkthrough is ready')
    await contains(main(page), 'Your seedling list needs another pass')
    await shot(page, 'wren-school-notifications')
  }))
  await test('book-meeting', () => session(browser, 'wren', async page => {
    await page.goto('/meetings')
    await contains(main(page), /your time.*class time \(CT\)/)
    await expect(button(page, /Book/)).toBeVisible()
    assert.equal(await page.getByRole('button', { name: /Book/ }).count(), 2)
    await shot(page, 'wren-open-meetings')
    await button(page, /Book/).click()
    await button(page, /^Book meeting$/).click()
    const join = page.getByRole('link', { name: /Join meeting/ }).first()
    await visible(join)
    assert.equal(await join.getAttribute('href'), 'https://example.com/meet/demo')
    await page.reload()
    await visible(join)
    const pending = page.waitForEvent('download')
    await button(page, 'Add to calendar').click()
    const download = await pending
    const calendar = fs.readFileSync(await download.path(), 'utf8')
    assert.match(calendar, /BEGIN:VEVENT/)
    await shot(page, 'wren-booked-join-calendar')
  }))
  await test('learner-zip', () => session(browser, 'wren', async page => {
    await page.goto('/profile#download-my-work')
    await button(page, 'Download my work').click()
    await contains(page.locator('#download-my-work'), 'ZIP is ready')
    await button(page, 'Check download').click()
    await visible(button(page, 'Save ZIP'))
    await shot(page, 'wren-work-archive')
    const pending = page.waitForEvent('download')
    await button(page, 'Save ZIP').click()
    const download = await pending
    assert.equal(download.suggestedFilename(), 'my-work.zip')
    const file = await download.path()
    const entries = execFileSync('unzip', ['-Z1', file], { encoding: 'utf8' })
    const contents = execFileSync('unzip', ['-p', file], { encoding: 'utf8' })
    assert.match(entries, /\.csv|\.json/)
    assert.match(contents, /Seedling list project/)
    assert.match(contents, /Sort it from shortest to tallest/)
    assert.doesNotMatch(contents, /tamsin|bram|odette/i)
  }))
  await test('sections-and-phone', () => session(browser, 'wren', async page => {
    const lessonLink = page.getByRole('link', { name: 'Fix your redo' })
    await visible(lessonLink)
    await shot(page, 'phone-today')
    await lessonLink.tap()
    await contains(main(page), 'Optional: Sort by two fields')
    await contains(main(page), 'Core')
    const row = button(page, /Play Sort and print the list/)
    await row.scrollIntoViewIfNeeded()
    await page.evaluate(() => window.scrollBy(0, 200))
    await shot(page, 'phone-sections')
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1))
    await row.tap()
    const video = page.locator(`#block-${fixture.recording} video`)
    await expect.poll(() => video.evaluate(el => el.currentTime), { timeout: 15000 }).toBeGreaterThan(59.5)
    await expect.poll(() => video.evaluate(el => el.paused), { timeout }).toBe(true)
    const playerPart = page.locator(`#video-part-${fixture.recording}`)
    await visible(playerPart.getByRole('img', { name: 'Watched' }))
    await page.getByRole('link', { name: 'Learn', exact: true }).last().tap()
    await page.goto(lesson)
    const watched = page.locator(`#video-part-${fixture.recording}`)
    await visible(watched.getByRole('img', { name: 'Watched' }))
    const fold = watched.locator('details')
    if ((await fold.getAttribute('open')) === null) await watched.locator('summary').tap()
    await expect(fold).toHaveAttribute('open', '', { timeout })
    const finishedRows = watched.getByRole('button', { name: /section finished/i })
    await expect(finishedRows).toHaveCount(3, { timeout })
    await expect.poll(() => video.evaluate(el => el.currentTime), { timeout }).toBeGreaterThan(58.5)
    await shot(page, 'phone-reopened-progress')
    await page.goto('/announcements')
    await page.getByText('Week 5 check-in', { exact: true }).first().tap()
    await contains(main(page), 'Bring your seedling list questions')
    await contains(page.locator('header').first(), 'Actualize')
    await shot(page, 'phone-branded-update')
  }, true))
  if (only.has('phone-queue-export')) {
    await test('phone-queue-export', () => session(browser, 'wren', async page => {
      await button(page, 'More navigation').tap()
      await page.getByRole('dialog', { name: 'Site navigation' }).locator('button[aria-haspopup="menu"]').tap()
      await page.getByRole('menuitem', { name: 'Profile and settings' }).tap()
      await page.waitForURL('**/profile')
      const archive = page.locator('#download-my-work')
      await button(page, 'Download my work').click()
      await contains(archive, 'ZIP is ready')
      await shot(page, 'phone-work-archive-queued')
      await button(page, 'Check download').click()
      await contains(archive, 'Check Notifications')
      await expect(button(page, 'Save ZIP')).toHaveCount(0)
    }, true))
  }
  await test('instructor-queue-draft', () => session(browser, 'instructor1', async page => {
    await page.goto('/admin/grading')
    await visible(button(page, /Tamsin/))
    const cohortFilter = page.locator('select').filter({ has: page.getByRole('option', { name: 'Demo Cohort A' }) })
    if (await cohortFilter.count()) await cohortFilter.first().selectOption({ label: 'Demo Cohort A' })
    await contains(main(page), 'Seedling list project')
    await shot(page, 'instructor-grading-queue')
    await button(page, /Tamsin/).click()
    const editor = page.locator('[contenteditable="true"]').first()
    await editor.fill('Sorted correctly. One seedling per line.')
    await page.waitForTimeout(1100)
    await page.reload()
    await contains(editor, 'Sorted correctly')
    await contains(main(page), 'Restored your unsaved review')
    await shot(page, 'instructor-draft-after-reload')
    for (const label of ['Sorts correctly', 'Output is readable']) {
      await page.getByRole('group', { name: `Rating for ${label}` }).getByRole('button', { name: 'Meets', exact: true }).click()
    }
    await button(page, /^Pass$/).click()
    const saved = page.waitForResponse(res => res.request().method() === 'PATCH' && /submissions\/\d+\/grade$/.test(res.url()))
    await button(page, /Save (grade|and next)/).click()
    assert.ok((await saved).ok(), 'Saving the completed rubric and Pass should succeed')
    await expect(editor).not.toContainText('Sorted correctly', { timeout })
  }))
  await test('grade-progress-csv', () => session(browser, 'instructor1', async page => {
    await page.goto(cohort + '?tab=learning')
    await contains(main(page), /assigned lessons done or submitted/)
    await shot(page, 'instructor-cohort-progress')
    const csvButton = button(page, 'Download grades (CSV)')
    await visible(csvButton)
    await shot(page, 'instructor-csv-control')
    const pending = page.waitForEvent('download')
    await csvButton.click()
    const download = await pending
    const csvPath = path.join(evidence, 'instructor-grade-progress.csv')
    await download.saveAs(csvPath)
    const csv = fs.readFileSync(csvPath, 'utf8')
    assert.match(download.suggestedFilename(), /^demo-cohort-a-grades-.*\.csv$/)
    assert.match(csv, /Learner,Email,Enrollment status,Module,Lesson,Item,Status,Grade/)
    assert.match(csv, /Course progress \(%\)/)
    for (const learner of ['Wren', 'Tamsin', 'Bram', 'Odette']) assert.ok(csv.includes(learner))
    assert.match(csv, /Sorted correctly. One seedling per line/)
    assert.doesNotMatch(csv, /Total rows:/)
  }))
  await test('learner-receives-review', () => session(browser, 'tamsin', async page => {
    await page.goto('/my-work')
    await contains(main(page), 'Sorted correctly. One seedling per line')
    await visible(main(page).getByText('Pass', { exact: true }).first())
    await shot(page, 'tamsin-received-review')
  }))
  await test('observer-grading-csv', () => session(browser, 'observer1', async page => {
    await page.getByRole('link', { name: /Demo Cohort A/ }).first().click()
    await page.getByRole('link', { name: 'Grading', exact: true }).click()
    await contains(main(page), 'Tamsin')
    await visible(button(page, 'Download grades CSV'))
    await shot(page, 'observer-grading-download')
    const pending = page.waitForEvent('download')
    await button(page, 'Download grades CSV').click()
    const download = await pending
    const csvPath = path.join(evidence, 'observer-grade-progress.csv')
    await download.saveAs(csvPath)
    const csv = fs.readFileSync(csvPath, 'utf8')
    for (const learner of ['Wren', 'Tamsin', 'Bram', 'Odette']) assert.ok(csv.includes(learner))
    assert.match(csv, /^Tamsin,.*Seedling list project,Graded,Pass,.*Sorted correctly/m)
  }))
  await test('activated-dashboard-record-summaries', async () => {
    const checks = []
    async function peek(page, type, id, label, file) {
      const apiPath = `/api/v1/records/${type}/${id}/summary`
      const link = page.locator(`a[data-peek=${type}]`).filter({ hasText: label }).first()
      await visible(link)
      const loaded = page.waitForResponse(res => new URL(res.url()).pathname === apiPath)
      await link.hover()
      const res = await loaded
      assert.equal(res.status(), 200, apiPath)
      assert.equal((await res.json()).summary.title, label)
      await contains(page.getByRole('dialog').last(), label)
      await shot(page, file)
      checks.push({ path: apiPath, status: res.status() })
    }
    await session(browser, 'wren', async page => {
      const dashboard = page.waitForResponse(res => new URL(res.url()).pathname === '/api/v1/dashboard' && res.ok())
      await page.reload()
      await visible(page.getByRole('link', { name: 'Fix your redo' }))
      checks.push({ path: '/api/v1/dashboard', status: (await dashboard).status() })
      await peek(page, 'lesson', fixture.lesson, 'Lesson 2: Sort a seedling list', 'wren-lesson-record-summary')
    })
    await session(browser, 'instructor1', async page => {
      await page.goto('/admin/meetings?cohort_id=' + fixture.cohort)
      await peek(page, 'cohort', fixture.cohort, 'Demo Cohort A', 'instructor-cohort-record-summary')
    })
    return checks
  })
  await test('learner-resubmits', () => session(browser, 'wren', async page => {
    await page.goto(`${lesson}#block-${fixture.exercise}`)
    const input = page.getByLabel('Repository URL')
    await expect(input).toHaveValue('', { timeout })
    await input.fill('https://git.example.com/wren/seedling-list')
    await button(page, 'Resubmit links').click()
    await contains(main(page), /Attempt 2/i)
    await page.reload()
    await visible(page.locator('summary').getByText('View attempt 2', { exact: true }).first())
    await shot(page, 'wren-attempt-two-after-reload')
  }))
  if (only.has('invite-probe')) await test('invite-probe', () => session(browser, 'admin1', async page => {
    const exchanges = []
    const requests = new Set()
    page.on('response', response => {
      const request = response.request()
      const endpoint = new URL(response.url()).pathname
      if (request.method() !== 'POST' || !/\/api\/v1\/(users|enrollments|cohorts\/\d+\/enrollments)$/.test(endpoint)) return
      const read = (async () => exchanges.push({
        method: request.method(), path: endpoint, school: (await request.allHeaders())['x-school-slug'],
        request: request.postDataJSON(), status: response.status(),
        request_id: (await response.allHeaders())['x-request-id'],
        response: await response.json(),
      }))()
      requests.add(read)
    })
    await page.goto(cohort + '?tab=students')
    await button(page, /^Add student$/).click()
    const form = page.locator('form').filter({ has: page.getByLabel(/Email address/) })
    await expect(form.getByLabel('Send invite email')).toBeChecked()
    await form.getByLabel(/Email address/).fill('invitee@example.com')
    await shot(page, 'admin-add-student-send-invite')
    await form.getByRole('button', { name: /^Add student$/ }).click()
    const outcome = page.getByText(/School integration is unavailable|Added invitee@example.com|Failed to create user/).last()
    await visible(outcome)
    await Promise.all(requests)
    const text = await outcome.innerText()
    fs.writeFileSync(path.join(evidence, 'invite-exchange.json'), JSON.stringify({ ui: text, exchanges }, null, 2))
    await shot(page, 'admin-add-student-result')
    assert.ok(exchanges.length >= 1)
    return { ui: text, statuses: exchanges.map(exchange => exchange.status) }
  }))

}

;(async () => {
  const browser = await chromium.launch({ headless: true })
  try {
    await verify(browser)
  } finally {
    await browser.close()
    const reportName = only.size ? `verification-${[...only].join('-')}.json` : 'verification.json'
    fs.writeFileSync(path.join(evidence, reportName), JSON.stringify({ mode: run.mode, results: report }, null, 2))
    process.exitCode = Object.values(report).some(result => result.status !== 'passed') ? 1 : 0
  }
})().catch(error => { console.error(error.message); process.exitCode = 1 })
