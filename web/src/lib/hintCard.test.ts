import { deflateRawSync } from 'node:zlib'
import { describe, expect, it } from 'vitest'
import { HINT_CODE_MAX, HINT_INFLATED_MAX, HINT_OUTPUT_MAX, decodeHintCard, errorLine, readHintCard } from './hintCard'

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
