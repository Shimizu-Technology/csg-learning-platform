import { describe, expect, it } from 'vitest'
import { messagePreview } from './messagePreview'

describe('messagePreview', () => {
  it('returns Attachment for nullish or blank bodies', () => {
    expect(messagePreview(null)).toBe('Attachment')
    expect(messagePreview(undefined)).toBe('Attachment')
    expect(messagePreview('   ')).toBe('Attachment')
  })

  it('uses Code snippet for code-only inbox previews and keeps code text for search snippets', () => {
    const codeOnly = '```ruby\ncounter = 2\n```'
    expect(messagePreview(codeOnly)).toBe('Code snippet')
    expect(messagePreview(codeOnly, { codeFallback: false })).toBe('counter = 2')
  })

  it('strips Markdown syntax and truncates long previews', () => {
    expect(messagePreview('**Practice question** about `counter`\n```ruby\nputs 5\n```')).toBe(
      'Practice question about counter puts 5',
    )
    const longText = 'word '.repeat(25).trim()
    const formatted = messagePreview(longText)
    expect(formatted.length).toBe(80)
    expect(formatted.endsWith('...')).toBe(true)
  })
})
