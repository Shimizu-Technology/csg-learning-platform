import { deflateRawSync } from 'node:zlib'
import { describe, expect, it, vi } from 'vitest'
import { HINT_CODE_MAX, HINT_INFLATE_SLICE, HINT_INFLATED_MAX, HINT_OUTPUT_MAX, HINT_PAYLOAD_MAX, decodeHintCard, errorLine, inflateRaw, readHintCard } from './hintCard'

// Hafa Code's #project= encoding: `z.` + base64url raw DEFLATE, or plain base64url JSON.
const compressed = (value: unknown) => `z.${deflateRawSync(Buffer.from(typeof value === 'string' ? value : JSON.stringify(value))).toString('base64url')}`
const plain = (value: unknown) => Buffer.from(typeof value === 'string' ? value : JSON.stringify(value)).toString('base64url')

const traceback = 'Traceback (most recent call last):\n  File "main.py", line 3, in <module>\n    print(totl)\nNameError: name \'totl\' is not defined'
const payload = {
  v: 1,
  files: [{ path: 'expense_summary.py', content: 'total = 0\nprint(totl)\n' }, { path: 'data/notes.txt', content: 'rent' }],
  omitted: ['data/big.csv'],
  run: { at: '2026-12-06T10:15:00Z', status: 'error', output: traceback, outputTrimmed: false },
  changedSinceRun: true,
  later: 'ignored',
}

describe('decodeHintCard', () => {
  it('reads the compressed and the plain encoding alike, ignoring unknown keys', async () => {
    const expected = {
      files: payload.files,
      omitted: ['data/big.csv'],
      run: { at: '2026-12-06T10:15:00Z', status: 'error', output: traceback, outputTrimmed: false, error: "NameError: name 'totl' is not defined" },
      changedSinceRun: true,
    }
    expect(await decodeHintCard(compressed(payload))).toEqual(expected)
    expect(await decodeHintCard(plain(payload))).toEqual(expected)
  })

  it('reads a project that has not run yet in this session, and never says it changed since a run', async () => {
    expect(await decodeHintCard(plain({ ...payload, run: null, changedSinceRun: true }))).toMatchObject({ run: null, changedSinceRun: false })
    expect(await decodeHintCard(plain({ v: 1, files: payload.files }))).toMatchObject({ run: null, omitted: [], changedSinceRun: false })
  })

  it.each([
    ['another version', { ...payload, v: 2 }],
    ['no files (the entry file alone was over)', { ...payload, files: [] }],
    ['more than 8 files', { ...payload, files: Array.from({ length: 9 }, (_, index) => ({ path: `f${index}.py`, content: '' })) }],
    ['more code than the bound', { ...payload, files: [{ path: 'a.py', content: 'x'.repeat(HINT_CODE_MAX - 3) }, { path: 'b.py', content: 'xxxx' }] }],
    ['a path over 100 characters', { ...payload, files: [{ path: `${'p'.repeat(98)}.py`, content: '' }] }],
    ['a path with a control character', { ...payload, files: [{ path: 'a\n.py', content: '' }] }],
    ['a blank path', { ...payload, files: [{ path: '  ', content: '' }] }],
    ['the same path twice', { ...payload, files: [{ path: 'a.py', content: '' }, { path: 'a.py', content: '' }] }],
    ['content that is not text', { ...payload, files: [{ path: 'a.py', content: 3 }] }],
    ['run output over the bound', { ...payload, run: { ...payload.run, output: 'x'.repeat(HINT_OUTPUT_MAX + 1) } }],
    ['a run status other than ok or error', { ...payload, run: { ...payload.run, status: 'crashed' } }],
    ['a run time that is not an ISO time with an offset', { ...payload, run: { ...payload.run, at: '2026-12-06 10:15' } }],
    // Date.parse rolls these over; the server's Time.iso8601 refuses them.
    ['a run time on a day the month does not have', { ...payload, run: { ...payload.run, at: '2026-02-31T10:15:00Z' } }],
    ['a run time at hour 24', { ...payload, run: { ...payload.run, at: '2026-12-06T24:00:00Z' } }],
    ['a run time at second 60', { ...payload, run: { ...payload.run, at: '2026-12-06T10:15:60Z' } }],
    ['a run time in month 13', { ...payload, run: { ...payload.run, at: '2026-13-01T10:15:00Z' } }],
    ['a run time with an offset past 23 hours', { ...payload, run: { ...payload.run, at: '2026-12-06T10:15:00+24:00' } }],
    ['an omitted path that is not a path', { ...payload, omitted: [7] }],
    ['changedSinceRun that is not true or false', { ...payload, changedSinceRun: 'yes' }],
    ['a list', [payload]],
  ])('refuses %s', async (_case, value) => {
    expect(await decodeHintCard(compressed(value))).toBeNull()
  })

  it('refuses anything that is not a payload, without throwing', async () => {
    for (const value of ['', 'z.', 'z.!!!', 'not base64 ~', plain('{"v":1,'), plain('<img src=x onerror=alert(1)>'), `z.${plain(payload)}`, 'z.' + Buffer.from([0xff, 0xfe]).toString('base64url')]) {
      expect(await decodeHintCard(value)).toBeNull()
    }
    // Not UTF-8.
    expect(await decodeHintCard(`z.${deflateRawSync(Buffer.from([0x7b, 0xff, 0x7d])).toString('base64url')}`)).toBeNull()
  })

  it('accepts real run times with an offset or fractional seconds', async () => {
    for (const at of ['2028-02-29T23:59:59Z', '2026-12-07T01:00:00.123Z', '2026-12-07T11:00:00+10:00', '2026-12-06T10:15:00-09:30']) {
      expect((await decodeHintCard(plain({ ...payload, run: { ...payload.run, at } })))?.run?.at).toBe(at)
    }
  })

  it('refuses a payload longer than the hand-off address bound before decoding it', async () => {
    const atob = vi.spyOn(globalThis, 'atob')
    try {
      expect(await decodeHintCard(`z.${'A'.repeat(HINT_PAYLOAD_MAX)}`)).toBeNull()
      expect(await decodeHintCard('A'.repeat(HINT_PAYLOAD_MAX + 1))).toBeNull()
      expect(atob).not.toHaveBeenCalled()
    } finally { atob.mockRestore() }
  })

  it('feeds a high-ratio payload a slice at a time and stops at the cap, holding no more than the cap and one slice', async () => {
    // About 20 MiB of zeros in about 20 KB: deflate's ratio is at most about 1,032 to 1.
    const bytes = deflateRawSync(Buffer.alloc(20 * 1024 * 1024))
    expect(bytes.length).toBeLessThan(HINT_PAYLOAD_MAX)
    const meter = { fed: 0, inflated: 0 }
    expect(await inflateRaw(new Uint8Array(bytes), meter)).toBeNull()
    expect(meter.inflated).toBeGreaterThan(HINT_INFLATED_MAX)
    expect(meter.inflated).toBeLessThanOrEqual(HINT_INFLATED_MAX + 1_032 * HINT_INFLATE_SLICE)
  })

  it('pulls no more slices once the cap is passed, where the inflater applies backpressure as browsers do', async () => {
    // A browser's DecompressionStream is a TransformStream. This one turns each
    // slice into the most deflate can make of it (about 1,032 times its size).
    const original = globalThis.DecompressionStream
    let slices = 0
    globalThis.DecompressionStream = class {
      constructor() {
        return new TransformStream<Uint8Array, Uint8Array>({ transform(chunk, controller) { slices += 1; controller.enqueue(new Uint8Array(chunk.length * 1_032)) } })
      }
    } as unknown as typeof DecompressionStream
    try {
      const meter = { fed: 0, inflated: 0 }
      expect(await inflateRaw(new Uint8Array(24_000), meter)).toBeNull()
      expect(meter.inflated).toBeLessThanOrEqual(HINT_INFLATED_MAX + 1_032 * HINT_INFLATE_SLICE)
      // One slice already passes the cap; only the slices the stream queues ahead were pulled.
      expect(slices).toBeLessThanOrEqual(3)
      expect(meter.fed).toBeLessThanOrEqual(4 * HINT_INFLATE_SLICE)
    } finally {
      globalThis.DecompressionStream = original
    }
  })

  it('stops inflating past 128 KiB, however small the link', async () => {
    const bomb = { ...payload, padding: 'x'.repeat(HINT_INFLATED_MAX) }
    const link = compressed(bomb)
    expect(link.length).toBeLessThan(2_000)
    expect(await decodeHintCard(link)).toBeNull()
  })
})

describe('readHintCard', () => {
  it('keeps run time optional', () => {
    expect(readHintCard({ v: 1, files: payload.files, run: { status: 'ok', output: '' } })?.run).toEqual({ at: null, status: 'ok', output: '', outputTrimmed: false, error: null })
  })
})

describe('errorLine', () => {
  it("names a traceback's error, not its first line", () => {
    expect(errorLine(traceback)).toBe("NameError: name 'totl' is not defined")
    expect(errorLine('Exception\n')).toBe('Exception')
    expect(errorLine('Uncaught TypeError: x is not a function')).toBe('TypeError: x is not a function')
  })

  it('falls back to the last line, kept to one short line', () => {
    expect(errorLine('Killed\n\n')).toBe('Killed')
    expect(errorLine('   \n')).toBeNull()
    const long = errorLine(`ValueError: ${'x'.repeat(400)}`)!
    expect(Array.from(long)).toHaveLength(160)
    expect(long.endsWith('…')).toBe(true)
  })
})
