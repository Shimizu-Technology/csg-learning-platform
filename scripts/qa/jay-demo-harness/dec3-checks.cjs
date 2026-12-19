// Dec 3 checks on a fresh offline run: 3.1 meeting week cards, Today's week line, and the 4.5 observer gate.
// Usage: node dec3-checks.cjs   (writes evidence/dec3-checks-20261203/)
const fs = require('node:fs')
const path = require('node:path')
const repo = path.resolve(__dirname, '../../wt-jay-harness')
const { chromium, expect } = require(path.join(repo, 'web/node_modules/@playwright/test'))
const local = path.join(repo, '.qa-local/jay')
const fixture = JSON.parse(fs.readFileSync(path.join(local, 'fixture.json')))
const run = JSON.parse(fs.readFileSync(path.join(local, 'run.json')))
if (run.mode !== 'offline') throw new Error('Run on an --offline harness')
const baseURL = 'http://127.0.0.1:5177'
const out = path.join(__dirname, 'evidence/dec3-checks-20261203')
fs.mkdirSync(out, { recursive: true })
const report = { started: new Date().toISOString(), observer_accepted: !!run.observer_accepted, checks: {} }
const norm = s => (s || '').replace(/\s+/g, ' ').trim()

async function session(browser, persona, work) {
  const context = await browser.newContext({ baseURL, viewport: { width: 1280, height: 800 }, serviceWorkers: 'block', reducedMotion: 'reduce',
    timezoneId: persona === 'wren' ? 'America/Los_Angeles' : 'America/Chicago' })
  await context.route('**/*', route => new URL(route.request().url()).origin === baseURL ? route.continue() : route.abort())
  const page = await context.newPage()
  page.setDefaultTimeout(12000)
  const subject = ({ admin1: 'admin', instructor1: 'instructor', observer1: 'observer' })[persona] || persona
  const part = obj => Buffer.from(JSON.stringify(obj)).toString('base64url')
  await context.addCookies([{ name: '__session', value: `${part({ alg: 'none' })}.${part({ sub: 'qa_demo_' + subject, exp: Date.now() / 1000 + 86400 })}.qa`, url: baseURL }])
  try {
    await page.goto(`/dashboard?qa_user=${fixture.personas[persona].id}`)
    await expect(page).toHaveTitle(/Actualize/)
    return await work(page)
  } finally { await context.close() }
}

;(async () => {
  const browser = await chromium.launch({ headless: true })
  try {
    report.checks.today = await session(browser, 'wren', async page => {
      const main = page.getByRole('main').first()
      await expect(main.getByText(/Week 5 · Lesson 2 of 3/).first()).toBeVisible()
      await page.screenshot({ path: path.join(out, '1.1-today-wren.png') })
      return { hero_week_line: norm(await main.getByText(/Week 5 · Lesson 2 of 3/).first().innerText()) }
    })
    report.checks['3.1'] = await session(browser, 'wren', async page => {
      await page.getByRole('link', { name: 'My meetings' }).first().click()
      await page.waitForURL('**/meetings**')
      const main = page.getByRole('main').first()
      await expect(main.getByText(/times? available/).first()).toBeVisible()
      const text = norm(await main.innerText())
      const weeks = [...new Set([...text.matchAll(/Week (\d+)/g)].map(m => Number(m[1])))]
      const slots = await main.getByText(/your time · .* class time \(CT\)/).allInnerTexts()
      await page.screenshot({ path: path.join(out, '3.1-meetings-one-week.png') })
      const result = { weeks_on_page: weeks, no_empty_week: !/No times are open/.test(text), available: text.match(/\d+ times? available/)?.[0], slots: slots.map(norm) }
      if (weeks.length !== 1 || weeks[0] !== 5 || !result.no_empty_week || slots.length !== 2) throw new Error('3.1 mismatch ' + JSON.stringify(result))
      return result
    })
    report.checks['4.5'] = await session(browser, 'observer1', async page => {
      const gate = page.getByText('Student records access').first()
      await expect(gate).toBeVisible()
      const gateText = norm(await page.locator('body').innerText())
      await page.screenshot({ path: path.join(out, '4.5-gate.png') })
      const draftOnGate = /draft/i.test(gateText)
      await page.getByRole('button', { name: 'Agree and continue' }).click()
      await expect(page.getByText('School overview').first()).toBeVisible()
      const overviewText = norm(await page.locator('body').innerText())
      await page.screenshot({ path: path.join(out, '4.5-after-agree-overview.png') })
      const result = { gate_text: gateText.slice(0, 600), draft_on_gate: draftOnGate, draft_on_overview: /draft/i.test(overviewText),
        overview_counts: overviewText.match(/\d+ cohorts? · \d+ learners?/)?.[0] }
      if (result.draft_on_gate || result.draft_on_overview) throw new Error('DRAFT text on screen')
      return result
    })
  } catch (error) {
    report.error = error.message.split('\n').slice(0, 6).join('\n')
  } finally {
    fs.writeFileSync(path.join(out, 'report.json'), JSON.stringify(report, null, 2))
    console.log(JSON.stringify(report, null, 2))
    await browser.close()
  }
})()
