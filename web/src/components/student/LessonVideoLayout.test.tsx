// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, expect, it } from 'vitest'
import type { ContentBlock } from '../shared/contentBlockTypes'
import { MarkdownRenderer } from '../shared/MarkdownRenderer'
import { VideoSegmentControls } from '../shared/VideoSegmentControls'
import { LessonVideoLayout } from './LessonVideoLayout'

const video: ContentBlock = {
  id: 1, block_type: 'video', position: 0, title: 'First part', body: null,
  video_url: null, filename: null, metadata: {},
}
const text: ContentBlock = {
  ...video, id: 3, block_type: 'text', position: 2, title: null,
  body: '## First step\n\n<div data-lesson-video="1"></div>\n\nTry it yourself.',
}
const segment = { label: 'Final section', start_seconds: 1, end_seconds: 3, required: true }

;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true

let cleanup: (() => void) | undefined
afterEach(() => cleanup?.())

async function mount(status: string) {
  const container = document.body.appendChild(document.createElement('div'))
  const root = createRoot(container)
  cleanup = () => {
    act(() => root.unmount())
    container.remove()
  }
  const update = (status: string) => act(async () => root.render(
    <LessonVideoLayout layout="steps"
      blocks={[
        { ...video, progress: { status, completed_at: null } },
        { ...video, id: 2, title: 'Second part', position: 1 },
        text,
      ]}
      render={(block) => block.block_type === 'text'
        ? <MarkdownRenderer content={block.body!} />
        : <VideoSegmentControls segments={[segment]} onSelect={() => {}} completedRanges={['1:3']} />}
    />,
  ))
  await update(status)
  return { container, update, part: () => container.querySelector<HTMLDetailsElement>('#video-part-1 details')! }
}

it('keeps an open Markdown-placed video and its finished section mounted when progress becomes completed', async () => {
  const { container, update, part } = await mount('in_progress')
  const originalPart = part()
  const sections = originalPart.querySelector('[aria-label="Recording sections"]')
  const listLink = container.querySelector('nav a[href="#video-part-1"]')!
  expect(originalPart.open).toBe(true)
  expect(originalPart.textContent).toContain('Section finished')
  expect(listLink.querySelector('[aria-label="Watched"]')).toBeNull()

  await update('completed')

  expect(part().open).toBe(true)
  expect(part()).toBe(originalPart)
  expect(part().querySelector('[aria-label="Recording sections"]')).toBe(sections)
  expect(part().textContent).toContain('Section finished')
  expect(part().querySelector('summary [aria-label="Watched"]')).not.toBeNull()
  expect(listLink.querySelector('[aria-label="Watched"]')).not.toBeNull()
})

it('starts an already watched part folded and lets the learner open and close it', async () => {
  const { part } = await mount('completed')
  const summary = part().querySelector('summary')!
  expect(part().open).toBe(false)
  expect(summary.querySelector('[aria-label="Watched"]')).not.toBeNull()
  expect(part().textContent).not.toContain('Section finished')

  await act(async () => {
    summary.click()
    part().dispatchEvent(new Event('toggle'))
  })
  expect(part().open).toBe(true)
  expect(part().textContent).toContain('Section finished')

  await act(async () => {
    summary.click()
    part().dispatchEvent(new Event('toggle'))
  })
  expect(part().open).toBe(false)
  expect(part().textContent).not.toContain('Section finished')
})
