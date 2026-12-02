/**
 * "Show under:" placement for the "With the steps" video layout.
 *
 * A video is placed under an h2 or h3 heading by writing the usual
 * `<div data-lesson-video="ID"></div>` marker right after that heading's
 * section intro. The section intro is the first element after the heading,
 * in the same parent, that is not a heading and not another placement marker:
 *
 *   <h2>Add a task</h2>          <- heading
 *   <p>Open App.jsx.</p>         <- section intro, the marker goes after it
 *   <div data-lesson-video="2"></div>
 *   <p>Then add the input.</p>
 *
 * Comments are skipped. Markers that already follow the intro stay first, so
 * a second video under the same heading lands after them. When the heading
 * is followed by another heading, by bare text, or by the end of its parent,
 * there is no intro and the marker goes right after the heading (and any
 * markers already there). A Markdown intro that opens a code example, script
 * or comment split by blank lines runs until that example closes.
 *
 * Markers inside code, scripts, textareas and comments are examples, not
 * placements (createMarkerScanner, shared with the student renderer), so they
 * are never offered, moved or removed here.
 *
 * Writing and clearing use the body's LF or CRLF line breaks.
 * - HTML bodies get one line break plus the marker, and clearing removes
 *   both. Place, move and clear leave the rest of the body byte-identical.
 * - Markdown bodies get two line breaks before the marker and a blank line
 *   after it when the next block starts on the very next line.
 *   The blank line above keeps it a separate block for the student renderer
 *   and a chip in the editor. Clearing removes the marker and the blank line
 *   above it (back to the end of the previous block), so place, move and
 *   clear are byte-identical when blocks are separated by a blank line, as
 *   they usually are. One exception: two blocks on consecutive lines, such as
 *   "## A\n## B", keep one blank line between them after clearing. The
 *   result is the same Markdown; a marker the editor wrote in that spot looks
 *   identical, and removing its blank line could join two paragraphs.
 * Nothing new is stored: the markers are the ones the "Insert video" picker
 * writes, so the student layout, chips, copy and duplicate all keep working.
 */
import type { Root, RootContent } from 'mdast'
import { unified } from 'unified'
import remarkParse from 'remark-parse'
import { isLessonHtml } from './lessonHtml'
import { lessonVideoMarker, lessonVideoMarkerId } from './lessonVideoMarkers'
import { createMarkerScanner } from './lessonVideoMarkdown'

export type ShowUnderHeading = { level: 2 | 3; text: string; start: number; insertAt: number }
/** `introEnd`: where the heading's intro ends (the heading's own end when it has none). */
type Section = ShowUnderHeading & { introEnd: number }

const MARKER_ID = /^(?:\d+|draft-[\w-]+)$/

type Token = { start: number; end: number; kind: 'open' | 'close' | 'leaf' | 'marker'; name: string }

const HTML_TOKEN = /<!--[\s\S]*?-->|<(pre|code|script|style|textarea)\b[^>]*>[\s\S]*?(?:<\/\1\s*>|$)|<div data-lesson-video="(?:\d+|draft-[\w-]+)"><\/div>|<(?:"[^"]*"|'[^']*'|[^'">])*>/gi
const VOID = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta', 'param', 'source', 'track', 'wbr'])
const HEADING = /^h[1-6]$/

function tokenize(html: string): Token[] {
  return [...html.matchAll(HTML_TOKEN)].map((match) => {
    const start = match.index
    const end = start + match[0].length
    if (match[1] || match[0].startsWith('<!')) return { start, end, kind: 'leaf', name: (match[1] || '').toLowerCase() }
    if (lessonVideoMarkerId(match[0])) return { start, end, kind: 'marker', name: 'div' }
    const tag = /^<(\/?)([a-zA-Z][\w-]*)/.exec(match[0])
    if (!tag) return { start, end, kind: 'leaf', name: '' }
    const name = tag[2].toLowerCase()
    if (tag[1]) return { start, end, kind: 'close', name }
    return { start, end, kind: VOID.has(name) || match[0].endsWith('/>') ? 'leaf' : 'open', name }
  })
}

/** Where the element opened by tokens[index] ends, closing unclosed children on the way. */
function elementEnd(tokens: Token[], index: number): number {
  const open: string[] = []
  for (let i = index; i < tokens.length; i += 1) {
    const token = tokens[i]
    if (token.kind === 'open') open.push(token.name)
    else if (token.kind === 'close') {
      const at = open.lastIndexOf(token.name)
      // A close tag for an outer element ends this one where that tag starts.
      if (at < 0) return token.start
      open.length = at
    } else if (i === index) return token.end
    if (open.length === 0) return token.end
  }
  return tokens.at(-1)?.end ?? 0
}

const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' }
function htmlText(html: string) {
  return html.replace(/<[^>]*>/g, '')
    .replace(/&(#x[\da-f]+|#\d+|[a-z]+);/gi, (entity, code: string) => {
      if (code[0] === '#') {
        const point = code[1].toLowerCase() === 'x' ? parseInt(code.slice(2), 16) : Number(code.slice(1))
        return Number.isInteger(point) && point >= 0 && point <= 0x10ffff ? String.fromCodePoint(point) : entity
      }
      return ENTITIES[code.toLowerCase()] ?? entity
    })
    .replace(/\s+/g, ' ').trim()
}

function htmlHeadings(html: string): Section[] {
  const tokens = tokenize(html)
  const headings: Section[] = []
  tokens.forEach((token, index) => {
    if (token.kind !== 'open' || (token.name !== 'h2' && token.name !== 'h3')) return
    const headingEnd = elementEnd(tokens, index)
    let insertAt = headingEnd
    let introEnd = headingEnd
    let cursor = headingEnd
    let intro = false
    for (const item of tokens) {
      if (item.start < cursor) continue
      if (html.slice(cursor, item.start).trim()) break
      if (item.kind === 'leaf' && !item.name) {
        // A comment or doctype is not content: look past it without moving the marker.
        cursor = item.end
        continue
      }
      if (item.kind === 'marker') insertAt = item.end
      else if (item.kind === 'close' || intro || HEADING.test(item.name)) break
      else {
        intro = true
        insertAt = elementEnd(tokens, tokens.indexOf(item))
        introEnd = insertAt
      }
      cursor = Math.max(item.end, insertAt)
    }
    headings.push({ level: token.name === 'h2' ? 2 : 3, text: htmlText(html.slice(token.start, headingEnd)), start: token.start, insertAt, introEnd })
  })
  return headings
}

function mdText(node: RootContent): string {
  if ('value' in node && node.type !== 'html') return node.value
  return 'children' in node ? (node.children as RootContent[]).map(mdText).join('') : ''
}

const parseMarkdown = (body: string) => unified().use(remarkParse).parse(body)
type MdMarker = { id: string; node: RootContent; siblings: RootContent[]; index: number }

/**
 * One pass over a Markdown body in document order: its placement markers (the
 * block-level HTML nodes that are exactly a marker, outside code and
 * comments), and for each top-level node whether a code example or comment
 * was open before and after it.
 */
function scanMarkdown(body: string) {
  const root = parseMarkdown(body) as Root
  const scan = createMarkerScanner()
  const probe = lessonVideoMarker(0)
  // Scanning a bare marker changes no state, and is only reported when nothing is open.
  const open = () => {
    let live = false
    scan(probe, () => { live = true; return undefined })
    return !live
  }
  const markers: MdMarker[] = []
  const openBefore = new Map<RootContent, boolean>()
  const openAfter = new Map<RootContent, boolean>()
  const visit = (node: RootContent, siblings: RootContent[], index: number, block: boolean) => {
    if (node.type === 'html') {
      const id = lessonVideoMarkerId(node.value)
      scan(node.value, block ? (found) => {
        if (found === id) markers.push({ id, node, siblings, index })
        return undefined
      } : undefined)
    } else if ('children' in node) {
      const children = node.children as RootContent[]
      children.forEach((child, at) => visit(child, children, at, node.type === 'blockquote' || node.type === 'listItem'))
    }
  }
  root.children.forEach((node, index) => {
    openBefore.set(node, open())
    visit(node, root.children, index, true)
    openAfter.set(node, open())
  })
  return { nodes: root.children, markers, openBefore, openAfter }
}

/** A whole comment in its own HTML block: not content, so it is never the intro. */
const isComment = (node: RootContent | undefined) =>
  node?.type === 'html' && node.value.includes('<!--') && node.value.replace(/<!--[\s\S]*?-->/g, '').trim() === ''

function markdownHeadings(body: string): Section[] {
  const { nodes, markers, openBefore, openAfter } = scanMarkdown(body)
  const live = new Set(markers.map((marker) => marker.node))
  const headings: Section[] = []
  // Steps past markers (the new one goes after them) and comments (skipped without moving it).
  const skip = (from: number, last: RootContent) => {
    let next = from
    while (nodes[next] && (live.has(nodes[next]) || isComment(nodes[next]))) {
      if (live.has(nodes[next])) last = nodes[next]
      next += 1
    }
    return { next, last }
  }
  nodes.forEach((node, index) => {
    if (node.type !== 'heading' || (node.depth !== 2 && node.depth !== 3) || openBefore.get(node)) return
    let { next, last } = skip(index + 1, node)
    let introEnd = node.position?.end.offset ?? body.length
    const intro = nodes[next]
    if (intro && intro.type !== 'heading') {
      last = intro
      next += 1
      // A code example or comment split by blank lines is one intro.
      while (openAfter.get(last) && nodes[next]) last = nodes[next++]
      introEnd = last.position?.end.offset ?? body.length
      last = skip(next, last).last
    }
    headings.push({
      level: node.depth, text: mdText(node).replace(/\s+/g, ' ').trim(), start: node.position?.start.offset ?? 0,
      insertAt: last.position?.end.offset ?? body.length, introEnd,
    })
  })
  return headings
}

/** The h2 and h3 headings a video can be shown under, in body order. */
export function showUnderHeadings(body: string | null | undefined): ShowUnderHeading[] {
  return sections(body)
}

function sections(body: string | null | undefined): Section[] {
  if (!body) return []
  return isLessonHtml(body) ? htmlHeadings(body) : markdownHeadings(body)
}

/** The body with each live marker for `id` (outside code and comments) replaced by `mark`, or by `mark` only the first time. */
function markHtml(body: string, id: string, first = false) {
  let mark = '\u0000'
  while (body.includes(mark)) mark += '\u0000'
  let found = false
  const marked = createMarkerScanner()(body, (match) => {
    if (match !== id || (first && found)) return undefined
    found = true
    return mark
  })
  return { marked, mark }
}

/** Removes every placement of this video from the body. Markers in code examples stay. */
export function clearVideoPlacement(body: string, id: string): string {
  if (!MARKER_ID.test(id) || !body.includes(`data-lesson-video="${id}"`)) return body
  if (isLessonHtml(body)) {
    // Placement writes one line break before the marker, so clearing removes it too.
    const { marked, mark } = markHtml(body, id)
    return marked.split(mark).reduce((result, part) => result.replace(/\r?\n$/, '') + part)
  }
  // [start, end, first in its container]: a first marker also takes the blank lines after it.
  const ranges = scanMarkdown(body).markers.flatMap(({ id: found, node, siblings, index }): Array<[number, number, boolean]> => {
    if (found !== id || !node.position) return []
    const start = node.position.start.offset ?? 0
    const end = node.position.end.offset ?? start
    const previous = siblings[index - 1]?.position?.end.offset
    return [previous === undefined ? [start, end, true] : [previous, end, false]]
  }).sort((a, b) => a[0] - b[0])
  // Two markers side by side can claim the same newlines: merge before cutting.
  const merged = ranges.reduce<Array<[number, number, boolean]>>((all, range) => {
    const last = all.at(-1)
    if (last && range[0] <= last[1]) last[1] = Math.max(last[1], range[1])
    else all.push([...range])
    return all
  }, [])
  return merged.reverse().reduce((result, [start, end, first]) => {
    // Only the blank lines: the next line keeps its indentation (an indented code block stays one).
    const cut = first ? end + (/^(?:[ \t]*\r?\n)*/.exec(result.slice(end))?.[0].length ?? 0) : end
    return result.slice(0, start) + result.slice(cut)
  }, body)
}

/** Places the video under the heading at `headingIndex` (from showUnderHeadings). */
export function placeVideoUnder(body: string, id: string, headingIndex: number): string {
  const heading = showUnderHeadings(body)[headingIndex]
  if (!heading || !MARKER_ID.test(id)) return body
  const marker = lessonVideoMarker(id)
  const before = body.slice(0, heading.insertAt)
  const after = body.slice(heading.insertAt)
  const nextNewline = /^\r?\n/.exec(after)?.[0]
  const newline = nextNewline ?? /\r?\n/.exec(body)?.[0] ?? '\n'
  if (isLessonHtml(body)) return `${before}${newline}${marker}${after}`
  const blankLine = newline.repeat(2)
  const gap = /^(?:\r?\n[ \t]*\r?\n|\s*$)/.test(after) ? '' : nextNewline ? newline : blankLine
  return `${before}${blankLine}${marker}${gap}${after}`
}

/**
 * Where a video is placed in one body: the index of the heading whose section
 * holds its first marker, "text" for a marker before the first heading, or
 * null when the body has no marker for it (markers in code examples don't count).
 */
export function videoPlacementIn(body: string | null | undefined, id: string): number | 'text' | null {
  if (!body?.includes(`data-lesson-video="${id}"`)) return null
  let at = -1
  if (isLessonHtml(body)) {
    const { marked, mark } = markHtml(body, id, true)
    at = marked.indexOf(mark)
  } else {
    at = scanMarkdown(body).markers.find((marker) => marker.id === id)?.node.position?.start.offset ?? -1
  }
  if (at < 0) return null
  // Same ownership as placing: a heading inside another heading's intro doesn't own
  // a marker that comes after that whole intro.
  const all = sections(body)
  const above = all.filter((heading) => heading.start < at)
  const owner = above.filter((heading) => !above.some((outer) =>
    outer.start < heading.start && heading.start < outer.introEnd && outer.introEnd <= at)).at(-1)
  return owner ? all.indexOf(owner) : 'text'
}
