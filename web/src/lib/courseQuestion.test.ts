// @vitest-environment jsdom
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { courseQuestionContext, prefillCourseQuestion } from './courseQuestion'
import { composerDestinationKey, readComposerDraft, writeComposerDraft } from './messageComposerState'
import { markdownToPlainText } from './messageFormat'

beforeEach(() => localStorage.clear())
describe('course question draft handoff', () => {
  it('preserves an existing draft, appends context once, and isolates user/conversation', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const content = { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'My unsent question' }] }] }
    writeComposerDraft(key, { version: 1, body: 'My unsent question', content }, localStorage)
    expect(prefillCourseQuestion(7, 20, 'Lists', 'https://learn.test/lessons/42?cohort_id=4', localStorage)).toBe(true)
    const first = readComposerDraft(key, localStorage)!
    expect(first.body).toContain('My unsent question\n\nQuestion about: [Lists](https://learn.test/lessons/42?cohort_id=4)')
    expect(first.content.content?.[0]).toEqual(content.content[0])
    prefillCourseQuestion(7, 20, 'Lists', 'https://learn.test/lessons/42?cohort_id=4', localStorage)
    expect(readComposerDraft(key, localStorage)).toEqual(first)
    expect(readComposerDraft(composerDestinationKey(8, { type: 'dm', id: 20 }, null), localStorage)).toBeNull()
    expect(readComposerDraft(composerDestinationKey(7, { type: 'dm', id: 21 }, null), localStorage)).toBeNull()
  })
  it('does not duplicate context after the rich text editor normalizes paragraph spacing', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const original = { version: 1 as const, body: 'Question about:   [Lists](https://learn.test/lessons/42)\n\n\n', content: { type: 'doc', content: [] } }
    writeComposerDraft(key, original, localStorage)
    expect(prefillCourseQuestion(7, 20, 'Lists', 'https://learn.test/lessons/42', localStorage)).toBe(true)
    expect(readComposerDraft(key, localStorage)).toEqual(original)
  })
  it('preserves a full existing draft without appending beyond the message limit', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const original = { version: 1 as const, body: 'x'.repeat(4990), content: { type: 'doc', content: [] } }
    writeComposerDraft(key, original, localStorage)
    expect(prefillCourseQuestion(7, 20, 'Lists', 'https://learn.test/lessons/42', localStorage)).toBe(false)
    expect(readComposerDraft(key, localStorage)).toEqual(original)
  })
  it('dedupes an existing context link by destination URL when reopened with a numbered label', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const url = 'https://learn.test/lessons/42?cohort_id=4'
    expect(prefillCourseQuestion(7, 20, 'Lists', url, localStorage)).toBe(true)
    const first = readComposerDraft(key, localStorage)!
    expect(prefillCourseQuestion(7, 20, 'Lesson 42 · Lists', url, localStorage)).toBe(true)
    const second = readComposerDraft(key, localStorage)!
    expect(second).toEqual(first)
    expect(second.body.match(/Question about:/g)).toHaveLength(1)
  })
  it('keeps distinct lesson and exercise targets as separate links', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const lessonUrl = 'https://learn.test/lessons/42?cohort_id=4'
    const exerciseUrl = `${lessonUrl}#block-99`
    expect(prefillCourseQuestion(7, 20, 'Lesson 42 · Lists', lessonUrl, localStorage)).toBe(true)
    expect(prefillCourseQuestion(7, 20, 'Lesson 42 · Lists · Practice', exerciseUrl, localStorage)).toBe(true)
    const draft = readComposerDraft(key, localStorage)!
    expect(draft.body.match(/Question about:/g)).toHaveLength(2)
    expect(draft.body).toContain(`(${lessonUrl})`)
    expect(draft.body).toContain(`(${exerciseUrl})`)

    localStorage.clear()
    expect(prefillCourseQuestion(7, 20, 'Lesson 42 · Lists · Practice', exerciseUrl, localStorage)).toBe(true)
    expect(prefillCourseQuestion(7, 20, 'Lesson 42 · Lists', lessonUrl, localStorage)).toBe(true)
    expect(readComposerDraft(key, localStorage)!.body.match(/Question about:/g)).toHaveLength(2)
  })
  it('succeeds on a near-limit draft that already has the link under an older label', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const url = 'https://learn.test/lessons/42?cohort_id=4'
    const prefix = `${courseQuestionContext('Lists', url)}\n\n`
    const original = { version: 1 as const, body: `${prefix}${'x'.repeat(4990 - prefix.length)}`, content: { type: 'doc', content: [] } }
    writeComposerDraft(key, original, localStorage)
    expect(prefillCourseQuestion(7, 20, 'Lesson 42 · Lists', url, localStorage)).toBe(true)
    expect(readComposerDraft(key, localStorage)).toEqual(original)
  })
  it('writes a readable link with the lesson title instead of a raw URL', () => {
    expect(prefillCourseQuestion(7, 20, 'Loops [part 2]', 'https://learn.test/lessons/396?cohort_id=2', localStorage)).toBe(true)
    const draft = readComposerDraft(composerDestinationKey(7, { type: 'dm', id: 20 }, null), localStorage)!
    expect(draft.body).toBe('Question about: [Loops (part 2)](https://learn.test/lessons/396?cohort_id=2)\n\n')
    expect(draft.body).not.toMatch(/\n https?:\/\//)
    const paragraph = draft.content.content?.[0]
    const link = paragraph?.content?.find((node) => node.marks?.some((mark) => mark.type === 'link'))
    expect(link?.text).toBe('Loops (part 2)')
    expect(link?.marks?.[0]?.attrs?.href).toBe('https://learn.test/lessons/396?cohort_id=2')
  })
  it('keeps parentheses and spaces in the URL from ending the link early', () => {
    expect(courseQuestionContext('Lists', 'https://learn.test/lessons/42?q=a b(c)')).toBe('Question about: [Lists](https://learn.test/lessons/42?q=a%20b%28c%29)')
  })
  it.each([
    ['__init__ and *args', '[\\_\\_init\\_\\_ and \\*args]'],
    ['Use `map` here', '[Use \\`map\\` here]'],
    ['Loops [part 2]', '[Loops (part 2)]'],
    ['**Bold** _claims_', '[\\*\\*Bold\\*\\* \\_claims\\_]'],
  ])('keeps the lesson title %j literal in Markdown and Rich modes', (title, markdownLabel) => {
    expect(prefillCourseQuestion(7, 20, title, 'https://learn.test/lessons/9', localStorage)).toBe(true)
    const draft = readComposerDraft(composerDestinationKey(7, { type: 'dm', id: 20 }, null), localStorage)!
    expect(draft.body).toBe(`Question about: ${markdownLabel}(https://learn.test/lessons/9)\n\n`)
    const paragraph = draft.content.content?.[0]
    expect(paragraph?.type).toBe('paragraph')
    expect(paragraph?.content).toEqual([
      { type: 'text', text: 'Question about: ' },
      { type: 'text', text: title.replace('[', '(').replace(']', ')'), marks: [{ type: 'link', attrs: { href: 'https://learn.test/lessons/9', spelling: 'inline' } }] },
    ])
    // Read back as Markdown, the label is the title, not emphasis or code.
    expect(markdownToPlainText(draft.body).trim()).toBe(`Question about: ${title.replace('[', '(').replace(']', ')')}`)
  })
  it('reports a storage failure so navigation cannot silently lose context', () => {
    const storage = { getItem: vi.fn(() => null), setItem: vi.fn(() => { throw new Error('full') }) } as unknown as Storage
    expect(prefillCourseQuestion(7, 20, 'Lists', 'https://learn.test/lessons/42', storage)).toBe(false)
  })
  it('prefills an Ask Leon message and attaches the study helper thread source locally, updating the source on reopen', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const url = 'https://learn.test/lessons/42?cohort_id=4#block-7'
    expect(prefillCourseQuestion(7, 20, 'Sum a list', url, localStorage, {
      message: "I'm still stuck on Sum a list after the hints.",
      source: { type: 'study_helper_thread', id: 41, title: 'Sum a list' },
    })).toBe(true)
    const first = readComposerDraft(key, localStorage)!
    expect(first.body).toBe(`Question about: [Sum a list](${url})\n\nI'm still stuck on Sum a list after the hints.`)
    expect(first.source).toEqual({ type: 'study_helper_thread', id: 41, title: 'Sum a list', destination: url })

    // Reopening from a newer conversation on the same exercise updates the attached source without duplicating text.
    expect(prefillCourseQuestion(7, 20, 'Sum a list', url, localStorage, {
      message: "I'm still stuck on Sum a list after the hints.",
      source: { type: 'study_helper_thread', id: 42, title: 'Sum a list' },
    })).toBe(true)
    const updated = readComposerDraft(key, localStorage)!
    expect(updated.body).toBe(first.body)
    expect(updated.source).toEqual({ type: 'study_helper_thread', id: 42, title: 'Sum a list', destination: url })

    // Reopening the same exercise without a new source keeps the existing same-exercise source.
    expect(prefillCourseQuestion(7, 20, 'Sum a list', url, localStorage)).toBe(true)
    expect(readComposerDraft(key, localStorage)!.source).toEqual({ type: 'study_helper_thread', id: 42, title: 'Sum a list', destination: url })
  })
  it('drops a stale attached source when prefilling a different exercise with no conversation', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const urlA = 'https://learn.test/lessons/42?cohort_id=4#block-7'
    const urlB = 'https://learn.test/lessons/42?cohort_id=4#block-8'
    expect(prefillCourseQuestion(7, 20, 'Sum a list', urlA, localStorage, {
      message: "I'm still stuck on Sum a list after the hints.",
      source: { type: 'study_helper_thread', id: 5, title: 'Sum a list' },
    })).toBe(true)
    expect(readComposerDraft(key, localStorage)!.source).toEqual({ type: 'study_helper_thread', id: 5, title: 'Sum a list', destination: urlA })

    expect(prefillCourseQuestion(7, 20, 'Count items', urlB, localStorage, {
      message: "I'm still stuck on Count items after the hints.",
    })).toBe(true)
    const afterB = readComposerDraft(key, localStorage)!
    expect(afterB.body).toContain(urlB)
    expect(afterB.source).toBeUndefined()
  })
  it('drops exercise B\'s attached source when reopening exercise A without a thread (A -> B -> A)', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const urlA = 'https://learn.test/lessons/42?cohort_id=4#block-7'
    const urlB = 'https://learn.test/lessons/42?cohort_id=4#block-8'

    // 1. Open Ask on exercise A with no thread, leaving it unsent.
    expect(prefillCourseQuestion(7, 20, 'Sum a list', urlA, localStorage, {
      message: "I'm still stuck on Sum a list after the hints.",
    })).toBe(true)
    expect(readComposerDraft(key, localStorage)!.source).toBeUndefined()

    // 2. Open Ask on exercise B with thread 42.
    expect(prefillCourseQuestion(7, 20, 'Count items', urlB, localStorage, {
      message: "I'm still stuck on Count items after the hints.",
      source: { type: 'study_helper_thread', id: 42, title: 'Count items' },
    })).toBe(true)
    expect(readComposerDraft(key, localStorage)!.source).toEqual({
      type: 'study_helper_thread', id: 42, title: 'Count items', destination: urlB,
    })

    // 3. Reopen Ask on exercise A with no thread: draft still mentions A, so it must drop B's thread 42.
    const bodyBeforeReopen = readComposerDraft(key, localStorage)!.body
    expect(prefillCourseQuestion(7, 20, 'Sum a list', urlA, localStorage, {
      message: "I'm still stuck on Sum a list after the hints.",
    })).toBe(true)
    const afterReopenA = readComposerDraft(key, localStorage)!
    expect(afterReopenA.body).toBe(bodyBeforeReopen)
    expect(afterReopenA.source).toBeUndefined()

    // 4. Reopening exercise A with A's own new thread replaces the source cleanly.
    expect(prefillCourseQuestion(7, 20, 'Sum a list', urlA, localStorage, {
      message: "I'm still stuck on Sum a list after the hints.",
      source: { type: 'study_helper_thread', id: 99, title: 'Sum a list' },
    })).toBe(true)
    expect(readComposerDraft(key, localStorage)!.source).toEqual({
      type: 'study_helper_thread', id: 99, title: 'Sum a list', destination: urlA,
    })
  })
  it('truncates source display titles over 500 characters on both new drafts and existing-context updates', () => {
    const key = composerDestinationKey(7, { type: 'dm', id: 20 }, null)
    const url = 'https://learn.test/lessons/42?cohort_id=4#block-7'
    const longTitle = `Exercise ${'a'.repeat(550)}`
    const message = "I'm still stuck after the hints."

    expect(prefillCourseQuestion(7, 20, longTitle, url, localStorage, {
      message,
      source: { type: 'study_helper_thread', id: 71, title: longTitle },
    })).toBe(true)
    const created = readComposerDraft(key, localStorage)!
    expect(created.body).toContain(message)
    expect(created.source).toEqual({ type: 'study_helper_thread', id: 71, title: longTitle.slice(0, 500), destination: url })

    const updatedLongTitle = `Updated ${'b'.repeat(550)}`
    expect(prefillCourseQuestion(7, 20, updatedLongTitle, url, localStorage, {
      message,
      source: { type: 'study_helper_thread', id: 72, title: updatedLongTitle },
    })).toBe(true)
    const updated = readComposerDraft(key, localStorage)!
    expect(updated.body).toBe(created.body)
    expect(updated.source).toEqual({ type: 'study_helper_thread', id: 72, title: updatedLongTitle.slice(0, 500), destination: url })
  })
})
