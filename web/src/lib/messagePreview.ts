import { markdownToPlainText, parseMessageBlocks } from './messageFormat'

/** Short plain-text copy for inbox, search and conversation rows. */
export function messagePreview(
  text: string | null | undefined,
  options: { codeFallback?: boolean } = {},
) {
  const source = text || ''
  if (!source.trim()) return 'Attachment'

  if (options.codeFallback !== false) {
    const blocks = parseMessageBlocks(source)
    if (blocks.some((block) => block.type === 'code') && blocks.every((block) => block.type === 'code' || block.type === 'spacer')) {
      return 'Code snippet'
    }
  }

  // An unmatched backtick is literal Markdown, but reads as noise in a short preview.
  const plain = markdownToPlainText(source).replace(/`+/g, '').trim()
  return plain.length > 80 ? `${plain.slice(0, 77)}...` : plain || 'Message'
}
