import { markdownToEditorDoc } from '../components/shared/MarkdownEditor/markdownToEditorJson'
import { MESSAGE_BODY_LIMIT, MESSAGE_SOURCE_DESTINATION_LIMIT, MESSAGE_SOURCE_TITLE_LIMIT, messageCharacterCount, composerDestinationKey, readComposerDraft, writeComposerDraft, type StoredMessageSource } from './messageComposerState'
import { editorJsonToMarkdown } from './messageFormat'

/**
 * Link text without square brackets: escaped brackets would read as a Markdown
 * block in Rich mode, so "Loops [part 2]" becomes "Loops (part 2)".
 */
function linkText(text: string) {
  return text.replace(/\[/g, '(').replace(/\]/g, ')').replace(/\\/g, '/').replace(/\s+/g, ' ').trim()
}

/** A URL that can sit inside a Markdown link's (parentheses) without ending it early. */
function linkDestination(url: string) {
  return url.trim().replace(/\s/g, '%20').replace(/\(/g, '%28').replace(/\)/g, '%29')
}

/**
 * The question's context line: a readable link with the lesson's title, not a
 * raw URL ("Question about: [Loops](https://…/lessons/42?cohort_id=4)") (U-4.11).
 * Written by the composer's own serializer, so a title like `__init__`,
 * `*args` or one with backticks is escaped and reads literally in both
 * Markdown and Rich modes.
 */
export function courseQuestionContext(label: string, url: string) {
  return editorJsonToMarkdown({
    type: 'paragraph',
    content: [
      { type: 'text', text: 'Question about: ' },
      { type: 'text', text: linkText(label), marks: [{ type: 'link', attrs: { href: linkDestination(url) } }] },
    ],
  })
}

const QUESTION_CONTEXT_LINK = /Question about: \[(?:\\.|[^\]\\])*\]\(([^)\s]+)\)/g

function hasCourseQuestionContext(body: string, url: string) {
  const destination = linkDestination(url)
  for (const match of body.replace(/\s+/g, ' ').matchAll(QUESTION_CONTEXT_LINK)) {
    if (match[1] === destination) return true
  }
  return false
}

function normalizedDraftSource(source: StoredMessageSource | undefined, destination: string): StoredMessageSource | undefined {
  if (!source) return undefined
  const title = source.title.length <= MESSAGE_SOURCE_TITLE_LIMIT
    ? source.title
    : source.title.slice(0, MESSAGE_SOURCE_TITLE_LIMIT)
  const storedDestination = destination.length > 0 && destination.length <= MESSAGE_SOURCE_DESTINATION_LIMIT
    ? destination
    : undefined
  return storedDestination ? { ...source, title, destination: storedDestination } : { ...source, title }
}

/** Uses the same root-DM draft contract as Messages; never sends a message. */
export function prefillCourseQuestion(
  userId: number,
  conversationId: number,
  label: string,
  url: string,
  storage: Storage,
  options?: { message?: string; source?: StoredMessageSource },
) {
  const key = composerDestinationKey(userId, { type: 'dm', id: conversationId }, null)
  const previous = readComposerDraft(key, storage)
  const destination = linkDestination(url)
  const nextSource = normalizedDraftSource(options?.source, destination)
  if (previous?.body && hasCourseQuestionContext(previous.body, url)) {
    if (!nextSource) {
      // Keep an existing attached source only when it belongs to this same exercise.
      if (!previous.source || previous.source.destination === destination) return true
      writeComposerDraft(key, { version: previous.version, body: previous.body, content: previous.content }, storage)
      const saved = readComposerDraft(key, storage)
      return saved?.body === previous.body && saved?.source === undefined
    }
    writeComposerDraft(key, { ...previous, source: nextSource }, storage)
    const saved = readComposerDraft(key, storage)
    return saved?.body === previous.body
      && saved?.source?.type === nextSource.type
      && saved?.source?.id === nextSource.id
      && saved?.source?.destination === nextSource.destination
  }
  // A new exercise's Ask never carries over an older exercise's attached source.
  const context = courseQuestionContext(label, url)
  const messageText = options?.message?.trim()
  const body = messageText
    ? (previous?.body.trim() ? `${previous.body}\n\n${context}\n\n${messageText}` : `${context}\n\n${messageText}`)
    : (previous?.body.trim() ? `${previous.body}\n\n${context}\n\n` : `${context}\n\n`)
  if (messageCharacterCount(body) > MESSAGE_BODY_LIMIT) return false
  const extraNodes = messageText
    ? (markdownToEditorDoc(messageText).doc.content || [])
    : [{ type: 'paragraph' }]
  writeComposerDraft(key, {
    version: 1, body,
    content: { type: 'doc', content: [...(previous?.content.content || []), ...(markdownToEditorDoc(context).doc.content || []), ...extraNodes] },
    ...(nextSource ? { source: nextSource } : {}),
  }, storage)
  const saved = readComposerDraft(key, storage)
  return saved?.body === body && (!nextSource || (saved?.source?.type === nextSource.type && saved?.source?.id === nextSource.id))
}
