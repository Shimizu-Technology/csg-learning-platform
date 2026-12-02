// @vitest-environment jsdom
import { describe, expect, it } from 'vitest'
import { newBlock, type BlockDraft } from './blockDraft'
import { applyShowUnder, showUnderGroups, showUnderValue, videoMarkerId } from './showUnder'

const html = '<h2>Create a task list</h2>\n<p>Open App.jsx.</p>\n<h3>Style it</h3>\n<p>Use flex.</p>'
const markdown = '## Add a task\n\nType a task and press Enter.\n\nThen clear the input.'

function lesson(): BlockDraft[] {
  const video = { ...newBlock('video'), id: 41, title: 'Create a task list' }
  const draftVideo = { ...newBlock('video'), title: 'Add a task' }
  const text = { ...newBlock('text'), id: 51, body: html }
  const exercise = { ...newBlock('exercise'), id: 52, title: 'Practice', body: markdown }
  const checkpoint = { ...newBlock('checkpoint'), id: 53, body: '## Not offered' }
  return [video, draftVideo, text, exercise, checkpoint]
}

describe('show under', () => {
  it('offers h2 and h3 headings from text and exercise blocks only', () => {
    const blocks = lesson()
    expect(showUnderGroups(blocks).map((group) => [group.label, group.headings.map((heading) => heading.text)])).toEqual([
      ['3. Text', ['Create a task list', 'Style it']],
      ['4. Practice', ['Add a task']],
    ])
  })

  it('places, moves and clears a video, leaving other bodies byte-identical', () => {
    const blocks = lesson()
    const [video, , text, exercise] = blocks
    const id = videoMarkerId(video)
    expect(showUnderValue(blocks, id)).toBe('top')

    const placed = applyShowUnder(blocks, id, `${text.key}:1`)
    expect(placed[2].body).toBe(`${html}\n<div data-lesson-video="41"></div>`)
    expect(placed[3]).toBe(exercise)
    expect(showUnderValue(placed, id)).toBe(`${text.key}:1`)

    const moved = applyShowUnder(placed, id, `${exercise.key}:0`)
    expect(moved[2].body).toBe(html)
    expect(moved[3].body).toBe(markdown.replace('Enter.', 'Enter.\n\n<div data-lesson-video="41"></div>'))
    expect(showUnderValue(moved, id)).toBe(`${exercise.key}:0`)

    const cleared = applyShowUnder(moved, id, 'top')
    expect(cleared.map((block) => block.body)).toEqual(blocks.map((block) => block.body))
    expect(showUnderValue(cleared, id)).toBe('top')
  })

  it('moves a video between ATX, setext and HTML headings in CRLF bodies', () => {
    const windowsHtml = html.replaceAll('\n', '\r\n')
    const windowsMarkdown = [
      '## Add a task', '', 'Type a task', 'and press Enter.', '', 'Then clear the input.', '',
      'Check the list', '--------------', '', 'Look for the new task.', '', 'Done.',
    ].join('\r\n')
    const blocks = lesson()
    blocks[2] = { ...blocks[2], body: windowsHtml }
    blocks[3] = { ...blocks[3], body: windowsMarkdown }
    const [video, , text, exercise] = blocks
    const id = videoMarkerId(video)
    const marker = '<div data-lesson-video="41"></div>'

    expect(showUnderGroups(blocks)[1].headings.map(({ level, text }) => [level, text]))
      .toEqual([[2, 'Add a task'], [2, 'Check the list']])

    const atx = applyShowUnder(blocks, id, `${exercise.key}:0`)
    expect(atx[3].body).toBe(windowsMarkdown.replace('and press Enter.', `and press Enter.\r\n\r\n${marker}`))
    expect(showUnderValue(atx, id)).toBe(`${exercise.key}:0`)

    const setext = applyShowUnder(atx, id, `${exercise.key}:1`)
    expect(setext[3].body).toBe(windowsMarkdown.replace('Look for the new task.', `Look for the new task.\r\n\r\n${marker}`))
    expect(showUnderValue(setext, id)).toBe(`${exercise.key}:1`)

    const moved = applyShowUnder(setext, id, `${text.key}:0`)
    expect(moved[3].body).toBe(windowsMarkdown)
    expect(moved[2].body).toBe(windowsHtml.replace('Open App.jsx.</p>', `Open App.jsx.</p>\r\n${marker}`))
    expect(showUnderValue(moved, id)).toBe(`${text.key}:0`)

    const cleared = applyShowUnder(moved, id, 'top')
    expect(cleared.map((block) => block.body)).toEqual(blocks.map((block) => block.body))
    expect(showUnderValue(cleared, id)).toBe('top')
  })

  it('uses a draft marker for an unsaved video and reports a hand-placed marker as text', () => {
    const blocks = lesson()
    const id = videoMarkerId(blocks[1])
    expect(id).toBe(`draft-${blocks[1].key}`)
    const placed = applyShowUnder(blocks, id, `${blocks[2].key}:0`)
    expect(placed[2].body).toContain(`<p>Open App.jsx.</p>\n<div data-lesson-video="${id}"></div>`)
    const hand = blocks.map((block, index) => index === 4 ? { ...block, body: '<div data-lesson-video="41"></div>' } : block)
    expect(showUnderValue(hand, '41')).toBe('text')
  })

  it('clearing a first marker keeps the indentation of an indented code block after it', () => {
    const blocks = lesson()
    const code = '    const x = 1\n    console.log(x)\n\nAfter the code.'
    const withMarker = blocks.map((block, index) => index === 2 ? { ...block, body: `<div data-lesson-video="41"></div>\n\n${code}` } : block)
    const cleared = applyShowUnder(withMarker, '41', 'top')
    expect(cleared[2].body).toBe(code)
    expect(cleared[3]).toBe(withMarker[3])
  })

  it('an outer heading whose intro holds an inner heading round-trips to the outer one', () => {
    const outer = '<h2>Outer</h2><div class="card"><h3>Inner</h3><p>Inside.</p></div><p>After.</p>'
    const blocks = lesson().map((block, index) => index === 2 ? { ...block, body: outer } : block)
    const id = videoMarkerId(blocks[0])
    expect(showUnderGroups(blocks)[0].headings.map((heading) => heading.text)).toEqual(['Outer', 'Inner'])

    const underOuter = applyShowUnder(blocks, id, `${blocks[2].key}:0`)
    expect(underOuter[2].body).toBe(outer.replace('</div>', '</div>\n<div data-lesson-video="41"></div>'))
    expect(showUnderValue(underOuter, id)).toBe(`${blocks[2].key}:0`)

    const underInner = applyShowUnder(underOuter, id, `${blocks[2].key}:1`)
    expect(underInner[2].body).toBe(outer.replace('Inside.</p>', 'Inside.</p>\n<div data-lesson-video="41"></div>'))
    expect(showUnderValue(underInner, id)).toBe(`${blocks[2].key}:1`)
    expect(applyShowUnder(underInner, id, 'top')[2].body).toBe(outer)
  })
})
