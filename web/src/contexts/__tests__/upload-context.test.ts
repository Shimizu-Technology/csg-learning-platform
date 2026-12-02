// @vitest-environment jsdom
import { act, createElement } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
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
  const key = 'content_videos/scoped/clip.mp4'
  const confirmed = { data: null, error: null, status: 204 }
  const environment = globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT?: boolean }
  let previousEnvironment: boolean | undefined
  let root: ReturnType<typeof createRoot>
  let uploader: ReturnType<typeof useUpload>

  beforeEach(async () => {
    vi.spyOn(api, 'presignGenericVideo').mockResolvedValue({
      data: { upload_url: 'https://storage.example.test', fields: {}, s3_key: key, complete_upload: true },
      error: null,
    })
    vi.spyOn(storage, 'uploadToS3').mockResolvedValue(undefined)
    vi.spyOn(api, 'completeEditorVideoUpload').mockResolvedValue(confirmed)
    vi.spyOn(api, 'abandonUpload').mockResolvedValue({ data: null, error: null })
    root = createRoot(document.createElement('div'))
    previousEnvironment = environment.IS_REACT_ACT_ENVIRONMENT
    environment.IS_REACT_ACT_ENVIRONMENT = true

    function CaptureUploadContext() {
      uploader = useUpload()
      return null
    }
    await act(async () => {
      root.render(createElement(MemoryRouter, null,
        createElement(UploadProvider, { children: createElement(CaptureUploadContext) })))
    })
  })

  afterEach(async () => {
    await act(async () => root.unmount())
    environment.IS_REACT_ACT_ENVIRONMENT = previousEnvironment
    vi.useRealTimers()
    vi.restoreAllMocks()
  })

  async function startUpload() {
    let pending!: ReturnType<typeof uploader.startVideoUpload>
    await act(async () => {
      pending = uploader.startVideoUpload(new File(['video'], 'clip.mp4', { type: 'video/mp4' }), { lessonId: 17, deferPersistence: true })
    })
    return pending
  }

  it('exposes the draft video key only after scoped upload completion', async () => {
    let finishCompletion!: () => void
    const completion = new Promise<typeof confirmed>((resolve) => { finishCompletion = () => resolve(confirmed) })
    const complete = vi.mocked(api.completeEditorVideoUpload).mockReturnValue(completion)
    const pending = await startUpload()

    expect(complete).toHaveBeenCalledWith(key, expect.any(AbortSignal))
    expect(api.presignGenericVideo).toHaveBeenCalledWith('clip.mp4', 'video/mp4', 17)
    expect(vi.mocked(storage.uploadToS3).mock.invocationCallOrder[0]).toBeLessThan(complete.mock.invocationCallOrder[0])
    expect(uploader.uploads[0].s3Key).toBeUndefined()

    await act(async () => {
      finishCompletion()
      await expect(pending.result).resolves.toMatchObject({ s3Key: key })
    })
    expect(uploader.uploads[0]).toMatchObject({ s3Key: key, status: 'waiting' })
  })

  it('retries with the same key after the server commits and the response is lost', async () => {
    vi.useFakeTimers()
    const uploadedKeys = new Set<string>()
    const complete = vi.mocked(api.completeEditorVideoUpload).mockImplementation(async (s3Key) => {
      if (uploadedKeys.has(s3Key)) return confirmed
      uploadedKeys.add(s3Key)
      return { data: null, error: 'Bad gateway', status: 502 }
    })
    const pending = await startUpload()
    await act(async () => {
      await vi.runAllTimersAsync()
      await expect(pending.result).resolves.toMatchObject({ s3Key: key })
    })
    expect(complete.mock.calls.map(([s3Key]) => s3Key)).toEqual([key, key])
    expect(storage.uploadToS3).toHaveBeenCalledTimes(1)
    expect(api.abandonUpload).not.toHaveBeenCalled()
  })

  it('abandons once when the server rejects confirmation', async () => {
    const error = 'Uploaded video could not be verified'
    vi.mocked(api.completeEditorVideoUpload).mockResolvedValue({ data: null, error, status: 422 })

    const pending = await startUpload()
    await expect(pending.result).resolves.toBeNull()
    expect(uploader.uploads[0]).toMatchObject({ status: 'error', error })
    expect(api.completeEditorVideoUpload).toHaveBeenCalledTimes(1)
    expect(vi.mocked(api.abandonUpload).mock.calls).toEqual([[key]])
  })

  it('keeps the upload when a rejection follows an ambiguous attempt', async () => {
    vi.useFakeTimers()
    const error = 'Uploaded video could not be verified'
    const complete = vi.mocked(api.completeEditorVideoUpload)
      .mockResolvedValueOnce({ data: null, error: 'Bad gateway', status: 502 })
      .mockResolvedValue({ data: null, error, status: 422 })
    const pending = await startUpload()
    await act(async () => {
      await vi.runAllTimersAsync()
      await expect(pending.result).resolves.toBeNull()
    })
    expect(complete).toHaveBeenCalledTimes(2)
    expect(uploader.uploads[0]).toMatchObject({ status: 'error', error })
    expect(api.abandonUpload).not.toHaveBeenCalled()
  })

  it.each([401, 408, 429])('retries a %i confirmation response without abandoning', async (status) => {
    vi.useFakeTimers()
    const complete = vi.mocked(api.completeEditorVideoUpload)
      .mockResolvedValueOnce({ data: null, error: 'Try again', status })
      .mockResolvedValue(confirmed)
    const pending = await startUpload()
    await act(async () => {
      await vi.runAllTimersAsync()
      await expect(pending.result).resolves.toMatchObject({ s3Key: key })
    })
    expect(complete).toHaveBeenCalledTimes(2)
    expect(api.abandonUpload).not.toHaveBeenCalled()
  })

  it('surfaces the last error after three ambiguous responses without abandoning', async () => {
    vi.useFakeTimers()
    const error = 'Request timed out'
    const complete = vi.mocked(api.completeEditorVideoUpload)
      .mockResolvedValueOnce({ data: null, error: 'Connection lost', errorKind: 'network' })
      .mockResolvedValueOnce({ data: null, error: 'Bad gateway', status: 502 })
      .mockResolvedValue({ data: null, error, errorKind: 'timeout' })

    const pending = await startUpload()
    await act(async () => {
      await vi.runAllTimersAsync()
      await expect(pending.result).resolves.toBeNull()
    })
    expect(complete.mock.calls.map(([s3Key]) => s3Key)).toEqual([key, key, key])
    expect(uploader.uploads[0]).toMatchObject({ status: 'error', error })
    expect(uploader.uploads[0].s3Key).toBeUndefined()
    expect(api.abandonUpload).not.toHaveBeenCalled()
  })

  it('aborts an in-flight confirmation and leaves the unknown grant for expiry', async () => {
    vi.mocked(api.completeEditorVideoUpload).mockImplementation((_key, signal) => new Promise((resolve) => {
      signal?.addEventListener('abort', () => resolve({ data: null, error: 'Request canceled' }), { once: true })
    }))
    const pending = await startUpload()

    await act(async () => {
      uploader.cancelUpload(pending.uploadId)
      await expect(pending.result).resolves.toBeNull()
    })
    expect(api.completeEditorVideoUpload).toHaveBeenCalledTimes(1)
    expect(uploader.uploads).toHaveLength(0)
    expect(api.abandonUpload).not.toHaveBeenCalled()
  })

  it('abandons once when cancelled before any confirmation request', async () => {
    let finishUpload!: () => void
    vi.mocked(storage.uploadToS3).mockReturnValue(new Promise<void>((resolve) => { finishUpload = resolve }))
    const pending = await startUpload()

    await act(async () => {
      uploader.cancelUpload(pending.uploadId)
      finishUpload()
      await expect(pending.result).resolves.toBeNull()
    })
    expect(api.completeEditorVideoUpload).not.toHaveBeenCalled()
    expect(vi.mocked(api.abandonUpload).mock.calls).toEqual([[key]])
  })

  it('stops retrying when cancelled during backoff', async () => {
    vi.useFakeTimers()
    vi.mocked(api.completeEditorVideoUpload).mockResolvedValue({ data: null, error: 'Connection lost', errorKind: 'network' })
    const pending = await startUpload()

    await act(async () => {
      uploader.cancelUpload(pending.uploadId)
      await expect(pending.result).resolves.toBeNull()
      await vi.runAllTimersAsync()
    })
    expect(api.completeEditorVideoUpload).toHaveBeenCalledTimes(1)
    expect(api.abandonUpload).not.toHaveBeenCalled()
  })
})
