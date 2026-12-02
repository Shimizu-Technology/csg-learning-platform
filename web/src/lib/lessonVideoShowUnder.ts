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
 * Markers that already follow the intro stay first, so a second video under
 * the same heading lands after them. When the heading is followed by another
 * heading, by bare text, or by the end of its parent, there is no intro and
 * the marker goes right after the heading (and any markers already there).
 *
 * HTML bodies get "\n" + marker, and clearing removes exactly that, so place,
 * move and clear leave the rest of an HTML body byte-identical. Markdown
 * bodies get the marker as its own HTML block, separated by blank lines.
 * Nothing new is stored: the markers are the ones the "Insert video" picker
 * writes, so the student layout, chips, copy and duplicate all keep working.
 */
import type { Root, RootContent } from 'mdast'
import { unified } from 'unified'
import remarkParse from 'remark-parse'
import { isLessonHtml } from './lessonHtml'
import { lessonVideoMarker, lessonVideoMarkerId } from './lessonVideoMarkers'

export type ShowUnderHeading = { level: 2 | 3; text: string; start: number; insertAt: number }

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
      if (code[0] === '#') return String.fromCodePoint(code[1].toLowerCase() === 'x' ? parseInt(code.slice(2), 16) : Number(code.slice(1)))
      return ENTITIES[code.toLowerCase()] ?? entity
    })
    .replace(/\s+/g, ' ').trim()
}

function htmlHeadings(html: string): ShowUnderHeading[] {
  const tokens = tokenize(html)
  const headings: ShowUnderHeading[] = []
  tokens.forEach((token, index) => {
    if (token.kind !== 'open' || (token.name !== 'h2' && token.name !== 'h3')) return
    const headingEnd = elementEnd(tokens, index)
    let insertAt = headingEnd
    let cursor = headingEnd
    let intro = false
    for (const item of tokens) {
      if (item.start < cursor) continue
      if (html.slice(cursor, item.start).trim()) break
      if (item.kind === 'marker') insertAt = item.end
      else if (item.kind === 'close' || intro || HEADING.test(item.name)) break
      else if (item.name || item.kind !== 'leaf') {
        intro = true
        insertAt = elementEnd(tokens, tokens.indexOf(item))
      }
      // A comment or doctype is not content: look past it without moving the marker.
      cursor = Math.max(item.end, insertAt)
    }
    headings.push({ level: token.name === 'h2' ? 2 : 3, text: htmlText(html.slice(token.start, headingEnd)), start: token.start, insertAt })
  })
  return headings
}

function mdText(node: RootContent): string {
  if ('value' in node && node.type !== 'html') return node.value
  return 'children' in node ? (node.children as RootContent[]).map(mdText).join('') : ''
}

const isMdMarker = (node: RootContent | undefined) => node?.type === 'html' && Boolean(lessonVideoMarkerId(node.value))
const parseMarkdown = (body: string) => unified().use(remarkParse).parse(body)

function markdownHeadings(body: string): ShowUnderHeading[] {
  const nodes = parseMarkdown(body).children
  const headings: ShowUnderHeading[] = []
  nodes.forEach((node, index) => {
    if (node.type !== 'heading' || (node.depth !== 2 && node.depth !== 3)) return
    let last: RootContent = node
    let next = index + 1
    while (isMdMarker(nodes[next])) last = nodes[next++]
    const intro = nodes[next]
    if (intro && intro.type !== 'heading') {
      last = intro
      next += 1
      while (isMdMarker(nodes[next])) last = nodes[next++]
    }
    headings.push({ level: node.depth, text: mdText(node).replace(/\s+/g, ' ').trim(), start: node.position?.start.offset ?? 0, insertAt: last.position?.end.offset ?? body.length })
  })
  return headings
}

/** The h2 and h3 headings a video can be shown under, in body order. */
export function showUnderHeadings(body: string | null | undefined): ShowUnderHeading[] {
  if (!body) return []
  return isLessonHtml(body) ? htmlHeadings(body) : markdownHeadings(body)
}

/** Removes every placement of this video from the body. */
export function clearVideoPlacement(body: string, id: string): string {
  if (!body.includes(`data-lesson-video="${id}"`)) return body
  if (isLessonHtml(body)) {
    const marker = lessonVideoMarker(id)
    // Placement writes "\n" + marker, so clearing removes that newline too.
    return [...body.matchAll(HTML_TOKEN)].filter((match) => match[0] === marker).reverse()
      .reduce((result, { index }) => {
        const start = result[index - 1] === '\n' ? index - 1 : index
        return result.slice(0, start) + result.slice(index + marker.length)
      }, body)
  }
  const ranges: Array<[number, number]> = []
  const visit = (children: RootContent[]) => children.forEach((node, index) => {
    if (node.type === 'html' && lessonVideoMarkerId(node.value) === id && node.position) {
      const previous = children[index - 1]?.position?.end.offset
      const following = children[index + 1]?.position?.start.offset
      ranges.push(previous !== undefined
        ? [previous, node.position.end.offset ?? previous]
        : [node.position.start.offset ?? 0, following ?? node.position.end.offset ?? 0])
    } else if (node.type === 'blockquote' || node.type === 'list' || node.type === 'listItem') visit(node.children as RootContent[])
  })
  visit((parseMarkdown(body) as Root).children)
  return ranges.reverse().reduce((result, [start, end]) => result.slice(0, start) + result.slice(end), body)
}

/** Places the video under the heading at `headingIndex` (from showUnderHeadings). */
export function placeVideoUnder(body: string, id: string, headingIndex: number): string {
  const heading = showUnderHeadings(body)[headingIndex]
  if (!heading) return body
  const before = body.slice(0, heading.insertAt)
  const after = body.slice(heading.insertAt)
  const marker = lessonVideoMarker(id)
  if (isLessonHtml(body)) return `${before}\n${marker}${after}`
  const gap = /^(?:\n[ \t]*\n|\s*$)/.test(after) ? '' : after.startsWith('\n') ? '\n' : '\n\n'
  return `${before}\n\n${marker}${gap}${after}`
}

/**
 * Where a video is placed in one body: the index of the heading whose section
 * holds its first marker, "text" for a marker before the first heading, or
 * null when the body has no marker for it.
 */
export function videoPlacementIn(body: string | null | undefined, id: string): number | 'text' | null {
  if (!body?.includes(`data-lesson-video="${id}"`)) return null
  const marker = lessonVideoMarker(id)
  let at = -1
  if (isLessonHtml(body)) {
    at = [...body.matchAll(HTML_TOKEN)].find((match) => match[0] === marker)?.index ?? -1
  } else {
    const find = (children: RootContent[]): number | undefined => {
      for (const node of children) {
        if (node.type === 'html' && lessonVideoMarkerId(node.value) === id) return node.position?.start.offset
        if (node.type === 'blockquote' || node.type === 'list' || node.type === 'listItem') {
          const found = find(node.children as RootContent[])
          if (found !== undefined) return found
        }
      }
    }
    at = find(parseMarkdown(body).children) ?? -1
  }
  if (at < 0) return null
  const headings = showUnderHeadings(body)
  const index = headings.filter((heading) => heading.start < at).length - 1
  return index >= 0 ? index : 'text'
}
