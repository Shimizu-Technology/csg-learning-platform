/**
 * Copies text, falling back to a hidden textarea when the async Clipboard API
 * is unavailable (older iOS WebViews, insecure origins) or rejects.
 */
export async function copyText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      return true
    }
  } catch {
    // Fall through to the legacy path.
  }
  const area = document.createElement('textarea')
  try {
    area.value = text
    area.setAttribute('readonly', '')
    area.style.position = 'fixed'
    area.style.opacity = '0'
    document.body.appendChild(area)
    area.select()
    return document.execCommand('copy')
  } catch {
    return false
  } finally {
    area.remove()
  }
}

export type LoadedCopyResult = 'copied' | 'load_failed' | 'copy_failed'

/**
 * Copies text that has to be fetched first, such as a transcript whose read
 * the server logs. Safari drops the tap's permission to write while a request
 * is in flight, so where `ClipboardItem` exists the write starts during the tap
 * with the text still on its way. Otherwise, or when that write is refused, the
 * text is loaded and copied with `copyText` and its textarea fallback.
 */
export async function copyLoadedText(load: () => Promise<string | null>): Promise<LoadedCopyResult> {
  const loading = load()
  if (typeof ClipboardItem !== 'undefined' && navigator.clipboard?.write) {
    try {
      const blob = loading.then((text) => {
        if (text === null) throw new Error('not loaded')
        return new Blob([text], { type: 'text/plain' })
      })
      await navigator.clipboard.write([new ClipboardItem({ 'text/plain': blob })])
      return 'copied'
    } catch {
      // Fall through: the text may still load and copy another way.
    }
  }
  const text = await loading
  if (text === null) return 'load_failed'
  return (await copyText(text)) ? 'copied' : 'copy_failed'
}
