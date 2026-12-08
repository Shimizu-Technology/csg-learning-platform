/**
 * Reads the code Hafa Code's Get a hint attached (design note 6.1, 6.2): the
 * `#handoff=` payload is `z.` + base64url raw-DEFLATE JSON, or plain base64url
 * JSON. Anyone can craft such a link, so everything here is treated like code
 * the learner pasted: checked against the same bounds the server applies and
 * shown only as text. The panel loads this module only when code arrived.
 *
 * decodeHintCard never throws and never reports: any failure is null, and the
 * panel asks for a paste instead. Nothing about the input is logged, so no
 * error report can quote the learner's code.
 */

export interface HintCardFile {
  path: string
  content: string
}

export interface HintCardRun {
  /** ISO 8601 with an offset, or null when Hafa Code didn't say when. */
  at: string | null
  status: 'ok' | 'error'
  output: string
  /** Only the end of the output came along. */
  outputTrimmed: boolean
  /** For an error run, the error it ended with, as one line (errorLine). */
  error: string | null
}

export interface HintCard {
  files: HintCardFile[]
  /** Paths Hafa Code left out to stay under the code bound. */
  omitted: string[]
  /** null: not run yet in this session. */
  run: HintCardRun | null
  /** The code changed after the run above. */
  changedSinceRun: boolean
}

// The server's bounds for attached code (StudyHelper::StudentCode), counted
// here in UTF-16 units, which can only be more than its code points.
export const HINT_CODE_MAX = 8_000
export const HINT_FILES_MAX = 8
export const HINT_PATH_MAX = 100
export const HINT_OUTPUT_MAX = 3_000
/** The largest inflated payload read (the largest valid one is about 66 KB). */
export const HINT_INFLATED_MAX = 128 * 1024
/** The longest payload read, the hand-off address bound index.html applies. */
export const HINT_PAYLOAD_MAX = 32_000
/** Compressed bytes fed to the inflater at a time. */
export const HINT_INFLATE_SLICE = 256
const RUN_AT_MAX = 40
const RUN_AT = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,9})?(?:Z|[+-](\d{2}):(\d{2}))$/
// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001F\u007F]/
const COMPRESSED_PREFIX = 'z.'

function base64UrlBytes(text: string) {
  if (!/^[A-Za-z0-9_-]+$/.test(text)) return null
  const body = text.replace(/-/g, '+').replace(/_/g, '/')
  const binary = atob(body.padEnd(body.length + ((4 - (body.length % 4)) % 4), '='))
  return Uint8Array.from(binary, (char) => char.charCodeAt(0))
}

/** What inflateRaw has read so far, for tests: compressed bytes in, inflated bytes out. */
export interface InflateMeter {
  fed: number
  inflated: number
}

// Inflates in a stream, feeding the compressed bytes a small slice at a time
// only as the inflater asks for more, and stops past the cap. A small crafted
// payload can't expand into a large one: at most the cap plus what one
// slice inflates to is ever held.
export async function inflateRaw(bytes: Uint8Array, meter: InflateMeter = { fed: 0, inflated: 0 }) {
  let offset = 0
  const input = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (offset >= bytes.length) return controller.close()
      const slice = bytes.slice(offset, offset + HINT_INFLATE_SLICE)
      offset += slice.length
      meter.fed += slice.length
      controller.enqueue(slice)
    },
  }, { highWaterMark: 0 })
  const stream = input.pipeThrough(new DecompressionStream('deflate-raw') as unknown as ReadableWritablePair<Uint8Array, Uint8Array>)
  const reader = stream.getReader()
  const chunks: Uint8Array[] = []
  let total = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    total += value.length
    meter.inflated = total
    if (total > HINT_INFLATED_MAX) {
      void reader.cancel().catch(() => undefined)
      return null
    }
    chunks.push(value)
  }
  const out = new Uint8Array(total)
  let at = 0
  for (const chunk of chunks) {
    out.set(chunk, at)
    at += chunk.length
  }
  return out
}

// An ISO 8601 time with its offset that names a real moment: the server's
// Time.iso8601 refuses 2026-02-31 or 24:00, which Date.parse would roll over.
function realTime(at: string) {
  const match = at.length <= RUN_AT_MAX ? RUN_AT.exec(at) : null
  if (!match) return false
  const [year, month, day, hour, minute, second] = match.slice(1, 7).map(Number)
  const [offsetHours, offsetMinutes] = [Number(match[7] ?? 0), Number(match[8] ?? 0)]
  const date = new Date(Date.UTC(year, month - 1, day, hour, minute, second))
  return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day &&
    date.getUTCHours() === hour && date.getUTCMinutes() === minute && date.getUTCSeconds() === second &&
    offsetHours <= 23 && offsetMinutes <= 59
}

function validPath(path: unknown): path is string {
  return typeof path === 'string' && path.trim() !== '' && path.length <= HINT_PATH_MAX && !CONTROL.test(path)
}

function readFiles(raw: unknown): HintCardFile[] | null {
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > HINT_FILES_MAX) return null
  const files: HintCardFile[] = []
  let total = 0
  for (const file of raw) {
    if (!file || typeof file !== 'object') return null
    const { path, content } = file as Record<string, unknown>
    if (!validPath(path) || typeof content !== 'string') return null
    total += content.length
    files.push({ path, content })
  }
  if (total > HINT_CODE_MAX || new Set(files.map((file) => file.path)).size !== files.length) return null
  return files
}

function readRun(raw: unknown): HintCardRun | null | undefined {
  if (raw === null || raw === undefined) return null
  if (typeof raw !== 'object' || Array.isArray(raw)) return undefined
  const { at, status, output, outputTrimmed } = raw as Record<string, unknown>
  if (status !== 'ok' && status !== 'error') return undefined
  if (typeof output !== 'string' || output.length > HINT_OUTPUT_MAX) return undefined
  if (outputTrimmed !== undefined && typeof outputTrimmed !== 'boolean') return undefined
  let time: string | null = null
  if (at !== null && at !== undefined) {
    if (typeof at !== 'string' || !realTime(at)) return undefined
    time = at
  }
  return { at: time, status, output, outputTrimmed: outputTrimmed === true, error: status === 'error' ? errorLine(output) : null }
}

/** The payload's JSON, version 1, checked against the bounds; null otherwise. */
export function readHintCard(json: unknown): HintCard | null {
  if (!json || typeof json !== 'object' || Array.isArray(json)) return null
  const { v, files: rawFiles, omitted: rawOmitted, run: rawRun, changedSinceRun } = json as Record<string, unknown>
  if (v !== 1) return null
  const files = readFiles(rawFiles)
  if (!files) return null
  const omitted = rawOmitted === undefined ? [] : rawOmitted
  if (!Array.isArray(omitted) || !omitted.every(validPath)) return null
  const run = readRun(rawRun)
  if (run === undefined) return null
  if (changedSinceRun !== undefined && typeof changedSinceRun !== 'boolean') return null
  return { files, omitted, run, changedSinceRun: run !== null && changedSinceRun === true }
}

export async function decodeHintCard(payload: string): Promise<HintCard | null> {
  try {
    if (payload.length > HINT_PAYLOAD_MAX) return null
    const compressed = payload.startsWith(COMPRESSED_PREFIX)
    const bytes = base64UrlBytes(compressed ? payload.slice(COMPRESSED_PREFIX.length) : payload)
    if (!bytes || (!compressed && bytes.length > HINT_INFLATED_MAX)) return null
    const json = compressed ? await inflateRaw(bytes) : bytes
    if (!json) return null
    return readHintCard(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(json)))
  } catch {
    return null
  }
}

// An error line, as the ladder reads one (StudyHelper::Ladder::ERROR_LINE).
const ERROR_LINE = /^(?:[A-Za-z_]\w*\.)*(?:[A-Z]\w*(?:Error|Exception|Warning|Exit|Interrupt)|Exception|Error|Warning|StopIteration)(?::.*)?$/
const ERROR_LINE_SHOWN = 160

/**
 * The error a run ended with, as one line: the last line that names an
 * error (a traceback's own message), else the output's last line.
 */
export function errorLine(output: string) {
  const lines = output.split(/\r?\n/).map((line) => line.replace(/\s+/g, ' ').trim().replace(/^Uncaught /, '')).filter(Boolean)
  const line = [...lines].reverse().find((candidate) => ERROR_LINE.test(candidate)) ?? lines[lines.length - 1]
  if (!line) return null
  const chars = Array.from(line)
  return chars.length > ERROR_LINE_SHOWN ? `${chars.slice(0, ERROR_LINE_SHOWN - 1).join('')}…` : line
}
