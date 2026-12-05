import { markdownToPlainText, parseMessageBlocks } from './messageFormat'

/** Short plain-text copy for inbox and conversation rows. */
export function messagePreview(text: string) {
  if (!text.trim()) return 'Attachment'

  const blocks = parseMessageBlocks(text)
  if (blocks.some((block) => block.type === 'code') && blocks.every((block) => block.type === 'code' || block.type === 'spacer')) {
    return 'Code snippet'
  }

  // An unmatched backtick is literal Markdown, but reads as noise in a short preview.
  const plain = markdownToPlainText(text).replace(/`+/g, '').trim()
  return plain.length > 80 ? `${plain.slice(0, 77)}...` : plain || 'Message'
}
