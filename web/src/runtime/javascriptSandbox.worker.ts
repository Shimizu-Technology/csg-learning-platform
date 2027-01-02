import type { RuntimeFile } from '@shimizu/hafa-runtime'
import { loadQuickJsRuntime, runJavaScriptInteractive } from '@shimizu/hafa-runtime/workers/javascript'
import { runJavaScriptCheck } from '../lib/codeSandbox'

const WORKER_BOOT_ID = Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join('')

interface WorkerRunMessage {
  id: string
  type: 'run' | 'check' | 'warmup'
  code?: string
  entryPath?: string
  files?: RuntimeFile[]
  check?: string
  checkId?: string
  checkName?: string
  timeoutMs?: number
  startupTimeoutMs?: number
  wasmUrl: string
}

const send = self.postMessage.bind(self)

self.onmessage = async ({ data }: MessageEvent<WorkerRunMessage>) => {
  if (!data || typeof data !== 'object') return

  const { id, wasmUrl } = data
  try {
    const quickjs = await loadQuickJsRuntime(wasmUrl)
    if (data.type === 'warmup') {
      send({ id, type: 'warm', workerBootId: WORKER_BOOT_ID })
      return
    }

    const code = data.code ?? ''
    const entryPath = data.entryPath ?? 'main.js'
    const files = data.files ?? [{ path: entryPath, language: 'javascript', content: code }]
    const timeoutMs = data.timeoutMs ?? 3000

    if (data.type === 'check') {
      const outcome = runJavaScriptCheck(
        quickjs,
        code,
        { id: data.checkId ?? 'check-1', name: data.checkName ?? 'Check', code: data.check ?? '' },
        timeoutMs,
        {
          onPhase: (phase) => {
            if (phase === 'student') send({ id, type: 'started', workerBootId: WORKER_BOOT_ID })
            else if (phase === 'check') send({ id, type: 'checking' })
          },
        },
        { files, entryPath },
      )
      send({
        id,
        type: 'result',
        stdout: outcome.stdout,
        stderr: outcome.error ?? '',
        passed: outcome.passed,
        timedOut: outcome.timedOut,
        ...(outcome.visibleExports ? { visibleExports: outcome.visibleExports } : {}),
        exitCode: outcome.passed ? 0 : 1,
        workerBootId: WORKER_BOOT_ID,
      })
      return
    }

    const result = await runJavaScriptInteractive(
      quickjs,
      {
        id,
        type: 'run',
        code,
        entryPath,
        files,
        timeoutMs,
        startupTimeoutMs: data.startupTimeoutMs ?? 30000,
        wasmUrl,
      },
      (msg) => send({ ...msg, ...(msg.type === 'started' ? { workerBootId: WORKER_BOOT_ID } : {}) }),
    )
    send({
      id,
      type: 'result',
      stdout: result.stdout,
      stderr: result.stderr,
      exitCode: result.exitCode,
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
