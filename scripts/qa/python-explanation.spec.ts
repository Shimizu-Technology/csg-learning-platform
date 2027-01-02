import { fileURLToPath } from 'node:url'
import { expect, test, type Page } from '../../web/node_modules/@playwright/test/index.mjs'
import { checkedLifecycle } from './ownership.mjs'

// One fresh python-runner-fixture.rb lesson per suite. Each project owns one of its four checked blocks.
const lesson = process.env.QA_PYTHON_LESSON
const session = process.env.DEV_LIFECYCLE_SESSION
if (!lesson || !/^\/lessons\/\d+\?cohort_id=\d+&qa_user=3$/.test(lesson) || !session) {
  throw new Error('Set QA_PYTHON_LESSON to the printed fixture path and DEV_LIFECYCLE_SESSION to your session.')
}

async function localMonaco(page: Page) {
  // Match the app's pinned version without depending on a CDN during local QA.
  await page.route('https://cdn.jsdelivr.net/npm/monaco-editor@0.55.1/min/vs/**', route => {
    const relative = new URL(route.request().url()).pathname.split('/min/vs/')[1]
    return route.fulfill({
      path: fileURLToPath(new URL('../../web/node_modules/monaco-editor/min/vs/' + relative, import.meta.url)),
      headers: { 'Access-Control-Allow-Origin': '*' },
    })
  })
}

test('Browser Back shows Keep editing above the full-size Python editor', async ({ page }, info) => {
  const owner = `python-back-${info.project.name}`
  checkedLifecycle(session, 'claim', owner)
  try {
    await localMonaco(page)
    // Enter through React Router so Back traverses a real in-app history entry.
    await page.goto(lesson)
    // Finish loading Monaco before navigating away from the first lesson.
    const block = page.getByTestId('code-workspace').last()
    const lines = block.locator('.monaco-editor .view-lines')
    await expect(lines).toBeVisible({ timeout: 15_000 })
    const navigation = page.getByRole('navigation', { name: 'Lesson navigation' })
    const path = lesson.split('?')[0]
    await navigation.locator('a[href^="/lessons/"]').first().click()
    await navigation.locator(`a[href="${path}"], a[href^="${path}?"]`).click()
    await lines.click({ position: { x: 15, y: 10 } })
    await page.keyboard.press('ControlOrMeta+a')
    await page.keyboard.insertText('print(731)')
    await expect(lines).toContainText('print(731)')
    await block.getByTestId('code-workspace-fullsize').click()
    const expanded = block.getByRole('dialog')
    await expect(expanded).toBeVisible()
    const url = page.url()
    await page.goBack()
    const confirm = page.getByRole('dialog', { name: 'Leave this answer?' })
    await expect(confirm).toBeVisible()
    const keep = confirm.getByRole('button', { name: 'Keep editing' })
    // Visibility alone would also pass for a dialog behind the editor.
    await expect.poll(() => keep.evaluate(button => {
      const rect = button.getBoundingClientRect()
      return button.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2))
    })).toBe(true)
    await keep.click()
    await expect(confirm).toHaveCount(0)
    await expect(page).toHaveURL(url)
    await expect(expanded).toBeVisible()
    await expect(lines).toContainText('print(731)')
  } finally {
    await page.close()
    checkedLifecycle(session, 'release', owner)
  }
})

test('Python code and explanation survive editing, staff review and redo', async ({ page }, info) => {
  test.setTimeout(100_000)
  const owner = `python-explanation-${info.project.name}`
  checkedLifecycle(session, 'claim', owner)
  try {
    const index = ['chromium-1280', 'chromium-390', 'webkit-1280', 'webkit-390'].indexOf(info.project.name)
    expect(index).toBeGreaterThanOrEqual(0)
    const block = page.getByTestId('code-workspace').nth(index)
    const control = (id: string) => block.getByTestId(`code-workspace-${id}`)
    const explanation = control('explanation')
    const source = index % 2 === 0 ? 'total = 2 + 5\nprint(total)' : [
      'amounts = [', ...Array.from({ length: 56 }, (_, i) => `    ${i % 8 === 0 ? 1 : 0},`),
      ']', 'total = sum(amounts)', 'print(total)',
    ].join('\n')
    const notes = [
      'Run 1: 3 + 4 = 7',
      'Run 2: 0 + 7 = 7',
      'Run 3: 9 + (-2) = 7',
      'Run 4: 2 + 5 = 7',
      '',
      'I tried zero and a negative number. I checked each total by hand.',
      'Self-score: 4/4',
    ].join('\n')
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
      await control('editor').locator('.monaco-editor').waitFor()
      await editor('focus')
      await page.keyboard.press('ControlOrMeta+a')
      // insertText simulates typing and compounds Monaco's automatic indentation.
      if (value.includes('    ')) await editor({ paste: value })
      else await page.keyboard.insertText(value)
      await expect.poll(() => editor()).toBe(value)
    }
    const checkDraft = async (text: string, prose: string) => {
      await control('editor').locator('.monaco-editor').waitFor()
      await expect.poll(() => editor()).toBe(text)
      await expect(explanation).toHaveValue(prose)
    }
    const submit = async (method: 'POST' | 'PATCH', text: string, prose: string) => {
      const response = page.waitForResponse(r => r.url().includes('/api/v1/submissions') && r.request().method() === method)
      await control('submit').click()
      const saved = await response
      expect(saved.status()).toBe(method === 'POST' ? 201 : 200)
      const { submission } = await saved.json()
      expect(submission).toMatchObject({ text, notes: prose })
      await expect(block.getByText('Edit and resubmit')).toBeVisible()
      const attempt = block.locator('details').filter({ hasText: 'View attempt' }).first()
      await attempt.locator('summary').click()
      await expect(attempt).toContainText('practice' + (index + 1) + '.py')
      await expect(attempt).toContainText(prose)
      await attempt.locator('summary').click()
      return submission.id as number
    }
    const review = async (id: number, prose: string) => {
      await page.goto(`/admin/submissions/${id}?qa_user=2`)
      const heading = page.getByRole('heading', { name: 'Student explanation' })
      await expect(heading).toBeVisible()
      expect(await heading.locator('..').locator('p').textContent()).toBe(prose)
      await expect(page.locator('[data-runner-checks=passed]')).toContainText('All 2 checks passed', { timeout: 20000 })
      await page.getByTestId('code-workspace-run').click()
      await expect(page.getByTestId('code-workspace-status')).toHaveAttribute('data-run-state', 'success')
      await expect(page.getByTestId('code-workspace-output')).toHaveText('7')
    }

    await localMonaco(page)
    await page.goto(lesson)
    await control('editor').locator('.monaco-editor').waitFor({ timeout: 15000 })
    await expect(control('editor').locator('.monaco-editor-background').first()).toHaveCSS('background-color', 'rgb(11, 17, 34)')
    await expect(control('output')).toHaveCSS('background-color', 'rgb(15, 23, 41)')
    await expect(block.getByText('practice' + (index + 1) + '.py', { exact: true })).toHaveCount(1)
    await expect(control('output')).toHaveRole('region')
    await expect(control('output')).toHaveAccessibleName(/^Output for practice/)
    if (info.project.use.hasTouch) {
      await expect(control('editor').locator('.iPadShowKeyboard')).toBeHidden()
      await control('editor').locator('.view-lines').tap({ position: { x: 30, y: 12 } })
      await expect.poll(() => control('editor').evaluate(el => el.contains(document.activeElement))).toBe(true)
      await explanation.focus()
      await control('editor').locator('.editor-scrollable').first().tap({ position: { x: 30, y: 150 } })
      await expect.poll(() => control('editor').evaluate(el => el.contains(document.activeElement))).toBe(true)
      await expect(control('editor').locator('.view-lines')).toHaveCSS('font-size', '16px')
    }
    await test.step('Traceback frames keep their alignment and the full suggestion fits the output pane', async () => {
      await enterCode('total = 3 + 4\nprint(totl)')
      await control('run').click()
      const output = control('output')
      const message = output.locator('pre').filter({ hasText: 'NameError:' })
      await expect(message).toContainText("Did you mean: 'total'?", { timeout: 20000 })
      await expect(message).toHaveCSS('white-space', 'pre-wrap')
      const frame = output.locator('pre').filter({ hasText: 'File "' })
      await expect(frame).toHaveCSS('white-space', 'pre')
      await expect(frame).toHaveCSS('overflow-x', 'auto')
      expect(await message.evaluate(el => {
        const pane = el.closest('[role=region]')!
        return el.scrollWidth <= el.clientWidth && el.getBoundingClientRect().bottom <= pane.getBoundingClientRect().bottom
      })).toBe(true)
    })
    await test.step('Run checks reports excess output as an execution error', async () => {
      await enterCode('print("x" * 100001)')
      await control('run-checks').click()
      await expect(control('status')).toHaveAttribute('data-run-state', 'error', { timeout: 20000 })
      await expect(control('status')).toContainText('Output is too long. Try printing less.')
      await expect(control('output')).toContainText('Output is too long. Try printing less.')
      await expect(control('output').locator('pre').filter({ hasText: 'Output is too long.' })).toHaveCSS('white-space', 'pre-wrap')
      await expect(block.locator('[data-check-status=failed]')).toHaveCount(2)
    })
    const checksHeight = () => block.locator('[data-code-checks]').evaluate(el => el.clientHeight)
    const beforeEdit = await checksHeight()
    await enterCode(source)
    await expect(block.getByText('Code changed. Rerun checks.')).toBeVisible()
    expect(await checksHeight()).toBe(beforeEdit)
    await expect(explanation).toHaveAccessibleName('Your explanation')
    await expect(explanation).toHaveAttribute('rows', '5')
    await expect(explanation).toHaveAttribute('maxlength', '5000')
    const height = () => explanation.evaluate(el => el.clientHeight)
    const initialHeight = await height()
    await control('fullsize').click()
    const dialog = block.getByRole('dialog')
    await editor('focus')
    await page.keyboard.press('ControlOrMeta+f')
    const find = control('editor').locator('.find-widget')
    await expect(find).toHaveClass(/visible/)
    await page.keyboard.press('Escape')
    await expect(find).not.toHaveClass(/visible/)
    await expect(dialog).toBeVisible()
    await editor('focus')
    await page.keyboard.press('Escape')
    await expect(dialog).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(dialog).toHaveCount(0)
    await explanation.fill('x'.repeat(4499))
    await expect(explanation).toHaveAccessibleDescription('')
    await explanation.press('End')
    await page.keyboard.insertText('x')
    await expect(explanation).toHaveAccessibleDescription('4,500 / 5,000 characters')
    await explanation.fill('x'.repeat(5000))
    await page.keyboard.insertText('!')
    await expect(explanation).toHaveValue('x'.repeat(5000))
    await expect(explanation).toHaveAccessibleDescription('5,000 / 5,000 characters')
    await explanation.clear()
    await expect.poll(height).toBe(initialHeight)
    await explanation.fill(notes)
    await expect(explanation).toHaveAccessibleDescription('')
    await expect.poll(height).toBeGreaterThan(initialHeight)
    await page.reload()
    await checkDraft(source, notes)
    await expect.poll(height).toBeGreaterThan(initialHeight)
    expect(await explanation.evaluate(el => el.scrollHeight - el.clientHeight)).toBeLessThanOrEqual(1)
    await control('run-checks').click()
    await expect(block.locator('[data-check-status=passed]')).toHaveCount(2, { timeout: 20000 })
    const first = await submit('POST', source, notes)
    await block.getByText('Edit and resubmit').click()
    await checkDraft(source, notes)
    const edited = notes + '\n\nThe sum is seven.'
    await explanation.fill(edited)
    await page.reload()
    await checkDraft(source, edited)
    expect(await submit('PATCH', source, edited)).toBe(first)
    await review(first, edited)

    await page.getByRole('textbox', { name: 'Overall feedback' }).fill('Explain how you checked the output.')
    await page.locator('[data-grade-bar]').getByRole('button', { name: /^Redo/ }).click()
    await page.getByRole('button', { name: 'Save grade' }).click()
    await expect(page.getByRole('heading', { name: /Saved feedback/ })).toBeVisible()
    await page.goto(lesson)
    await checkDraft(source, edited)
    const revised = source.replace('print(total)', 'print(total + 0)')
    const finalNotes = edited + '\n\nI added the amounts twice and got 7 each time.'
    await enterCode(revised)
    await explanation.fill(finalNotes)
    await page.reload()
    await checkDraft(revised, finalNotes)
    const second = await submit('POST', revised, finalNotes)
    expect(second).not.toBe(first)
    await review(second, finalNotes)
    await page.goto(lesson)
    await block.getByText('Edit and resubmit').click()
    await checkDraft(revised, finalNotes)
  } finally {
    await page.close()
    checkedLifecycle(session, 'release', owner)
  }
})
