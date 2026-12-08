// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import { copyLoadedText, copyText } from './clipboard'

const TRANSCRIPT = 'Hint helper conversation\nLearner: Ana Cruz\n\nAna Cruz, Dec 9, 2026, 12:00 PM ChST:\nCan I have a hint?\n'

class FakeClipboardItem {
  readonly items: Record<string, Promise<Blob>>
  constructor(items: Record<string, Promise<Blob>>) {
    this.items = items
  }
}

afterEach(() => {
  vi.unstubAllGlobals()
  Reflect.deleteProperty(navigator, 'clipboard')
  Reflect.deleteProperty(document, 'execCommand')
})

function readBlob(blob: Blob) {
  return new Promise<string>((resolve) => {
    const reader = new FileReader()
    reader.onload = () => resolve(String(reader.result))
    reader.readAsText(blob)
  })
}

function stubClipboard(clipboard: Partial<Clipboard>) {
  Object.defineProperty(navigator, 'clipboard', { value: clipboard, configurable: true })
}

it('starts the write during the tap with the text still loading, where ClipboardItem exists', async () => {
  const written: string[] = []
  vi.stubGlobal('ClipboardItem', FakeClipboardItem)
  stubClipboard({
    write: vi.fn(async (items: ClipboardItems) => {
      const blob = await (items[0] as unknown as FakeClipboardItem).items['text/plain']
      written.push(await readBlob(blob))
    }),
  })
  let resolve: (text: string) => void = () => {}
  const result = copyLoadedText(() => new Promise((done) => { resolve = done }))
  expect(navigator.clipboard.write).toHaveBeenCalledTimes(1)
  resolve(TRANSCRIPT)
  expect(await result).toBe('copied')
  expect(written).toEqual([TRANSCRIPT])
})

it('falls back to writeText, then to a hidden textarea', async () => {
  const writeText = vi.fn(async () => {})
  stubClipboard({ writeText })
  expect(await copyLoadedText(async () => TRANSCRIPT)).toBe('copied')
  expect(writeText).toHaveBeenCalledWith(TRANSCRIPT)

  stubClipboard({ writeText: vi.fn(async () => { throw new Error('denied') }) })
  let copied = ''
  Object.defineProperty(document, 'execCommand', {
    configurable: true,
    value: vi.fn(() => { copied = (document.activeElement as HTMLTextAreaElement | null)?.value ?? document.querySelector('textarea')?.value ?? ''; return true }),
  })
  expect(await copyText(TRANSCRIPT)).toBe(true)
  expect(copied).toBe(TRANSCRIPT)
  expect(document.querySelector('textarea')).toBeNull()
})

it('reports a transcript that could not be loaded, and a copy every way refused', async () => {
  vi.stubGlobal('ClipboardItem', FakeClipboardItem)
  stubClipboard({ write: vi.fn(async (items: ClipboardItems) => { await (items[0] as unknown as FakeClipboardItem).items['text/plain'] }) })
  expect(await copyLoadedText(async () => null)).toBe('load_failed')

  vi.unstubAllGlobals()
  stubClipboard({ writeText: vi.fn(async () => { throw new Error('denied') }) })
  Object.defineProperty(document, 'execCommand', { configurable: true, value: vi.fn(() => false) })
  expect(await copyLoadedText(async () => TRANSCRIPT)).toBe('copy_failed')
})
