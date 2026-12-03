import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

/*
 * No vendor names in user-facing copy (web and native). Learners and staff
 * see "sign in", not "sign in via Clerk"; the hosting, database, email and
 * analytics providers are never named on screen.
 *
 * Flagged: a vendor name inside JSX text, or inside a quoted string that reads
 * like a sentence (it has a space before the name). Imports, identifiers,
 * comments and env names are fine. "Resend" is left out on purpose: in copy
 * it is the verb ("Resend invite").
 *
 * Adding an exception: only where naming the provider is the point. Add
 * `'<file>': '<why>'` below.
 */
const ALLOWED: Record<string, string> = {
  'web/src/pages/Legal.tsx': 'the privacy policy and terms must name the service providers that handle personal data',
  'web/src/main.tsx': 'boot error shown only when a deployment is missing its sign-in configuration (operators, not learners)',
}

const VENDORS = 'Clerk|Netlify|Render|Neon|PostHog'
const JSX_TEXT = new RegExp(`>[^<>{}]*\\b(?:${VENDORS})\\b[^<>{}]*<`, 'g')
const SENTENCE_STRING = new RegExp(`(['"\`])(?:(?!\\1).)*\\s(?:${VENDORS})\\b(?:(?!\\1).)*\\1`, 'g')

export function findVendorCopy(source: string) {
  const hits: string[] = []
  source.split('\n').forEach((line, index) => {
    if (/^\s*(\/\/|\/?\*|import\s)/.test(line)) return
    for (const pattern of [JSX_TEXT, SENTENCE_STRING]) {
      for (const match of line.matchAll(pattern)) hits.push(`${index + 1}: ${match[0].trim()}`)
    }
  })
  return hits
}

const web = resolve(__dirname, '../..')
const roots = [join(web, 'src'), resolve(web, '../mobile/src')].filter((dir) => existsSync(dir))

function sources(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name)
    if (statSync(path).isDirectory()) return name === '__tests__' ? [] : sources(path)
    return /\.tsx$/.test(name) && !/\.test\.tsx$/.test(name) ? [path] : []
  })
}

describe('vendor names in UI copy', () => {
  it('finds vendor names in copy but not in code', () => {
    expect(findVendorCopy('<p>Their name fills in when they sign in via Clerk.</p>')).toHaveLength(1)
    expect(findVendorCopy("toast.error('Could not reach Netlify')")).toHaveLength(1)
    expect(findVendorCopy("import { useClerk } from '@clerk/clerk-react'")).toEqual([])
    expect(findVendorCopy('const { signOut } = useClerk()')).toEqual([])
    expect(findVendorCopy('<ClerkProvider publishableKey={key}>')).toEqual([])
    expect(findVendorCopy('<Button>Resend invite</Button>')).toEqual([])
  })

  it('no web or native screen names a vendor', () => {
    const hits = roots.flatMap((root) => sources(root).flatMap((file) => {
      const name = relative(resolve(web, '..'), file)
      return name in ALLOWED ? [] : findVendorCopy(readFileSync(file, 'utf8')).map((hit) => `${name}:${hit}`)
    }))
    expect(hits).toEqual([])
  })

  it('keeps every exception justified and still needed', () => {
    for (const [file, why] of Object.entries(ALLOWED)) {
      expect(why.length, file).toBeGreaterThan(20)
      expect(findVendorCopy(readFileSync(resolve(web, '..', file), 'utf8')).length, `${file} no longer names a vendor; drop the exception`).toBeGreaterThan(0)
    }
  })
})
