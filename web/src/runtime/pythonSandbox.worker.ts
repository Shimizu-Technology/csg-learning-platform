import type { createStdinBridge, RuntimeFile } from '@shimizu/hafa-runtime'
import { loadPythonRuntime, runPythonInteractive } from '@shimizu/hafa-runtime/workers/python'
import { createPythonSandbox } from '../python/pythonSandbox'

const WORKER_BOOT_ID = Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join('')

interface WorkerRunMessage {
  id: string
  type: 'run' | 'check' | 'warmup'
  code?: string
  entryPath?: string
  files?: RuntimeFile[]
  check?: string
  authoredInput?: string
  timeoutMs?: number
  startupTimeoutMs?: number
  indexURL: string
}

interface WorkerStdinMessage {
  id: string
  type: 'stdin'
  value: string
}

interface WorkerAbortMessage {
  id: string
  type: 'abort'
}

type WorkerMessage = WorkerRunMessage | WorkerStdinMessage | WorkerAbortMessage

let checkExecutor: ReturnType<typeof createPythonSandbox> | undefined
const inputBridges = new Map<string, ReturnType<typeof createStdinBridge>>()
const send = self.postMessage.bind(self)

self.onmessage = async ({ data }: MessageEvent<WorkerMessage>) => {
  if (!data || typeof data !== 'object') return

  if (data.type === 'stdin') {
    inputBridges.get(data.id)?.write(data.value)
    return
  }

  if (data.type === 'abort') {
    inputBridges.get(data.id)?.abort()
    return
  }

  const { id, indexURL } = data
  try {
    const pyodide = await loadPythonRuntime({ indexURL })
    if (data.type === 'warmup') {
      send({ id, type: 'warm', workerBootId: WORKER_BOOT_ID })
      return
    }

    const code = data.code ?? ''
    const entryPath = data.entryPath ?? 'main.py'
    const files = data.files ?? [{ path: entryPath, language: 'python', content: code }]

    if (data.type === 'check') {
      checkExecutor ??= createPythonSandbox(pyodide)
      send({ id, type: 'started', workerBootId: WORKER_BOOT_ID })
      const outcome = checkExecutor(
        code,
        entryPath,
        data.check,
        () => send({ id, type: 'checking' }),
        { files, authoredInput: data.authoredInput },
      )
      const passed = !outcome.skipped && !outcome.needsInput && !outcome.stderr
      send({
        id,
        type: 'result',
        stdout: outcome.stdout,
        stderr: outcome.stderr,
        passed,
        ...(outcome.skipped ? { skipped: true } : {}),
        ...(outcome.checkError ? { checkError: true } : {}),
        ...(outcome.needsInput ? { needsInput: true } : {}),
        ...(outcome.traceback ? { traceback: outcome.traceback } : {}),
        exitCode: passed ? 0 : 1,
        workerBootId: WORKER_BOOT_ID,
      })
      return
    }

    // Interactive Run mode (from @shimizu/hafa-runtime)
    const result = await runPythonInteractive(
      pyodide,
      {
        id,
        type: 'run',
        code,
        entryPath,
        files,
        timeoutMs: data.timeoutMs ?? 5000,
        startupTimeoutMs: data.startupTimeoutMs ?? 120000,
        indexURL,
      },
      {
        post: (msg) => send({ ...msg, ...(msg.type === 'started' ? { workerBootId: WORKER_BOOT_ID } : {}) }),
        onInputBridge: (runId, bridge) => {
          if (bridge) inputBridges.set(runId, bridge)
          else inputBridges.delete(runId)
        },
      },
    )
    send({
      id,
      type: 'result',
      stdout: result.stdout,
      stderr: result.stderr,
      exitCode: result.exitCode,
      ...(result.fullTraceback ? { fullTraceback: result.fullTraceback } : {}),
      workerBootId: WORKER_BOOT_ID,
    })
  } catch (error) {
    send({
      id,
      type: 'result',
      stdout: '',
      stderr: error instanceof Error ? error.message : String(error),
      exitCode: 1,
      workerBootId: WORKER_BOOT_ID,
    })
  }
}
