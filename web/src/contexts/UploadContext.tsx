import { createContext, useContext, useState, useCallback, useRef, useEffect } from 'react'
import { useNavigate } from 'react-router-dom'
import { Upload, X, CheckCircle2, AlertCircle, Film, ChevronDown, ChevronUp } from 'lucide-react'
import {
  MULTIPART_UPLOAD_THRESHOLD,
  uploadMultipartToS3,
  uploadToS3,
  waitForUploadRetry,
  formatFileSize,
  type MultipartUploadPart,
  type UploadProgress,
} from '../lib/uploadToS3'
import { api } from '../lib/api'
import { isUploadActive, trackUpload, useUploadInProgress } from '../lib/uploadActivity'
import { resolvedVideoContentType } from '../lib/videoUploadValidation'
import { IconButton } from '../components/ui/Button'
import { TextButton } from '../components/ui/Choice'

interface ActiveUpload {
  id: string
  fileName: string
  fileSize: number
  contentType: string
  progress: number
  status: 'queued' | 'presigning' | 'uploading' | 'waiting' | 'saving' | 'done' | 'error'
  error?: string
  s3Key?: string
  contentBlockId?: number
  deferPersistence?: boolean
  cohortRecording?: CohortRecordingUploadTarget
  linkTo?: string
  linkLabel?: string
  abortController: AbortController
}

export const MAX_CONCURRENT_VIDEO_UPLOADS = 2
const MAX_COMPLETION_ATTEMPTS = 3
// Auth, timeout and rate-limit responses say nothing about the upload itself.
const AMBIGUOUS_CLIENT_STATUSES = new Set([401, 408, 429])

interface UploadWaiter {
  resolve: (release: () => void) => void
  reject: (error: Error) => void
  signal?: AbortSignal
  abortHandler?: () => void
}

export class UploadConcurrencyQueue {
  private active = 0
  private readonly waiters: UploadWaiter[] = []
  private readonly limit: number

  constructor(limit: number) {
    if (!Number.isInteger(limit) || limit < 1) throw new Error('Upload concurrency must be at least one')
    this.limit = limit
  }

  acquire(signal?: AbortSignal): Promise<() => void> {
    if (signal?.aborted) return Promise.reject(new Error('Upload cancelled'))

    return new Promise((resolve, reject) => {
      const waiter: UploadWaiter = { resolve, reject, signal }
      waiter.abortHandler = () => {
        const index = this.waiters.indexOf(waiter)
        if (index >= 0) this.waiters.splice(index, 1)
        reject(new Error('Upload cancelled'))
      }

      if (this.active < this.limit) {
        this.start(waiter)
      } else {
        signal?.addEventListener('abort', waiter.abortHandler, { once: true })
        this.waiters.push(waiter)
      }
    })
  }

  private start(waiter: UploadWaiter) {
    waiter.signal?.removeEventListener('abort', waiter.abortHandler!)
    if (waiter.signal?.aborted) {
      waiter.reject(new Error('Upload cancelled'))
      this.startNext()
      return
    }

    this.active += 1
    let released = false
    waiter.resolve(() => {
      if (released) return
      released = true
      this.active -= 1
      this.startNext()
    })
  }

  private startNext() {
    while (this.active < this.limit) {
      const next = this.waiters.shift()
      if (!next) return
      if (next.signal?.aborted) {
        next.reject(new Error('Upload cancelled'))
        continue
      }
      this.start(next)
    }
  }
}

interface UploadResult {
  s3Key: string
  contentType: string
  fileSize: number
}

interface UploadStartResult {
  uploadId: string
  result: Promise<UploadResult | null>
}

interface UploadStartOpts {
  lessonId?: number
  contentBlockId?: number
  deferPersistence?: boolean
  cohortRecording?: CohortRecordingUploadTarget
  linkTo?: string
  linkLabel?: string
}

export interface CohortRecordingUploadTarget {
  cohortId: number
  title: string
  description?: string
  recordedDate?: string
  lessonIds?: number[]
  publishImmediately?: boolean
}

export function createCohortRecordingForUpload(
  recordingApi: Pick<typeof api, 'createRecording'>,
  target: CohortRecordingUploadTarget,
  s3Key: string,
  contentType: string,
  fileSize: number,
  durationSeconds?: number,
) {
  return recordingApi.createRecording(target.cohortId, {
    title: target.title,
    description: target.description,
    s3_key: s3Key,
    content_type: contentType,
    file_size: fileSize,
    duration_seconds: durationSeconds,
    lesson_ids: target.lessonIds?.length ? target.lessonIds : undefined,
    recorded_date: target.recordedDate,
    publish_immediately: target.publishImmediately,
  })
}

// Read local metadata alongside the upload. Persist whatever is available
// when storage finishes and release the object URL on every exit.
function probeRecordingDuration(file: File) {
  if (typeof URL.createObjectURL !== 'function') return
  let url: string
  try {
    url = URL.createObjectURL(file)
  } catch {
    return
  }
  const video = document.createElement('video')
  let seconds: number | undefined
  const dispose = () => {
    video.onloadedmetadata = null
    video.onerror = null
    if (!video.hasAttribute('src')) return
    video.removeAttribute('src')
    video.load()
    URL.revokeObjectURL(url)
  }
  video.preload = 'metadata'
  video.onloadedmetadata = () => {
    const rounded = Math.round(video.duration)
    if (rounded >= 1 && rounded <= 86_400) seconds = rounded
    dispose()
  }
  video.onerror = dispose
  video.src = url
  return { value: () => seconds, dispose }
}

interface UploadAttachmentPatch {
  contentBlockId?: number
  linkTo?: string
  linkLabel?: string
  persistedS3Key?: string | null
}

export function prepareUploadAttachment(
  currentTarget: UploadStartOpts,
  currentUpload: ActiveUpload | undefined,
  patch: UploadAttachmentPatch,
) {
  const { persistedS3Key, ...attachmentPatch } = patch
  const statePatch: UploadStartOpts = attachmentPatch.contentBlockId
    ? { ...attachmentPatch, deferPersistence: false }
    : attachmentPatch

  return {
    persistedS3Key,
    statePatch,
    target: { ...currentTarget, ...statePatch },
    nextUpload: currentUpload ? { ...currentUpload, ...statePatch } : null,
  }
}

interface UploadContextValue {
  uploads: ActiveUpload[]
  hasActiveUploadsNow: () => boolean
  startVideoUpload: (file: File, opts?: UploadStartOpts) => UploadStartResult
  cancelUpload: (id: string) => void
  completeDeferredUpload: (id: string) => void
  attachUpload: (id: string, patch: UploadAttachmentPatch) => void
}

const UploadContext = createContext<UploadContextValue | null>(null)

export function useUpload() {
  const ctx = useContext(UploadContext)
  if (!ctx) throw new Error('useUpload must be used within UploadProvider')
  return ctx
}

function hasActiveUpload(uploads: ActiveUpload[]) {
  return uploads.some(({ status }) => status !== 'done' && status !== 'error')
}

export function useUploadActivity() {
  const upload = useContext(UploadContext)
  const transferring = useUploadInProgress()
  return {
    active: transferring || Boolean(upload && hasActiveUpload(upload.uploads)),
    isActive: () => isUploadActive() || Boolean(upload?.hasActiveUploadsNow()),
  }
}

export function UploadProvider({ children }: { children: React.ReactNode }) {
  const [uploads, setUploads] = useState<ActiveUpload[]>([])
  const uploadsRef = useRef(uploads)
  const uploadTargetsRef = useRef(new Map<string, UploadStartOpts>())
  const uploadQueueRef = useRef(new UploadConcurrencyQueue(MAX_CONCURRENT_VIDEO_UPLOADS))
  const hasActiveUploadsNow = () => hasActiveUpload(uploadsRef.current)

  const updateUpload = useCallback((id: string, patch: Partial<ActiveUpload>) => {
    uploadsRef.current = uploadsRef.current.map(u => u.id === id ? { ...u, ...patch } : u)
    setUploads(uploadsRef.current)
  }, [])

  const removeUpload = useCallback((id: string) => {
    uploadTargetsRef.current.delete(id)
    uploadsRef.current = uploadsRef.current.filter(u => u.id !== id)
    setUploads(uploadsRef.current)
  }, [])

  const completeUpload = useCallback((id: string) => {
    updateUpload(id, { status: 'done' })
    setTimeout(() => removeUpload(id), 5000)
  }, [removeUpload, updateUpload])

  useEffect(() => {
    if (!hasActiveUpload(uploads)) return

    const handleBeforeUnload = (event: BeforeUnloadEvent) => {
      event.preventDefault()
      event.returnValue = ''
    }

    window.addEventListener('beforeunload', handleBeforeUnload)
    return () => window.removeEventListener('beforeunload', handleBeforeUnload)
  }, [uploads])

  const persistUploadTarget = useCallback(async (
    uploadId: string,
    fallbackOpts: UploadStartOpts,
    s3Key: string,
    contentType: string,
    fileSize: number,
    durationSeconds?: number
  ) => {
    const liveTarget = uploadTargetsRef.current.get(uploadId)
    const contentBlockId = liveTarget?.contentBlockId ?? fallbackOpts.contentBlockId
    const deferPersistence = liveTarget?.deferPersistence ?? fallbackOpts.deferPersistence
    const cohortRecording = liveTarget?.cohortRecording ?? fallbackOpts.cohortRecording

    if (contentBlockId) {
      if (deferPersistence) return false
      updateUpload(uploadId, { status: 'saving' })
      const res = await api.updateContentBlock(contentBlockId, {
        s3_video_key: s3Key,
        s3_video_content_type: contentType,
        s3_video_size: fileSize,
        video_url: null,
      })
      if (res.error) throw new Error(res.error)
      return true
    }

    if (cohortRecording) {
      updateUpload(uploadId, { status: 'saving' })
      const res = await createCohortRecordingForUpload(api, cohortRecording, s3Key, contentType, fileSize, durationSeconds)
      if (res.error) throw new Error(res.error)
      return true
    }

    return false
  }, [updateUpload])

  const startVideoUpload = useCallback((
    file: File,
    opts?: UploadStartOpts
  ): UploadStartResult => {
    const id = crypto.randomUUID()
    const abortController = new AbortController()
    const contentType = resolvedVideoContentType(file)
    uploadTargetsRef.current.set(id, opts || {})

    const upload: ActiveUpload = {
      id, fileName: file.name, fileSize: file.size, contentType,
      progress: 0, status: 'queued', abortController,
      contentBlockId: opts?.contentBlockId,
      deferPersistence: opts?.deferPersistence,
      cohortRecording: opts?.cohortRecording,
      linkTo: opts?.linkTo,
      linkLabel: opts?.linkLabel,
    }
    uploadsRef.current = [...uploadsRef.current, upload]
    setUploads(uploadsRef.current)

    const result = trackUpload(async (): Promise<UploadResult | null> => {
      // Track the uploaded object when it is safe for the catch handler to abandon it.
      let uploadedS3Key: string | null = null
      let releaseUploadSlot: (() => void) | null = null
      let durationProbe: ReturnType<typeof probeRecordingDuration> | undefined
      try {
        releaseUploadSlot = await uploadQueueRef.current.acquire(abortController.signal)
        updateUpload(id, { status: 'presigning' })
        if (opts?.cohortRecording) durationProbe = probeRecordingDuration(file)
        let s3Key: string

        if (file.size >= MULTIPART_UPLOAD_THRESHOLD) {
          let multipartUploadId: string | null = null
          let multipartS3Key: string | null = null

          await uploadMultipartToS3(file, {
            initiate: async (signal?: AbortSignal) => {
              const res = await api.initiateMultipartUpload({
                filename: file.name,
                content_type: contentType,
                file_size: file.size,
                content_block_id: opts?.contentBlockId,
                cohort_id: opts?.cohortRecording?.cohortId,
                lesson_id: opts?.lessonId,
              }, signal)
              if (!res.data) throw new Error(res.error || 'Failed to start multipart upload')
              multipartUploadId = res.data.upload_id
              multipartS3Key = res.data.s3_key
              updateUpload(id, { status: 'uploading', s3Key: res.data.s3_key })
            },
            getPartUrl: async (partNumber: number, signal?: AbortSignal) => {
              if (!multipartUploadId || !multipartS3Key) throw new Error('Multipart upload is not ready')
              const res = await api.getMultipartUploadPartUrl({
                s3_key: multipartS3Key,
                upload_id: multipartUploadId,
                part_number: partNumber,
              }, signal)
              if (!res.data) throw new Error(res.error || 'Failed to prepare upload chunk')
              return res.data.upload_url
            },
            complete: async (parts: MultipartUploadPart[]) => {
              if (!multipartUploadId || !multipartS3Key) throw new Error('Multipart upload is not ready')
              const res = await api.completeMultipartUpload({
                s3_key: multipartS3Key,
                upload_id: multipartUploadId,
                parts,
              })
              if (res.error) throw new Error(res.error)
            },
            abort: async () => {
              if (!multipartUploadId || !multipartS3Key) return
              await api.abortMultipartUpload({ s3_key: multipartS3Key, upload_id: multipartUploadId })
            },
          }, (p: UploadProgress) => {
            updateUpload(id, { progress: p.percent })
          }, abortController.signal)

          if (!multipartS3Key) throw new Error('Multipart upload did not return an S3 key')
          s3Key = multipartS3Key
        } else {
          let presignRes
          if (opts?.contentBlockId) {
            presignRes = await api.presignContentBlockVideo(opts.contentBlockId, file.name, contentType)
          } else if (opts?.cohortRecording) {
            presignRes = await api.presignRecordingUpload(opts.cohortRecording.cohortId, file.name, contentType)
          } else {
            presignRes = await api.presignGenericVideo(file.name, contentType, opts?.lessonId)
          }

          if (!presignRes.data) throw new Error(presignRes.error || 'Failed to get upload URL')

          const { upload_url, fields, s3_key } = presignRes.data
          s3Key = s3_key
          const requiresCompletion = 'complete_upload' in presignRes.data && presignRes.data.complete_upload
          updateUpload(id, requiresCompletion ? { status: 'uploading' } : { status: 'uploading', s3Key: s3_key })

          await uploadToS3(upload_url, fields, file, (p: UploadProgress) => {
            updateUpload(id, { progress: p.percent })
          }, abortController.signal)
          uploadedS3Key = s3Key
          if (requiresCompletion) {
            const { signal } = abortController
            if (signal.aborted) throw new Error('Upload cancelled')

            // The server may commit even if we lose the response. Leave the
            // grant for expiry unless we receive a definitive outcome.
            uploadedS3Key = null
            for (let attempt = 1; ; attempt += 1) {
              const result = await api.completeEditorVideoUpload(s3Key, signal).catch((error: unknown) => ({
                error: error instanceof Error ? error.message : 'Failed to confirm video upload',
                status: undefined,
              }))
              if (result.status !== undefined && result.status >= 400 && result.status < 500 && !AMBIGUOUS_CLIENT_STATUSES.has(result.status)) {
                // After an ambiguous attempt the server may already hold the upload, so leave it for expiry.
                if (attempt === 1) uploadedS3Key = s3Key
                throw new Error(result.error || 'Video upload confirmation was rejected')
              }
              if (signal.aborted) throw new Error('Upload cancelled')
              if (result.error === null) break
              if (attempt === MAX_COMPLETION_ATTEMPTS) throw new Error(result.error)
              await waitForUploadRetry(250 * attempt, signal)
              if (signal.aborted) throw new Error('Upload cancelled')
            }
            updateUpload(id, { s3Key })
          }
        }

        // Past this point the object is in the bucket — if any of the DB
        // writes below fail, we need to clean it up.
        uploadedS3Key = s3Key
        releaseUploadSlot()
        releaseUploadSlot = null
        const persisted = await persistUploadTarget(id, opts || {}, s3Key, contentType, file.size, durationProbe?.value())

        if (persisted) {
          completeUpload(id)
        } else {
          updateUpload(id, { status: 'waiting', progress: 100 })
        }

        return { s3Key, contentType, fileSize: file.size }
      } catch (err) {
        if (abortController.signal.aborted) {
          // Cancellation after a successful S3 PUT also leaves an orphan —
          // best-effort cleanup mirrors the error path.
          if (uploadedS3Key) api.abandonUpload(uploadedS3Key).catch(() => {})
          removeUpload(id)
          return null
        }
        // S3 PUT succeeded but the follow-up DB write didn't — the object is
        // now in the bucket with no row pointing at it. Fire-and-forget
        // cleanup so we don't leak storage. Failure here is non-fatal; the
        // object can also be reaped by an S3 lifecycle rule as a backstop.
        if (uploadedS3Key) api.abandonUpload(uploadedS3Key).catch(() => {})
        const msg = err instanceof Error ? err.message : 'Upload failed'
        updateUpload(id, { status: 'error', error: msg })
        return null
      } finally {
        durationProbe?.dispose()
        releaseUploadSlot?.()
      }
    })()

    return { uploadId: id, result }
  }, [completeUpload, persistUploadTarget, removeUpload, updateUpload])

  const cancelUpload = useCallback((id: string) => {
    const u = uploadsRef.current.find(u => u.id === id)
    if (u) u.abortController.abort()
    if (u?.status === 'waiting' && u.s3Key) {
      api.abandonUpload(u.s3Key).catch(() => {})
    }
    removeUpload(id)
  }, [removeUpload])

  const attachUpload = useCallback((id: string, patch: UploadAttachmentPatch) => {
    const currentTarget = uploadTargetsRef.current.get(id) || {}
    const current = uploadsRef.current.find((upload) => upload.id === id)
    const { persistedS3Key, statePatch, target, nextUpload: next } = prepareUploadAttachment(
      currentTarget,
      current,
      patch,
    )
    uploadTargetsRef.current.set(id, target)
    updateUpload(id, statePatch)

    // Exercise creation may have persisted the completed upload already. In
    // that case there is no follow-up PATCH to perform and the upload must
    // leave the active/waiting set immediately.
    if (next?.s3Key && persistedS3Key === next.s3Key) {
      completeUpload(id)
      return
    }

    if (next?.contentBlockId && next.s3Key && next.status === 'waiting') {
      const attachedS3Key = next.s3Key
      void trackUpload(async () => {
        try {
          const persisted = await persistUploadTarget(
            id,
            { contentBlockId: next.contentBlockId, linkTo: next.linkTo, linkLabel: next.linkLabel },
            attachedS3Key,
            next.contentType,
            next.fileSize
          )
          if (persisted) completeUpload(id)
        } catch (error) {
          api.abandonUpload(attachedS3Key).catch(() => {})
          const message = error instanceof Error ? error.message : 'Upload failed'
          updateUpload(id, { status: 'error', error: message })
        }
      })()
    }
  }, [completeUpload, persistUploadTarget, updateUpload])

  return (
    <UploadContext.Provider value={{ uploads, hasActiveUploadsNow, startVideoUpload, cancelUpload, attachUpload, completeDeferredUpload: completeUpload }}>
      {children}
      <UploadIndicator uploads={uploads} onCancel={cancelUpload} onDismiss={removeUpload} />
    </UploadContext.Provider>
  )
}

function UploadIndicator({ uploads, onCancel, onDismiss }: {
  uploads: ActiveUpload[]
  onCancel: (id: string) => void
  onDismiss: (id: string) => void
}) {
  const [collapsed, setCollapsed] = useState(false)
  const navigate = useNavigate()
  const inProgress = uploads.filter(u => !['done', 'error'].includes(u.status))
  const hasErrors = uploads.some(u => u.status === 'error')

  if (uploads.length === 0) return null

  return (
    <div className="fixed inset-x-4 bottom-4 z-50 rounded-2xl border border-line bg-surface-raised shadow-overlay overflow-hidden sm:left-auto sm:right-4 sm:w-80">
      <button
        type="button"
        onClick={() => setCollapsed(!collapsed)}
        aria-expanded={!collapsed}
        className="pressable w-full min-h-11 flex items-center justify-between gap-2 px-4 py-2.5 text-left bg-surface-sunken border-b border-line hover:bg-surface-hover"
      >
        <div className="flex min-w-0 items-center gap-2">
          <Upload className={`h-4 w-4 shrink-0 ${inProgress.length > 0 ? 'text-info-ink' : hasErrors ? 'text-danger-ink' : 'text-success-ink'}`} />
          <span className="truncate text-sm font-semibold text-ink tabular-nums">
            {inProgress.length > 0
              ? `Processing ${inProgress.length} file${inProgress.length > 1 ? 's' : ''}...`
              : hasErrors
                ? 'Upload needs attention'
                : 'Uploads complete'}
          </span>
        </div>
        {collapsed ? <ChevronUp className="h-4 w-4 shrink-0 text-ink-muted" /> : <ChevronDown className="h-4 w-4 shrink-0 text-ink-muted" />}
      </button>

      {!collapsed && (
        <div className="max-h-60 overflow-y-auto divide-y divide-line">
          {uploads.map(u => (
            <div key={u.id} className="px-4 py-3 space-y-1.5">
              <div className="flex items-start gap-2">
                <Film className="h-4 w-4 text-ink-muted mt-0.5 shrink-0" />
                <div className="flex-1 min-w-0">
                  {u.linkTo ? (
                    <button
                      type="button"
                      onClick={() => navigate(u.linkTo!)}
                      className="pressable text-left w-full min-h-11 rounded-lg group"
                      title={`Open ${u.linkLabel || u.fileName}`}
                    >
                      <p className="text-sm text-ink truncate group-hover:underline underline-offset-2">{u.fileName}</p>
                      <p className="text-xs text-ink-muted truncate tabular-nums">
                        {formatFileSize(u.fileSize)}{u.linkLabel ? ` · ${u.linkLabel}` : ''}
                      </p>
                    </button>
                  ) : (
                    <>
                      <p className="text-sm text-ink truncate" title={u.fileName}>{u.fileName}</p>
                      <p className="text-xs text-ink-muted tabular-nums">{formatFileSize(u.fileSize)}</p>
                    </>
                  )}
                </div>
                {u.status === 'done' ? (
                  <IconButton label={`Dismiss ${u.fileName}`} size="sm" className="-my-2 -mr-2" onClick={() => onDismiss(u.id)}>
                    <X className="h-3.5 w-3.5" />
                  </IconButton>
                ) : u.status === 'error' ? (
                  <IconButton label={`Dismiss ${u.fileName}`} size="sm" className="-my-2 -mr-2" onClick={() => onDismiss(u.id)}>
                    <X className="h-3.5 w-3.5" />
                  </IconButton>
                ) : (
                  <TextButton tone="danger" className="-my-2 shrink-0 text-xs" onClick={() => onCancel(u.id)}>Cancel</TextButton>
                )}
              </div>
              {u.status === 'uploading' && (
                <div className="space-y-1">
                  <div className="w-full h-1.5 bg-info-soft rounded-full overflow-hidden">
                    <div
                      className="h-full bg-info-solid rounded-full transition-[width] duration-300"
                      style={{ width: `${u.progress}%` }}
                    />
                  </div>
                  <p className="text-xs font-semibold text-info-ink text-right tabular-nums">{u.progress}%</p>
                  <p className="text-xs text-ink-muted">Keep this tab open until upload completes.</p>
                </div>
              )}
              {u.status === 'presigning' && (
                <p className="text-xs text-info-ink">Preparing upload...</p>
              )}
              {u.status === 'queued' && (
                <p className="text-xs text-ink-muted tabular-nums">Queued — up to {MAX_CONCURRENT_VIDEO_UPLOADS} videos upload at once.</p>
              )}
              {u.status === 'saving' && (
                <p className="text-xs text-info-ink">Saving...</p>
              )}
              {u.status === 'waiting' && (
                <p className="text-xs text-info-ink">Uploaded to storage. Waiting for the exercise to finish attaching...</p>
              )}
              {u.status === 'done' && (
                <div role="status" className="flex items-center gap-1 text-xs font-semibold text-success-ink">
                  <CheckCircle2 className="h-3.5 w-3.5" />
                  Upload complete
                </div>
              )}
              {u.status === 'error' && (
                <div role="alert" className="space-y-1 rounded-lg border border-danger-line bg-danger-soft px-2 py-1.5 text-xs text-danger-ink">
                  <div className="flex items-center gap-1">
                    <AlertCircle className="h-3.5 w-3.5" />
                    {u.error}
                  </div>
                  <p className="text-ink-secondary">To retry, reopen the uploader and select this file again.</p>
                </div>
              )}
            </div>
          ))}
        </div>
      )}
    </div>
  )
}
