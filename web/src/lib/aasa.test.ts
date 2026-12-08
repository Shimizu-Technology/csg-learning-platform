import { readFileSync } from 'node:fs'
import ts from 'typescript'
import { expect, it } from 'vitest'
const association = JSON.parse(readFileSync('public/.well-known/apple-app-site-association', 'utf8'))
const paths: string[] = association.applinks.details[0].paths
const matches = (pattern: string, path: string) => new RegExp('^' + pattern.split('*').map(p => p.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('.*') + '$').test(path)
const claims = (path: string) => { for (const rule of paths) if (matches(rule.replace(/^NOT /, ''), path)) return !rule.startsWith('NOT '); return false }
it('claims no public Route in App, including any future public route', () => {
  const source = ts.createSourceFile('App.tsx', readFileSync('src/App.tsx', 'utf8'), ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX)
  const publicPaths: string[] = []
  function walk(node: ts.Node) {
    if (ts.isJsxElement(node) && node.openingElement.tagName.getText(source) === 'Routes') {
      for (const child of node.children) if (ts.isJsxSelfClosingElement(child) && child.tagName.getText(source) === 'Route') {
        const attr = child.attributes.properties.find(a => ts.isJsxAttribute(a) && a.name.getText(source) === 'path')
        if (attr && ts.isJsxAttribute(attr) && attr.initializer && ts.isStringLiteral(attr.initializer) && attr.initializer.text !== '*') publicPaths.push(attr.initializer.text)
      }
    }
    ts.forEachChild(node, walk)
  }
  walk(source)
  expect(publicPaths).toEqual(expect.arrayContaining(['/', '/privacy', '/terms', '/account-deletion', '/support', '/courses', '/courses/:slug']))
  for (const path of publicPaths) for (const url of [path, path.replace(/\/$/, '') + '/new-public-child']) expect(claims(url), url).toBe(false)
  expect(paths).not.toContain('/*')
})
it.each(['/courses', '/courses/python-fundamentals'])('keeps public course browsing in Safari: %s', path => expect(claims(path)).toBe(false))
it.each(['/lessons/42', '/modules/7', '/messages/dm/3', '/meetings', '/admin/submissions/7'])('keeps native learning links %s', path => expect(claims(path)).toBe(true))
// The Hafa Code hand-off carries code in its fragment, so it must open on the web, never in the app.
const CLAIMS_BEFORE_HANDOFF = Object.freeze([
  'NOT /auth/*', 'NOT /sign-in*', 'NOT /sign-up*', '/school-invitation', '/dashboard', '/lessons/*', '/modules/*', '/cohorts/*',
  '/meetings', '/materials', '/recordings', '/resources', '/messages', '/messages/*', '/announcements/*', '/admin/students/*',
  '/admin/submissions/*', '/admin/help-requests/*', '/admin/interventions/*', '/admin/cohorts/*', '/admin/meetings', '/admin/content',
])
it('excludes the hint hand-off first and keeps every other entry in order', () => {
  expect(paths[0]).toBe('NOT /hint-handoff*')
  expect(paths.slice(1)).toEqual(CLAIMS_BEFORE_HANDOFF)
})
it.each(['/hint-handoff', '/hint-handoff/', '/hint-handoff?lesson=1&block=2', '/hint-handoff/lessons/42', '/sign-in'])('keeps %s in Safari', path => expect(claims(path)).toBe(false))
it('still claims lesson links after the hand-off exclusion', () => expect(claims('/lessons/42')).toBe(true))
