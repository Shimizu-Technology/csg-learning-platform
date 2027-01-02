// Adapted from Shimizu-Technology/hafa-code pythonRunner.worker.ts (1a0574c).
import type { PyodideInterface } from 'pyodide'
import { cleanPythonTraceback, PYTHON_PROJECT_ROOT } from './pythonTraceback'
import { pythonFilename } from './pythonFilename'
import { PYTHON_OUTPUT_LIMIT_MESSAGE, pythonResultText } from './pythonLimits'

const OUTPUT_LIMIT = 100_000

const SETUP = `
import ast, builtins, linecache, os, shutil, sys, types

def lesson_input(prompt=""):
    raise RuntimeError("input() isn't available in the lesson runner yet. Use a variable instead, or try it in Hafa Code.")

def assert_equal(expected, actual, message=None):
    if expected != actual:
        raise AssertionError(message or f"Expected {expected!r}, got {actual!r}")

def assert_includes(collection, item, message=None):
    if item not in collection:
        raise AssertionError(message or f"Expected {collection!r} to include {item!r}")

def prepare(root, path):
    os.chdir("/home/pyodide")
    if os.path.exists(root):
        shutil.rmtree(root)
    os.mkdir(root)
    os.chdir(root)
    linecache.clearcache()
    sys.argv = [path]
    # Fresh wrappers prevent close(), reconfigure() or reassignment carrying
    # over to the next program. The interpreter owns file descriptors 1 and 2.
    sys.stdout = sys.__stdout__ = open(1, "w", encoding="utf-8", buffering=1, closefd=False)
    sys.stderr = sys.__stderr__ = open(2, "w", encoding="utf-8", buffering=1, closefd=False)
    builtins.input = lesson_input
    main = types.ModuleType("__main__")
    sys.modules["__main__"] = main
    scope = vars(main)
    scope.clear()
    scope.update(__name__="__main__", __builtins__=vars(builtins).copy())
    return scope

def capture_flush():
    # Keep the actual run wrappers even if a program redirects all four names.
    streams = sys.stdout, sys.stderr
    def flush():
        for stream in streams:
            try:
                stream.flush()
            except (OSError, ValueError):
                pass  # Closing one stream must not prevent flushing the other.
    return flush

def run_student(scope, source, path):
    exec(compile(source, path, "exec"), scope)

def run_checks(scope, output, source, error, check, execute=exec, compile_check=compile):
    tree = ast.parse(check, filename="<check>")
    if error is not None and not any(isinstance(node, ast.Name) and node.id == "error" and
                                     isinstance(node.ctx, ast.Load) for node in ast.walk(tree)):
        return "skip"
    def assert_output(expected):
        wanted, actual = expected.rstrip("\\n"), output.rstrip("\\n")
        if wanted != actual:
            raise AssertionError(f"Expected {wanted}, got {actual or 'no output'}")
    scope.update(output=output, source=source, error=error, assert_output=assert_output,
                 assert_equal=assert_equal, assert_includes=assert_includes)
    try:
        execute(compile_check(tree, "<check>", "exec"), scope)
    except AssertionError as exc:
        return "fail:" + (str(exc) or "Assertion failed.")
    return "pass"

def snapshot():
    namespace = vars(builtins)
    saved = namespace.copy()
    streams = sys.stdout, sys.stderr, sys.__stdout__, sys.__stderr__
    modules = sys.modules.copy()
    path = sys.path.copy()
    def restore():
        namespace.clear()
        namespace.update(saved)
        sys.stdout, sys.stderr, sys.__stdout__, sys.__stderr__ = streams
        sys.path[:] = path
        sys.modules.clear()
        sys.modules.update(modules)
    return restore
`

// The worker, not Python output, decides whether the check returned normally.
// Its random request id stays in JS. Checks are feedback, not a security boundary:
// Python introspection, mutable modules and custom comparisons can affect results.
export function createPythonSandbox(py: PyodideInterface) {
  py.runPython(SETUP)
  const prepare = py.globals.get('prepare')
  const student = py.globals.get('run_student')
  const check = py.globals.get('run_checks')
  const snapshot = py.globals.get('snapshot')
  const captureFlush = py.globals.get('capture_flush')

  return (code: string, filename: string, checks?: string, onCheck?: () => void) => {
    const path = PYTHON_PROJECT_ROOT + '/' + pythonFilename(filename)
    const restore = snapshot()
    const scope = prepare(PYTHON_PROJECT_ROOT, path)
    const flush = captureFlush()
    let stdout = ''
    let stderr = ''
    let checking = false
    let skipped = false
    let checkError = false
    let traceback = ''
    let limited: 'stdout' | 'stderr' | undefined
    let remaining = OUTPUT_LIMIT
    function stream(channel: 'stdout' | 'stderr') {
      const decoder = new TextDecoder()
      return {
        isatty: true,
        write(buffer: Uint8Array) {
          if (limited || checking) return buffer.length
          const bytes = buffer.subarray(0, remaining)
          if (bytes.length < buffer.length) limited = channel
          remaining -= bytes.length
          const text = decoder.decode(bytes, { stream: true })
          if (channel === 'stdout') stdout += text
          else stderr += text
          return buffer.length
        },
      }
    }
    py.setStdout(stream('stdout'))
    py.setStderr(stream('stderr'))
    try {
      py.FS.writeFile(path, code)
      // exec uses file semantics (including a final expression without print).
      let lastLine: string | undefined
      try {
        student(scope, code, path)
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error)
        lastLine = message.trimEnd().split('\n').at(-1) || 'Python error'
        const cleaned = cleanPythonTraceback(message)
        stderr += cleaned.hiddenFrames ? cleaned.text : lastLine
      }
      try { flush() } catch { /* a closed stream has nothing more to show */ }
      // A deliberate error can be the exercise. Only the check decides the verdict.
      if (checks !== undefined && !limited) {
        checking = true
        onCheck?.()
        traceback = stderr
        stderr = ''
        try {
          const verdict = check(scope, stdout, code, lastLine, checks)
          if (verdict === 'skip') skipped = true
          else if (typeof verdict === 'string' && verdict.startsWith('fail:')) stderr = verdict.slice(5) || 'Assertion failed.'
          else if (verdict !== 'pass') stderr = 'Check failed.'
        } catch {
          checkError = true
          stderr = "This check couldn't read your code. Did you rename something it looks for?"
        } finally {
          // Discard buffered check prints before the next run installs its streams.
          try { flush() } catch { /* closed by the program */ }
        }
      }
    } finally {
      flush.destroy()
      scope.destroy()
      restore()
      restore.destroy()
    }
    // Bound only the reply. Checks above can still inspect the full exception.
    if (limited) {
      if (limited === 'stderr') stderr = pythonResultText(stderr, OUTPUT_LIMIT, true)
      stderr = PYTHON_OUTPUT_LIMIT_MESSAGE + (stderr ? '\n' + stderr : '')
      // The check didn't start. Report the execution error to the output pane too.
      if (checks !== undefined) traceback = stderr
    }
    return {
      stdout: pythonResultText(stdout, OUTPUT_LIMIT, limited === 'stdout'),
      stderr: pythonResultText(stderr),
      ...(checkError && { checkError }),
      ...(skipped && { skipped }),
      ...(traceback && { traceback: pythonResultText(traceback) }),
    }
  }
}
