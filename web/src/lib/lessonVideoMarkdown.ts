import type { Root, RootContent } from 'mdast'
import { unified } from 'unified'
import remarkParse from 'remark-parse'
import DOMPurify from 'dompurify'
import { isLessonHtml } from './lessonHtml'
import { lessonVideoMarkerId } from './lessonVideoMarkers'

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
