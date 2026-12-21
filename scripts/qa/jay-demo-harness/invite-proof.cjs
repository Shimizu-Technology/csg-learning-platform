// Scene 4.1 invite proof (Dec 3). Admin 1 adds one learner with "Send invite email" on and
// records the toast, the POST exchanges and screenshots.
// Usage: node invite-proof.cjs <email> <label>   (writes evidence/invite-proof-20261203/<label>-*)
// Works in Clerk mode (real development sign-in) and --offline mode (QA cookie sign-in).
const fs = require('node:fs')
const path = require('node:path')
const repo = path.resolve(__dirname, '../../wt-jay-harness')
const { chromium, expect } = require(path.join(repo, 'web/node_modules/@playwright/test'))
const local = path.join(repo, '.qa-local/jay')
const fixture = JSON.parse(fs.readFileSync(path.join(local, 'fixture.json')))
const run = JSON.parse(fs.readFileSync(path.join(local, 'run.json')))
const clerk = run.mode === 'clerk' ? JSON.parse(fs.readFileSync(path.join(local, 'clerk.json'))) : null
const baseURL = 'http://127.0.0.1:5177'
const [email, label] = process.argv.slice(2)
if (!email || !label) throw new Error('Usage: node invite-proof.cjs <email> <label>')
const out = path.join(__dirname, 'evidence/invite-proof-20261203')
fs.mkdirSync(out, { recursive: true })
const timeout = 15000
const redact = (text) => clerk ? String(text).replaceAll(clerk.password, '[redacted]') : String(text)

;(async () => {
  const browser = await chromium.launch({ headless: true })
  const context = await browser.newContext({ baseURL, timezoneId: 'America/Chicago', viewport: { width: 1280, height: 800 },
    serviceWorkers: 'block', reducedMotion: 'reduce' })
  await context.route('**/*', route => {
    const url = new URL(route.request().url())
    const host = url.hostname
    const allowed = url.origin === baseURL || (clerk && (url.origin === clerk.issuer || host === 'clerk.com' || host.endsWith('.clerk.com') ||
      host === 'clerk.dev' || host.endsWith('.clerk.dev') || host === 'challenges.cloudflare.com' || host === 'cdn.jsdelivr.net'))
    return allowed ? route.continue() : route.abort()
  })
  const page = await context.newPage()
  page.setDefaultTimeout(timeout)
  const report = { label, email, mode: run.mode, invite_mode: run.invite_mode ?? null, invite_mail: run.invite_mail ?? null,
    started: new Date().toISOString(), exchanges: [] }
  const pending = []
  page.on('response', response => {
    const request = response.request()
    const endpoint = new URL(response.url()).pathname
    if (request.method() !== 'POST' || !/\/api\/v1\/(users|cohorts\/\d+\/enrollments)$/.test(endpoint)) return
    pending.push((async () => {
      const headers = await response.allHeaders()
      report.exchanges.push({ method: 'POST', path: endpoint, school: (await request.allHeaders())['x-school-slug'],
        request: request.postDataJSON(), status: response.status(), request_id: headers['x-request-id'],
        response: await response.json().catch(() => null) })
    })())
  })
  try {
    const person = fixture.personas.admin1
    if (clerk) {
      await page.goto('/sign-in')
      await page.locator('input[name="identifier"]').fill(person.email)
      const password = page.locator('input[name="password"]')
      const next = page.getByRole('button', { name: /^Continue$/ }).first()
      if (!(await password.isVisible())) await next.click()
      await password.fill(clerk.password)
      await next.click()
      const code = page.locator('input[autocomplete="one-time-code"]').first()
      await Promise.race([page.waitForURL(url => !url.pathname.startsWith('/sign-in')), code.waitFor()])
      if (await code.isVisible()) await code.pressSequentially('424242')
    } else {
      const part = obj => Buffer.from(JSON.stringify(obj)).toString('base64url')
      const cookie = `${part({ alg: 'none' })}.${part({ sub: 'qa_demo_admin', exp: Date.now() / 1000 + 86400 })}.qa`
      await context.addCookies([{ name: '__session', value: cookie, url: baseURL }])
      await page.goto(`/dashboard?qa_user=${person.id}`)
    }
    await expect(page).toHaveTitle(/Actualize/, { timeout })
    report.signed_in_as = person.email
    await page.goto(`/admin/cohorts/${fixture.cohort}?tab=students`)
    await page.getByRole('button', { name: /^Add student$/ }).first().click()
    const form = page.locator('form').filter({ has: page.getByLabel(/Email address/) })
    await expect(form.getByLabel('Send invite email')).toBeChecked()
    await form.getByLabel(/Email address/).fill(email)
    await page.screenshot({ path: path.join(out, `${label}-form.png`) })
    await form.getByRole('button', { name: /^Add student$/ }).click()
    // ToastContext: role="status" for success, role="alert" for errors; each stays 4.5 s.
    const toast = page.locator('[role="status"], [role="alert"]').filter({ hasText: email }).first()
    await expect(toast).toBeVisible()
    report.toast = (await toast.innerText()).replace(/\s+/g, ' ').trim()
    report.toast_type = (await toast.getAttribute('role')) === 'status' ? 'success' : 'error'
    await page.screenshot({ path: path.join(out, `${label}-toast.png`) })
    await toast.screenshot({ path: path.join(out, `${label}-toast-zoom.png`) })
    await Promise.all(pending)
    report.success_toast = report.toast === `Added ${email} to cohort`
  } catch (error) {
    report.error = redact(error.message).split('\n').slice(0, 8).join('\n')
    await page.screenshot({ path: path.join(out, `${label}-error.png`) }).catch(() => {})
  } finally {
    await Promise.all(pending)
    report.finished = new Date().toISOString()
    fs.writeFileSync(path.join(out, `${label}-exchange.json`), redact(JSON.stringify(report, null, 2)))
    console.log(JSON.stringify({ label, toast: report.toast, toast_type: report.toast_type, success_toast: report.success_toast,
      statuses: report.exchanges.map(e => `${e.path} ${e.status}`), invitation: report.exchanges.find(e => e.response?.invitation)?.response?.invitation,
      error: report.error }, null, 2))
    await context.close()
    await browser.close()
  }
})()
