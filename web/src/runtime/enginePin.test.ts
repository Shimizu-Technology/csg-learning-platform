import { readFileSync } from 'node:fs'
import { RUNTIME_VERSIONS } from '@shimizu/hafa-runtime'
import { expect, it } from 'vitest'

const read = (path: string) => readFileSync(new URL(path, import.meta.url), 'utf8')

/** Reads the engine list's fixed shape and refuses any other line, so a typo can't pass unread. */
function engineList() {
  const list = { current: '', builds: {} as Record<string, Record<string, string>> }
  let build = ''
  for (const line of read('../../../api/config/code_workspace_engine.yml').split('\n')) {
    if (!line.trim() || line.startsWith('#') || line === 'builds:') continue
    const current = line.match(/^current: "([^"]+)"$/)
    const name = line.match(/^ {2}"([^"]+)":$/)
    const version = line.match(/^ {4}(\w+): "([^"]+)"$/)
    if (current) list.current = current[1]
    else if (name) list.builds[build = name[1]] = {}
    else if (version && build) list.builds[build][version[1]] = version[2]
    else throw new Error(`Unexpected line in code_workspace_engine.yml: ${line}`)
  }
  return list
}

it('pins one engine build across package.json, the lockfile, the installed package and the API', () => {
  const { current, builds } = engineList()
  const specifier = JSON.parse(read('../../package.json')).dependencies['@shimizu/hafa-runtime']
  const { packages } = JSON.parse(read('../../package-lock.json'))
  const locked = packages['node_modules/@shimizu/hafa-runtime']
  const installed = JSON.parse(read('../../node_modules/@shimizu/hafa-runtime/package.json'))

  expect(packages[''].dependencies['@shimizu/hafa-runtime']).toBe(specifier)
  expect((locked.link ? packages[locked.resolved] : locked).version).toBe(current)
  expect(installed.version).toBe(current)
  // A release is pinned by its exact URL and hash. Only the interim package is a local folder.
  if (!locked.link) {
    expect(locked.resolved).toBe(specifier)
    expect(specifier).toContain(`/engine-v${current}/`)
    expect(locked.integrity).toMatch(/^sha512-/)
  }
  expect(builds[current]).toEqual(RUNTIME_VERSIONS)
})

it('ships the Python runtime the engine was built for', () => {
  expect(JSON.parse(read('../../node_modules/pyodide/package.json')).version).toBe(RUNTIME_VERSIONS.pyodide)
})
