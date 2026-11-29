export function saveBlob(blob: Blob, filename: string) {
  const url = URL.createObjectURL(blob)
  try {
    const link = document.createElement('a')
    link.href = url
    link.download = filename
    link.rel = 'noreferrer'
    link.click()
  } finally {
    globalThis.setTimeout(() => URL.revokeObjectURL(url), 60_000)
  }
}
