// @vitest-environment jsdom

import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { UploadProvider } from '../../contexts/UploadContext'
import { api } from '../../lib/api'
import { MULTIPART_UPLOAD_THRESHOLD } from '../../lib/uploadToS3'
import { VideoUploadField } from './VideoUploadField'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

it('sends the lesson ID when a new video has no saved content block', async () => {
  const initiate = vi.spyOn(api, 'initiateMultipartUpload').mockResolvedValue({ data: null, error: 'Test stops at initiation' })
  const file = new File(['video'], 'lesson.mp4', { type: 'video/mp4' })
  Object.defineProperty(file, 'size', { value: MULTIPART_UPLOAD_THRESHOLD })

  const container = document.body.appendChild(document.createElement('div'))
  const root = createRoot(container)
  try {
    await act(async () => root.render(
      <MemoryRouter>
        <UploadProvider>
          <VideoUploadField
            lessonId={27}
            videoUrl=""
            s3VideoKey={null}
            deferPersistence
            onVideoUrlChange={vi.fn()}
            onS3VideoUploaded={vi.fn()}
            onS3VideoRemoved={vi.fn()}
          />
        </UploadProvider>
      </MemoryRouter>,
    ))
    const buttons = () => Array.from(container.querySelectorAll('button'))
    act(() => buttons().find(button => button.textContent?.trim() === 'Use upload')!.click())
    const drop = new Event('drop', { bubbles: true, cancelable: true })
    Object.defineProperty(drop, 'dataTransfer', { value: { files: [file] } })
    await act(async () => {
      buttons().find(button => button.textContent?.includes('Choose a video'))!.dispatchEvent(drop)
    })

    expect(initiate).toHaveBeenCalledWith({
      filename: 'lesson.mp4',
      content_type: 'video/mp4',
      file_size: MULTIPART_UPLOAD_THRESHOLD,
      lesson_id: 27,
      content_block_id: undefined,
      cohort_id: undefined,
    }, expect.any(AbortSignal))
  } finally {
    act(() => root.unmount())
    container.remove()
    initiate.mockRestore()
  }
})
