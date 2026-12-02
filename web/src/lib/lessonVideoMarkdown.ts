import type { Root, RootContent } from 'mdast'
import { unified } from 'unified'
import remarkParse from 'remark-parse'
import DOMPurify from 'dompurify'
import { isLessonHtml } from './lessonHtml'
import { lessonVideoMarker, lessonVideoMarkerId } from './lessonVideoMarkers'

const htmlMarkup = /<!--[\s\S]*?-->|<!--|-->|<div data-lesson-video="(\d+|draft-[\w-]+)"><\/div>|<(?:"[^"]*"|'[^']*'|[^'">])*>/gi
const protectedTag = /^<(pre|code|script|style|textarea)(?=\s|>)/i
const closingTag = /^<\/([a-z]+)\s*>$/i

/** Feeds HTML in document order and calls `replace` only for markers outside code, script, textarea and comments. */
export function createMarkerScanner() {
  let excluded: string | undefined
  return (html: string, replace?: (id: string) => string | undefined) => html.replace(htmlMarkup, (tag, id?: string) => {
    if (excluded === 'comment') {
      if (tag === '-->') excluded = undefined
    } else if (excluded) {
      if (closingTag.exec(tag)?.[1].toLowerCase() === excluded) excluded = undefined
    } else if (tag === '<!--') {
      excluded = 'comment'
    } else {
      excluded = protectedTag.exec(tag)?.[1].toLowerCase()
      if (id && replace) return replace(id) ?? tag
    }
    return tag
  })
}

function visitHtml(parent: Root | RootContent, visit: (node: Extract<RootContent, { type: 'html' }>, nodes: RootContent[], index: number, block: boolean) => void) {
  if (!('children' in parent)) return
  const block = parent.type === 'root' || parent.type === 'blockquote' || parent.type === 'listItem'
  const nodes = parent.children as RootContent[]
  nodes.forEach((node, index) => {
    if (node.type === 'html') visit(node, nodes, index, block)
    else visitHtml(node, visit)
  })
}

function visitMarkers(root: Root, onMarker: (id: string, nodes: RootContent[], index: number) => void) {
  const scan = createMarkerScanner()
  visitHtml(root, (node, nodes, index, block) => {
    scan(node.value, block ? (id) => {
      if (/^\d+$/.test(id) && lessonVideoMarkerId(node.value) === id) onMarker(id, nodes, index)
      return undefined
    } : undefined)
  })
}

export function remarkLessonVideoMarkers() {
  return (root: Root) => {
    const seen = new Set<string>()
    visitMarkers(root, (id, nodes, index) => {
      if (seen.has(id)) return
      seen.add(id)
      nodes[index] = { type: 'paragraph', children: [], data: { hName: 'lesson-video-placement', hProperties: { 'data-lesson-video': id } } }
    })
  }
}

export function lessonVideoIds(body: string | null | undefined): string[] {
  if (!body?.includes('data-lesson-video')) return []
  const ids: string[] = []
  if (isLessonHtml(body)) {
    const clean = DOMPurify.sanitize(body, { RETURN_DOM_FRAGMENT: true })
    clean.querySelectorAll('div[data-lesson-video]').forEach((element) => {
      const id = element.getAttribute('data-lesson-video')
      if (id && /^\d+$/.test(id) && !element.closest('pre, code, textarea') && !element.hasChildNodes()) ids.push(id)
    })
  } else {
    visitMarkers(unified().use(remarkParse).parse(body), (id) => ids.push(id))
  }
  return ids
}


export function rewriteDraftVideoMarkers(body: string, resolve: (key: string) => string | number | undefined) {
  if (!body.includes('data-lesson-video="draft-')) return body
  const scan = createMarkerScanner()
  let offset = 0
  let result = ''
  visitHtml(unified().use(remarkParse).parse(body), (node, _nodes, _index, block) => {
    if (!node.position) return
    const from = node.position.start.offset ?? 0
    const to = node.position.end.offset ?? from
    const html = body.slice(from, to)
    // Closing tags can be inline even when their opener was a block.
    const rewritten = scan(html, block ? (id) => {
      const resolved = id.startsWith('draft-') ? resolve(id.slice(6)) : undefined
      return resolved === undefined ? undefined : lessonVideoMarker(resolved)
    } : undefined)
    result += body.slice(offset, from) + rewritten
    offset = to
  })
  return result + body.slice(offset)
}
