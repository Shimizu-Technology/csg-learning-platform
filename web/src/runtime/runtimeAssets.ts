import { buildSync } from 'esbuild'
import { fileURLToPath } from 'node:url'
import { createHash } from 'node:crypto'
import { createReadStream, readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import type { Plugin } from 'vite'

const require = createRequire(import.meta.url)

const PYODIDE_RUNTIME_FILES = [
  'pyodide.asm.mjs',
  'pyodide.asm.wasm',
  'pyodide-lock.json',
  'python_stdlib.zip',
]

const PYODIDE_DIRECTORY = dirname(require.resolve('pyodide'))
const RUBY_WASM_PATH = require.resolve('@ruby/3.3-wasm-wasi/dist/ruby+stdlib.wasm')
const QUICKJS_WASM_PATH = require.resolve('@jitl/quickjs-wasmfile-release-sync/wasm')

function hashFiles(entries: Array<{ name: string; bytes: Buffer }>): string {
  const hash = createHash('sha256')
  for (const { name, bytes } of entries.sort((a, b) => a.name.localeCompare(b.name))) {
    hash.update(name).update('\0').update(bytes)
  }
  return hash.digest('hex').slice(0, 12)
}

function buildClassicWorker(relativeEntry: string, label: string) {
  const contents = buildSync({
    entryPoints: [fileURLToPath(new URL(relativeEntry, import.meta.url))],
    write: false,
    bundle: true,
    platform: 'browser',
    format: 'iife',
    minify: true,
    external: ['node:*', 'ws'],
  }).outputFiles[0].contents
  const hash = createHash('sha256').update(contents).digest('hex').slice(0, 12)
  return { fileName: `${label}-${hash}.mjs`, contents: Buffer.from(contents) }
}

export interface RuntimeAssetsManifest {
  python: { assetDir: string; workerFile: string }
  ruby: { assetDir: string; workerFile: string; wasmFile: string }
  javascript: { assetDir: string; workerFile: string; wasmFile: string }
}

/**
 * Bundles standalone classic workers and serves pinned runtime assets for Python (Pyodide),
 * Ruby (ruby.wasm), and JavaScript (QuickJS) under content-hashed directories with
 * `Access-Control-Allow-Origin: *` so opaque-origin sandbox iframes (`origin === 'null'`)
 * can fetch them cleanly.
 */
export function copySharedRuntimes(): Plugin {
  const pyodideEntries = PYODIDE_RUNTIME_FILES.map((fileName) => ({
    name: fileName,
    bytes: readFileSync(join(PYODIDE_DIRECTORY, fileName)),
  }))
  const pyodideDir = `assets/pyodide/${hashFiles(pyodideEntries)}/`

  const rubyWasmBytes = readFileSync(RUBY_WASM_PATH)
  const rubyDir = `assets/ruby/${hashFiles([{ name: 'ruby+stdlib.wasm', bytes: rubyWasmBytes }])}/`

  const quickJsWasmBytes = readFileSync(QUICKJS_WASM_PATH)
  const quickJsDir = `assets/quickjs/${hashFiles([{ name: 'emscripten-module.wasm', bytes: quickJsWasmBytes }])}/`

  const pythonWorker = buildClassicWorker('./pythonSandbox.worker.ts', 'python-runtime')
  const rubyWorker = buildClassicWorker('./rubySandbox.worker.ts', 'ruby-runtime')
  const jsWorker = buildClassicWorker('./javascriptSandbox.worker.ts', 'javascript-runtime')

  const manifest: RuntimeAssetsManifest = {
    python: { assetDir: pyodideDir, workerFile: pythonWorker.fileName },
    ruby: { assetDir: rubyDir, workerFile: rubyWorker.fileName, wasmFile: 'ruby+stdlib.wasm' },
    javascript: { assetDir: quickJsDir, workerFile: jsWorker.fileName, wasmFile: 'emscripten-module.wasm' },
  }

  const memoryAssets = new Map<string, { contentType: string; bytes: Buffer }>([
    [`${pyodideDir}${pythonWorker.fileName}`, { contentType: 'application/javascript', bytes: pythonWorker.contents }],
    [`${rubyDir}${rubyWorker.fileName}`, { contentType: 'application/javascript', bytes: rubyWorker.contents }],
    [`${jsDirOr(quickJsDir)}${jsWorker.fileName}`, { contentType: 'application/javascript', bytes: jsWorker.contents }],
  ])

  const diskAssets = new Map<string, { contentType: string; diskPath: string }>([
    [`${pyodideDir}pyodide.asm.mjs`, { contentType: 'application/javascript', diskPath: join(PYODIDE_DIRECTORY, 'pyodide.asm.mjs') }],
    [`${pyodideDir}pyodide.asm.wasm`, { contentType: 'application/wasm', diskPath: join(PYODIDE_DIRECTORY, 'pyodide.asm.wasm') }],
    [`${pyodideDir}pyodide-lock.json`, { contentType: 'application/json', diskPath: join(PYODIDE_DIRECTORY, 'pyodide-lock.json') }],
    [`${pyodideDir}python_stdlib.zip`, { contentType: 'application/zip', diskPath: join(PYODIDE_DIRECTORY, 'python_stdlib.zip') }],
    [`${rubyDir}ruby+stdlib.wasm`, { contentType: 'application/wasm', diskPath: RUBY_WASM_PATH }],
    [`${quickJsDir}emscripten-module.wasm`, { contentType: 'application/wasm', diskPath: QUICKJS_WASM_PATH }],
  ])

  const assetPrefixes = [pyodideDir, rubyDir, quickJsDir]

  return {
    name: 'hafa-class-shared-runtimes',
    config() {
      return {
        define: {
          __HAFA_RUNTIME_MANIFEST__: JSON.stringify(manifest),
        },
        optimizeDeps: {
          exclude: ['pyodide', '@ruby/3.3-wasm-wasi', '@ruby/wasm-wasi', 'quickjs-emscripten', '@jitl/quickjs-wasmfile-release-sync'],
        },
      }
    },
    configureServer(server) {
      server.middlewares.use((request, response, next) => {
        const rawPath = request.url?.split('?')[0] ?? ''
        const base = server.config.base
        if (!rawPath.startsWith(base)) return next()
        const relPath = rawPath.slice(base.length)
        if (!['GET', 'HEAD'].includes(request.method ?? '')) return next()

        const mem = memoryAssets.get(relPath)
        if (mem) {
          response.setHeader('Access-Control-Allow-Origin', '*')
          response.setHeader('Cross-Origin-Resource-Policy', 'cross-origin')
          response.setHeader('Content-Type', mem.contentType)
          return response.end(request.method === 'HEAD' ? undefined : mem.bytes)
        }

        const disk = diskAssets.get(relPath)
        if (!disk) return next()
        const stream = createReadStream(disk.diskPath)
        stream.on('error', next)
        stream.on('open', () => {
          response.setHeader('Access-Control-Allow-Origin', '*')
          response.setHeader('Cross-Origin-Resource-Policy', 'cross-origin')
          response.setHeader('Content-Type', disk.contentType)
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
      for (const prefix of assetPrefixes) {
        server.middlewares.use(server.config.base + prefix, (_request, response, next) => {
          response.setHeader('Access-Control-Allow-Origin', '*')
          response.setHeader('Cross-Origin-Resource-Policy', 'cross-origin')
          next()
        })
      }
    },
    generateBundle() {
      for (const [fileName, { bytes }] of memoryAssets) {
        this.emitFile({ type: 'asset', fileName, source: bytes })
      }
      for (const [fileName, { diskPath }] of diskAssets) {
        this.emitFile({ type: 'asset', fileName, source: readFileSync(diskPath) })
      }
    },
  }
}

function jsDirOr(dir: string) {
  return dir
}
