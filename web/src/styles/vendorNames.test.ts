import { readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { proseLiterals, scanUiSource, uiSources, type UiText } from '../test/uiTextScan'

/*
 * No vendor names in user-facing copy. Learners and staff see "sign in", not
 * "sign in via Clerk"; the hosting, database, email and analytics providers
 * are never named on screen. Mobile has the same check in
 * mobile/src/lib/__tests__/vendor-names.test.ts.
 *
 * The text comes from the shared syntax-tree scanner (JSX text across lines,
 * copy attributes and props, toasts, label maps) plus every prose-like string
 * literal in .ts and .tsx sources. Imports, identifiers and class names are
 * never scanned. "Resend" is only flagged as the provider ("RESEND_",
 * "via Resend"): in copy it is the verb ("Resend invite").
 *
 * Adding an exception: only where naming the provider is the point. Add
 * `'<file>': '<why>'` below.
 */
export const VENDOR = /\b(?:Clerk|Netlify|Render|Neon|PostHog)\b|RESEND_\w*|\b(?:via|with|in|on|from|through) Resend\b/

const ALLOWED: Record<string, string> = {
  'src/pages/Legal.tsx': 'the privacy policy and terms must name the service providers that handle personal data',
  'src/main.tsx': 'boot error shown only when a deployment is missing its sign-in configuration (operators, not learners)',
}

/** Strings that are not copy: console and logger arguments, thrown developer errors. */
function isDeveloperText(source: string, item: UiText) {
  const line = source.split('\n')[item.line - 1] ?? ''
  return /\bconsole\.\w+\(|\blogger\.\w+\(|\bthrow new \w*Error\(/.test(line)
}

export function vendorCopy(source: string, file: string) {
  const items = [...scanUiSource(source, file), ...proseLiterals(source, file)]
  const seen = new Set<string>()
  return items.filter((item) => {
    const key = `${item.line}:${item.text}`
    if (seen.has(key) || !VENDOR.test(item.text) || isDeveloperText(source, item)) return false
    seen.add(key)
    return true
  }).map((item) => `${file}:${item.line}: ${item.text}`)
}

const web = resolve(__dirname, '../..')
const sources = uiSources(web, 'src')
// Scan once at load, like naming.test.ts: the whole tree takes a few seconds on CI.
const scanned = sources.map((file) => ({ file, hits: vendorCopy(readFileSync(join(web, file), 'utf8'), file) }))

describe('vendor names in UI copy', () => {
  it('finds vendor names in copy across forms the old line scan missed', () => {
    const multiline = `export const A = () => (
      <p className="text-xs">
        Enter the student's email. Their name will be filled automatically when they sign in via Clerk.
      </p>
    )`
    expect(vendorCopy(multiline, 'a.tsx')).toHaveLength(1)
    expect(vendorCopy('export const B = () => <button title="Clerk settings" aria-label="PostHog off">Go</button>', 'b.tsx').length).toBeGreaterThan(0)
    expect(vendorCopy("export const note = 'Netlify also needs a key.'", 'c.ts')).toHaveLength(1)
    expect(vendorCopy("export const hint = 'Set RESEND_API_KEY first'", 'd.ts')).toHaveLength(1)
  })

  it('leaves code, the verb "Resend" and developer messages alone', () => {
    expect(vendorCopy("import { useClerk } from '@clerk/clerk-react'\nexport const C = () => <ClerkProvider publishableKey={k}><Button>Resend invite</Button></ClerkProvider>", 'e.tsx')).toEqual([])
    expect(vendorCopy("console.warn('PostHog failed to load')\nthrow new Error('Clerk key missing')", 'f.ts')).toEqual([])
  })

  it('scans the web sources', () => {
    expect(sources.length).toBeGreaterThan(100)
    expect(scanned).toHaveLength(sources.length)
  })

  it('no web screen names a vendor', () => {
    expect(scanned.filter(({ file }) => !(file in ALLOWED)).flatMap(({ hits }) => hits)).toEqual([])
  })

  it('keeps every exception justified and still needed', () => {
    for (const [file, why] of Object.entries(ALLOWED)) {
      expect(why.length, file).toBeGreaterThan(20)
      expect(scanned.find((entry) => entry.file === file)?.hits.length ?? 0, `${file} no longer names a vendor; drop the exception`).toBeGreaterThan(0)
    }
  })
})
