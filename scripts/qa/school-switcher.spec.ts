import { execFileSync } from 'node:child_process'
import { test, expect, type Page } from '../../web/node_modules/@playwright/test/index.mjs'

const otherSchool = 'Pacific Demo School'
const csg = 'Code School of Guam'

function updateFixture(action: 'pause' | 'restore') {
  const { QA_DATABASE, DATABASE_URL, PRIMARY_DATABASE_URL } = process.env
  console.log(`DATABASE_URL=${DATABASE_URL}\nPRIMARY_DATABASE_URL=${PRIMARY_DATABASE_URL}`)
  if (!QA_DATABASE || !/^csg_qa_[a-z0-9_]+$/.test(QA_DATABASE) || DATABASE_URL !== `postgresql://localhost/${QA_DATABASE}` || PRIMARY_DATABASE_URL !== DATABASE_URL) {
    throw new Error('Invalid QA fixture database')
  }
  execFileSync('bundle', ['exec', 'ruby', '../scripts/qa/school-switcher-fixtures.rb', action], { cwd: 'api', stdio: 'inherit' })
}

async function openAccount(page: Page) {
  if (page.viewportSize()!.width === 390) await page.getByRole('button', { name: 'More navigation' }).click()
  const trigger = page.getByRole('button', { name: /QA Program/i })
  await expect(trigger).toBeVisible()
  await trigger.focus()
  await page.keyboard.press('Enter')
  await expect(page.getByRole('menu', { name: 'Account' })).toBeVisible()
  return trigger
}

test('real school session and account switch', async ({ page }, info) => {
  test.skip(process.env.QA_SCHOOL_SWITCHER !== 'on')
  const shot = (name: string) => page.screenshot({ path: `.qa-local/screens/${info.project.name}-${name}.png`, animations: 'disabled' })
  await page.goto('/dashboard?qa_user=3', { waitUntil: 'domcontentloaded' })
  await expect(page.getByRole('heading', { name: 'Choose a school' })).toBeVisible({ timeout: 25_000 })
  await expect(page.getByRole('list', { name: 'Your schools' }).getByRole('listitem')).toHaveCount(2)
  await expect(page.getByRole('button', { name: otherSchool })).toBeVisible()
  await shot('picker')
  await page.evaluate(() => { Reflect.set(window, 'qaPageIdentity', 'original-document') })
  const chooseCsg = page.waitForResponse(response => response.url().endsWith('/api/v1/sessions') && response.request().headers()['x-school-slug'] === 'csg')
  await page.getByRole('button', { name: csg }).focus()
  await page.keyboard.press('Enter')
  expect((await chooseCsg).status()).toBe(200)
  const trigger = await openAccount(page)
  await expect(page.getByRole('menuitem', { name: 'Profile and settings' })).toBeFocused()
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowDown')
  const item = page.getByRole('menuitem', { name: 'Switch school' })
  await expect(item).toBeFocused()
  await shot('account-menu')
  await page.keyboard.press('Enter')
  let dialog = page.getByRole('dialog', { name: 'Switch school' })
  await expect(dialog.getByRole('button', { name: otherSchool })).toBeFocused()
  await expect(dialog.getByRole('button', { name: new RegExp(csg) })).toHaveAttribute('aria-current', 'true')
  await shot('switcher')
  for (let i = 0; i < 4; i += 1) {
    await page.keyboard.press('Tab')
    // Native dialog can move to browser chrome between cycles. Focus never reaches the app below.
    expect(await page.evaluate(() => document.activeElement === document.body || !!document.activeElement?.closest('dialog[open]'))).toBe(true)
  }
  await page.keyboard.press('Escape')
  await expect(dialog).toHaveCount(0)
  await expect(trigger).toBeFocused()
  await page.keyboard.press('Enter')
  await item.click()

  // Pause the synthetic membership after opening the menu. Rails rejects the stale choice.
  updateFixture('pause')
  try {
    await dialog.getByRole('button', { name: otherSchool }).click()
    await expect(dialog.getByRole('alert')).toHaveText('School access required')
    await expect(dialog.getByRole('button', { name: otherSchool })).toHaveCount(0)
  } finally {
    updateFixture('restore')
  }
  await expect(dialog.getByRole('button', { name: new RegExp(csg) })).toHaveAttribute('aria-current', 'true')
  expect(await page.evaluate(() => localStorage.getItem('csg-learn:school-selection:qa_3'))).toBe('csg')
  // A fresh session sees the restored membership. The stale choice stays gone in the old dialog.
  await page.goto('/profile', { waitUntil: 'domcontentloaded' })
  await openAccount(page)
  await item.click()
  await page.evaluate(() => {
    localStorage.setItem('csg-api-cache:clerk:qa_3:/legacy-test', 'legacy')
    Reflect.set(window, 'qaPageIdentity', 'original-document')
  })
  const chooseOther = page.waitForResponse(response => response.url().endsWith('/api/v1/sessions') && response.request().headers()['x-school-slug'] === 'pacific-demo')
  await dialog.getByRole('button', { name: otherSchool }).click()
  const otherSession = await chooseOther
  expect(otherSession.status()).toBe(200)
  expect((await otherSession.json()).user.community_policy).toMatchObject({
    version: 'qa-pacific-demo-v1',
    accepted: false,
    privacy_url: 'https://example.invalid/privacy',
    terms_url: 'https://example.invalid/terms',
    deletion_url: 'https://example.invalid/account-deletion',
  })

  await expect(page).toHaveURL(/\/dashboard$/)
  const gateTitle = page.getByRole('heading', { name: 'Before class: our community guidelines' })
  await expect(gateTitle).toBeVisible()
  await expect(page.getByRole('banner').getByText(otherSchool)).toBeVisible()
  await expect(page.locator('html')).toHaveAttribute('data-school-brand', 'school')
  expect(await page.evaluate(() => Reflect.get(window, 'qaPageIdentity'))).toBe('original-document')
  expect(await page.evaluate(() => localStorage.getItem('csg-api-cache:clerk:qa_3:/legacy-test'))).toBe('legacy')
  expect(await page.evaluate(() => localStorage.getItem('csg-learn:school-selection:qa_3'))).toBe('pacific-demo')
  await shot('new-brand')

  const restored = page.waitForResponse(response => response.url().endsWith('/api/v1/sessions') && response.request().headers()['x-school-slug'] === 'pacific-demo')
  await page.reload({ waitUntil: 'domcontentloaded' })
  expect((await restored).status()).toBe(200)
  await expect(gateTitle).toBeVisible()
  await page.getByRole('button', { name: 'Switch school' }).click()
  dialog = page.getByRole('dialog', { name: 'Switch school' })
  await dialog.getByRole('button', { name: csg }).click()
  await expect(page.getByRole('heading', { name: 'Before class: our community guidelines' })).toHaveCount(0)
  await expect(page.locator('html')).not.toHaveAttribute('data-school-brand', 'school')
  expect(await page.evaluate(() => localStorage.getItem('csg-learn:school-selection:qa_3'))).toBe('csg')
})

test('explicitly activated CSG loads the seeded learner session', async ({ page }) => {
  test.skip(process.env.QA_SCHOOL_SWITCHER !== 'csg')
  const response = page.waitForResponse(res => res.url().endsWith('/api/v1/sessions'))
  await page.goto('/dashboard?qa_user=3', { waitUntil: 'domcontentloaded' })
  const session = await response
  expect(session.status()).toBe(200)
  expect(await session.json()).toMatchObject({
    school: { slug: 'csg' },
    schools: [{ slug: 'csg' }],
    user: { id: 3, role: 'student', community_policy: { accepted: true } },
    enrollments: [{ cohort: { name: 'QA Program' }, status: 'active' }],
  })
  await openAccount(page)
})

test('flag-off CSG account menu', async ({ page }, info) => {
  test.skip(process.env.QA_SCHOOL_SWITCHER !== 'off')
  const response = page.waitForResponse(res => res.url().endsWith('/api/v1/sessions'))
  await page.goto('/dashboard?qa_user=3', { waitUntil: 'domcontentloaded' })
  expect((await (await response).json()).schools).toBeUndefined()
  await expect(page.getByRole('heading', { name: 'Choose a school' })).toHaveCount(0)
  await openAccount(page)
  const menu = page.getByRole('menu', { name: 'Account' })
  await expect(menu.getByRole('menuitem')).toHaveText(['Profile and settings', 'Sign-in and security', 'Sign out'])
  await expect(menu.getByRole('menuitemradio')).toHaveText(['Light', 'Dark', 'System'])
  await expect(page.locator('html')).not.toHaveAttribute('data-school-brand', 'school')
  await page.screenshot({ path: `.qa-local/screens/${info.project.name}-flag-off.png`, animations: 'disabled' })
})
