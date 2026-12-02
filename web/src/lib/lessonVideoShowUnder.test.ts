// @vitest-environment jsdom
import { describe, expect, it } from 'vitest'
import { clearVideoPlacement, placeVideoUnder, showUnderHeadings, videoPlacementIn } from './lessonVideoShowUnder'
import { lessonVideoIds } from './lessonVideoMarkdown'

const marker = (id: string) => `<div data-lesson-video="${id}"></div>`

const html = [
  '<h2>Create a task list</h2>',
  '<p>Open <code>App.jsx</code> &amp; start.</p>',
  '<p>Then add the list.</p>',
  '<!-- note -->',
  '<h3>Style it</h3>',
  '<ul>',
  '  <li>Use <strong>flex</strong></li>',
  '  <li>Add gaps</li>',
  '</ul>',
  '<pre><code>&lt;h2&gt;Not a heading&lt;/h2&gt;\n<div data-lesson-video="3"></div></code></pre>',
  '<h2>Show state</h2>',
  '<h3>Empty</h3><p>No tasks yet.</p>',
].join('\n')

describe('showUnderHeadings', () => {
  it('lists h2 and h3 headings of an HTML body with their section intro', () => {
    const headings = showUnderHeadings(html)
    expect(headings.map(({ level, text }) => [level, text])).toEqual([
      [2, 'Create a task list'], [3, 'Style it'], [2, 'Show state'], [3, 'Empty'],
    ])
    expect(html.slice(0, headings[0].insertAt).endsWith('<p>Open <code>App.jsx</code> &amp; start.</p>')).toBe(true)
    expect(html.slice(0, headings[1].insertAt).endsWith('</ul>')).toBe(true)
    // A heading followed by another heading has no intro: the marker follows the heading.
    expect(html.slice(0, headings[2].insertAt).endsWith('<h2>Show state</h2>')).toBe(true)
    expect(html.slice(0, headings[3].insertAt).endsWith('<p>No tasks yet.</p>')).toBe(true)
  })

  it('looks inside wrappers and past comments, and ignores headings in code', () => {
    const body = '<div class="lesson"><h2>Setup</h2><!-- c --><p>Install it.</p></div><pre>## Not\n<h3>Not</h3></pre>'
    const [heading, ...rest] = showUnderHeadings(body)
    expect(rest).toEqual([])
    expect(body.slice(0, heading.insertAt)).toBe('<div class="lesson"><h2>Setup</h2><!-- c --><p>Install it.</p>')
    const bare = '<div><h2>End</h2></div>'
    expect(bare.slice(0, showUnderHeadings(bare)[0].insertAt)).toBe('<div><h2>End</h2>')
  })

  it('lists Markdown headings, ATX and setext, but not h1, h4 or fenced code', () => {
    const body = '# Title\n\n## First\n\nIntro.\n\nMore.\n\nSecond\n------\n\n```md\n## fenced\n```\n\n#### Deep\n\n### Third'
    expect(showUnderHeadings(body).map(({ level, text }) => [level, text])).toEqual([[2, 'First'], [2, 'Second'], [3, 'Third']])
  })
})

describe('placeVideoUnder on an HTML body', () => {
  it('places, moves and clears without touching any other byte', () => {
    const placed = placeVideoUnder(html, '7', 0)
    expect(placed).toBe(html.replace('start.</p>', `start.</p>\n${marker('7')}`))
    expect(lessonVideoIds(placed)).toEqual(['7'])
    expect(videoPlacementIn(placed, '7')).toBe(0)

    const moved = placeVideoUnder(clearVideoPlacement(placed, '7'), '7', 1)
    expect(moved).toBe(html.replace('</ul>', `</ul>\n${marker('7')}`))
    expect(videoPlacementIn(moved, '7')).toBe(1)

    expect(clearVideoPlacement(moved, '7')).toBe(html)
    expect(videoPlacementIn(clearVideoPlacement(moved, '7'), '7')).toBeNull()
  })

  it('keeps markers in code untouched and puts a second video after the first', () => {
    const first = placeVideoUnder(html, '3', 0)
    const both = placeVideoUnder(first, 'draft-abc', 0)
    expect(both).toBe(html.replace('start.</p>', `start.</p>\n${marker('3')}\n${marker('draft-abc')}`))
    expect(clearVideoPlacement(both, '3')).toBe(html.replace('start.</p>', `start.</p>\n${marker('draft-abc')}`))
    expect(clearVideoPlacement(clearVideoPlacement(both, 'draft-abc'), '3')).toBe(html)
  })

  it('places under a heading with no intro and clears a hand-placed marker', () => {
    const placed = placeVideoUnder(html, '9', 2)
    expect(placed).toBe(html.replace('<h2>Show state</h2>', `<h2>Show state</h2>\n${marker('9')}`))
    expect(clearVideoPlacement(placed, '9')).toBe(html)
    const hand = `<p>Intro.</p>\n${marker('4')}\n<h2>Later</h2>`
    expect(videoPlacementIn(hand, '4')).toBe('text')
    expect(clearVideoPlacement(hand, '4')).toBe('<p>Intro.</p>\n<h2>Later</h2>')
  })

  it('keeps a body that starts with a marker as HTML', () => {
    const body = `${marker('1')}\n<h2>A</h2><p>B</p>`
    const placed = placeVideoUnder(body, '2', 0)
    expect(placed).toBe(`${marker('1')}\n<h2>A</h2><p>B</p>\n${marker('2')}`)
    expect(clearVideoPlacement(placed, '2')).toBe(body)
  })
})

describe('placeVideoUnder on a Markdown body', () => {
  const body = '## Create a task list\n\nOpen App.jsx.\n\nThen add the list.\n\n### Style it\n- flex\n- gaps\n\n## Show state\n## Empty\nNo tasks yet.'

  it('writes the marker as its own block after the section intro', () => {
    const placed = placeVideoUnder(body, '7', 0)
    expect(placed).toBe(body.replace('Open App.jsx.', `Open App.jsx.\n\n${marker('7')}`))
    expect(lessonVideoIds(placed)).toEqual(['7'])
    expect(clearVideoPlacement(placed, '7')).toBe(body)
    expect(videoPlacementIn(placed, '7')).toBe(0)
  })

  it('separates the marker from a following block and clears it again', () => {
    const list = placeVideoUnder(body, '7', 1)
    expect(list).toContain(`- gaps\n\n${marker('7')}\n\n## Show state`)
    expect(lessonVideoIds(list)).toEqual(['7'])
    expect(clearVideoPlacement(list, '7')).toBe(body)

    const tight = placeVideoUnder(body, '8', 2)
    expect(tight).toContain(`## Show state\n\n${marker('8')}\n\n## Empty`)
    expect(lessonVideoIds(tight)).toEqual(['8'])
    expect(showUnderHeadings(clearVideoPlacement(tight, '8')).map((heading) => heading.text)).toEqual(showUnderHeadings(body).map((heading) => heading.text))

    const end = placeVideoUnder(body, '9', 3)
    expect(end).toBe(`${body}\n\n${marker('9')}`)
    expect(clearVideoPlacement(end, '9')).toBe(body)
  })

  it('reports no placement for a body without the marker', () => {
    expect(videoPlacementIn(body, '7')).toBeNull()
    expect(videoPlacementIn(null, '7')).toBeNull()
    expect(placeVideoUnder(body, '7', 99)).toBe(body)
  })
})
