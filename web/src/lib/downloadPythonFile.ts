import { pythonFilename } from '../python/pythonFilename'

export interface DownloadPythonFileResult {
  ok: boolean
  filename: string
  error?: string
}

/**
 * Triggers a client-only UTF-8 file download for a learner's Python source.
 * Returns a structured result so callers can offer a retry without disturbing
 * the editor or submitted code view.
 */
export function downloadPythonFile(content: string, filename?: string | null): DownloadPythonFileResult {
  const safeName = pythonFilename(filename)
  let url: string | null = null
  try {
    if (typeof URL === 'undefined' || typeof URL.createObjectURL !== 'function') {
      throw new Error('Browser file download is unavailable.')
    }
    const blob = new Blob([content], { type: 'text/x-python;charset=utf-8' })
    url = URL.createObjectURL(blob)
    if (!url) throw new Error('Could not create a download URL.')
    const link = document.createElement('a')
    link.href = url
    link.download = safeName
    link.rel = 'noreferrer'
    link.style.display = 'none'
    document.body.appendChild(link)
    try {
      link.click()
    } finally {
      link.remove()
    }
    return { ok: true, filename: safeName }
  } catch {
    if (url && typeof URL.revokeObjectURL === 'function') {
      try { URL.revokeObjectURL(url) } catch { /* ignore */ }
    }
    url = null
    return {
      ok: false,
      filename: safeName,
      error: `Couldn't download ${safeName}.`,
    }
  } finally {
    if (url && typeof URL.revokeObjectURL === 'function') {
      const createdUrl = url
      globalThis.setTimeout(() => {
        try { URL.revokeObjectURL(createdUrl) } catch { /* ignore */ }
      }, 60_000)
    }
  }
}
