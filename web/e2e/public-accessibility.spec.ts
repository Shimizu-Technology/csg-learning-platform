import AxeBuilder from '@axe-core/playwright'
import { expect, test, type Page } from '@playwright/test'

const publicRoutes = [
  { path: '/', heading: /Your course, your questions, and your progress/i },
  { path: '/sign-in', heading: /Sign in and pick up where you left off/i },
  { path: '/sign-up', heading: /Create your account/i },
  { path: '/terms', heading: /Terms and Community Guidelines/i },
  { path: '/support', heading: /^Hafa Class support$/ },
]

async function expectNoSeriousAccessibilityViolations(page: Page) {
  const results = await new AxeBuilder({ page })
    .withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'])
    .analyze()

  const seriousViolations = results.violations.filter(
    ({ impact }) => impact === 'serious' || impact === 'critical',
  )

  expect(
    seriousViolations,
    seriousViolations
      .map(({ id, help, nodes }) => `${id}: ${help} (${nodes.length} node${nodes.length === 1 ? '' : 's'})`)
      .join('\n'),
  ).toEqual([])
}

for (const route of publicRoutes) {
  for (const colorScheme of ['light', 'dark'] as const) {
    test(`${route.path} has no serious WCAG violations in ${colorScheme} @accessibility`, async ({ page }) => {
      await page.emulateMedia({ colorScheme })
      await page.goto(route.path)
      await expect(page.locator('html')).toHaveAttribute('data-theme', colorScheme)
      await expect(page.getByRole('heading', { level: 1, name: route.heading })).toBeVisible()
      await expectNoSeriousAccessibilityViolations(page)
    })
  }
}

test('the theme is applied before the app bundle runs, so there is no flash @accessibility', async ({ page }) => {
  // With every script bundle blocked, only the inline index.html script can set the theme.
  await page.route('**/*.{js,tsx,ts}', (route) => route.abort())
  await page.emulateMedia({ colorScheme: 'dark' })
  await page.goto('/sign-in')
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
  await expect(page.locator('meta[name="theme-color"]')).toHaveAttribute('content', '#11100d')
  expect(await page.evaluate(() => getComputedStyle(document.documentElement).backgroundColor)).toBe('rgb(17, 16, 13)')

  // A saved Light choice wins over a dark OS.
  await page.addInitScript(() => localStorage.setItem('csg-learn:theme', 'light'))
  await page.goto('/dashboard')
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light')
  await expect(page.locator('meta[name="theme-color"]')).toHaveAttribute('content', '#ffffff')
})

test('the public footer switches the theme, remembers it, and follows the OS on System @accessibility', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'light' })
  await page.goto('/terms')
  const theme = page.getByRole('group', { name: 'Theme' })
  await theme.getByRole('button', { name: 'Dark' }).click()
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
  await expect(theme.getByRole('button', { name: 'Dark' })).toHaveAttribute('aria-pressed', 'true')
  await expectNoSeriousAccessibilityViolations(page)
  await page.reload()
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
  await page.getByRole('group', { name: 'Theme' }).getByRole('button', { name: 'System' }).click()
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light')
  await page.emulateMedia({ colorScheme: 'dark' })
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
})

test('reduced motion leaves nothing animating after a page change @accessibility', async ({ page }) => {
  await page.emulateMedia({ reducedMotion: 'reduce' })
  await page.goto('/')
  await page.getByRole('link', { name: 'Terms' }).first().click()
  await expect(page.getByRole('heading', { level: 1, name: publicRoutes[3].heading })).toBeVisible()
  expect(await page.evaluate(() => document.getAnimations().filter((animation) => animation.playState === 'running').length)).toBe(0)
})

test('public navigation remains keyboard operable @accessibility', async ({ page }) => {
  await page.goto('/')
  await expect(page.getByRole('heading', { level: 1, name: publicRoutes[0].heading })).toBeVisible()

  await page.keyboard.press('Tab')
  await expect(page.getByRole('link', { name: 'Skip to content' })).toBeFocused()
  await page.keyboard.press('Tab')
  await expect(page.getByRole('link', { name: 'Hafa Class home' })).toBeFocused()
  await page.keyboard.press('Tab')
  await expect(page.getByRole('link', { name: 'Sign in', exact: true }).first()).toBeFocused()
})

test('the landing makes the invitation path obvious and never scrolls sideways', async ({ page }) => {
  for (const width of [320, 390]) {
    await page.setViewportSize({ width, height: 800 })
    await page.goto('/')
    await expect(page.getByRole('link', { name: 'I have an invitation' }).first()).toBeVisible()
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)
    expect(overflow, `horizontal overflow at ${width}px`).toBeLessThanOrEqual(0)
    const header = page.locator('header').first()
    expect((await header.boundingBox())!.height, `header wraps at ${width}px`).toBeLessThanOrEqual(80)
  }
})

test('the shared public footer shows every link, on one row from tablet width up, and never scrolls sideways', async ({ page }) => {
  for (const path of ['/support', '/privacy', '/account-deletion', '/sign-in']) {
    for (const width of [1440, 1280, 1024, 768, 640, 390, 320]) {
      await page.setViewportSize({ width, height: 800 })
      await page.goto(path)
      await expect(page.locator('footer nav[aria-label="Footer"]')).toBeVisible()

      const metrics = await page.evaluate(() => {
        const nav = document.querySelector<HTMLElement>('footer nav[aria-label="Footer"]')!
        const theme = document.querySelector<HTMLElement>('footer [role="group"][aria-label="Theme"]')!
        const links = Array.from(nav.querySelectorAll<HTMLElement>('a')).map((el) => {
          const rect = el.getBoundingClientRect()
          return { text: el.textContent?.trim(), left: rect.left, right: rect.right, top: rect.top, height: rect.height, centerY: rect.top + rect.height / 2 }
        })
        const buttons = Array.from(theme.querySelectorAll<HTMLElement>('button')).map((el) => {
          const rect = el.getBoundingClientRect()
          return { text: el.textContent?.trim(), top: rect.top, height: rect.height, centerY: rect.top + rect.height / 2 }
        })
        const navRect = nav.getBoundingClientRect()
        const themeRect = theme.getBoundingClientRect()
        return {
          pageOverflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
          navOverflow: nav.scrollWidth - nav.clientWidth,
          navCenterY: navRect.top + navRect.height / 2,
          themeCenterY: themeRect.top + themeRect.height / 2,
          links,
          buttons,
        }
      })

      expect(metrics.pageOverflow, `${path} page horizontal overflow at ${width}px`).toBeLessThanOrEqual(0)
      expect(metrics.links.length, `${path} footer link count at ${width}px`).toBe(4)
      expect(metrics.buttons.length, `${path} theme button count at ${width}px`).toBe(3)

      // On phones the school's site has its own row above Privacy, Terms and Support.
      const sameRow = width < 640 ? metrics.links.slice(1) : metrics.links
      for (const link of sameRow) {
        expect(Math.abs(link.centerY - sameRow[0].centerY), `${path} footer link "${link.text}" wrapped at ${width}px`).toBeLessThanOrEqual(2)
      }
      if (width < 640) {
        expect(metrics.links[0].top + metrics.links[0].height, `${path} site link not above the others at ${width}px`).toBeLessThanOrEqual(sameRow[0].top)
      }
      for (const link of metrics.links) {
        expect(link.left, `${path} footer link "${link.text}" cut off at ${width}px`).toBeGreaterThanOrEqual(0)
        expect(link.right, `${path} footer link "${link.text}" cut off at ${width}px`).toBeLessThanOrEqual(width)
        expect(link.height, `${path} footer link "${link.text}" height at ${width}px`).toBeGreaterThanOrEqual(44)
        expect(link.height, `${path} footer link "${link.text}" multi-line height at ${width}px`).toBeLessThanOrEqual(52)
      }

      const firstBtnY = metrics.buttons[0].centerY
      for (const btn of metrics.buttons) {
        expect(Math.abs(btn.centerY - firstBtnY), `${path} theme button "${btn.text}" wrapped at ${width}px`).toBeLessThanOrEqual(2)
        if (width < 1024) {
          expect(btn.height, `${path} theme button "${btn.text}" touch height at ${width}px`).toBeGreaterThanOrEqual(44)
        }
      }

      if (width >= 768) {
        expect(Math.abs(metrics.navCenterY - metrics.themeCenterY), `${path} footer nav and theme pill misaligned at ${width}px`).toBeLessThanOrEqual(4)
      }
      expect(metrics.navOverflow, `${path} footer nav clipped at ${width}px`).toBeLessThanOrEqual(1)
    }
  }
})

test('the shared public footer holds large text and a long school address', async ({ page }) => {
  const host = 'learning.a-school-with-a-very-long-name-for-its-website.example.edu'
  // Breakpoints are in rem, so at 200% text a real browser keeps the phone layout on wider screens.
  // Setting the root size by script does not move them, so large text is checked at phone widths only.
  const cases = [
    ...[320, 390].map((width) => ({ width, rootPx: 32, host: null })),
    ...[320, 390, 640, 768].map((width) => ({ width, rootPx: 16, host })),
  ]
  for (const { width, rootPx, host } of cases) {
    await page.setViewportSize({ width, height: 800 })
    await page.goto('/support')
    await expect(page.locator('footer nav[aria-label="Footer"]')).toBeVisible()
    const result = await page.evaluate(({ rootPx, host }) => {
      document.documentElement.style.fontSize = `${rootPx}px`
      const nav = document.querySelector<HTMLElement>('footer nav[aria-label="Footer"]')!
      if (host) nav.querySelector('a span')!.textContent = host
      const links = Array.from(nav.querySelectorAll<HTMLElement>('a'))
      const theme = document.querySelector('footer [role="group"][aria-label="Theme"]')!.getBoundingClientRect()
      return {
        navOverflow: nav.scrollWidth - nav.clientWidth,
        spilling: links.filter((el) => el.scrollWidth > el.clientWidth || el.scrollHeight > el.clientHeight).map((el) => el.textContent),
        underTheme: links.filter((el) => {
          const rect = el.getBoundingClientRect()
          return rect.right > theme.left && rect.left < theme.right && rect.bottom > theme.top && rect.top < theme.bottom
        }).map((el) => el.textContent),
        pageRowTops: new Set(links.slice(1).map((el) => Math.round(el.getBoundingClientRect().top))).size,
      }
    }, { rootPx, host })
    const at = `at ${width}px with ${host ? 'a long address' : '200% text'}`
    expect(result.navOverflow, `footer nav overflows ${at}`).toBeLessThanOrEqual(1)
    expect(result.spilling, `label spills out of its link ${at}`).toEqual([])
    expect(result.underTheme, `link overlaps the theme switch ${at}`).toEqual([])
    if (host) expect(result.pageRowTops, `Privacy, Terms and Support split up ${at}`).toBe(1)
  }
})

test('Clerk invitation links open the sign-up page with the ticket', async ({ page }) => {
  await page.goto('/?__clerk_ticket=example_ticket&__clerk_status=sign_up')
  await expect(page).toHaveURL(/\/sign-up\?__clerk_ticket=example_ticket/)
  await expect(page.getByRole('heading', { level: 1, name: /Accept your invitation/i })).toBeVisible()
})

test('the signed-out landing does not download analytics or markdown', async ({ page }) => {
  const scripts: string[] = []
  page.on('request', (request) => {
    if (request.resourceType() === 'script') scripts.push(new URL(request.url()).pathname)
  })
  await page.goto('/', { waitUntil: 'networkidle' })
  expect(scripts.filter((path) => /vendor-(analytics|markdown)/.test(path))).toEqual([])
  await expect(page.locator('html')).toHaveAttribute('data-surface', 'public')
  await expect(page.locator('meta[name="theme-color"]')).toHaveAttribute('content', '#faf7f0')
})
