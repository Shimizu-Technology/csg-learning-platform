import { buildSync } from 'esbuild'
import { fileURLToPath } from 'node:url'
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
  // Opaque documents cannot use Vite's same-origin module worker graph.
  // Emit a standalone browser module under the same restricted asset prefix.
  const worker = buildSync({
    entryPoints: [fileURLToPath(new URL('./pythonRunner.worker.ts', import.meta.url))],
    write: false, bundle: true, platform: 'browser', format: 'iife', minify: true,
    external: ['node:*', 'ws'],
  }).outputFiles[0].contents
  const workerName = `python-${createHash('sha256').update(worker).digest('hex').slice(0, 12)}.mjs`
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
        define: { __HAFA_PYTHON_WORKER__: JSON.stringify(workerName), __HAFA_PYODIDE_ASSET_DIRECTORY__: JSON.stringify(PYODIDE_ASSET_DIRECTORY) },
        optimizeDeps: { exclude: ['pyodide'] },
      }
    },
    configureServer(server) {
      const routes = new Map(PYODIDE_RUNTIME_FILES.map((fileName) => [
        `${server.config.base}${PYODIDE_ASSET_DIRECTORY}${fileName}`, fileName,
      ]))
      server.middlewares.use((request, response, next) => {
        const path = request.url?.split('?')[0] ?? ''
        if (path === server.config.base + PYODIDE_ASSET_DIRECTORY + workerName) {
          response.setHeader('Access-Control-Allow-Origin', '*')
          response.setHeader('Content-Type', 'application/javascript')
          return response.end(worker)
        }
        const fileName = routes.get(path)
        if (!fileName || !['GET', 'HEAD'].includes(request.method ?? '')) return next()
        const stream = createReadStream(join(PYODIDE_DIRECTORY, fileName))
        stream.on('error', next)
        stream.on('open', () => {
          response.setHeader('Access-Control-Allow-Origin', '*')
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
    configurePreviewServer(server) {
      server.middlewares.use(server.config.base + PYODIDE_ASSET_DIRECTORY, (_request, response, next) => {
        response.setHeader('Access-Control-Allow-Origin', '*')
        next()
      })
    },
    generateBundle() {
      this.emitFile({ type: 'asset', fileName: PYODIDE_ASSET_DIRECTORY + workerName, source: worker })
      for (const fileName of PYODIDE_RUNTIME_FILES) {
        this.emitFile({
          type: 'asset', fileName: `${PYODIDE_ASSET_DIRECTORY}${fileName}`,
          source: readFileSync(join(PYODIDE_DIRECTORY, fileName)),
        })
      }
    },
  }
}
