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

  it('clears a CRLF HTML marker and leaves the surrounding bytes intact', () => {
    const before = '<h2>Check the list</h2>\r\n<p>Open the list.</p>'
    const after = '\r\n\t<!-- Keep this comment. -->\r\n<p>Then add a task.</p>\r\n'
    const body = `${before}\r\n${marker('7')}${after}`
    expect(videoPlacementIn(body, '7')).toBe(0)
    expect(clearVideoPlacement(body, '7')).toBe(`${before}${after}`)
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
    // The documented exception: blocks on consecutive lines keep one blank line between them.
    expect(clearVideoPlacement(tight, '8')).toBe(body.replace('## Show state\n## Empty', '## Show state\n\n## Empty'))
    expect(placeVideoUnder('## A\n## B', '8', 0)).toBe(`## A\n\n${marker('8')}\n\n## B`)
    expect(clearVideoPlacement(placeVideoUnder('## A\n## B', '8', 0), '8')).toBe('## A\n\n## B')

    const end = placeVideoUnder(body, '9', 3)
    expect(end).toBe(`${body}\n\n${marker('9')}`)
    expect(clearVideoPlacement(end, '9')).toBe(body)
  })

  it('reports no placement for a body without the marker', () => {
    expect(videoPlacementIn(body, '7')).toBeNull()
    expect(videoPlacementIn(null, '7')).toBeNull()
    expect(placeVideoUnder(body, '7', 99)).toBe(body)
  })

  it('adds a CRLF blank line after a marker between adjacent headings', () => {
    const placed = placeVideoUnder('## A\r\n### B', '7', 0)
    expect(placed).toBe(`## A\r\n\r\n${marker('7')}\r\n\r\n### B`)
    expect(lessonVideoIds(placed)).toEqual(['7'])
    expect(clearVideoPlacement(placed, '7')).toBe('## A\r\n\r\n### B')
  })

  it('removes CRLF blank lines after a first marker and keeps the next block indented', () => {
    const code = '    const x = 1\r\n    console.log(x)\r\n\r\nAfter the code.'
    const body = `${marker('7')}\r\n \t\r\n${code}`
    expect(clearVideoPlacement(body, '7')).toBe(code)
  })
})

describe('code examples and edge cases', () => {
  it('leaves Markdown markers inside a <pre> split by blank lines alone', () => {
    const example = `<pre>\n\n${marker('7')}\n\n## Not a heading\n\n</pre>`
    const body = `## Placement\n\n${example}\n\nAfter the example.`
    expect(showUnderHeadings(body).map((heading) => heading.text)).toEqual(['Placement'])
    expect(videoPlacementIn(body, '7')).toBeNull()
    expect(clearVideoPlacement(body, '7')).toBe(body)
    expect(lessonVideoIds(body)).toEqual([])

    // The example is the intro, so the marker goes after its closing tag.
    const placed = placeVideoUnder(body, '7', 0)
    expect(placed).toBe(body.replace('</pre>', `</pre>\n\n${marker('7')}`))
    expect(videoPlacementIn(placed, '7')).toBe(0)
    expect(lessonVideoIds(placed)).toEqual(['7'])
    expect(clearVideoPlacement(placed, '7')).toBe(body)
  })

  it('leaves markers in an open Markdown comment and in HTML code, textarea and comments alone', () => {
    const comment = `## A\n\nIntro.\n\n<!--\n\n${marker('7')}\n\n-->\n\n${marker('7')}`
    expect(clearVideoPlacement(comment, '7')).toBe(`## A\n\nIntro.\n\n<!--\n\n${marker('7')}\n\n-->`)
    const html = `<h2>A</h2>\n<p>Use <code>${marker('7')}</code>.</p>\n<textarea>${marker('7')}</textarea>\n<!-- ${marker('7')} -->\n${marker('7')}`
    expect(videoPlacementIn(html, '7')).toBe(0)
    expect(clearVideoPlacement(html, '7')).toBe(html.slice(0, html.lastIndexOf(`\n${marker('7')}`)))
    const onlyExamples = html.slice(0, html.lastIndexOf(`\n${marker('7')}`))
    expect(videoPlacementIn(onlyExamples, '7')).toBeNull()
    expect(clearVideoPlacement(onlyExamples, '7')).toBe(onlyExamples)
  })

  it('clears duplicate markers side by side without eating the next block', () => {
    expect(clearVideoPlacement(`${marker('7')}\n\n${marker('7')}\n\nKeep this.`, '7')).toBe('Keep this.')
    expect(clearVideoPlacement(`Intro.\n\n${marker('7')}\n\n${marker('7')}\n\nKeep this.`, '7')).toBe('Intro.\n\nKeep this.')
    const html = `<h2>A</h2><p>B</p>\n${marker('7')}\n${marker('7')}<p>C</p>`
    expect(clearVideoPlacement(html, '7')).toBe('<h2>A</h2><p>B</p><p>C</p>')
  })

  it('places after a marker that follows the intro across a comment', () => {
    const body = `<h2>A</h2><p>B</p><!-- note -->${marker('1')}<p>C</p>`
    const placed = placeVideoUnder(body, '2', 0)
    expect(placed).toBe(body.replace(marker('1'), `${marker('1')}\n${marker('2')}`))
    expect(clearVideoPlacement(placed, '2')).toBe(body)
  })

  it('keeps an out-of-range character reference as written', () => {
    const body = '<h2>Big &#99999999; &#x110000; &#x1F600; &amp; small</h2><p>x</p>'
    expect(() => showUnderHeadings(body)).not.toThrow()
    expect(showUnderHeadings(body)[0].text).toBe('Big &#99999999; &#x110000; \u{1F600} & small')
  })

  it('refuses a marker id that is not a video id', () => {
    const body = '## A\n\nIntro.'
    for (const id of ['7"><script>', '', 'draft-', 'abc']) {
      expect(placeVideoUnder(body, id, 0)).toBe(body)
      expect(clearVideoPlacement(body, id)).toBe(body)
    }
    expect(placeVideoUnder(body, 'draft-a1_b', 0)).toContain('data-lesson-video="draft-a1_b"')
  })

  it('treats many comments followed by text as content, in linear time', () => {
    // A block of repeated comments ending in text used to backtrack exponentially in isComment.
    const intro = `${'<!---->'.repeat(40)}x`
    const body = `## A\n\n${intro}\n\nNext.`
    const started = performance.now()
    const placed = placeVideoUnder(body, '7', 0)
    expect(performance.now() - started).toBeLessThan(200)
    expect(placed).toBe(body.replace(intro, `${intro}\n\n${marker('7')}`))
    expect(clearVideoPlacement(placed, '7')).toBe(body)
  })

  it('skips a Markdown comment when choosing the intro, without moving the marker past it', () => {
    const body = '## A\n\n<!-- note -->\n\nIntro.\n\nMore.'
    const placed = placeVideoUnder(body, '7', 0)
    expect(placed).toBe(body.replace('Intro.', `Intro.\n\n${marker('7')}`))
    expect(videoPlacementIn(placed, '7')).toBe(0)
    expect(clearVideoPlacement(placed, '7')).toBe(body)

    const noIntro = '## A\n\n<!-- note -->\n\n## B'
    expect(placeVideoUnder(noIntro, '7', 0)).toBe(`## A\n\n${marker('7')}\n\n<!-- note -->\n\n## B`)
    const second = `## A\n\nIntro.\n\n<!-- note -->\n\n${marker('1')}\n\nMore.`
    expect(placeVideoUnder(second, '2', 0)).toBe(second.replace(marker('1'), `${marker('1')}\n\n${marker('2')}`))
    // A comment with blank lines inside is still one comment block, so it is skipped too.
    const long = '## A\n\n<!--\n\nhidden\n\n-->\n\nAfter.'
    expect(placeVideoUnder(long, '7', 0)).toBe(`${long}\n\n${marker('7')}`)
    expect(clearVideoPlacement(placeVideoUnder(long, '7', 0), '7')).toBe(long)
  })
})
