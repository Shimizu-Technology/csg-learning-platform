import { loadPyodide, type PyodideInterface } from 'pyodide'
import { stageProjectFiles } from '../fileStaging.ts'
import { createRunOutput, type RunOutput } from '../limits.ts'
import type { RunEvent, RunOutcome, RunRequest, RuntimeFile } from '../protocol.ts'
import { createStdinBridge, splitAuthoredInputLines, type StdinBridge } from '../stdin.ts'
import { cleanPythonTraceback, locateError, PYTHON_PROJECT_ROOT } from '../traceback.ts'

export interface PythonCheckValue { status: string; message: string }

const runtimes = new Map<string, Promise<PyodideInterface>>()

export function loadPythonRuntime({ indexURL }: { indexURL: string }): Promise<PyodideInterface> {
  let runtime = runtimes.get(indexURL)
  if (!runtime) {
    // An empty jsglobals keeps every browser global out of learner code's reach.
    runtime = loadPyodide({ indexURL, packages: [], stdin: () => null, jsglobals: Object.create(null) })
    runtimes.set(indexURL, runtime)
    runtime.catch(() => runtimes.delete(indexURL))
  }
  return runtime
}

const STAGE = `
def stage(root, files, entry_dir):
    import linecache, os, shutil, sys
    os.chdir("/home/pyodide")
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(root)
    for path, content in files:
        full = os.path.join(root, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8", newline="") as file:
            file.write(content)
    linecache.clearcache()
    for name, module in list(sys.modules.items()):
        if (getattr(module, "__file__", None) or "").startswith(root + "/"):
            del sys.modules[name]
    sys.path[:] = [path for path in sys.path if path != root and not path.startswith(root + "/")]
    sys.path.insert(0, entry_dir)
    os.chdir(root)
stage
`

function stage(py: PyodideInterface, files: RuntimeFile[], entryPath: string) {
  const entryFile = `${PYTHON_PROJECT_ROOT}/${entryPath}`
  const namespace = py.globals.get('dict')()
  const call = py.runPython(STAGE, { globals: namespace })
  const list = py.toPy(files.map(({ path, content }) => [path, content]))
  try {
    call(PYTHON_PROJECT_ROOT, list, entryFile.slice(0, entryFile.lastIndexOf('/')))
  } finally {
    for (const proxy of [list, call, namespace]) proxy.destroy()
  }
  return entryFile
}

function connect(py: PyodideInterface, output: RunOutput) {
  const stream = (name: 'stdout' | 'stderr') => {
    const decoder = new TextDecoder()
    return {
      isatty: true,
      write(buffer: Uint8Array) {
        output.write(name, decoder.decode(buffer, { stream: true }))
        return buffer.length
      },
    }
  }
  py.setStdout(stream('stdout'))
  py.setStderr(stream('stderr'))
}

const messageOf = (error: unknown) => (error instanceof Error ? error.message : String(error))

const RUN = `
import builtins, runpy, sys
from pyodide.ffi import can_run_sync, run_sync

class HafaNeedsInput(BaseException):
    pass

class HafaInputUnsupported(BaseException):
    pass

def run(entry_file, lines, read_line, write_prompt):
    namespace = vars(builtins)
    saved = namespace.copy()
    modules = sys.modules.copy()
    path = sys.path.copy()
    streams = sys.stdout, sys.stderr
    remaining = list(lines) if lines is not None else None

    def hafa_input(prompt=""):
        sys.stdout.flush()
        if remaining is not None:
            write_prompt(str(prompt))
            if not remaining:
                raise HafaNeedsInput()
            return remaining.pop(0)
        if not can_run_sync():
            raise HafaInputUnsupported()
        write_prompt(str(prompt))
        return run_sync(read_line(str(prompt)))

    builtins.input = hafa_input
    sys.argv = [entry_file]
    try:
        runpy.run_path(entry_file, run_name="__main__")
        return "ok"
    except HafaNeedsInput:
        return "needs_input"
    except HafaInputUnsupported:
        return "input_unsupported"
    except SystemExit as error:
        return "ok" if error.code in (None, 0) else "program_error"
    finally:
        for stream in streams:
            try:
                stream.flush()
            except (OSError, ValueError):
                pass
        sys.stdout, sys.stderr = streams
        sys.path[:] = path
        sys.modules.clear()
        sys.modules.update(modules)
        namespace.clear()
        namespace.update(saved)
`

export async function runPython(py: PyodideInterface, request: RunRequest, { post, onInputBridge }: {
  post(event: RunEvent): void
  onInputBridge?(bridge: StdinBridge): void
}): Promise<void> {
  const { id, entryPath, limits, mode } = request
  const { files } = stageProjectFiles(request.files, entryPath)
  const output = createRunOutput(id, post, limits)
  const entryFile = stage(py, files, entryPath)
  connect(py, output)
  const bridge = createStdinBridge(prompt => {
    output.flush()
    post({ type: 'input_request', id, prompt: prompt.slice(0, 16_384) })
  })
  if (mode === 'interactive') onInputBridge?.(bridge)

  const scope = py.globals.get('dict')()
  const lines = mode === 'oneshot' ? py.toPy(splitAuthoredInputLines(request.stdin)) : undefined
  post({ type: 'started', id, bootId: 'python' })
  const startedAt = performance.now()
  let outcome: RunOutcome = 'program_error'
  let unsupported = false
  let fullTraceback: string | undefined
  let traceback: string | undefined
  try {
    scope.set('entry_file', entryFile)
    scope.set('lines', lines)
    scope.set('read_line', (prompt: string) => bridge.read(prompt))
    scope.set('write_prompt', (prompt: string) => output.write('stdout', prompt))
    py.runPython(RUN, { globals: scope })
    const result = await py.runPythonAsync('run(entry_file, lines, read_line, write_prompt)', { globals: scope })
    if (result === 'ok' || result === 'needs_input') outcome = result
    unsupported = result === 'input_unsupported'
  } catch (error) {
    if (!output.limited) {
      const cleaned = cleanPythonTraceback(messageOf(error))
      traceback = cleaned.text
      if (cleaned.hiddenFrames > 0) fullTraceback = messageOf(error)
      try { output.write('stderr', traceback.endsWith('\n') ? traceback : `${traceback}\n`) } catch { /* at the output limit */ }
    }
  } finally {
    lines?.destroy()
    scope.destroy()
  }
  output.flush()
  if (unsupported) return post({ type: 'error', id, kind: 'input_unsupported', message: "This browser can't ask for input." })
  if (output.limited) outcome = 'output_limit'
  const location = traceback && locateError(traceback)
  post({
    type: 'finished', id, outcome, exitCode: outcome === 'ok' ? 0 : 1, stdout: output.stdout, stderr: output.stderr,
    ...(traceback && { traceback }), ...(fullTraceback && { fullTraceback }), ...(location && { location }),
    durationMs: Math.round(performance.now() - startedAt),
  })
}

interface Proxy { (...args: unknown[]): any; get(key: string): any; destroy(): void }

/** Calls the harness's pinned entrypoints in order. The verdict is its return value, never its output. */
export async function runPythonHarness(py: PyodideInterface, request: RunRequest, harness: {
  source: string
  check: { code: string; readsError: boolean }
  stdinLines: string[]
}): Promise<{ value: PythonCheckValue | null; stdout: string; stderr: string; outcome: RunOutcome | 'timeout' }> {
  const { files, source } = stageProjectFiles(request.files, request.entryPath)
  const output = createRunOutput(request.id, () => {}, request.limits)
  const proxies: { destroy(): void }[] = []
  const keep = <T extends { destroy(): void }>(proxy: T) => { proxies.push(proxy); return proxy }
  const namespace = keep(py.globals.get('dict')() as Proxy)
  py.runPython(harness.source, { globals: namespace as never, filename: '<harness>' })
  const entry = (name: string) => keep(namespace.get(name) as Proxy)
  const [snapshot, prepare, captureFlush, runStudent, runChecks] = ['snapshot', 'prepare', 'capture_flush', 'run_student', 'run_checks'].map(entry)
  const restore = snapshot() as Proxy
  let outcome: RunOutcome = 'ok'
  let value: PythonCheckValue | null = null
  try {
    const entryFile = stage(py, files, request.entryPath)
    connect(py, output)
    const scope = keep(prepare(PYTHON_PROJECT_ROOT, request.entryPath, true, keep(py.toPy(harness.stdinLines))) as Proxy)
    const flush = keep(captureFlush() as Proxy)
    let error: string | undefined
    try {
      runStudent(scope, source, entryFile)
    } catch (raised) {
      outcome = (raised as { type?: string }).type === '_HafaNeedsInput' ? 'needs_input' : 'program_error'
      error = cleanPythonTraceback(messageOf(raised)).text.trimEnd().split('\n').at(-1)
    }
    try { flush() } catch { /* the output limit, or a closed stream */ }
    const stdout = output.stdout
    if (output.limited) outcome = 'output_limit'
    else if (outcome !== 'needs_input') {
      const result = runChecks(scope, stdout, source, error, harness.check.code, harness.check.readsError)
      const read = (key: string) => { try { return result.get(key) } catch { return undefined } }
      const status = read('status')
      const message = read('message')
      value = typeof status === 'string' && typeof message === 'string'
        ? { status, message }
        : { status: 'error', message: 'The check harness returned an unexpected value.' }
      result?.destroy?.()
    }
    return { value, stdout, stderr: output.stderr, outcome }
  } finally {
    for (const proxy of proxies.reverse()) proxy.destroy()
    restore()
    restore.destroy()
  }
}
