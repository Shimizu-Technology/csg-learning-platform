export interface UploadProgress {
  percent: number
  loaded: number
  total: number
}

export interface MultipartUploadPart {
  part_number: number
  etag: string
}

export interface MultipartUploadHandlers {
  initiate: (abortSignal?: AbortSignal) => Promise<void>
  getPartUrl: (partNumber: number, abortSignal?: AbortSignal) => Promise<string>
  complete: (parts: MultipartUploadPart[]) => Promise<void>
  abort: () => Promise<void>
}

export const MULTIPART_UPLOAD_THRESHOLD = 100 * 1024 * 1024
const MULTIPART_PART_SIZE = 16 * 1024 * 1024
const MULTIPART_CONCURRENCY = 3
const MULTIPART_MAX_ATTEMPTS = 4
export const DIRECT_UPLOAD_MAX_ATTEMPTS = 4

class DirectUploadError extends Error {
  readonly retryable: boolean

  constructor(message: string, retryable: boolean) {
    super(message)
    this.retryable = retryable
  }
}

export async function uploadToS3(
  url: string,
  fields: Record<string, string>,
  file: File,
  onProgress?: (progress: UploadProgress) => void,
  abortSignal?: AbortSignal
): Promise<void> {
  let lastError: unknown

  for (let attempt = 1; attempt <= DIRECT_UPLOAD_MAX_ATTEMPTS; attempt += 1) {
    try {
      await uploadPresignedPost(url, fields, file, onProgress, abortSignal)
      return
    } catch (error) {
      if (abortSignal?.aborted || (error instanceof DirectUploadError && !error.retryable)) throw error
      lastError = error
      if (attempt < DIRECT_UPLOAD_MAX_ATTEMPTS) {
        await waitForUploadRetry(750 * attempt * attempt, abortSignal)
      }
    }
  }

  const detail = lastError instanceof Error ? lastError.message : 'Upload failed'
  throw new Error(`Upload failed after ${DIRECT_UPLOAD_MAX_ATTEMPTS} attempts: ${detail}`)
}

function uploadPresignedPost(
  url: string,
  fields: Record<string, string>,
  file: File,
  onProgress?: (progress: UploadProgress) => void,
  abortSignal?: AbortSignal
): Promise<void> {
  if (abortSignal?.aborted) {
    return Promise.reject(new DirectUploadError('Upload cancelled', false))
  }

  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest()
    const formData = new FormData()
    Object.entries(fields).forEach(([key, value]) => formData.append(key, value))
    formData.append('file', file)

    xhr.upload.addEventListener('progress', (e) => {
      if (e.lengthComputable && onProgress) {
        onProgress({
          percent: Math.round((e.loaded / e.total) * 100),
          loaded: e.loaded,
          total: e.total,
        })
      }
    })

    const handleAbort = () => xhr.abort()
    const finish = (callback: () => void) => {
      abortSignal?.removeEventListener('abort', handleAbort)
      callback()
    }

    xhr.addEventListener('load', () => {
      if (xhr.status >= 200 && xhr.status < 300) finish(resolve)
      else {
        let detail = ''
        try {
          const parser = new DOMParser()
          const xml = parser.parseFromString(xhr.responseText, 'text/xml')
          const code = xml.querySelector('Code')?.textContent
          const message = xml.querySelector('Message')?.textContent
          if (code || message) detail = ` (${code}: ${message})`
        } catch { /* ignore parse errors */ }
        finish(() => reject(new DirectUploadError(
          `Upload failed with status ${xhr.status}${detail}`,
          xhr.status === 408 || xhr.status === 429 || xhr.status >= 500
        )))
      }
    })

    xhr.addEventListener('error', () => {
      console.error(
        'S3 direct upload failed before the file was accepted. Possible causes include a network issue, missing S3 bucket CORS origin, or bucket-region mismatch.'
      )
      finish(() => reject(new DirectUploadError(
        'Upload failed — the file could not be sent to storage. Check your connection and try again.',
        true
      )))
    })
    xhr.addEventListener('abort', () => finish(() => reject(new DirectUploadError('Upload cancelled', false))))

    if (abortSignal) {
      abortSignal.addEventListener('abort', handleAbort, { once: true })
    }

    xhr.open('POST', url)
    xhr.send(formData)
  })
}

export async function uploadMultipartToS3(
  file: File,
  handlers: MultipartUploadHandlers,
  onProgress?: (progress: UploadProgress) => void,
  abortSignal?: AbortSignal
): Promise<void> {
  const internalAbortController = new AbortController()
  const handleExternalAbort = () => internalAbortController.abort()
  if (abortSignal?.aborted) {
    internalAbortController.abort()
  } else {
    abortSignal?.addEventListener('abort', handleExternalAbort, { once: true })
  }

  const parts = buildParts(file)
  const loadedByPart = new Map<number, number>()
  const completedParts: MultipartUploadPart[] = []

  const reportProgress = () => {
    const loaded = Array.from(loadedByPart.values()).reduce((sum, value) => sum + value, 0)
    onProgress?.({
      loaded,
      total: file.size,
      percent: Math.min(99, Math.round((loaded / file.size) * 100)),
    })
  }

  let cursor = 0

  try {
    await handlers.initiate(internalAbortController.signal)

    await Promise.all(Array.from({ length: Math.min(MULTIPART_CONCURRENCY, parts.length) }, async () => {
      while (cursor < parts.length) {
        const part = parts[cursor]
        cursor += 1

        const etag = await uploadPartWithRetry(
          file.slice(part.start, part.end),
          part.number,
          (signal) => handlers.getPartUrl(part.number, signal),
          (loaded) => {
            loadedByPart.set(part.number, Math.max(loadedByPart.get(part.number) || 0, loaded))
            reportProgress()
          },
          internalAbortController.signal
        )

        loadedByPart.set(part.number, part.end - part.start)
        completedParts.push({ part_number: part.number, etag })
        reportProgress()
      }
    }))

    if (internalAbortController.signal.aborted) {
      throw new Error('Upload cancelled')
    }

    await handlers.complete(completedParts)
    onProgress?.({ loaded: file.size, total: file.size, percent: 100 })
  } catch (error) {
    internalAbortController.abort()
    await handlers.abort().catch(() => {})
    throw error
  } finally {
    abortSignal?.removeEventListener('abort', handleExternalAbort)
  }
}

function buildParts(file: File) {
  const parts: Array<{ number: number; start: number; end: number }> = []
  for (let start = 0, number = 1; start < file.size; start += MULTIPART_PART_SIZE, number += 1) {
    parts.push({ number, start, end: Math.min(start + MULTIPART_PART_SIZE, file.size) })
  }
  return parts
}

async function uploadPartWithRetry(
  blob: Blob,
  partNumber: number,
  getPartUrl: (abortSignal?: AbortSignal) => Promise<string>,
  onProgress: (loaded: number) => void,
  abortSignal?: AbortSignal
): Promise<string> {
  let lastError: unknown

  for (let attempt = 1; attempt <= MULTIPART_MAX_ATTEMPTS; attempt += 1) {
    try {
      if (abortSignal?.aborted) throw new Error('Upload cancelled')
      const url = await getPartUrl(abortSignal)
      return await uploadPart(url, blob, onProgress, abortSignal)
    } catch (error) {
      if (abortSignal?.aborted) throw error
      lastError = error
      if (attempt < MULTIPART_MAX_ATTEMPTS) {
        await waitForUploadRetry(750 * attempt * attempt, abortSignal)
      }
    }
  }

  throw lastError instanceof Error
    ? new Error(`Part ${partNumber} failed after ${MULTIPART_MAX_ATTEMPTS} attempts: ${lastError.message}`)
    : new Error(`Part ${partNumber} failed after ${MULTIPART_MAX_ATTEMPTS} attempts`)
}

function uploadPart(
  url: string,
  blob: Blob,
  onProgress: (loaded: number) => void,
  abortSignal?: AbortSignal
): Promise<string> {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest()

    xhr.upload.addEventListener('progress', (e) => {
      if (e.lengthComputable) onProgress(e.loaded)
    })

    xhr.addEventListener('load', () => {
      if (xhr.status >= 200 && xhr.status < 300) {
        const etag = xhr.getResponseHeader('ETag')
        if (etag) resolve(etag)
        else reject(new Error('Upload part completed but S3 did not expose an ETag header. Check the bucket CORS exposed headers.'))
      } else {
        reject(new Error(`Upload part failed with status ${xhr.status}`))
      }
    })

    xhr.addEventListener('error', () => reject(new Error('Network interrupted while uploading a video chunk. Retrying...')))
    xhr.addEventListener('abort', () => reject(new Error('Upload cancelled')))

    if (abortSignal) {
      abortSignal.addEventListener('abort', () => xhr.abort(), { once: true })
    }

    xhr.open('PUT', url)
    xhr.send(blob)
  })
}

export function waitForUploadRetry(ms: number, abortSignal?: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    if (abortSignal?.aborted) {
      reject(new Error('Upload cancelled'))
      return
    }

    const handleAbort = () => {
      window.clearTimeout(timeout)
      reject(new Error('Upload cancelled'))
    }
    const timeout = window.setTimeout(() => {
      abortSignal?.removeEventListener('abort', handleAbort)
      resolve()
    }, ms)
    abortSignal?.addEventListener('abort', handleAbort, { once: true })
  })
}

export function formatFileSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`
}
