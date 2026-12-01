// @vitest-environment jsdom
import { act, createElement } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { describe, expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import * as storage from '../../lib/uploadToS3'
import { createCohortRecordingForUpload, prepareUploadAttachment, UploadConcurrencyQueue, UploadProvider, useUpload } from '../UploadContext'

describe('UploadConcurrencyQueue', () => {
  it('starts no more than the configured number of uploads', async () => {
    const queue = new UploadConcurrencyQueue(2)
    const releaseFirst = await queue.acquire()
    const releaseSecond = await queue.acquire()
    let thirdStarted = false
    const third = queue.acquire().then((release) => {
      thirdStarted = true
      return release
    })

    await Promise.resolve()
    expect(thirdStarted).toBe(false)

    releaseFirst()
    const releaseThird = await third
    expect(thirdStarted).toBe(true)

    releaseSecond()
    releaseThird()
  })

  it('removes a cancelled upload while it is queued', async () => {
    const queue = new UploadConcurrencyQueue(1)
    const releaseFirst = await queue.acquire()
    const controller = new AbortController()
    const queued = queue.acquire(controller.signal)

    controller.abort()

    await expect(queued).rejects.toThrow('Upload cancelled')
    releaseFirst()
    const releaseNext = await queue.acquire()
    releaseNext()
  })
})

describe('prepareUploadAttachment', () => {
  it('enables persistence when a waiting deferred upload gets its content block', () => {
    const abortController = new AbortController()
    const currentUpload = {
      id: 'upload-1',
      fileName: 'exercise.mp4',
      fileSize: 1234,
      contentType: 'video/mp4',
      progress: 100,
      status: 'waiting' as const,
      s3Key: 'content_videos/upload-1/exercise.mp4',
      deferPersistence: true,
      abortController,
    }

    const attachment = prepareUploadAttachment(
      { deferPersistence: true },
      currentUpload,
      { contentBlockId: 42, persistedS3Key: null },
    )

    expect(attachment.persistedS3Key).toBeNull()
    expect(attachment.target).toMatchObject({ contentBlockId: 42, deferPersistence: false })
    expect(attachment.nextUpload).toMatchObject({
      contentBlockId: 42,
      deferPersistence: false,
      status: 'waiting',
      s3Key: 'content_videos/upload-1/exercise.mp4',
    })
  })
})

describe('createCohortRecordingForUpload', () => {
  it('sends the explicit publish-immediately choice to the recording API', async () => {
    const createRecording = vi.fn().mockResolvedValue({ data: { recording: { id: 1 } } })

    await createCohortRecordingForUpload(
      { createRecording } as never,
      { cohortId: 7, title: 'Public class', publishImmediately: true },
      'recordings/public.mp4',
      'video/mp4',
      1234,
    )

    expect(createRecording).toHaveBeenCalledWith(7, expect.objectContaining({
      title: 'Public class',
      publish_immediately: true,
    }))
  })

  it('keeps the default recording path private', async () => {
    const createRecording = vi.fn().mockResolvedValue({ data: { recording: { id: 2 } } })

    await createCohortRecordingForUpload(
      { createRecording } as never,
      { cohortId: 7, title: 'Draft class' },
      'recordings/draft.mp4',
      'video/mp4',
      1234,
    )

    expect(createRecording).toHaveBeenCalledWith(7, expect.objectContaining({
      title: 'Draft class',
      publish_immediately: undefined,
    }))
  })
})


describe('single-part editor uploads', () => {
  it('exposes the draft video key only after scoped upload completion', async () => {
    const key = 'content_videos/scoped/clip.mp4'
    const presign = vi.spyOn(api, 'presignGenericVideo').mockResolvedValue({
      data: { upload_url: 'https://storage.example.test', fields: {}, s3_key: key, complete_upload: true },
      error: null,
    })
    const upload = vi.spyOn(storage, 'uploadToS3').mockResolvedValue(undefined)
    let finishCompletion!: () => void
    const completion = new Promise<Awaited<ReturnType<typeof api.completeEditorVideoUpload>>>((resolve) => {
      finishCompletion = () => resolve({ data: null, error: null, status: 204 })
    })
    const complete = vi.spyOn(api, 'completeEditorVideoUpload').mockReturnValue(completion)
    const root = createRoot(document.createElement('div'))
    const environment = globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT?: boolean }
    const previousEnvironment = environment.IS_REACT_ACT_ENVIRONMENT
    environment.IS_REACT_ACT_ENVIRONMENT = true
    let uploader!: ReturnType<typeof useUpload>

    function CaptureUploadContext() {
      uploader = useUpload()
      return null
    }

    try {
      await act(async () => {
        root.render(createElement(MemoryRouter, null,
          createElement(UploadProvider, { children: createElement(CaptureUploadContext) })))
      })
      let pending!: ReturnType<typeof uploader.startVideoUpload>
      await act(async () => {
        pending = uploader.startVideoUpload(new File(['video'], 'clip.mp4', { type: 'video/mp4' }), { lessonId: 17, deferPersistence: true })
      })

      expect(complete).toHaveBeenCalledWith(key)
      expect(presign).toHaveBeenCalledWith('clip.mp4', 'video/mp4', 17)
      expect(upload.mock.invocationCallOrder[0]).toBeLessThan(complete.mock.invocationCallOrder[0])
      expect(uploader.uploads[0].s3Key).toBeUndefined()

      await act(async () => {
        finishCompletion()
        await expect(pending.result).resolves.toMatchObject({ s3Key: key })
      })
      expect(uploader.uploads[0]).toMatchObject({ s3Key: key, status: 'waiting' })
    } finally {
      await act(async () => root.unmount())
      environment.IS_REACT_ACT_ENVIRONMENT = previousEnvironment
      presign.mockRestore()
      upload.mockRestore()
      complete.mockRestore()
    }
  })
})
