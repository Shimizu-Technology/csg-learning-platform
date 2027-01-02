// Adapted from Shimizu-Technology/hafa-code web/src/workers/pythonRunner.worker.ts (1a0574c).
import { loadPyodide } from 'pyodide'
import { createPythonSandbox } from './pythonSandbox'
import type { PythonRequest } from './pythonRunner'

declare const __HAFA_PYODIDE_ASSET_DIRECTORY__: string

let execute: ReturnType<typeof createPythonSandbox> | undefined
const send = self.postMessage.bind(self)
self.onmessage = async ({ data }: MessageEvent<PythonRequest>) => {
  const { id, code, filename, check } = data
  try {
    execute ??= createPythonSandbox(await loadPyodide({
      indexURL: new URL(import.meta.env.BASE_URL + __HAFA_PYODIDE_ASSET_DIRECTORY__, self.location.origin).href,
      packages: [],
      stdin: () => null,
      jsglobals: Object.create(null),
    }))
    if (data.warmup) {
      send({ id, type: 'result', stdout: '', stderr: '' })
      return
    }
    send({ id, type: 'started' })
    const result = execute(code, filename, check, () => send({ id, type: 'checking' }))
    send({ id, type: 'result', ...result })
  } catch {
    send({ id, type: 'failed' })
  }
}
