import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

/*
 * Raw colours lint (U-6.1, design spec §7). Components use colour roles only
 * (bg-surface-raised, text-ink, border-line, text-danger-ink, bg-media …),
 * so every screen works in light and dark. This fails on:
 *
 * - Tailwind palette utilities: bg-surface-raised, text-ink-secondary, bg-danger-solid,
 *   ring-black/5, from-sky-400 …
 * - the old numbered ramps that only had light values: text-primary-ink,
 *   bg-action-primary, bg-warning-soft, text-success-ink …
 * - arbitrary colour values: bg-[#fff], text-[rgb(0_0_0)] …
 * - hex colours in TypeScript, except files that mirror tokens for a
 *   third-party API and are checked against index.css by their own test.
 *
 * Adding an exception: only for something that can't take a role (a
 * third-party widget's API, for example). Add `'<file>': '<why>'` below.
 */
const HEX_ALLOWED: Record<string, string> = {
  'src/lib/themeColors.ts': 'theme-color meta values for the browser chrome; asserted against index.css in theme.test.ts',
  'src/lib/clerkAppearance.ts': "Clerk's appearance API takes colour strings, not CSS variables; asserted against index.css in clerkAppearance.test.ts",
  'src/lib/monacoTheme.ts': 'Monaco theme colours (its API needs hex); asserted against index.css in theme.test.ts',
  'src/lib/schoolPalette.ts': "a school's colour tokens computed from its accent, with the surfaces they sit on mirrored from index.css; asserted in tokens.test.ts",
  'src/lib/schoolBrand.ts': "a school's generated tab icon (an SVG data URL needs literal colours)",
}

const PALETTE = 'white|black|slate|gray|zinc|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose'
const RAMPS = 'ruby|primary|success|warning|danger|info|pending'
const UTILITIES = 'bg|text|border(?:-[trblxyse])?|ring(?:-offset)?|outline|divide|from|via|to|fill|stroke|decoration|placeholder|accent|caret|shadow|inset-shadow|drop-shadow'

const RAW_CLASS = new RegExp(
  `(?<![\\w-])(?:${UTILITIES})-(?:(?:${PALETTE})(?:-\\d{2,3})?|(?:${RAMPS})-\\d{2,3})(?:\\/\\d+)?(?![\\w-])`,
  'g',
)
const ARBITRARY_COLOR = new RegExp(`(?<![\\w-])(?:${UTILITIES})-\\[(?:#|rgb|hsl|oklch|color:)[^\\]]*\\]`, 'g')
const HEX = /['"`]#[0-9a-fA-F]{3,8}['"`]/g
// The typography plugin's colour themes (prose-slate, prose-gray …): use prose-tokens.
const PROSE_THEME = new RegExp(`(?<![\\w-])prose-(?:${PALETTE})(?![\\w-])`, 'g')
// Undefined semantic utilities that Tailwind v4 silently drops because index.css defines
// `--color-action-primary`, `--color-on-action`, `--color-primary-soft`, `--color-primary-ink`, etc.
const NON_CLASS_ATTR = /\b(?:data-[\w-]+|id|htmlFor|aria-[\w-]+|href|to|src|alt|name|placeholder|title|type|role)\s*=\s*(?:"[^"]*"|'[^']*')/g
const UNDEFINED_SEMANTIC_CLASS = new RegExp(
  `(?<![\\w-])(?:${UTILITIES})-(?:primary|accent|on-primary)(?:\\/\\d+)?(?![\\w-])`,
  'g',
)

const root = resolve(__dirname, '../..')

function sources(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name)
    if (statSync(path).isDirectory()) return sources(path)
    return /\.(ts|tsx)$/.test(name) && !/\.test\.(ts|tsx)$/.test(name) && !path.includes(`${join('src', 'test')}`) ? [path] : []
  })
}

export function findRawColors(source: string, allowHex = false) {
  const lines = source.split('\n')
  const hits: string[] = []
  lines.forEach((line, index) => {
    // "#812" in a comment is a record number, not a colour.
    const comment = /^\s*(\/\/|\/?\*)/.test(line)
    for (const pattern of allowHex || comment ? [RAW_CLASS, ARBITRARY_COLOR, PROSE_THEME] : [RAW_CLASS, ARBITRARY_COLOR, PROSE_THEME, HEX]) {
      for (const match of line.matchAll(pattern)) hits.push(`${index + 1}: ${match[0]}`)
    }
  })
  return hits
}

export function findUndefinedSemanticClasses(source: string) {
  const lines = source.split('\n')
  const hits: string[] = []
  lines.forEach((line, index) => {
    if (/^\s*(\/\/|\/?\*)/.test(line)) return
    const stripped = line.replace(NON_CLASS_ATTR, '')
    for (const match of stripped.matchAll(UNDEFINED_SEMANTIC_CLASS)) hits.push(`${index + 1}: ${match[0]}`)
  })
  return hits
}

describe('raw colours lint', () => {
  it('finds raw palette, ramp, arbitrary and hex colours, and leaves roles alone', () => {
    expect(findRawColors('className="bg-white text-slate-600 hover:bg-red-600/90 ring-black/5"').map((hit) => hit.split(': ')[1]))
      .toEqual(['bg-white', 'text-slate-600', 'bg-red-600/90', 'ring-black/5'])
    expect(findRawColors("tone: 'bg-warning-50 text-success-700 border-ruby-200 bg-primary-600'")).toHaveLength(4)
    expect(findRawColors('className="bg-[#fff] text-[rgb(0_0_0)]"')).toHaveLength(2)
    expect(findRawColors('className="prose prose-slate prose-a:text-primary-ink"')).toHaveLength(1)
    expect(findRawColors('className="prose prose-tokens"')).toEqual([])
    expect(findRawColors("const color = '#1e1e1e'")).toHaveLength(1)
    expect(findRawColors("const color = '#1e1e1e'", true)).toHaveLength(0)
    expect(findRawColors('className="bg-surface-raised text-ink border-line text-danger-ink bg-warning-soft bg-action-primary text-on-action bg-media/80 ring-ink/5 text-primary-ink"')).toEqual([])
    // Words that only look like colours are not utilities.
    expect(findRawColors('const whiteSpace = "white-space"; label="Black History Month"; id="text-whitelist"')).toEqual([])
  })

  it('no component uses a raw colour', () => {
    const failures: string[] = []
    for (const file of sources(join(root, 'src'))) {
      const name = relative(root, file).replaceAll('\\', '/')
      const hits = findRawColors(readFileSync(file, 'utf8'), name in HEX_ALLOWED)
      failures.push(...hits.map((hit) => `${name}:${hit}`))
    }
    expect(failures, 'Use a colour role from index.css (bg-surface-raised, text-ink-secondary, text-danger-ink …)').toEqual([])
  })

  it('catches undefined semantic utilities (bg-primary, border-primary, text-on-primary, focus:ring-on-primary, accent-primary, bg-accent) while ignoring non-class attributes and allowing defined roles', () => {
    expect(
      findUndefinedSemanticClasses('className="bg-primary border-primary text-on-primary focus:ring-on-primary accent-primary bg-accent text-primary hover:bg-primary/90"')
        .map((hit) => hit.split(': ')[1]),
    ).toEqual(['bg-primary', 'border-primary', 'text-on-primary', 'ring-on-primary', 'accent-primary', 'bg-accent', 'text-primary', 'bg-primary/90'])
    expect(
      findUndefinedSemanticClasses('data-testid="bg-primary" id="border-primary" aria-label="text-on-primary"'),
    ).toEqual([])
    expect(
      findUndefinedSemanticClasses('className="bg-action-primary border-action-primary text-on-action focus:ring-on-action accent-action-primary bg-primary-soft text-primary-ink border-primary-soft-line text-primary-soft-ink"'),
    ).toEqual([])
  })

  it('no component uses undefined semantic utilities', () => {
    const failures: string[] = []
    for (const file of sources(join(root, 'src'))) {
      const name = relative(root, file).replaceAll('\\', '/')
      const hits = findUndefinedSemanticClasses(readFileSync(file, 'utf8'))
      failures.push(...hits.map((hit) => `${name}:${hit}`))
    }
    expect(failures, 'Use defined Tailwind v4 tokens from index.css (bg-action-primary, border-action-primary, text-on-action, accent-action-primary …)').toEqual([])
  })

  it('keeps every hex exception in use', () => {
    for (const file of Object.keys(HEX_ALLOWED)) {
      expect(readFileSync(join(root, file), 'utf8'), file).toMatch(HEX)
    }
  })

  it('keeps raw colours in index.css inside the token blocks', () => {
    const css = readFileSync(join(root, 'src/index.css'), 'utf8')
    const outside = css
      // Token declarations (--csg-*, --color-*, shadows) may hold literal colours.
      .replace(/^\s*--[\w-]+:[^;]*;/gm, '')
      // The self-hosted font notice and comments.
      .replace(/\/\*[\s\S]*?\*\//g, '')
    expect(outside.match(/#[0-9a-fA-F]{3,8}\b|rgba?\([^)]*\)|hsla?\([^)]*\)/g) || []).toEqual([])
    // @apply lines follow the same rule as class names.
    const applied = [...css.matchAll(/@apply ([^;]+);/g)].map((match) => match[1]).join(' ')
    expect(findRawColors(applied)).toEqual([])
  })
})
