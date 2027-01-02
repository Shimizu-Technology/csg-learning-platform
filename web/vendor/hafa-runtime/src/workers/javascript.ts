import { newQuickJSWASMModule, newVariant, RELEASE_SYNC, type QuickJSContext, type QuickJSHandle, type QuickJSWASMModule } from 'quickjs-emscripten'
import { analyzeJavaScriptProject, bundleJavaScriptProject, type JsAnalysis, stageProjectFiles } from '../fileStaging.ts'
import { createRunOutput, type RunOutput } from '../limits.ts'
import type { RunEvent, RunOutcome, RunRequest } from '../protocol.ts'

export interface JsDecodeContext {
  outcome: RunOutcome | 'timeout'
  exports: QuickJSHandle | null
  analysis: JsAnalysis
  stdout: string
  stderr: string
  studentError: string | null
  source: string
  drainMicrotasks(): { error?: unknown }
  resetDeadline(): void
}

const modules = new Map<string, Promise<QuickJSWASMModule>>()

export function loadQuickJs(wasmUrl: string): Promise<QuickJSWASMModule> {
  let module = modules.get(wasmUrl)
  if (!module) {
    module = newQuickJSWASMModule(newVariant(RELEASE_SYNC, { wasmLocation: wasmUrl }))
    modules.set(wasmUrl, module)
    module.catch(() => modules.delete(wasmUrl))
  }
  return module
}

function describe(value: unknown): string {
  if (typeof value === 'string') return value
  if (value && typeof value === 'object' && 'message' in value) {
    const { name, message } = value as { name?: unknown; message?: unknown }
    return name ? `${String(name)}: ${String(message)}` : String(message)
  }
  try { return JSON.stringify(value) ?? String(value) } catch { return String(value) }
}

const interrupted = (error: unknown) => describe(error) === 'InternalError: interrupted'

function open(quickjs: QuickJSWASMModule, request: RunRequest, output: RunOutput) {
  let deadline = Infinity
  const runtime = quickjs.newRuntime({
    interruptHandler: () => Date.now() > deadline,
    memoryLimitBytes: 8 * 1024 * 1024,
    maxStackSizeBytes: 512 * 1024,
  })
  const vm = runtime.newContext()
  const printer = (stream: 'stdout' | 'stderr') => vm.newFunction('print', (...args) => {
    output.write(stream, `${args.map(arg => describe(vm.dump(arg))).join(' ')}\n`)
  })
  const console = vm.newObject()
  const [out, err] = [printer('stdout'), printer('stderr')]
  for (const name of ['log', 'info']) vm.setProp(console, name, out)
  for (const name of ['warn', 'error']) vm.setProp(console, name, err)
  vm.setProp(vm.global, 'console', console)
  vm.setProp(vm.global, 'print', out)
  for (const handle of [console, out, err]) handle.dispose()

  const drainMicrotasks = (): { error?: unknown } => {
    const jobs = runtime.executePendingJobs()
    if (!jobs.error) return {}
    const error = vm.dump(jobs.error)
    jobs.error.dispose()
    return { error }
  }
  return {
    vm,
    drainMicrotasks,
    resetDeadline: () => { deadline = Date.now() + request.limits.executionMs },
    evaluate(code: string, path: string): { value: QuickJSHandle } | { error: unknown } {
      const result = vm.evalCode(code, path)
      if (!result.error) {
        const { error } = drainMicrotasks()
        if (error === undefined) return { value: result.value }
        result.value.dispose()
        return { error }
      }
      const error = vm.dump(result.error)
      result.error.dispose()
      return { error }
    },
    dispose() {
      vm.dispose()
      runtime.dispose()
    },
  }
}

/** Prints only: JavaScript programs don't read input. */
export async function runJavaScript(quickjs: QuickJSWASMModule, request: RunRequest, { post }: { post(event: RunEvent): void }): Promise<void> {
  const { id, entryPath, files, limits } = request
  if (request.stdin !== undefined) return post({ type: 'error', id, kind: 'validation', message: "JavaScript programs don't read input." })
  const bundle = bundleJavaScriptProject(files, entryPath, analyzeJavaScriptProject(files, entryPath))
  const output = createRunOutput(id, post, limits)
  const context = open(quickjs, request, output)
  post({ type: 'started', id, bootId: 'javascript' })
  const startedAt = performance.now()
  let outcome: RunOutcome = 'ok'
  try {
    context.resetDeadline()
    const result = context.evaluate(bundle.code, entryPath)
    if ('value' in result) result.value.dispose()
    else if (interrupted(result.error)) {
      output.flush()
      return post({ type: 'timeout', id, phase: 'execution', limitMs: limits.executionMs })
    } else {
      outcome = 'program_error'
      if (!output.limited) {
        try { output.write('stderr', `${describe(result.error)}\n`) } catch { /* at the output limit */ }
      }
    }
  } finally {
    context.dispose()
  }
  output.flush()
  if (output.limited) outcome = 'output_limit'
  post({
    type: 'finished', id, outcome, exitCode: outcome === 'ok' ? 0 : 1, stdout: output.stdout, stderr: output.stderr,
    durationMs: Math.round(performance.now() - startedAt),
  })
}

export async function runJavaScriptHarness<V>(quickjs: QuickJSWASMModule, request: RunRequest, harness: {
  prepare(vm: QuickJSContext): void
  decode(vm: QuickJSContext, context: JsDecodeContext): V
}): Promise<{ verdict: V; stdout: string; stderr: string }> {
  const { entryPath, files } = request
  const { source } = stageProjectFiles(files, entryPath)
  const analysis = analyzeJavaScriptProject(files, entryPath)
  const output = createRunOutput(request.id, () => {}, request.limits)
  const context = open(quickjs, request, output)
  let exports: QuickJSHandle | null = null
  try {
    harness.prepare(context.vm)
    context.resetDeadline()
    const result = context.evaluate(bundleJavaScriptProject(files, entryPath, analysis).code, entryPath)
    const studentError = 'error' in result ? describe(result.error) : null
    if ('value' in result) exports = result.value
    const outcome = output.limited ? 'output_limit' : 'error' in result ? (interrupted(result.error) ? 'timeout' : 'program_error') : 'ok'
    const verdict = harness.decode(context.vm, {
      outcome, exports, analysis, studentError, source, stdout: output.stdout, stderr: output.stderr,
      drainMicrotasks: context.drainMicrotasks, resetDeadline: context.resetDeadline,
    })
    return { verdict, stdout: output.stdout, stderr: output.stderr }
  } finally {
    exports?.dispose()
    context.dispose()
  }
}
