import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { test, expect, type Locator, type Page } from '../../web/node_modules/@playwright/test/index.mjs'

const harness = JSON.parse(readFileSync(new URL('../../.qa-local/state.json', import.meta.url), 'utf8')) as { database: string }
const evidenceDir = process.env.QA_EVIDENCE_DIR || join(homedir(), 'work', 'evidence', 'csg-courses-learn-p104')
mkdirSync(evidenceDir, { recursive: true })

function runFixture(action = 'reset') {
  const output = execFileSync('bundle', ['exec', 'ruby', '../scripts/qa/purchase-terms-fixtures.rb', action], {
    cwd: new URL('../../api/', import.meta.url).pathname,
    env: { ...process.env, PARALLEL_WORKERS: '1', DATABASE_URL: `postgresql://localhost/${harness.database}` },
    encoding: 'utf8',
  })
  return JSON.parse(output)
}

async function noOverflow(page: Page) {
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)
  expect(overflow).toBeLessThanOrEqual(1)
}

async function touchTarget(locator: Locator) {
  const box = await locator.boundingBox()
  expect(box?.height ?? 0).toBeGreaterThanOrEqual(44)
  expect(box?.width ?? 0).toBeGreaterThanOrEqual(44)
}

test('buyer purchase terms flow: tap count, back/reload, resume, expired renewal, loading/error states, and staff settings', async ({ page }, info) => {
  test.setTimeout(120_000)
  const width = info.project.use.viewport!.width
  const tag = width <= 430 ? '390' : '1280'
  const fixture = runFixture('reset') as { cohort_id: number; slug: string; buyer_id: number; version: string }

  await page.route('https://checkout.stripe.test/**', async (route) => {
    await route.fulfill({
      status: 200,
      contentType: 'text/html',
      body: '<!doctype html><html><body style="font-family:system-ui;padding:24px"><h1>Stubbed Stripe Checkout</h1><p>Local QA hosted checkout placeholder. No real Stripe call.</p></body></html>',
    })
  })
  await page.route('https://example.invalid/**', (route) => route.abort())

  await test.step('first-try buyer path from catalog reaches Stripe in 7 taps with every action counted', async () => {
    let taps = 0
    await page.goto(`/courses?qa_user=${fixture.buyer_id}`)
    const viewLink = page.getByRole('link', { name: 'View course' }).first()
    await expect(viewLink).toBeVisible({ timeout: 15_000 })
    await touchTarget(viewLink)
    await noOverflow(page)

    // Tap 1: Open course page from catalog.
    taps += 1
    await viewLink.click()
    await expect(page.getByRole('heading', { level: 1, name: 'Focused Programming Basics' })).toBeVisible()

    // Tap 2: Start enrollment from course page.
    const enrollBtn = page.getByRole('button', { name: /Continue to enrollment/i })
    await expect(enrollBtn).toBeVisible()
    await touchTarget(enrollBtn)
    taps += 1
    await enrollBtn.click()

    // Step 1: Community Guidelines gate.
    await expect(page.getByRole('heading', { name: /Before class: our community guidelines/i })).toBeVisible()
    await noOverflow(page)
    await page.screenshot({ path: join(evidenceDir, `01-community-guidelines-${tag}.png`), fullPage: true })
    const guidelinesLabel = page.locator('label', { hasText: /I agree to the terms and community guidelines/i })
    await touchTarget(guidelinesLabel)
    const agreeBtn = page.getByRole('button', { name: 'Agree and continue' })
    await expect(agreeBtn).toBeDisabled()
    await touchTarget(agreeBtn)

    // Tap 3: Tick Community Guidelines.
    taps += 1
    await guidelinesLabel.click()
    await expect(agreeBtn).toBeEnabled()

    // Tap 4: Agree and continue -> advances automatically to Purchase Terms with no error.
    taps += 1
    await agreeBtn.click()
    const termsHeading = page.getByRole('heading', { name: 'Review course terms' })
    await expect(termsHeading).toBeVisible()
    await expect(termsHeading).toBeFocused()
    await expect(page.getByText(/Placeholder terms v1\./)).toBeVisible()
    await expect(page.locator('[role="alert"]')).toHaveCount(0)
    await noOverflow(page)

    const termsLabel = page.locator('label', { hasText: "I've read these terms and the refund rule, and I agree." })
    const adultLabel = page.locator('label', { hasText: "I'm 18 or older." })
    const termsBox = termsLabel.locator('input[type="checkbox"]')
    const adultBox = adultLabel.locator('input[type="checkbox"]')
    const checkoutBtn = page.getByRole('button', { name: /Continue to secure checkout/i })

    await expect(termsBox).not.toBeChecked()
    await expect(adultBox).not.toBeChecked()
    await expect(checkoutBtn).toBeDisabled()
    await touchTarget(termsLabel)
    await touchTarget(adultLabel)
    await touchTarget(checkoutBtn)
    await page.screenshot({ path: join(evidenceDir, `02-purchase-terms-unticked-${tag}.png`), fullPage: true })

    // Taps 5, 6, 7: Tick both boxes and continue to stubbed Stripe.
    taps += 1
    await termsLabel.click()
    taps += 1
    await adultLabel.click()
    await expect(checkoutBtn).toBeEnabled()
    await page.screenshot({ path: join(evidenceDir, `03-purchase-terms-checked-${tag}.png`), fullPage: true })

    taps += 1
    await checkoutBtn.click()
    await expect(page.getByRole('heading', { name: 'Stubbed Stripe Checkout' })).toBeVisible({ timeout: 15_000 })
    await page.screenshot({ path: join(evidenceDir, `04-stubbed-stripe-${tag}.png`), fullPage: true })

    // 7 taps from catalog -> View course -> Stripe (6 taps starting on course page).
    expect(taps).toBe(7)
    console.log(`[QA ${tag}px] First-try taps from /courses catalog (with Community Guidelines): ${taps} (6 from course page)`)
  })

  await test.step('two-tab conflict shows open-checkout notice instead of redirecting under newer terms', async () => {
    const v2 = runFixture('update_terms_v2') as { cohort_id: number; purchase_id: number; version: string; recorded_version: string }
    expect(v2.recorded_version).toBe(fixture.version)
    expect(v2.version).not.toBe(fixture.version)

    // Simulate a second tab that opened ?checkout=terms before pending purchases included the open V1 attempt.
    let hidePendingOnce = true
    const pendingHandler = async (route: import('../../web/node_modules/@playwright/test/index.mjs').Route) => {
      if (route.request().method() === 'GET' && hidePendingOnce) {
        hidePendingOnce = false
        await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ purchases: [] }) })
        return
      }
      await route.continue()
    }
    await page.route('**/api/v1/course_checkouts', pendingHandler)

    await page.goto(`/courses/${fixture.slug}?checkout=terms&qa_user=${fixture.buyer_id}`)
    await expect(page.getByRole('heading', { name: 'Review course terms' })).toBeVisible({ timeout: 15_000 })
    await expect(page.getByText(/Placeholder terms v2 \(updated\)\./)).toBeVisible()

    await page.locator('label', { hasText: "I've read these terms and the refund rule, and I agree." }).click()
    await page.locator('label', { hasText: "I'm 18 or older." }).click()
    await page.getByRole('button', { name: /Continue to secure checkout/i }).click()

    await expect(page.getByText('You already have a checkout open. It uses the terms you agreed to when you started it.')).toBeVisible({ timeout: 15_000 })
    const continueBtn = page.getByRole('button', { name: 'Continue checkout' })
    await expect(continueBtn).toBeVisible()
    await noOverflow(page)
    await page.screenshot({ path: join(evidenceDir, `08-open-checkout-conflict-${tag}.png`), fullPage: true })

    await continueBtn.click()
    await expect(page.getByRole('heading', { name: 'Stubbed Stripe Checkout' })).toBeVisible({ timeout: 15_000 })
    const afterConflictResume = runFixture('inspect_purchase') as { acceptance: { version: string } }
    expect(afterConflictResume.acceptance.version).toBe(fixture.version)
    await page.unroute('**/api/v1/course_checkouts', pendingHandler)
  })

  await test.step('resuming open accepted session skips re-prompt even after terms update; expired session requires new terms', async () => {
    const v2 = runFixture('inspect_purchase') as { purchase_id: number; acceptance: { version: string } }
    expect(v2.acceptance.version).toBe(fixture.version)

    // Open accepted session resumes without asking for terms again.
    await page.goto(`/courses/${fixture.slug}?checkout=return&purchase_id=${v2.purchase_id}&offering_id=${fixture.cohort_id}&qa_user=${fixture.buyer_id}`)
    const continueBtn = page.getByRole('button', { name: 'Continue checkout' })
    await expect(continueBtn).toBeVisible({ timeout: 15_000 })
    await expect(page.locator('input[type="checkbox"]')).toHaveCount(0)
    await continueBtn.click()
    await expect(page.getByRole('heading', { name: 'Stubbed Stripe Checkout' })).toBeVisible({ timeout: 15_000 })

    // Recorded acceptance still holds v1.
    const afterResume = runFixture('inspect_purchase') as { acceptance: { version: string } }
    expect(afterResume.acceptance.version).toBe(fixture.version)

    // Expire the session -> status page now requires accepting v2 with two unticked boxes.
    runFixture('expire_purchase')
    await page.goto(`/courses/${fixture.slug}?checkout=return&purchase_id=${v2.purchase_id}&offering_id=${fixture.cohort_id}&qa_user=${fixture.buyer_id}`)
    await expect(page.getByText('Before you continue: course terms')).toBeVisible({ timeout: 15_000 })
    await expect(page.getByText(/Placeholder terms v2 \(updated\)\./)).toBeVisible()
    await noOverflow(page)
    await page.screenshot({ path: join(evidenceDir, `05-status-expired-terms-${tag}.png`), fullPage: true })

    const termsLabel = page.locator('label', { hasText: "I've read these terms and the refund rule, and I agree." })
    const adultLabel = page.locator('label', { hasText: "I'm 18 or older." })
    const submitBtn = page.getByRole('button', { name: /Continue to secure checkout/i })
    await expect(submitBtn).toBeDisabled()
    await termsLabel.click()
    await adultLabel.click()
    await expect(submitBtn).toBeEnabled()
    await submitBtn.click()
    await expect(page.getByRole('heading', { name: 'Stubbed Stripe Checkout' })).toBeVisible({ timeout: 15_000 })

    const afterRenewal = runFixture('inspect_purchase') as { acceptance: { version: string; confirmed_adult: boolean; accepted_at: string } }
    expect(afterRenewal.acceptance.version).not.toBe(fixture.version)
    expect(afterRenewal.acceptance.confirmed_adult).toBe(true)
    expect(afterRenewal.acceptance.accepted_at).toBeTruthy()
  })

  await test.step('reload and Back recovery preserve the terms step with unticked checkboxes', async () => {
    runFixture('reset')
    await page.goto(`/courses/${fixture.slug}?qa_user=${fixture.buyer_id}`)
    await page.getByRole('button', { name: /Continue to enrollment/i }).click()
    await expect(page.getByRole('heading', { name: /Before class: our community guidelines/i })).toBeVisible({ timeout: 15_000 })
    await page.locator('label', { hasText: /I agree to the terms and community guidelines/i }).click()
    await page.getByRole('button', { name: 'Agree and continue' }).click()
    await expect(page.getByRole('heading', { name: 'Review course terms' })).toBeVisible({ timeout: 15_000 })

    const termsLabel = page.locator('label', { hasText: "I've read these terms and the refund rule, and I agree." })
    const adultLabel = page.locator('label', { hasText: "I'm 18 or older." })
    const termsBox = termsLabel.locator('input[type="checkbox"]')
    const adultBox = adultLabel.locator('input[type="checkbox"]')
    const checkoutBtn = page.getByRole('button', { name: /Continue to secure checkout/i })

    // Reload after ticking one box: stays on Review course terms, never re-asks Community Guidelines, resets ticks.
    await termsLabel.click()
    await expect(termsBox).toBeChecked()
    await expect(checkoutBtn).toBeDisabled()
    await page.reload()
    await expect(page.getByRole('heading', { name: 'Review course terms' })).toBeVisible({ timeout: 15_000 })
    await expect(termsBox).not.toBeChecked()
    await expect(adultBox).not.toBeChecked()
    await expect(checkoutBtn).toBeDisabled()

    // Going Back returns cleanly to the course page; re-entering starts unticked.
    await page.goBack()
    await expect(page.getByRole('heading', { level: 1, name: 'Focused Programming Basics' })).toBeVisible()
    await page.getByRole('button', { name: /Continue to enrollment/i }).click()
    await expect(page.getByRole('heading', { name: 'Review course terms' })).toBeVisible()
    await expect(termsBox).not.toBeChecked()
    await expect(adultBox).not.toBeChecked()
  })

  await test.step('loading, offering failure, and failed session load offer a way forward', async () => {
    runFixture('reset')
    // Offering load failure + loading state.
    let failOffering = true
    const offeringHandler = async (route: import('../../web/node_modules/@playwright/test/index.mjs').Route) => {
      if (failOffering) {
        await new Promise((resolve) => setTimeout(resolve, 250))
        await route.fulfill({ status: 400, contentType: 'application/json', body: JSON.stringify({ error: 'Temporarily unavailable' }) })
        return
      }
      await route.continue()
    }
    await page.route(`**/api/v1/course_offerings/${fixture.slug}`, offeringHandler)
    const gotoPromise = page.goto(`/courses/${fixture.slug}?checkout=terms&qa_user=${fixture.buyer_id}`)
    await expect(page.getByText('Loading course terms…')).toBeVisible({ timeout: 5_000 })
    await gotoPromise
    await expect(page.getByRole('heading', { name: /couldn't load course terms/i })).toBeVisible({ timeout: 15_000 })
    await noOverflow(page)
    await page.screenshot({ path: join(evidenceDir, `06-error-state-${tag}.png`), fullPage: true })
    failOffering = false
    await page.getByRole('button', { name: 'Try again' }).click()
    await expect(page.getByRole('heading', { name: /Before class: our community guidelines/i })).toBeVisible({ timeout: 15_000 })
    await page.unroute(`**/api/v1/course_offerings/${fixture.slug}`, offeringHandler)

    // Session load failure on ?checkout=terms does not hang on loading; Try again recovers via syncSession().
    let failSession = true
    const sessionHandler = async (route: import('../../web/node_modules/@playwright/test/index.mjs').Route) => {
      if (failSession) {
        await route.fulfill({ status: 400, contentType: 'application/json', body: JSON.stringify({ error: 'Could not connect to your CSG account. Check your connection and try again.' }) })
        return
      }
      await route.continue()
    }
    await page.route('**/api/v1/sessions', sessionHandler)
    await page.goto(`/courses/${fixture.slug}?checkout=terms&qa_user=${fixture.buyer_id}`)
    await expect(page.getByRole('heading', { name: /couldn't load course terms/i })).toBeVisible({ timeout: 15_000 })
    await expect(page.getByText('Loading course terms…')).toHaveCount(0)
    await expect(page.getByRole('alert')).toContainText('Could not connect to your CSG account')
    await noOverflow(page)
    await page.screenshot({ path: join(evidenceDir, `09-session-failed-${tag}.png`), fullPage: true })

    failSession = false
    await page.getByRole('button', { name: 'Try again' }).click()
    await expect(page.getByRole('heading', { name: /Before class: our community guidelines/i })).toBeVisible({ timeout: 15_000 })
    await page.unroute('**/api/v1/sessions', sessionHandler)
  })

  await test.step('staff course offering settings shows purchase terms editor and readiness', async () => {
    await page.goto(`/admin/cohorts/${fixture.cohort_id}/settings?qa_user=1`)
    const termsTextarea = page.locator('#offering-purchase-terms')
    await expect(termsTextarea).toBeVisible({ timeout: 15_000 })
    await expect(page.getByText('Ready: Course purchase terms written')).toBeVisible()
    await noOverflow(page)
    await termsTextarea.scrollIntoViewIfNeeded()
    await page.screenshot({ path: join(evidenceDir, `07-admin-offering-terms-${tag}.png`) })
  })
})
