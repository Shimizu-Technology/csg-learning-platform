// Dec 3 re-walk of the v4 attendance scenes (3.5, 3.6, 4.4, 4.5) against a fresh
// ./up.sh --offline --live-cohort --attendance. Usage: node verify.cjs attendance [scene ...]. It takes attendance,
// so use a fresh run or ./reseed-attendance.sh first. Writes to evidence/rewalk-v4-20261203/.
const fs = require('node:fs')
const path = require('node:path')
const repo = path.resolve(__dirname, '../../wt-jay-harness')
const { chromium, expect } = require(path.join(repo, 'web/node_modules/@playwright/test'))
const local = path.join(repo, '.qa-local/jay')
const fixture = JSON.parse(fs.readFileSync(path.join(local, 'fixture.json')))
const runState = JSON.parse(fs.readFileSync(path.join(local, 'run.json')))
const baseURL = 'http://127.0.0.1:5177'
const out = path.join(__dirname, 'evidence/rewalk-v4-20261203')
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
  // 3.5 Take attendance for the last class (Tuesday) from Instructor 2's Today
  await scene('3.5', 'instructor2', {}, async page => {
    await page.goto('/admin'); await page.waitForLoadState('networkidle')
    const section = main(page).getByRole('heading', { name: 'Class attendance' }).locator('xpath=ancestor::section[1]')
    await check('Class attendance on Today', () => expect(section).toBeVisible())
    await label('Class attendance', section)
    await section.getByRole('link', { name: 'Take attendance' }).first().click()
    await page.waitForURL('**/attendance/**')
    await main(page).getByRole('heading', { name: 'Take attendance' }).waitFor()
    await label('take page', main(page))
    const jonah = main(page).getByRole('group', { name: 'Attendance for Jonah' })
    await check('four statuses', async () => { for (const s of ['Present', 'Late', 'Absent', 'Excused']) await expect(jonah.getByRole('button', { name: s })).toBeVisible() })
    await check('everyone starts Present', async () => { for (const n of ['Jonah', 'Mira', 'Priya', 'Teo']) await expect(main(page).getByRole('group', { name: `Attendance for ${n}` }).getByRole('button', { name: 'Present' })).toHaveAttribute('aria-pressed', 'true') })
    await shot(page, '3.5-take')
    await jonah.getByRole('button', { name: 'Absent' }).click()
    await main(page).getByRole('button', { name: 'Save attendance' }).click()
    await check('saved', () => expect(main(page).getByText('Attendance saved.')).toBeVisible())
    await shot(page, '3.5-saved')
  })
  // 3.6 The flag on the roster, the follow-up plan in Support, the staff notification, and nothing for Jonah
  await scene('3.6', 'instructor2', {}, async page => {
    await page.goto(`/admin/cohorts/${live}?tab=students`); await page.waitForLoadState('networkidle')
    const flag = main(page).getByText(/Attendance: 3 missed \(limit 3\)/).first()
    await check('roster flag', () => expect(flag).toBeVisible())
    await label('flagged row', flag.locator('xpath=ancestor::*[3]'))
    await check('only Jonah flagged', () => expect(main(page).getByText(/Attendance: \d+ missed/)).toHaveCount(1))
    await shot(page, '3.6-roster-flag')
    await page.goto('/admin/support'); await page.waitForLoadState('networkidle')
    const plans = main(page).locator('details[aria-label="Follow-up plans"]')
    if ((await plans.getAttribute('open')) === null) await plans.locator('summary').click()
    await check('attendance follow-up plan', () => expect(plans).toContainText(/Jonah[\s\S]*Spring Cohort · Attendance[\s\S]*Instructor 2/))
    await label('follow-up plans', plans)
    await shot(page, '3.6-support')
    await page.goto('/announcements?tab=inbox'); await page.waitForLoadState('networkidle')
    await check('staff notification', () => expect(main(page).getByText('Attendance follow-up for Jonah')).toBeVisible())
    await label('notification', main(page).getByText('Attendance follow-up for Jonah').locator('xpath=ancestor::*[3]'))
  })
  await scene('3.6-learner', 'jonah', {}, async page => {
    await page.goto('/announcements?tab=inbox'); await page.waitForLoadState('networkidle')
    current.labels['jonah inbox'] = norm(await main(page).innerText()).slice(0, 400)
    await check('Jonah is not notified', () => expect(main(page).getByText(/attendance|missed/i)).toHaveCount(0))
  })
  // 4.4 Observer 1: read-only attendance; no staff actions; no observer notifications (school setting off)
  await scene('4.4', 'observer1', {}, async page => {
    const gate = page.getByRole('button', { name: 'Agree and continue' })
    if (await gate.isVisible().catch(() => false)) await gate.click()
    await page.getByRole('link', { name: /Spring Cohort/ }).first().click()
    await main(page).getByRole('link', { name: 'Attendance', exact: true }).click()
    await page.waitForURL('**/attendance')
    await main(page).getByText('Attendance: 3 missed (limit 3)').waitFor()
    await label('attendance summary', main(page))
    await check('Jonah flagged 3 of 3', () => expect(main(page).getByText('Attendance: 3 missed (limit 3)')).toBeVisible())
    await check('no staff actions', async () => {
      const controls = await main(page).locator('button, a').allInnerTexts()
      const extra = controls.map(norm).filter(t => t && !/^(Back to cohort overview|Jonah|Mira|Priya|Teo)$/.test(t))
      if (extra.length) throw new Error(extra.join(', '))
    })
    await check('header says View only', () => expect(page.locator('header').first()).toContainText('View only'))
    await shot(page, '4.4-observer-attendance')
    await main(page).getByText('Jonah', { exact: true }).first().click()
    await page.waitForTimeout(800)
    await label('observer learner view', main(page))
    await shot(page, '4.4-observer-jonah')
  })
  // 4.5 The attendance columns in Spring Cohort's grades CSV (observer download)
  await scene('4.5', 'observer1', {}, async page => {
    await page.goto(`/cohorts/${live}/grading`); await page.waitForLoadState('networkidle')
    const pending = page.waitForEvent('download')
    await button(page, 'Download grades CSV').click()
    const file = path.join(out, '4.5-spring.csv')
    await (await pending).saveAs(file)
    const text = fs.readFileSync(file, 'utf8')
    const lines = text.replace(/^﻿/, '').split(/\r?\n/)
    current.labels['header'] = lines[0]
    for (const c of ['absences', 'lates', 'excused', 'attendance_sessions_taken', 'at_or_over_attendance_threshold']) {
      await check(`column ${c}`, async () => { if (!lines[0].split(',').includes(c)) throw new Error('missing') })
    }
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
