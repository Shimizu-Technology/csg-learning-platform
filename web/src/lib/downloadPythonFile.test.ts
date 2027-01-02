// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { downloadPythonFile } from './downloadPythonFile'

function readBlobBytes(blob: Blob): Promise<Uint8Array> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(new Uint8Array(reader.result as ArrayBuffer))
    reader.onerror = () => reject(reader.error)
    reader.readAsArrayBuffer(blob)
  })
}

afterEach(() => {
  vi.restoreAllMocks()
  vi.useRealTimers()
  document.body.innerHTML = ''
})

describe('downloadPythonFile', () => {
  it('saves exact UTF-8 bytes under the exercise filename and revokes the object URL later', async () => {
    vi.useFakeTimers()
    let capturedBlob: Blob | null = null
    const createObjectURL = vi.fn((blob: Blob | MediaSource) => {
      capturedBlob = blob as Blob
      return 'blob:python-test-1'
    })
    const revokeObjectURL = vi.fn()
    vi.spyOn(URL, 'createObjectURL').mockImplementation(createObjectURL)
    vi.spyOn(URL, 'revokeObjectURL').mockImplementation(revokeObjectURL)

    let clickedHref = ''
    let clickedDownload = ''
    let clickedRel = ''
    let attachedDuringClick = false
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
      clickedHref = this.href
      clickedDownload = this.download
      clickedRel = this.rel
      attachedDuringClick = document.body.contains(this)
    })

    const source = '\n# Håfa Adai\ntotal = 3 + 4\nprint(total)\n'
    const result = downloadPythonFile(source, 'receipt.py')

    expect(result).toEqual({ ok: true, filename: 'receipt.py' })
    expect(createObjectURL).toHaveBeenCalledTimes(1)
    expect(capturedBlob).toBeInstanceOf(Blob)
    expect(capturedBlob!.type).toBe('text/x-python;charset=utf-8')
    expect(clickedHref).toBe('blob:python-test-1')
    expect(clickedDownload).toBe('receipt.py')
    expect(clickedRel).toBe('noreferrer')
    expect(attachedDuringClick).toBe(true)
    expect(document.body.querySelector('a')).toBeNull()

    expect(revokeObjectURL).not.toHaveBeenCalled()
    vi.advanceTimersByTime(60_000)
    expect(revokeObjectURL).toHaveBeenCalledWith('blob:python-test-1')

    vi.useRealTimers()
    const bytes = await readBlobBytes(capturedBlob!)
    expect(Array.from(bytes)).toEqual(Array.from(new TextEncoder().encode(source)))
  })

  it.each([null, undefined, '', '../escape.py', 'sub/dir.py', 'bad"name.py', '.'])(
    'falls back to main.py for missing or unsafe filename %o',
    (rawName) => {
      vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:fallback')
      vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
      let clickedDownload = ''
      vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
        clickedDownload = this.download
      })

      const result = downloadPythonFile('print(1)', rawName)
      expect(result).toEqual({ ok: true, filename: 'main.py' })
      expect(clickedDownload).toBe('main.py')
    },
  )

  it('returns an error when createObjectURL throws and leaves the DOM clean', () => {
    vi.spyOn(URL, 'createObjectURL').mockImplementation(() => {
      throw new Error('quota exceeded')
    })
    const result = downloadPythonFile('print(1)', 'practice1.py')
    expect(result).toEqual({
      ok: false,
      filename: 'practice1.py',
      error: "Couldn't download practice1.py.",
    })
    expect(document.body.querySelector('a')).toBeNull()
  })

  it('revokes the created URL and cleans up the anchor if link.click throws', () => {
    vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:failed-click')
    const revokeObjectURL = vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {
      throw new Error('blocked')
    })

    const result = downloadPythonFile('print(1)', 'practice1.py')
    expect(result).toEqual({
      ok: false,
      filename: 'practice1.py',
      error: "Couldn't download practice1.py.",
    })
    expect(revokeObjectURL).toHaveBeenCalledWith('blob:failed-click')
    expect(document.body.querySelector('a')).toBeNull()
  })
})
