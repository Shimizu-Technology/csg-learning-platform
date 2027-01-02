import { createHash } from 'node:crypto'
import { createReadStream, readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import type { Plugin } from 'vite'

// Adapted from Shimizu-Technology/hafa-code web/vite.config.ts (1a0574c).
const PYODIDE_RUNTIME_FILES = [
  'pyodide.asm.mjs',
  'pyodide.asm.wasm',
  'pyodide-lock.json',
  'python_stdlib.zip',
]

const PYODIDE_DIRECTORY = dirname(createRequire(import.meta.url).resolve('pyodide'))

/**
 * Pyodide's file names never change between versions, so the files are served from a
 * directory named after their content hash. That makes them safe to cache as immutable.
 */
const PYODIDE_ASSET_DIRECTORY = (() => {
  const hash = createHash('sha256')
  for (const fileName of [...PYODIDE_RUNTIME_FILES].sort()) {
    hash.update(fileName).update('\0').update(readFileSync(join(PYODIDE_DIRECTORY, fileName)))
  }
  return `assets/pyodide/${hash.digest('hex').slice(0, 12)}/`
})()

// Only these pinned core files are served; arbitrary package paths stay private.
export function copyPyodideRuntime(): Plugin {
  const contentTypes: Record<string, string> = {
    'pyodide.asm.mjs': 'application/javascript',
    'pyodide.asm.wasm': 'application/wasm',
    'pyodide-lock.json': 'application/json',
    'python_stdlib.zip': 'application/zip',
  }
  return {
    name: 'hafa-code-pyodide-runtime',
    config() {
      return {
        define: { __HAFA_PYODIDE_ASSET_DIRECTORY__: JSON.stringify(PYODIDE_ASSET_DIRECTORY) },
        optimizeDeps: { exclude: ['pyodide'] },
      }
    },
    configureServer(server) {
      const routes = new Map(PYODIDE_RUNTIME_FILES.map((fileName) => [
        `${server.config.base}${PYODIDE_ASSET_DIRECTORY}${fileName}`, fileName,
      ]))
      server.middlewares.use((request, response, next) => {
        const fileName = routes.get(request.url?.split('?')[0] ?? '')
        if (!fileName || !['GET', 'HEAD'].includes(request.method ?? '')) return next()
        const stream = createReadStream(join(PYODIDE_DIRECTORY, fileName))
        stream.on('error', next)
        stream.on('open', () => {
          response.setHeader('Content-Type', contentTypes[fileName])
          if (request.method === 'HEAD') {
            stream.destroy()
            response.end()
          } else {
            stream.pipe(response)
          }
        })
        response.on('close', () => stream.destroy())
      })
    },
    generateBundle() {
      for (const fileName of PYODIDE_RUNTIME_FILES) {
        this.emitFile({
          type: 'asset', fileName: `${PYODIDE_ASSET_DIRECTORY}${fileName}`,
          source: readFileSync(join(PYODIDE_DIRECTORY, fileName)),
        })
      }
    },
  }
}
