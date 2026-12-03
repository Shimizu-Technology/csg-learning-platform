import { expect, test } from '@playwright/test'
import { readFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import fixture from '../../fixtures/lesson-video-layout.json' with { type: 'json' }

const lessonId = 99221
const cohort = { id: 11, name: 'Fixture React class', status: 'active' }
const media = process.env.LESSON_VIDEO_MOCK_MP4
const output = process.env.LESSON_VIDEO_SCREENSHOTS

for (const width of [1280, 390]) {
  test(`lesson video layouts at ${width}px`, async ({ page, baseURL }) => {
    const completed = new Set<number>()
    const video = media && await readFile(media)
    if (!video) throw new Error('Set LESSON_VIDEO_MOCK_MP4 to a synthetic MP4')
    let layout: 'stacked' | 'playlist' | 'steps' = 'stacked'
    const parity = process.env.LESSON_VIDEO_PARITY_ONLY === '1'
    const extras = !parity
    let omitPlacement = false
    const lessonBlocks = () => [
      ...[...fixture.parts, fixture.extra].map(({ title, duration }, index) => ({
        id: index + 1, title, position: index, block_type: index === 4 ? 'recording' : 'video',
        s3_video_key: `mock-${index}.mp4`, has_s3_video: true, s3_video_duration_seconds: duration,
        metadata: index === 4 && extras ? { optional_extra: true } : {},
        completion_required: !extras || index < 4,
        progress: completed.has(index + 1) ? { status: 'completed', completed_at: null } : undefined,
      })),
      ...fixture.parts.map(({ section, instructions }, index) => ({
        id: index + 11, title: null, position: index + 5, block_type: 'text', metadata: {},
        body: `## ${section}\n\n${parity ? '' : !(omitPlacement && index === 3) ? `<div data-lesson-video="${index + 1}"></div>` : '<div data-lesson-video="999"></div>'}\n\n${instructions}`,
      })),
    ]
    await page.setViewportSize({ width, height: width === 1280 ? 850 : 844 })
    await page.route('**/*', async (route) => {
      const url = new URL(route.request().url())
      if (url.origin !== baseURL) return route.abort()
      const path = url.pathname
      if (path === '/fixture.mp4') return route.fulfill({ body: video, contentType: 'video/mp4' })
      if (!path.startsWith('/api/v1/')) return route.continue()
      if (path === '/api/v1/sessions') return route.fulfill({ json: {
        user: { id: 51, clerk_id: 'observer-fixture', first_name: 'Fixture', full_name: 'Fixture Learner', role: 'student', is_staff: false },
        enrollments: [{ id: 1, status: 'active', cohort }],
      } })
      if (path === `/api/v1/records/lesson/${lessonId}/related`) return route.fulfill({ json: { related: {
        type: 'lesson', id: lessonId, context: { cohort, module: { id: 31, name: 'React' } }, items: [],
      } } })
      if (path === '/api/v1/cohorts/accessible') return route.fulfill({ json: { cohorts: [cohort] } })
      if (path === `/api/v1/lessons/${lessonId}`) return route.fulfill({ json: { lesson: {
        id: lessonId, title: fixture.title, module_id: 31, lesson_type: 'video', cohort_id: 11,
        ...(layout === 'stacked' ? {} : { video_layout: layout }),
        capabilities: { read_only: false, can_submit: true }, content_blocks: lessonBlocks(), objectives: [],
      } } })
      if (path.endsWith('/video_stream')) return route.fulfill({ json: { stream_url: `${baseURL}/fixture.mp4` } })
      if (path.endsWith('/video_progress')) {
        const id = Number(path.split('/').at(-2))
        completed.add(id)
        return route.fulfill({ json: { video_progress: { completed: true } } })
      }
      return route.fulfill({ status: 404, json: { error: 'Fixture endpoint unavailable' } })
    })

    const enter = async () => {
      await page.goto(`/lessons/${lessonId}?cohort_id=${cohort.id}`)
      await expect(page.getByRole('heading', { name: fixture.title })).toBeVisible()
    }
    const screenshot = async (name: string) => {
      if (output) await page.screenshot({ path: resolve(output, `${name}-${width}.png`), fullPage: true, animations: 'disabled' })
    }

    await enter()
    if (parity) {
      await expect(page.locator('video')).toHaveCount(5)
      await page.evaluate(() => document.fonts.ready)
      await screenshot('default-parity')
      return
    }
    await expect(page.locator('video')).toHaveCount(4)
    const extra = page.locator('summary').filter({ hasText: 'Optional:' })
    await expect(extra).toBeVisible()
    await expect(extra.locator('..')).not.toHaveAttribute('open')
    await screenshot('one-after-another')
    await extra.focus()
    await page.keyboard.press('Enter')
    await expect(page.locator('video')).toHaveCount(5)

    completed.clear()
    layout = 'playlist'
    await enter()
    const playlist = page.getByRole('navigation', { name: 'Lesson video playlist' })
    await expect(playlist.getByRole('button')).toHaveCount(4)
    await expect(page.locator('video')).toHaveCount(1)
    await expect.poll(() => page.locator('video').evaluate((element: HTMLVideoElement) => element.readyState)).toBeGreaterThan(0)
    await page.getByRole('button', { name: 'Play Create a task list', exact: true }).click()
    await page.locator('video').dispatchEvent('ended')
    await expect(playlist.getByRole('button', { name: /Add a task/ })).toHaveAttribute('aria-current', 'true')
    await expect.poll(() => page.locator('video[title="Add a task"]').evaluate((element: HTMLVideoElement) => element.paused)).toBe(false)
    await expect(playlist.getByRole('img', { name: 'Watched' }).first()).toBeVisible()
    await enter()
    await expect(playlist.getByRole('img', { name: 'Watched' }).first()).toBeVisible()
    await screenshot('playlist')
    await page.goto(`/lessons/${lessonId}?cohort_id=${cohort.id}#block-2`)
    await expect(playlist.getByRole('button', { name: /Add a task/ })).toHaveAttribute('aria-current', 'true')
    await expect(page.locator('#block-2')).toBeFocused()
    await playlist.getByRole('button', { name: /Show tasks with state/ }).click()
    await expect(playlist.getByRole('button', { name: /Show tasks with state/ })).toHaveAttribute('aria-current', 'true')
    await expect(page).toHaveURL(/#block-2$/)


    completed.clear()
    completed.add(2)
    layout = 'steps'
    await enter()
    const parts = page.getByRole('navigation', { name: 'Lesson video parts' })
    await expect(parts.getByRole('link')).toHaveCount(4)
    await expect(page.locator('#block-11 #video-part-1 video')).toBeVisible()
    const folded = page.locator('#block-12 #video-part-2 summary')
    await expect(folded.getByRole('img', { name: 'Watched' })).toBeVisible()
    await expect(page.locator('#video-part-2 video')).toHaveCount(0)
    const link = parts.getByRole('link', { name: /Add a task/ })
    await link.focus()
    await page.keyboard.press('Enter')
    await expect(page).toHaveURL(/#video-part-2$/)
    const target = page.getByRole('region', { name: 'Add a task', exact: true })
    await expect(target).toBeFocused()
    await link.focus()
    await link.click()
    await expect(target).toBeFocused()
    await page.evaluate(() => {
      (document.activeElement as HTMLElement | null)?.blur()
      window.scrollTo({ top: 0, behavior: 'instant' })
    })
    await screenshot('with-the-steps')

    omitPlacement = true
    await enter()
    await expect(page.locator('#video-part-4 video')).toBeVisible()
    await expect(page.locator('#block-14 #video-part-4')).toHaveCount(0)
    await expect(page.getByText('Video removed')).toHaveCount(0)
  })
}

for (const width of [1280, 390]) {
  test(`D-15 keeps the finished section open without a scroll jump at ${width}px`, async ({ page, baseURL }) => {
    const video = media && await readFile(media)
    if (!video) throw new Error('Set LESSON_VIDEO_MOCK_MP4 to a synthetic MP4 at least 4 seconds long')
    const [first, second] = fixture.parts
    const source = 'fixture-source'
    const finalRange = '2:4'
    let completed = false
    const progress = () => ({
      status: completed ? 'completed' : 'in_progress',
      completed_at: null,
      completed_video_sections: { [source]: completed ? ['0:2', finalRange] : ['0:2'] },
    })
    // Let the player show the confirmation before the lesson refresh updates the parts list.
    let releaseCompletion = () => {}
    const completionGate = new Promise<void>((resolve) => { releaseCompletion = resolve })
    await page.setViewportSize({ width, height: width === 1280 ? 850 : 844 })
    await page.route('**/*', async (route) => {
      const url = new URL(route.request().url())
      if (url.origin !== baseURL) return route.abort()
      const path = url.pathname
      if (path === '/fixture.mp4') return route.fulfill({ body: video, contentType: 'video/mp4' })
      if (!path.startsWith('/api/v1/')) return route.continue()
      if (path === '/api/v1/sessions') return route.fulfill({ json: {
        user: { id: 51, clerk_id: 'observer-fixture', first_name: 'Fixture', full_name: 'Fixture Learner', role: 'student', is_staff: false },
        enrollments: [{ id: 1, status: 'active', cohort }],
      } })
      if (path === '/api/v1/cohorts/accessible') return route.fulfill({ json: { cohorts: [cohort] } })
      if (path === `/api/v1/records/lesson/${lessonId}/related`) return route.fulfill({ json: { related: {
        type: 'lesson', id: lessonId, context: { cohort, module: { id: 31, name: 'React' } }, items: [],
      } } })
      if (path === `/api/v1/lessons/${lessonId}`) {
        if (completed) await completionGate
        return route.fulfill({ json: { lesson: {
          id: lessonId, title: fixture.title, module_id: 31, lesson_type: 'video', cohort_id: cohort.id,
          video_layout: 'steps', capabilities: { read_only: false, can_submit: true }, objectives: [],
          content_blocks: [
            { id: 1, position: 0, title: first.title, block_type: 'video', s3_video_key: 'part-1.mp4', metadata: {},
              progress: { status: 'completed', completed_at: null } },
            { id: 2, position: 1, title: second.title, block_type: 'video', s3_video_key: 'part-2.mp4',
              video_progress_sources: { default: source }, progress: progress(), metadata: { video_segments: [
                { label: 'Review the task list', start_seconds: 0, end_seconds: 2, required: true },
                { label: 'Check the result', start_seconds: 2, end_seconds: 4, required: true },
              ] } },
            ...[first, second].map(({ section, instructions }, index) => ({
              id: index + 11, position: index + 2, block_type: 'text', metadata: {},
              body: `## ${section}\n\n<div data-lesson-video="${index + 1}"></div>\n\n${instructions}`,
            })),
          ],
        } } })
      }
      if (path.endsWith('/video_stream')) return route.fulfill({ json: { stream_url: `${baseURL}/fixture.mp4` } })
      if (path === '/api/v1/content_blocks/2/video_progress') {
        if (route.request().postDataJSON().completed_section_ranges?.includes(finalRange)) completed = true
        return route.fulfill({ json: { video_progress: { ...progress(), completed } } })
      }
      return route.fulfill({ status: 404, json: { error: 'Fixture endpoint unavailable' } })
    })

    await page.goto(`/lessons/${lessonId}?cohort_id=${cohort.id}`)
    const parts = page.getByRole('navigation', { name: 'Lesson video parts' })
    const part = page.locator('#block-12 #video-part-2 details')
    const watchedInList = parts.getByRole('link', { name: /Add a task/ }).getByRole('img', { name: 'Watched' })
    const watchedInSummary = part.locator('summary').getByRole('img', { name: 'Watched' })
    const play = part.getByRole('button', { name: /Play Check the result/ })
    const confirmation = play.getByText('Section finished', { exact: true })
    const position = () => part.evaluate((element) => {
      const { top, bottom } = element.getBoundingClientRect()
      return { top, bottom, scrollY: window.scrollY }
    })
    try {
      await expect(part).toHaveAttribute('open')
      await expect(watchedInList).toHaveCount(0)
      await page.evaluate(() => document.fonts.ready)
      await play.click()
      await expect(confirmation).toBeInViewport()
      const before = await position()
      expect(before.scrollY).toBeGreaterThan(0)
      releaseCompletion()
      await expect(watchedInList).toHaveCount(1)
      await expect(watchedInSummary).toBeVisible()
      await expect(part).toHaveAttribute('open')
      await expect(confirmation).toBeInViewport()
      expect(await position()).toEqual(before)
      if (output) await page.screenshot({
        path: resolve(output, `d15-section-finished-${width}.png`), fullPage: true, animations: 'disabled',
      })
    } finally {
      releaseCompletion()
    }
    await page.reload()
    await expect(watchedInSummary).toBeVisible()
    await expect(part).not.toHaveAttribute('open')
  })
}

test('staff can insert, move and delete a placement chip', async ({ page, baseURL }) => {
  const blocks = [
    ...fixture.parts.map((part, index) => ({
      id: index + 1, block_type: 'video', title: part.title, position: index,
      video_url: 'https://example.test/fixture-video', metadata: {}, body: null,
    })),
    { id: 5, block_type: 'recording', title: fixture.extra.title, position: 4, video_url: 'https://example.test/recording', metadata: { optional_extra: true } },
    { id: 11, block_type: 'text', title: null, position: 5, metadata: {}, body: 'First step.\n\nSecond step.\n\n<div data-lesson-video="999"></div>' },
    { id: 12, block_type: 'exercise', title: 'Practice', position: 6, metadata: {}, body: 'Try it yourself.' },
  ]
  const response = {
    lesson: {
      id: lessonId, title: fixture.title, module_id: 31, curriculum_id: 1, video_layout: 'steps', lesson_type: 'video',
      position: 0, required: true, release_day: 0, updated_at: '2026-11-30T00:00:00Z', objectives: [], content_blocks: blocks,
    },
    access: { can_edit: true, reason: 'admin', grants: [], copy_cohorts: [], shared_with: [] },
    completion_impact: { completed_learners: 0, cohorts: [] },
    block_activity: [],
    context: {
      curriculum: { id: 1, name: 'React fixture' },
      module: { id: 31, name: 'React', release_days: [{ release_day: 0, week: 1, day_name: 'Monday' }] },
      used_in: [], other_cohorts_count: 0, submissions_count: 0, waiting_count: 0, open_help_count: 0,
    },
  }
  const writes: Array<{ lesson: { video_layout: string; blocks: Array<{ id: number; body: string | null }> } }> = []
  await page.setViewportSize({ width: 1280, height: 850 })
  await page.route('**/*', async (route) => {
    const url = new URL(route.request().url())
    if (url.origin !== baseURL) return route.abort()
    if (!url.pathname.startsWith('/api/v1/')) return route.continue()
    if (url.pathname === '/api/v1/sessions') return route.fulfill({ json: {
      user: { id: 51, clerk_id: 'observer-fixture', first_name: 'Fixture', full_name: 'Fixture Staff', role: 'admin', is_admin: true, is_staff: true },
      enrollments: [],
    } })
    if (url.pathname.endsWith('/block_editor')) {
      if (route.request().method() !== 'GET') writes.push(route.request().postDataJSON())
      return route.fulfill({ json: response })
    }
    if (url.pathname.endsWith('/learning_objectives')) return route.fulfill({ json: { learning_objectives: [] } })
    if (url.pathname.endsWith('/rubrics')) return route.fulfill({ json: { rubrics: [] } })
    return route.fulfill({ status: 404, json: { error: 'Fixture endpoint unavailable' } })
  })

  await page.goto(`/admin/lessons/${lessonId}/edit`)
  await expect(page.getByRole('group', { name: 'How should the videos show?' })).toBeVisible()
  await expect(page.getByRole('checkbox', { name: 'Optional extra' }).last()).toBeChecked()
  const text = page.getByRole('article', { name: /Text block/ })
  const exercise = page.getByRole('article', { name: /Exercise block/ })
  const removed = text.getByText('Video removed', { exact: true })
  await expect(removed).toBeVisible()
  const first = text.getByText('First step.', { exact: true })
  await first.click()
  await page.keyboard.press('End')
  await text.getByRole('button', { name: 'Insert video' }).click()
  await expect(text.getByRole('button', { name: fixture.extra.title })).toHaveCount(0)
  await text.getByRole('button', { name: /Lesson video 1 of 4/ }).click()
  const chip = text.locator('[data-video-placement="1"]')
  await expect(chip).toHaveText(/Lesson video 1 of 4: Create a task list/)
  const destination = text.locator('.tiptap > p').last()
  await expect(text.locator('.tiptap').locator(':scope > *').nth(1)).toHaveAttribute('data-video-placement', '1')
  await chip.dragTo(destination, { targetPosition: { x: 8, y: 8 } })
  await expect(text.locator('[data-video-placement]').last()).toHaveAttribute('data-video-placement', '1')
  await page.getByRole('button', { name: 'Save', exact: true }).first().click()
  await expect.poll(() => writes.at(-1)?.lesson.blocks.find((block) => block.id === 11)?.body).toContain('<div data-lesson-video="1"></div>')
  await exercise.getByText('Try it yourself.', { exact: true }).click()
  await exercise.getByRole('button', { name: 'Insert video' }).click()
  await exercise.getByRole('button', { name: /Lesson video 2 of 4/ }).click()
  const moved = exercise.locator('[data-video-placement="2"]')
  await moved.click()
  await page.keyboard.press('Backspace')
  await expect(moved).toHaveCount(0)
  await page.getByRole('button', { name: 'Preview', exact: true }).click()
  const preview = page.getByTestId('lesson-preview')
  await expect(preview.getByRole('navigation', { name: 'Lesson video parts' })).toBeVisible()
  await expect(preview.getByRole('region', { name: 'Create a task list', exact: true })).toBeVisible()
  await page.getByRole('button', { name: 'Edit', exact: true }).click()
  const insertVideo = text.getByRole('button', { name: 'Insert video' })
  for (const layout of ['One after another', 'Playlist']) {
    await page.getByRole('radio', { name: new RegExp(layout) }).check()
    await insertVideo.click()
    await expect(text.getByRole('button', { name: /Lesson video 4 of 4/ })).toBeVisible()
    await expect(text.getByRole('button', { name: fixture.extra.title })).toHaveCount(0)
    await insertVideo.click()
  }
  await page.getByRole('button', { name: 'Preview', exact: true }).click()
  await expect(preview.getByRole('navigation', { name: 'Lesson video playlist' })).toBeVisible()

})

for (const width of [1280, 390]) {
  test(`staff can show a video under a heading at ${width}px`, async ({ page, baseURL }) => {
    const html = [
      '<h2>Render the starting tasks</h2>',
      '<p>Create a TaskList component.</p>',
      '<p>Render it from an array of task objects.</p>',
      '<h3>Check the output</h3>',
      '<ul><li>Four tasks show in order.</li></ul>',
      '<h2>Handle the form submission</h2>',
      '<p>Read the input value when the form is submitted.</p>',
    ].join('\n')
    const markdown = '## Keep the list in state\n\nUse React state so the list updates.\n\nTry it twice.'
    const blocks = [
      ...fixture.parts.slice(0, 2).map((part, index) => ({
        id: index + 1, block_type: 'video', title: part.title, position: index,
        video_url: 'https://example.test/fixture-video', metadata: {}, body: null,
      })),
      { id: 11, block_type: 'text', title: null, position: 2, metadata: {}, body: html },
      { id: 12, block_type: 'exercise', title: 'Practice', position: 3, metadata: {}, body: markdown },
    ]
    const response = {
      lesson: {
        id: lessonId, title: fixture.title, module_id: 31, curriculum_id: 1, video_layout: 'steps', lesson_type: 'video',
        position: 0, required: true, release_day: 0, updated_at: '2026-11-30T00:00:00Z', objectives: [], content_blocks: blocks,
      },
      access: { can_edit: true, reason: 'admin', grants: [], copy_cohorts: [], shared_with: [] },
      completion_impact: { completed_learners: 0, cohorts: [] },
      block_activity: [],
      context: {
        curriculum: { id: 1, name: 'React fixture' },
        module: { id: 31, name: 'React', release_days: [{ release_day: 0, week: 1, day_name: 'Monday' }] },
        used_in: [], other_cohorts_count: 0, submissions_count: 0, waiting_count: 0, open_help_count: 0,
      },
    }
    const bodies: Array<Record<number, string | null>> = []
    await page.setViewportSize({ width, height: width === 1280 ? 850 : 844 })
    await page.route('**/*', async (route) => {
      const url = new URL(route.request().url())
      if (url.origin !== baseURL) return route.abort()
      if (!url.pathname.startsWith('/api/v1/')) return route.continue()
      if (url.pathname === '/api/v1/sessions') return route.fulfill({ json: {
        user: { id: 51, clerk_id: 'observer-fixture', first_name: 'Fixture', full_name: 'Fixture Staff', role: 'admin', is_admin: true, is_staff: true },
        enrollments: [],
      } })
      if (url.pathname.endsWith('/block_editor')) {
        if (route.request().method() !== 'GET') {
          const saved: { lesson: { blocks: Array<{ id: number; body: string | null }> } } = route.request().postDataJSON()
          bodies.push(Object.fromEntries(saved.lesson.blocks.map((block) => [block.id, block.body])))
          // Echo the saved bodies back, as the API does.
          for (const block of blocks) block.body = saved.lesson.blocks.find((item) => item.id === block.id)?.body ?? block.body
        }
        return route.fulfill({ json: response })
      }
      if (url.pathname.endsWith('/learning_objectives')) return route.fulfill({ json: { learning_objectives: [] } })
      if (url.pathname.endsWith('/rubrics')) return route.fulfill({ json: { rubrics: [] } })
      return route.fulfill({ status: 404, json: { error: 'Fixture endpoint unavailable' } })
    })
    const screenshot = async (name: string) => {
      await page.evaluate(() => document.fonts.ready)
      if (output) await page.screenshot({ path: resolve(output, `${name}-${width}.png`), fullPage: true, animations: 'disabled' })
    }
    const marker = (id: number) => `<div data-lesson-video="${id}"></div>`
    const save = async () => {
      const count = bodies.length
      await page.getByRole('button', { name: 'Save', exact: true }).first().click()
      await expect.poll(() => bodies.length).toBe(count + 1)
      return bodies.at(-1)!
    }

    await page.goto(`/admin/lessons/${lessonId}/edit`)
    const first = page.getByRole('article', { name: 'Video block, 1 of 4' }).getByRole('combobox', { name: 'Show under' })
    const second = page.getByRole('article', { name: 'Video block, 2 of 4' }).getByRole('combobox', { name: 'Show under' })
    await expect(first).toHaveValue('top')
    await expect(first.locator('optgroup')).toHaveCount(2)
    await expect(first.locator('option')).toHaveText(['Top of the lesson', 'Render the starting tasks', ' Check the output', 'Handle the form submission', 'Keep the list in state'])

    await first.selectOption({ label: 'Render the starting tasks' })
    await second.selectOption({ label: 'Keep the list in state' })
    await first.scrollIntoViewIfNeeded()
    await screenshot('show-under-editor')
    let saved = await save()
    expect(saved[11]).toBe(html.replace('component.</p>', `component.</p>\n${marker(1)}`))
    expect(saved[12]).toBe(markdown.replace('updates.', `updates.\n\n${marker(2)}`))

    await page.getByRole('button', { name: 'Preview', exact: true }).click()
    const preview = page.getByTestId('lesson-preview')
    const placed = preview.getByRole('region', { name: 'Create a task list', exact: true })
    await expect(placed).toBeVisible()
    const follows = (a: string, b: string) => page.evaluate(([before, after]) => {
      const find = (text: string) => [...document.querySelectorAll('[data-testid="lesson-preview"] p, [data-testid="lesson-preview"] section')]
        .find((element) => element.textContent?.startsWith(text) || element.getAttribute('aria-label') === text)
      const first = find(before)
      const second = find(after)
      return Boolean(first && second && first.compareDocumentPosition(second) & Node.DOCUMENT_POSITION_FOLLOWING)
    }, [a, b])
    expect(await follows('Create a TaskList component.', 'Create a task list')).toBe(true)
    expect(await follows('Create a task list', 'Render it from an array')).toBe(true)
    expect(await follows('Use React state', 'Add a task')).toBe(true)
    await screenshot('show-under-preview')
    await page.getByRole('button', { name: 'Edit', exact: true }).click()

    await first.selectOption({ label: ' Check the output' })
    saved = await save()
    expect(saved[11]).toBe(html.replace('order.</li></ul>', `order.</li></ul>\n${marker(1)}`))
    await expect(first).toHaveValue(/:1$/)

    await first.selectOption({ label: 'Top of the lesson' })
    await second.selectOption({ label: 'Top of the lesson' })
    saved = await save()
    expect(saved[11]).toBe(html)
    expect(saved[12]).toBe(markdown)
  })
}
