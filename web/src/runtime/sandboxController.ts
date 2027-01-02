import {
  createExecutionTimer,
  PYTHON_STARTUP_TIMEOUT_MS,
  PYTHON_TIMEOUT_MS,
  RUNNER_STARTUP_TIMEOUT_MS,
  RUNNER_TIMEOUT_MS,
  type RuntimeFile,
  type RuntimeLanguage,
} from '@shimizu/hafa-runtime'
import type { CodeRunnerCheck } from '../lib/codeRunner'
import { OpaqueSandboxFrame, type SandboxReply } from './opaqueSandboxFrame'

export interface InteractiveRunOptions {
  language: RuntimeLanguage
  files: RuntimeFile[]
  entryPath: string
  timeoutMs?: number
  startupTimeoutMs?: number
  isolated?: boolean
  signal?: AbortSignal
  onOutput?: (stream: 'stdout' | 'stderr', text: string) => void
  onInputRequest?: (sendInput: (value: string) => void) => void
  onPhaseChange?: (phase: 'loading' | 'executing' | 'input' | 'idle') => void
}

export interface InteractiveRunResult {
  status: 'success' | 'error' | 'timeout' | 'stopped'
  stdout: string
  stderr: string
  exitCode: number
  durationMs: number
  timedOut: boolean
  stopped: boolean
  pausedCount: number
  totalPausedMs: number
  frameInstanceId: string
  workerBootId?: string
}

export interface CheckRunOptions {
  language: RuntimeLanguage
  files: RuntimeFile[]
  entryPath: string
  checks: CodeRunnerCheck[]
  authoredInput?: string
  timeoutMs?: number
  isolated?: boolean
  signal?: AbortSignal
}

export interface CheckItemResult {
  id: string
  name: string
  passed: boolean
  skipped?: boolean
  checkError?: boolean
  needsInput?: boolean
  timedOut: boolean
  error: string | null
  stdout: string
  traceback?: string
  visibleExports?: string[]
  durationMs: number
  frameInstanceId: string
  workerBootId?: string
}

export interface CheckSequenceResult {
  passed: number
  failed: number
  needsInputCount: number
  total: number
  timedOut: boolean
  results: CheckItemResult[]
  frameInstanceIds: string[]
  workerBootIds: string[]
}

const sharedFrames = new Map<RuntimeLanguage, OpaqueSandboxFrame>()

export function disposeSharedFrame(language: RuntimeLanguage) {
  sharedFrames.get(language)?.terminate()
  sharedFrames.delete(language)
}

export function disposeAllSharedFrames() {
  for (const language of Array.from(sharedFrames.keys())) {
    disposeSharedFrame(language)
  }
}

function getFrame(language: RuntimeLanguage, isolated: boolean): OpaqueSandboxFrame {
  if (isolated) {
    disposeSharedFrame(language)
    return new OpaqueSandboxFrame(language)
  }
  let frame = sharedFrames.get(language)
  if (!frame) {
    frame = new OpaqueSandboxFrame(language)
    sharedFrames.set(language, frame)
  }
  return frame
}

export function runInteractiveInSandbox(options: InteractiveRunOptions): Promise<InteractiveRunResult> {
  const {
    language,
    files,
    entryPath,
    isolated = false,
    signal,
    onOutput,
    onInputRequest,
    onPhaseChange,
  } = options
  const executionTimeoutMs = options.timeoutMs ?? (language === 'python' ? PYTHON_TIMEOUT_MS : RUNNER_TIMEOUT_MS)
  const startupTimeoutMs = options.startupTimeoutMs ?? (language === 'python' ? PYTHON_STARTUP_TIMEOUT_MS : RUNNER_STARTUP_TIMEOUT_MS)
  const entryFile = files.find((f) => f.path === entryPath)
  const code = entryFile?.content ?? ''

  return new Promise((resolve) => {
    const id = crypto.randomUUID()
    const frame = getFrame(language, isolated)
    const frameInstanceId = frame.frameInstanceId
    let workerBootId: string | undefined
    let finished = false
    let startedAt: number | null = null
    let streamedStdout = ''
    let streamedStderr = ''
    let sawStreamedStdout = false
    let sawStreamedStderr = false

    const cleanupFrame = (reset: boolean) => {
      frame.onmessage = null
      frame.onerror = null
      if (isolated) {
        frame.terminate()
      } else if (reset) {
        disposeSharedFrame(language)
      }
    }

    const timer = createExecutionTimer({
      startupTimeoutMs,
      executionTimeoutMs,
      onStartupTimeout: () => finish('timeout', streamedStdout, streamedStderr || 'Runtime startup timed out.', 1, true, false, true),
      onExecutionTimeout: () => finish('timeout', streamedStdout, streamedStderr || `Execution stopped after ${executionTimeoutMs}ms.`, 1, true, false, true),
    })

    function finish(
      status: InteractiveRunResult['status'],
      stdout: string,
      stderr: string,
      exitCode: number,
      timedOut: boolean,
      stopped: boolean,
      resetFrame: boolean,
    ) {
      if (finished) return
      finished = true
      timer.stop()
      signal?.removeEventListener('abort', onAbort)
      cleanupFrame(resetFrame)
      onPhaseChange?.('idle')
      const state = timer.getState()
      resolve({
        status,
        stdout,
        stderr,
        exitCode,
        durationMs: startedAt === null ? 0 : Math.round(performance.now() - startedAt),
        timedOut,
        stopped,
        pausedCount: state.pausedCount,
        totalPausedMs: state.totalPausedMs,
        frameInstanceId,
        workerBootId,
      })
    }

    const onAbort = () => {
      finish('stopped', streamedStdout, streamedStderr || 'Execution stopped.', 1, false, true, true)
    }

    if (signal?.aborted) {
      onAbort()
      return
    }
    signal?.addEventListener('abort', onAbort, { once: true })

    onPhaseChange?.('loading')
    timer.startStartup()

    frame.onerror = () => finish('error', streamedStdout, streamedStderr || 'Sandbox frame failed.', 1, false, false, true)
    frame.onmessage = ({ data }: MessageEvent<SandboxReply>) => {
      if (data.id !== id) return

      if (data.type === 'started') {
        workerBootId = data.workerBootId ?? workerBootId
        startedAt = performance.now()
        onPhaseChange?.('executing')
        timer.startExecution(true)
        return
      }

      if (data.type === 'output') {
        if (data.stream === 'stdout') {
          sawStreamedStdout = true
          streamedStdout += data.text
        } else {
          sawStreamedStderr = true
          streamedStderr += data.text
        }
        onOutput?.(data.stream, data.text)
        return
      }

      if (data.type === 'output_limit') {
        finish('error', streamedStdout, data.text, 1, false, false, true)
        return
      }

      if (data.type === 'input_request') {
        timer.pauseForInput()
        onPhaseChange?.('input')
        onInputRequest?.((value: string) => {
          if (finished) return
          onPhaseChange?.('executing')
          frame.sendStdin(id, value)
          timer.resumeAfterInput()
        })
        return
      }

      if (data.type === 'failed') {
        finish('error', streamedStdout, streamedStderr || 'Runtime worker failed.', 1, false, false, true)
        return
      }

      if (data.type === 'result') {
        workerBootId = data.workerBootId ?? workerBootId
        const stdout = sawStreamedStdout ? streamedStdout : data.stdout
        const stderr = sawStreamedStderr ? streamedStderr : data.stderr
        const exitCode = data.exitCode ?? (stderr ? 1 : 0)
        finish(exitCode === 0 ? 'success' : 'error', stdout, stderr, exitCode, false, false, false)
      }
    }

    frame.postRequest({
      id,
      type: 'run',
      code,
      entryPath,
      files,
      timeoutMs: executionTimeoutMs,
      startupTimeoutMs,
    })
  })
}

export async function runChecksInSandbox(options: CheckRunOptions): Promise<CheckSequenceResult> {
  const {
    language,
    files,
    entryPath,
    checks,
    authoredInput,
    isolated = false,
    signal,
  } = options
  const executionTimeoutMs = options.timeoutMs ?? (language === 'python' ? PYTHON_TIMEOUT_MS : RUNNER_TIMEOUT_MS)
  const startupTimeoutMs = language === 'python' ? PYTHON_STARTUP_TIMEOUT_MS : RUNNER_STARTUP_TIMEOUT_MS
  const entryFile = files.find((f) => f.path === entryPath)
  const code = entryFile?.content ?? ''

  const results: CheckItemResult[] = []
  const frameInstanceIds = new Set<string>()
  const workerBootIds = new Set<string>()

  // For isolated staff runs, dispose before AND after the submission so every staff run gets a brand-new interpreter.
  let frame = getFrame(language, isolated)
  frameInstanceIds.add(frame.frameInstanceId)

  try {
    for (const check of checks) {
      if (signal?.aborted) {
        results.push({
          id: check.id,
          name: check.name,
          passed: false,
          timedOut: false,
          error: 'Cancelled.',
          stdout: '',
          durationMs: 0,
          frameInstanceId: frame.frameInstanceId,
        })
        continue
      }

      const item = await runSingleCheck(frame, {
        language,
        code,
        entryPath,
        files,
        check,
        authoredInput,
        executionTimeoutMs,
        startupTimeoutMs,
        signal,
      })

      frameInstanceIds.add(item.frameInstanceId)
      if (item.workerBootId) workerBootIds.add(item.workerBootId)
      results.push(item)

      if (item.timedOut) {
        frame.terminate()
        if (!isolated) disposeSharedFrame(language)
        frame = getFrame(language, isolated)
        frameInstanceIds.add(frame.frameInstanceId)
      }
    }
  } finally {
    if (isolated) {
      frame.terminate()
    }
  }

  return {
    passed: results.filter((r) => r.passed).length,
    failed: results.filter((r) => !r.passed && !r.skipped && !r.needsInput).length,
    needsInputCount: results.filter((r) => r.needsInput).length,
    total: results.length,
    timedOut: results.some((r) => r.timedOut),
    results,
    frameInstanceIds: Array.from(frameInstanceIds),
    workerBootIds: Array.from(workerBootIds),
  }
}

function runSingleCheck(
  frame: OpaqueSandboxFrame,
  params: {
    language: RuntimeLanguage
    code: string
    entryPath: string
    files: RuntimeFile[]
    check: CodeRunnerCheck
    authoredInput?: string
    executionTimeoutMs: number
    startupTimeoutMs: number
    signal?: AbortSignal
  },
): Promise<CheckItemResult> {
  return new Promise((resolve) => {
    const id = crypto.randomUUID()
    let finished = false
    let startedAt: number | null = null
    let workerBootId: string | undefined

    const timer = createExecutionTimer({
      startupTimeoutMs: params.startupTimeoutMs,
      executionTimeoutMs: params.executionTimeoutMs,
      onStartupTimeout: () => finish({ passed: false, timedOut: true, error: 'Check runtime did not start in time.', stdout: '' }),
      onExecutionTimeout: () => finish({ passed: false, timedOut: true, error: `Stopped after ${params.executionTimeoutMs}ms.`, stdout: '' }),
    })

    function finish(partial: Omit<CheckItemResult, 'id' | 'name' | 'durationMs' | 'frameInstanceId' | 'workerBootId'>) {
      if (finished) return
      finished = true
      timer.stop()
      frame.onmessage = null
      frame.onerror = null
      params.signal?.removeEventListener('abort', onAbort)
      resolve({
        id: params.check.id,
        name: params.check.name,
        ...partial,
        durationMs: startedAt === null ? 0 : Math.round(performance.now() - startedAt),
        frameInstanceId: frame.frameInstanceId,
        workerBootId,
      })
    }

    const onAbort = () => finish({ passed: false, timedOut: false, error: 'Cancelled.', stdout: '' })
    params.signal?.addEventListener('abort', onAbort, { once: true })

    timer.startStartup()
    frame.onerror = () => finish({ passed: false, timedOut: false, error: 'Sandbox frame failed.', stdout: '' })
    frame.onmessage = ({ data }: MessageEvent<SandboxReply>) => {
      if (data.id !== id) return
      if (data.type === 'started') {
        workerBootId = data.workerBootId ?? workerBootId
        startedAt ??= performance.now()
        timer.startExecution(true)
        return
      }
      if (data.type === 'checking') {
        timer.startExecution(true)
        return
      }
      if (data.type === 'failed') {
        finish({ passed: false, timedOut: false, error: 'Check worker failed.', stdout: '' })
        return
      }
      if (data.type === 'result') {
        workerBootId = data.workerBootId ?? workerBootId
        const passed = data.passed ?? (!data.skipped && !data.needsInput && !data.stderr)
        finish({
          passed,
          skipped: data.skipped,
          checkError: data.checkError,
          needsInput: data.needsInput,
          timedOut: Boolean(data.timedOut),
          error: data.stderr || null,
          stdout: data.stdout,
          traceback: data.traceback,
          visibleExports: data.visibleExports,
        })
      }
    }

    frame.postRequest({
      id,
      type: 'check',
      code: params.code,
      entryPath: params.entryPath,
      files: params.files,
      check: params.check.code,
      checkId: params.check.id,
      checkName: params.check.name,
      authoredInput: params.authoredInput,
      timeoutMs: params.executionTimeoutMs,
      startupTimeoutMs: params.startupTimeoutMs,
    })
  })
}
