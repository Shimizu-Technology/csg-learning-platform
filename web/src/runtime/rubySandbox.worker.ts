import type { createStdinBridge, RuntimeFile } from '@shimizu/hafa-runtime'
import { loadRubyWasmModule, runRubyInteractive } from '@shimizu/hafa-runtime/workers/ruby'
import { runRubyCheck } from '../lib/codeSandbox'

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
  authoredInput?: string
  timeoutMs?: number
  startupTimeoutMs?: number
  wasmUrl: string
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

  const { id, wasmUrl } = data
  try {
    const module = await loadRubyWasmModule(wasmUrl)
    if (data.type === 'warmup') {
      send({ id, type: 'warm', workerBootId: WORKER_BOOT_ID })
      return
    }

    const code = data.code ?? ''
    const entryPath = data.entryPath ?? 'main.rb'
    const files = data.files ?? [{ path: entryPath, language: 'ruby', content: code }]

    if (data.type === 'check') {
      // Hafa Class hardened WASI check harness (JS bridge stripped, nonce-verified, one-shot authored stdin).
      const outcome = await runRubyCheck(
        module,
        code,
        { id: data.checkId ?? 'check-1', name: data.checkName ?? 'Check', code: data.check ?? '' },
        {
          onPhase: (phase) => {
            if (phase === 'student') send({ id, type: 'started', workerBootId: WORKER_BOOT_ID })
            else if (phase === 'check') send({ id, type: 'checking' })
          },
        },
        { files, entryPath, authoredInput: data.authoredInput },
      )
      send({
        id,
        type: 'result',
        stdout: outcome.stdout,
        stderr: outcome.error ?? '',
        passed: outcome.passed,
        ...(outcome.needsInput ? { needsInput: true } : {}),
        exitCode: outcome.passed ? 0 : 1,
        workerBootId: WORKER_BOOT_ID,
      })
      return
    }

    // Interactive Run mode (from @shimizu/hafa-runtime)
    const result = await runRubyInteractive(
      module,
      {
        id,
        type: 'run',
        code,
        entryPath,
        files,
        timeoutMs: data.timeoutMs ?? 3000,
        startupTimeoutMs: data.startupTimeoutMs ?? 30000,
        wasmUrl,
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
