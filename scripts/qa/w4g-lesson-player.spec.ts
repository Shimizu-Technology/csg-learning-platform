import { test, expect, type Locator } from '../../web/node_modules/@playwright/test/index.mjs'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { checkedLifecycle } from './ownership.mjs'

const state = JSON.parse(readFileSync(new URL('../../.qa-local/state.json', import.meta.url), 'utf8'))
const ids = JSON.parse(readFileSync(new URL('../../.qa-local/w4g-lesson-player.json', import.meta.url), 'utf8'))
const clipPath = fileURLToPath(new URL('../../.qa-local/w4g-sample-4min.mp4', import.meta.url))
const evidenceDir = fileURLToPath(new URL('../../qa-evidence/w4g-player', import.meta.url))
const lifecycle = process.env.DEV_LIFECYCLE_SESSION

function ensureSyntheticSampleVideo() {
  if (existsSync(clipPath)) return
  execFileSync('ffmpeg', [
    '-y', '-hide_banner', '-loglevel', 'error',
    '-f', 'lavfi', '-i', 'testsrc=size=640x360:rate=5:duration=240',
    '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=22050:duration=240',
    '-c:v', 'libx264', '-preset', 'fast', '-crf', '30', '-pix_fmt', 'yuv420p', '-g', '15',
    '-c:a', 'aac', '-b:a', '24k', '-movflags', '+faststart',
    clipPath,
  ], { stdio: 'inherit' })
}

test.setTimeout(120_000)

test.beforeAll(async ({ request }) => {
  mkdirSync(evidenceDir, { recursive: true })
  ensureSyntheticSampleVideo()

  // Upload the 4-minute synthetic sample video through the real hosted (S3-style)
  // presign -> upload -> attach content block path.
  const baseURL = `http://127.0.0.1:${state.web_port}`
  const adminHeaders = { Authorization: 'Bearer test_token_1' }
  const blockRes = await request.get(`${baseURL}/api/v1/content_blocks/${ids.hosted_block}`, { headers: adminHeaders })
  expect(blockRes.status(), await blockRes.text()).toBe(200)
  const existing = (await blockRes.json()).content_block
  if (existing.s3_video_key) return

  const presignRes = await request.post(`${baseURL}/api/v1/content_blocks/${ids.hosted_block}/video_presign`, {
    headers: adminHeaders,
    data: { filename: 'w4g-sample-4min.mp4', content_type: 'video/mp4' },
  })
  expect(presignRes.status(), await presignRes.text()).toBe(200)
  const { upload_url, fields, s3_key } = await presignRes.json()

  const clipBuffer = readFileSync(clipPath)
  const uploadRes = await request.post(upload_url, {
    multipart: {
      ...fields,
      file: { name: 'w4g-sample-4min.mp4', mimeType: 'video/mp4', buffer: clipBuffer },
    },
  })
  expect(uploadRes.status(), await uploadRes.text()).toBe(204)

  const attachRes = await request.patch(`${baseURL}/api/v1/content_blocks/${ids.hosted_block}`, {
    headers: adminHeaders,
    data: {
      s3_video_key: s3_key,
      s3_video_content_type: 'video/mp4',
      s3_video_size: clipBuffer.length,
      s3_video_duration_seconds: 240,
    },
  })
  expect(attachRes.status(), await attachRes.text()).toBe(200)
  const attached = (await attachRes.json()).content_block
  expect(attached.s3_video_key).toBe(s3_key)
  expect(attached.s3_video_duration_seconds).toBe(240)
})

test('VID-01 hosted lesson player with 4 sections, active highlight, resume, reload and Drive fallback', async ({ browser, baseURL }, info) => {
  const viewport = info.project.use.viewport!
  const phone = viewport.width === 390
  const device = phone ? 'phone-390' : 'desktop-1280'
  const userId = phone ? ids.learners.phone : ids.learners.desktop
  const tab = `w4g-lesson-player-${device}`

  const context = await browser.newContext({
    baseURL,
    viewport,
    isMobile: phone,
    hasTouch: phone,
  })
  const page = await context.newPage()
  if (lifecycle) checkedLifecycle(lifecycle, 'claim', tab)

  const shot = (name: string) => `${evidenceDir}/vid01-${device}-${name}.png`
  const act = (locator: Locator) => (phone ? locator.tap() : locator.click())

  try {
    await page.route('**/*', (route) => (
      ['127.0.0.1', 'localhost'].includes(new URL(route.request().url()).hostname)
        ? route.continue()
        : route.abort()
    ))

    const readBlock = async (lessonId: number, blockId: number) => {
      const response = await page.request.get(`/api/v1/lessons/${lessonId}?cohort_id=${ids.cohort}`, {
        headers: { Authorization: `Bearer test_token_${userId}` },
      })
      expect(response.status()).toBe(200)
      const body = await response.json()
      return body.lesson.content_blocks.find((block: { id: number }) => block.id === blockId)
    }

    const hostedPath = `/lessons/${ids.hosted_lesson}?cohort_id=${ids.cohort}&qa_user=${userId}`
    await page.goto(hostedPath)

    const video = page.locator('video')
    const ready = () => expect.poll(() => video.evaluate((v: HTMLVideoElement) => v.readyState)).toBeGreaterThanOrEqual(2)
    const currentTime = () => video.evaluate((v: HTMLVideoElement) => v.currentTime)
    const paused = () => video.evaluate((v: HTMLVideoElement) => v.paused)
    const sectionBtn = (label: string) => page.getByRole('button', { name: new RegExp(`^Play ${label},`) })

    await ready()
    await expect.poll(() => video.evaluate((v: HTMLVideoElement) => Math.round(v.duration))).toBe(240)

    // Verify 4 sections (3 Core, 1 Optional), no horizontal overflow, and unclipped controls.
    for (const label of [
      'Lesson overview and goals',
      'Core code walkthrough',
      'Optional live Q&A',
      'Recap and next steps',
    ]) {
      await expect(sectionBtn(label)).toBeVisible()
    }
    const sectionRegion = page.getByRole('region', { name: 'Recording sections' })
    expect(await sectionRegion.getByText('Core', { exact: true }).count()).toBe(3)
    expect(await sectionRegion.getByText('Optional', { exact: true }).count()).toBe(1)

    expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true)
    const slider = page.getByRole('slider', { name: 'Seek video' })
    const sliderBox = await slider.boundingBox()
    expect(sliderBox?.height).toBeGreaterThanOrEqual(44)
    expect((sliderBox?.x ?? 0) + (sliderBox?.width ?? 0)).toBeLessThanOrEqual(viewport.width + 1)
    for (const controlName of ['Back 10 seconds', 'Forward 10 seconds', 'Mute', 'Full screen']) {
      const box = await page.getByRole('button', { name: controlName }).boundingBox()
      expect(box?.height).toBeGreaterThanOrEqual(44)
      expect((box?.x ?? 0) + (box?.width ?? 0)).toBeLessThanOrEqual(viewport.width + 1)
    }

    await page.screenshot({ path: shot('initial'), fullPage: true })

    // Desktop keyboard accessibility check.
    if (!phone) {
      await slider.focus()
      await expect(slider).toBeFocused()
      await page.keyboard.press('ArrowRight')
      await expect.poll(currentTime).toBeCloseTo(1, 0)
      await page.keyboard.press('Home')
      await expect.poll(currentTime).toBeCloseTo(0, 0)
      await sectionBtn('Core code walkthrough').focus()
      await expect(sectionBtn('Core code walkthrough')).toBeFocused()
    }

    const hostedBlockInitial = await readBlock(ids.hosted_lesson, ids.hosted_block)
    const source = hostedBlockInitial.video_progress_sources.default as string
    expect(source).toBeTruthy()
    const savedRanges = async () => (await readBlock(ids.hosted_lesson, ids.hosted_block)).progress?.completed_video_sections?.[source] ?? []

    // 1. Click Section 2 (Core code walkthrough, 1:00-1:05) -> seeks to 60s, highlights while playing,
    // clears highlight when paused halfway while keeping stop target, resumes and checks off at 65s.
    await act(sectionBtn('Core code walkthrough'))
    await expect.poll(currentTime).toBeGreaterThanOrEqual(60)
    await expect.poll(paused).toBe(false)
    await expect(sectionBtn('Core code walkthrough')).toHaveAttribute('aria-current', 'true')
    await expect(sectionRegion.getByText('Playing this section')).toBeVisible()
    await page.screenshot({ path: shot('playing-section'), fullPage: true })

    await act(page.getByRole('button', { name: 'Pause', exact: true }))
    await expect.poll(paused).toBe(true)
    await expect(sectionBtn('Core code walkthrough')).not.toHaveAttribute('aria-current', 'true')
    await expect(sectionRegion.getByText('Playing this section')).toHaveCount(0)

    await act(page.getByRole('button', { name: 'Play', exact: true }))
    await expect.poll(paused).toBe(false)
    await expect(sectionBtn('Core code walkthrough')).toHaveAttribute('aria-current', 'true')

    await expect.poll(currentTime, { timeout: 15_000 }).toBeGreaterThanOrEqual(65)
    await expect.poll(paused).toBe(true)
    await expect(sectionBtn('Core code walkthrough')).toHaveAccessibleName(/section finished/)
    await expect.poll(savedRanges).toEqual(['60:65'])
    expect((await readBlock(ids.hosted_lesson, ids.hosted_block)).progress.status).toBe('in_progress')

    // 2. Continuous playback highlight WITHOUT clicking a section button:
    // seek to 0:00 and press Play directly; verify Section 1 highlights while playing and completes at 0:05,
    // then pause at ~0:07 to save an explicit mid-video resume point.
    await video.evaluate((v: HTMLVideoElement) => { v.currentTime = 0 })
    await expect.poll(currentTime).toBeLessThan(0.5)
    await act(page.getByRole('button', { name: 'Play', exact: true }))
    await expect.poll(paused).toBe(false)
    await expect(sectionBtn('Lesson overview and goals')).toHaveAttribute('aria-current', 'true')
    await expect(sectionRegion.getByText('Playing this section')).toBeVisible()
    await expect.poll(currentTime, { timeout: 15_000 }).toBeGreaterThanOrEqual(6.5)
    await act(page.getByRole('button', { name: 'Pause', exact: true }))
    await expect.poll(paused).toBe(true)
    await expect.poll(savedRanges).toEqual(expect.arrayContaining(['60:65', '0:5']))
    await expect(sectionBtn('Lesson overview and goals')).toHaveAccessibleName(/section finished/)

    const savedBeforeLeave = (await readBlock(ids.hosted_lesson, ids.hosted_block)).progress
    expect(savedBeforeLeave.video_last_position).toBeGreaterThanOrEqual(6)

    // 3. Leave the lesson, reopen it, and do a full page reload: verify resume at saved position and persisted checks.
    await page.goto(`/materials?cohort_id=${ids.cohort}&qa_user=${userId}`)
    await expect(page).toHaveURL(/\/materials/)
    await page.goto(hostedPath)
    await ready()
    await page.reload()
    await ready()

    await expect.poll(currentTime).toBeGreaterThanOrEqual(savedBeforeLeave.video_last_position - 1)
    await expect.poll(currentTime).toBeLessThanOrEqual(savedBeforeLeave.video_last_position + 2)
    await expect(sectionBtn('Lesson overview and goals')).toHaveAccessibleName(/section finished/)
    await expect(sectionBtn('Core code walkthrough')).toHaveAccessibleName(/section finished/)
    await expect(sectionBtn('Optional live Q&A')).not.toHaveAccessibleName(/section finished/)
    await expect(sectionBtn('Recap and next steps')).not.toHaveAccessibleName(/section finished/)
    await page.screenshot({ path: shot('resumed-after-reload'), fullPage: true })

    // 4. Complete the final Core section (3:00-3:05) -> block completes even though Optional section is unwatched.
    await act(sectionBtn('Recap and next steps'))
    await expect.poll(currentTime).toBeGreaterThanOrEqual(180)
    await expect(sectionBtn('Recap and next steps')).toHaveAttribute('aria-current', 'true')
    await expect.poll(currentTime, { timeout: 15_000 }).toBeGreaterThanOrEqual(185)
    await expect.poll(paused).toBe(true)
    await expect(sectionBtn('Recap and next steps')).toHaveAccessibleName(/section finished/)
    await expect.poll(async () => (await readBlock(ids.hosted_lesson, ids.hosted_block)).progress?.status).toBe('completed')
    await expect(page.getByText('Lesson complete')).toBeVisible()

    await page.reload()
    await ready()
    await expect(sectionBtn('Lesson overview and goals')).toHaveAccessibleName(/section finished/)
    await expect(sectionBtn('Core code walkthrough')).toHaveAccessibleName(/section finished/)
    await expect(sectionBtn('Recap and next steps')).toHaveAccessibleName(/section finished/)
    await expect(sectionBtn('Optional live Q&A')).not.toHaveAccessibleName(/section finished/)
    await expect(page.getByText('Lesson complete')).toBeVisible()
    await page.screenshot({ path: shot('completed'), fullPage: true })

    // 5. Google Drive fallback (B-P0-1): no blank black box, Open recording link, honest explanation, non-interactive sections, manual check-off works.
    await page.goto(`/lessons/${ids.drive_lesson}?cohort_id=${ids.cohort}&qa_user=${userId}`)
    const openLink = page.getByRole('link', { name: 'Open recording' })
    await expect(openLink).toBeVisible()
    await expect(openLink).toHaveAttribute('href', 'https://drive.google.com/file/d/1SyntheticHafaW4GDemo/view')
    await expect(openLink).toHaveAttribute('target', '_blank')
    expect(await page.locator('.bg-media').count()).toBe(0)
    await expect(page.getByText(/Automatic watch progress isn’t tracked for external links/)).toBeVisible()
    await expect(page.getByText(/Watch progress and section jumping aren’t available for this external link/)).toBeVisible()
    await expect(page.getByText('Setup review')).toBeVisible()
    await expect(page.getByText('Optional discussion')).toBeVisible()
    expect(await page.getByRole('button', { name: /^Play Setup review/ }).count()).toBe(0)
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true)
    await page.screenshot({ path: shot('drive-fallback'), fullPage: true })

    await act(page.getByRole('button', { name: 'Mark complete' }))
    await expect.poll(async () => (await readBlock(ids.drive_lesson, ids.drive_block)).progress?.status).toBe('completed')
    const driveProgress = (await readBlock(ids.drive_lesson, ids.drive_block)).progress
    expect(driveProgress.video_total_watched ?? 0).toBe(0)
    expect(driveProgress.video_last_position ?? 0).toBe(0)
    expect(driveProgress.completed_video_sections ?? {}).toEqual({})
    await page.reload()
    await expect(page.getByRole('button', { name: 'Completed' })).toBeVisible()
  } finally {
    await context.close()
    if (lifecycle) checkedLifecycle(lifecycle, 'release', tab)
  }
})
