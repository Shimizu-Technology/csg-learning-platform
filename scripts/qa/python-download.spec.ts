import { readFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { expect, test, type Locator, type Page } from '../../web/node_modules/@playwright/test/index.mjs'
import { checkedLifecycle } from './ownership.mjs'

// One fresh python-runner-fixture.rb lesson per run. Each project owns one of the four checked blocks.
const lesson = process.env.QA_PYTHON_LESSON
const session = process.env.DEV_LIFECYCLE_SESSION
const captureEvidence = process.env.QA_CAPTURE_DOWNLOAD === '1'
if (!lesson || !/^\/lessons\/\d+\?cohort_id=\d+&qa_user=3$/.test(lesson) || !session) {
  throw new Error('Set QA_PYTHON_LESSON to the printed fixture path and DEV_LIFECYCLE_SESSION to your session.')
}

async function localMonaco(page: Page) {
  await page.route('https://cdn.jsdelivr.net/npm/monaco-editor@0.55.1/min/vs/**', route => {
    const relative = new URL(route.request().url()).pathname.split('/min/vs/')[1]
    return route.fulfill({
      path: fileURLToPath(new URL('../../web/node_modules/monaco-editor/min/vs/' + relative, import.meta.url)),
      headers: { 'Access-Control-Allow-Origin': '*' },
    })
  })
}

async function readDownloadBytes(download: { path(): Promise<string | null>; createReadStream(): Promise<NodeJS.ReadableStream> }) {
  const filePath = await download.path()
  if (filePath) return readFile(filePath)
  const stream = await download.createReadStream()
  const chunks: Buffer[] = []
  for await (const chunk of stream) {
    chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk))
  }
  return Buffer.concat(chunks)
}

async function setTheme(page: Page, theme: 'light' | 'dark') {
  await page.emulateMedia({ colorScheme: theme })
  await page.evaluate((nextTheme) => {
    localStorage.removeItem('csg-learn:theme')
    document.documentElement.dataset.theme = nextTheme
    document.documentElement.style.colorScheme = nextTheme
  }, theme)
  await expect.poll(() => page.evaluate(() => document.documentElement.dataset.theme)).toBe(theme)
}

async function captureElementInBothThemes(page: Page, target: Locator, prefix: string, width: number) {
  const styleHandle = await page.addStyleTag({ content: 'header, nav, [data-reading-progress], .fixed.inset-x-0 { visibility: hidden !important; }' })
  const originalHeight = page.viewportSize()?.height ?? 844
  try {
    for (const theme of ['light', 'dark'] as const) {
      await setTheme(page, theme)
      await target.scrollIntoViewIfNeeded()
      const box = await target.boundingBox()
      if (box && box.height + 64 > originalHeight) {
        await page.setViewportSize({ width, height: Math.ceil(box.height + 64) })
        await target.scrollIntoViewIfNeeded()
      }
      const outputPath = fileURLToPath(new URL(`../../evidence/in-lesson-python/${prefix}-${width}-${theme}.png`, import.meta.url))
      await target.screenshot({ path: outputPath })
    }
  } finally {
    await styleHandle.evaluate((el) => el.remove()).catch(() => {})
    await setTheme(page, 'light')
    await page.setViewportSize({ width, height: originalHeight })
  }
}

async function failNextCreateObjectURL(page: Page) {
  await page.evaluate(() => {
    const original = URL.createObjectURL.bind(URL)
    let failed = false
    URL.createObjectURL = ((obj: Blob | MediaSource) => {
      if (!failed) {
        failed = true
        URL.createObjectURL = original
        throw new Error('Simulated download failure')
      }
      return original(obj)
    }) as typeof URL.createObjectURL
  })
}

test('Python Download saves unsaved editor code and passed submitted code with retry and draft survival', async ({ page }, info) => {
  test.setTimeout(120_000)
  const owner = `python-download-${info.project.name}`
  checkedLifecycle(session, 'claim', owner)
  try {
    const index = ['chromium-1280', 'chromium-390', 'webkit-1280', 'webkit-390'].indexOf(info.project.name)
    expect(index).toBeGreaterThanOrEqual(0)
    const filename = `practice${index + 1}.py`
    const isTouch = Boolean(info.project.use.hasTouch)
    const width = info.project.use.viewport?.width ?? 1280
    const shouldCapture = captureEvidence && info.project.name.startsWith('chromium-')

    const block = page.getByTestId('code-workspace').nth(index)
    const control = (id: string) => block.getByTestId(`code-workspace-${id}`)
    const tapOrClick = (locator: Locator) => (isTouch ? locator.tap() : locator.click())

    const editor = (action?: 'focus' | { paste: string }) => control('editor').evaluate((el, command) => {
      type Editor = {
        getDomNode(): HTMLElement
        focus(): void
        getValue(): string
        trigger(source: string, action: string, payload: { text: string }): void
      }
      const { monaco } = window as unknown as { monaco: { editor: { getEditors(): Editor[] } } }
      const current = monaco.editor.getEditors().find(item => el.contains(item.getDomNode()))
      if (!current) throw new Error('Missing exercise editor')
      if (command === 'focus') current.focus()
      else if (command) current.trigger('keyboard', 'paste', { text: command.paste })
      return current.getValue()
    }, action)

    const enterCode = async (value: string) => {
      await control('editor').locator('.monaco-editor').waitFor({ timeout: 15_000 })
      await editor('focus')
      await page.keyboard.press('ControlOrMeta+a')
      await editor({ paste: value })
      await expect.poll(() => editor()).toBe(value)
    }

    await localMonaco(page)
    await page.goto(lesson)
    await block.scrollIntoViewIfNeeded()
    await control('editor').locator('.monaco-editor').waitFor({ timeout: 30_000 })
    await expect(control('filename')).toHaveText(filename)

    const unsavedSource = `# Håfa Adai\ntotal = 3 + 4\nprint(total)\n`
    await enterCode(unsavedSource)
    if (shouldCapture) {
      await expect(control('status')).toHaveAttribute('data-run-state', 'idle', { timeout: 20_000 })
    }

    // 1. Open More (tap 1), verify order/labels/testids, capture More menu if requested, and download (tap 2).
    await tapOrClick(control('more'))
    const menu = page.getByRole('menu', { name: 'More' })
    await expect(menu).toBeVisible()
    const menuItems = menu.getByRole('menuitem')
    await expect(menuItems).toHaveCount(4)
    await expect(menuItems.nth(0)).toHaveAttribute('data-testid', 'code-workspace-reset')
    await expect(menuItems.nth(0)).toHaveText('Reset starter code')
    await expect(menuItems.nth(1)).toHaveText('Use Tab to move focus')
    await expect(menuItems.nth(2)).toHaveText('Open in Hafa Code')
    await expect(menuItems.nth(3)).toHaveAttribute('data-testid', 'code-workspace-download')
    await expect(menuItems.nth(3)).toHaveText(`Download ${filename}`)

    if (shouldCapture) {
      await captureElementInBothThemes(page, block, 'download-menu', width)
      // Ensure menu is still open after theme toggles.
      if (!(await menu.isVisible())) {
        await tapOrClick(control('more'))
        await expect(menu).toBeVisible()
      }
    }

    const editorDownloadPromise = page.waitForEvent('download', { timeout: 15_000 })
    await tapOrClick(control('download'))
    const editorDownload = await editorDownloadPromise
    expect(editorDownload.suggestedFilename()).toBe(filename)
    const editorBytes = await readDownloadBytes(editorDownload)
    expect(editorBytes.equals(Buffer.from(unsavedSource, 'utf8'))).toBe(true)

    // 2. Unsaved draft survives Download, navigation and reload.
    await expect.poll(() => editor()).toBe(unsavedSource)
    const navigation = page.getByRole('navigation', { name: 'Lesson navigation' })
    const lessonPath = lesson.split('?')[0]
    await navigation.locator('a[href^="/lessons/"]').first().click({ timeout: 15_000 })
    const confirmLeave = page.getByRole('dialog', { name: 'Leave this answer?' })
    await expect(confirmLeave).toBeVisible({ timeout: 5_000 })
    await confirmLeave.getByRole('button', { name: 'Leave with draft saved' }).click({ timeout: 10_000 })
    await expect(page).not.toHaveURL(new RegExp(`${lessonPath.replace('/', '\\/')}(\\?|$)`), { timeout: 10_000 })
    await navigation.locator(`a[href="${lessonPath}"], a[href^="${lessonPath}?"]`).click({ timeout: 15_000 })
    await control('editor').locator('.monaco-editor').waitFor({ timeout: 15_000 })
    await expect.poll(() => editor()).toBe(unsavedSource)
    await page.reload()
    await control('editor').locator('.monaco-editor').waitFor({ timeout: 15_000 })
    await expect.poll(() => editor()).toBe(unsavedSource)

    // 3. Failed editor download shows Retry, leaves code unchanged, and Retry succeeds.
    await failNextCreateObjectURL(page)
    await tapOrClick(control('more'))
    await tapOrClick(control('download'))
    const editorAlert = block.getByRole('alert')
    await expect(editorAlert).toContainText(`Couldn't download ${filename}.`, { timeout: 10_000 })
    await expect.poll(() => editor()).toBe(unsavedSource)
    const retryDownloadPromise = page.waitForEvent('download', { timeout: 15_000 })
    await tapOrClick(editorAlert.getByRole('button', { name: 'Retry' }))
    const retryDownload = await retryDownloadPromise
    expect(retryDownload.suggestedFilename()).toBe(filename)
    expect((await readDownloadBytes(retryDownload)).equals(Buffer.from(unsavedSource, 'utf8'))).toBe(true)
    await expect(editorAlert).toHaveCount(0)
    await expect.poll(() => editor()).toBe(unsavedSource)

    // 4. Submit, grade as Passed, verify passed-work Download link with no editor.
    const submitResponsePromise = page.waitForResponse(
      r => r.url().includes('/api/v1/submissions') && r.request().method() === 'POST',
    )
    await tapOrClick(control('submit'))
    const submitResponse = await submitResponsePromise
    expect(submitResponse.status()).toBe(201)
    const { submission } = await submitResponse.json() as { submission: { id: number; text: string } }
    expect(submission.text).toBe(unsavedSource)

    // Instructor grades submission as passing (Pass or A depending on cohort scale).
    await page.goto(`/admin/submissions/${submission.id}?qa_user=2`)
    await page.getByRole('textbox', { name: 'Overall feedback' }).fill('Clean solution.')
    await page.locator('[data-grade-bar]').getByRole('button', { name: /^(Pass|A\b)/ }).first().click({ timeout: 10_000 })
    await page.getByRole('button', { name: 'Save grade' }).click({ timeout: 10_000 })
    await expect(page.getByRole('heading', { name: /Saved feedback/ })).toBeVisible({ timeout: 15_000 })

    // Return to lesson as learner: work is passed, no editor is shown.
    await page.goto(lesson)
    await expect(block.getByText(/Reviewed by your instructor/)).toBeVisible({ timeout: 15_000 })
    await expect(control('editor')).toHaveCount(0)
    await expect(control('download')).toHaveCount(0)

    const attempt = block.locator('details').filter({ hasText: 'View attempt 1' })
    await tapOrClick(attempt.locator('summary'))
    const passedDownloadButton = attempt.getByRole('button', { name: `Download ${filename}` })
    await expect(passedDownloadButton).toBeVisible()
    await expect(passedDownloadButton).toHaveText('Download')

    if (shouldCapture) {
      await captureElementInBothThemes(page, block, 'download-passed', width)
    }

    const passedDownloadPromise = page.waitForEvent('download')
    await tapOrClick(passedDownloadButton)
    const passedDownload = await passedDownloadPromise
    expect(passedDownload.suggestedFilename()).toBe(filename)
    expect((await readDownloadBytes(passedDownload)).equals(Buffer.from(unsavedSource, 'utf8'))).toBe(true)

    // 5. Failed passed-work download shows Retry, keeps submitted code unchanged, and Retry succeeds.
    await failNextCreateObjectURL(page)
    await tapOrClick(passedDownloadButton)
    const passedAlert = attempt.getByRole('alert')
    await expect(passedAlert).toContainText(`Couldn't download ${filename}.`)
    await expect(attempt.locator('.code-block pre code')).toContainText('total = 3 + 4')

    const passedRetryPromise = page.waitForEvent('download')
    await tapOrClick(passedAlert.getByRole('button', { name: 'Retry' }))
    const passedRetry = await passedRetryPromise
    expect(passedRetry.suggestedFilename()).toBe(filename)
    expect((await readDownloadBytes(passedRetry)).equals(Buffer.from(unsavedSource, 'utf8'))).toBe(true)
    await expect(passedAlert).toHaveCount(0)
  } finally {
    await page.close()
    checkedLifecycle(session, 'release', owner)
  }
})
