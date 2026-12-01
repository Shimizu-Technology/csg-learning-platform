import type { Root, RootContent } from 'mdast'
import { unified } from 'unified'
import remarkParse from 'remark-parse'
import DOMPurify from 'dompurify'
import { isLessonHtml } from './lessonHtml'
import { lessonVideoMarker, lessonVideoMarkerId } from './lessonVideoMarkers'

function visitMarkers(parent: { children: RootContent[] }, onMarker: (id: string, nodes: RootContent[], index: number) => void) {
  parent.children.forEach((node, index) => {
    const id = node.type === 'html' ? lessonVideoMarkerId(node.value) : undefined
    if (id && /^\d+$/.test(id)) onMarker(id, parent.children, index)
    else if ('children' in node) visitMarkers(node as { children: RootContent[] }, onMarker)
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
      if (id && /^\d+$/.test(id) && !element.closest('pre') && !element.hasChildNodes()) ids.push(id)
    })
  } else {
    visitMarkers(unified().use(remarkParse).parse(body), (id) => ids.push(id))
  }
  return ids
}


const htmlMarkup = /<!--[\s\S]*?-->|<(pre|code|script|style|textarea)\b[^>]*>[\s\S]*?(?:<\/\1\s*>|$)|<div data-lesson-video="draft-([\w-]+)"><\/div>|<(?:"[^"]*"|'[^']*'|[^'">])*>/gi

export function rewriteDraftVideoMarkers(body: string, resolve: (key: string) => string | number | undefined) {
  if (!body.includes('data-lesson-video="draft-')) return body
  const rewriteHtml = (html: string) => html.replace(htmlMarkup, (match, _protectedTag, key) => {
    const id = key ? resolve(key) : undefined
    return id === undefined ? match : lessonVideoMarker(id)
  })

  const ranges: Array<{ start: number; end: number }> = []
  function collect(node: Root | RootContent) {
    if (node.type === 'html' && node.position) {
      const { start, end } = node.position
      const from = start.offset ?? 0
      const to = end.offset ?? from
      ranges.push({ start: from, end: to })
    } else if (node.type === 'root' || node.type === 'blockquote' || node.type === 'list' || node.type === 'listItem') {
      node.children.forEach((child) => collect(child as RootContent))
    }
  }
  collect(unified().use(remarkParse).parse(body))
  return ranges.reverse().reduce((result, { start, end }) =>
    result.slice(0, start) + rewriteHtml(result.slice(start, end)) + result.slice(end), body)
}
