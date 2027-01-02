// Build-time only: bundles the frame's script and workers, and serves every runtime file under
// /assets/runtime/<language>/<hash>/ with the headers an opaque frame needs to load it.
import { buildSync } from 'esbuild'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import type { Plugin } from 'vite'
import type { RuntimeManifest } from './frameDocument'

const require = createRequire(import.meta.url)
const PREFIX = 'assets/runtime/'
const HEADERS = { 'Access-Control-Allow-Origin': '*', 'Cross-Origin-Resource-Policy': 'cross-origin' }
const CONTENT_TYPES: Record<string, string> = {
  mjs: 'application/javascript', wasm: 'application/wasm', json: 'application/json', zip: 'application/zip',
}

const hash12 = (parts: (string | Uint8Array)[]) => {
  const hash = createHash('sha256')
  for (const part of parts) hash.update(part).update('\0')
  return hash.digest('hex').slice(0, 12)
}

function bundle(entry: string) {
  return buildSync({
    entryPoints: [fileURLToPath(new URL(entry, import.meta.url))],
    write: false, bundle: true, platform: 'browser', format: 'iife', minify: true, target: 'es2022',
    external: ['node:*', 'ws'],
  }).outputFiles[0].contents
}

/** The folder is named for the runtime's own files and each worker for its contents, so a worker change doesn't re-download the runtime. */
function language(name: string, runtimeFiles: Record<string, string>, workers: Record<string, string>) {
  const names = Object.keys(runtimeFiles).sort()
  const folder = `${PREFIX}${name}/${hash12(names.flatMap(file => [file, readFileSync(runtimeFiles[file])]))}/`
  const files = new Map<string, () => Uint8Array>(names.map(file => [folder + file, () => readFileSync(runtimeFiles[file])]))
  const workerFiles: Record<string, string> = {}
  for (const [kind, entry] of Object.entries(workers)) {
    const contents = bundle(entry)
    workerFiles[kind] = `${kind}-${hash12([contents])}.mjs`
    files.set(folder + workerFiles[kind], () => contents)
  }
  return { folder, files, workerFiles }
}

export function sharedRuntimes(): Plugin {
  const pyodide = dirname(require.resolve('pyodide'))
  const python = language('python', Object.fromEntries(
    ['pyodide.asm.mjs', 'pyodide.asm.wasm', 'pyodide-lock.json', 'python_stdlib.zip'].map(file => [file, join(pyodide, file)]),
  ), { python: './pythonSandbox.worker.ts' })
  const ruby = language('ruby', { 'ruby.wasm': require.resolve('@ruby/3.3-wasm-wasi/dist/ruby+stdlib.wasm') },
    { 'ruby-check': './rubyCheckSandbox.worker.ts', 'ruby-run': './rubyRunSandbox.worker.ts' })
  const javascript = language('javascript', { 'quickjs.wasm': require.resolve('@jitl/quickjs-wasmfile-release-sync/wasm') },
    { javascript: './javascriptSandbox.worker.ts' })

  const manifest: RuntimeManifest = {
    python: { folder: python.folder, worker: python.workerFiles.python },
    'ruby-check': { folder: ruby.folder, worker: ruby.workerFiles['ruby-check'], wasm: 'ruby.wasm' },
    'ruby-run': { folder: ruby.folder, worker: ruby.workerFiles['ruby-run'], wasm: 'ruby.wasm' },
    javascript: { folder: javascript.folder, worker: javascript.workerFiles.javascript, wasm: 'quickjs.wasm' },
  }
  const files = new Map([...python.files, ...ruby.files, ...javascript.files])

  return {
    name: 'hafa-class-shared-runtimes',
    config: () => ({
      define: {
        __HAFA_RUNTIME_MANIFEST__: JSON.stringify(manifest),
        __HAFA_RUNTIME_FRAME_SCRIPT__: JSON.stringify(new TextDecoder().decode(bundle('./frameMain.ts'))),
      },
    }),
    configureServer(server) {
      server.middlewares.use((request, response, next) => {
        const path = request.url?.split('?')[0] ?? ''
        const name = path.startsWith(server.config.base) ? path.slice(server.config.base.length) : ''
        const read = files.get(name)
        if (!read || !['GET', 'HEAD'].includes(request.method ?? '')) return next()
        for (const [header, value] of Object.entries(HEADERS)) response.setHeader(header, value)
        response.setHeader('Cache-Control', 'public, max-age=31536000, immutable')
        response.setHeader('Content-Type', CONTENT_TYPES[name.split('.').at(-1)!])
        response.end(request.method === 'HEAD' ? undefined : read())
      })
    },
    configurePreviewServer(server) {
      server.middlewares.use(server.config.base + PREFIX, (_request, response, next) => {
        for (const [header, value] of Object.entries(HEADERS)) response.setHeader(header, value)
        next()
      })
    },
    generateBundle() {
      for (const [fileName, read] of files) this.emitFile({ type: 'asset', fileName, source: read() })
    },
  }
}
