import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { expect, it } from 'vitest'
import { contrast, TEXT_CONTRAST } from './schoolPalette'
import { workspaceTokens } from './pythonWorkspaceTheme'

const css = readFileSync(resolve(__dirname, '../components/shared/pythonWorkspace.css'), 'utf8')
function color(role: string) {
  const value = css.match(new RegExp(`--py-${role}:\\s*(#[0-9a-f]{6});`, 'i'))?.[1]
  if (!value) throw new Error(`Missing Python workspace color: ${role}`)
  return value
}

it.each(Object.entries(workspaceTokens))('keeps %s at WCAG AA on editor and current-line backgrounds', (_, token) => {
  for (const surface of ['code', 'line']) {
    expect(contrast(token, color(surface))).toBeGreaterThanOrEqual(TEXT_CONTRAST)
  }
})

it('keeps line numbers, the filename, fallback text and bracket colors at AA', () => {
  for (const role of ['ink', 'gutter', 'blue', 'trace']) {
    for (const surface of ['code', 'line']) {
      expect(contrast(color(role), color(surface))).toBeGreaterThanOrEqual(TEXT_CONTRAST)
    }
  }
  // Pair levels one and two share the tested function and escape colors.
  expect(css).toContain(`color: #${workspaceTokens.function};`)
  expect(css).toContain(`color: #${workspaceTokens['string.escape']};`)
})

it.each(['ink', 'muted', 'trace', 'error'])('keeps output %s at WCAG AA', role => {
  expect(contrast(color(role), color('output'))).toBeGreaterThanOrEqual(TEXT_CONTRAST)
})

it('keeps even comments legible on a selection', () => {
  const selection = css.match(/--vscode-editor-selectionBackground: #([0-9a-f]{8});/i)![1]
  const alpha = parseInt(selection.slice(6), 16) / 255
  for (const surface of ['code', 'line']) {
    const background = color(surface).slice(1)
    const selected = [0, 2, 4].map(i => {
      const base = parseInt(background.slice(i, i + 2), 16)
      const overlay = parseInt(selection.slice(i, i + 2), 16)
      return Math.round(base * (1 - alpha) + overlay * alpha).toString(16).padStart(2, '0')
    }).join('')
    for (const [name, token] of Object.entries(workspaceTokens)) {
      expect(contrast(name === 'comment' ? color('selected-comment') : token, selected)).toBeGreaterThanOrEqual(TEXT_CONTRAST)
    }
  }
})
