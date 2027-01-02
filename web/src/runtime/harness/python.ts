// Stand-in for the hardened Python check harness. It defines the package's pinned entrypoints
// with the fewest helpers that exercise them: `assert`, `output`, `source` and `error`.
import type { PythonCheckValue } from '@shimizu/hafa-runtime/workers/python'
import type { CheckVerdict, RunOutcome } from '@shimizu/hafa-runtime/protocol'
import { verdictFrom } from './verdict'

export const PYTHON_HARNESS = `
import builtins, sys, types

class _HafaNeedsInput(BaseException):
    pass

def snapshot():
    namespace = vars(builtins)
    saved = namespace.copy()
    streams = sys.stdout, sys.stderr
    modules = sys.modules.copy()
    path = sys.path.copy()
    def restore():
        namespace.clear()
        namespace.update(saved)
        sys.stdout, sys.stderr = streams
        sys.path[:] = path
        sys.modules.clear()
        sys.modules.update(modules)
    return restore

def prepare(project_root, entry_path, staged, authored_lines):
    lines = list(authored_lines)
    def authored_input(prompt=""):
        sys.stdout.write(str(prompt))
        if not lines:
            raise _HafaNeedsInput()
        return lines.pop(0)
    sys.argv = [project_root + "/" + entry_path]
    sys.stdout = open(1, "w", encoding="utf-8", buffering=1, closefd=False)
    sys.stderr = open(2, "w", encoding="utf-8", buffering=1, closefd=False)
    builtins.input = authored_input
    main = types.ModuleType("__main__")
    sys.modules["__main__"] = main
    scope = vars(main)
    scope["__builtins__"] = vars(builtins).copy()
    return scope

def capture_flush():
    streams = sys.stdout, sys.stderr
    def flush():
        for stream in streams:
            try:
                stream.flush()
            except (OSError, ValueError):
                pass
    return flush

def run_student(scope, source, path, execute=exec, compile_source=compile):
    execute(compile_source(source, path, "exec"), scope)

def run_checks(scope, output, source, error, check_code, reads_error, execute=exec, compile_source=compile):
    if error is not None and not reads_error:
        return {"status": "not_run", "message": "Not run: fix the error first"}
    scope.update(output=output, source=source, error=error)
    try:
        execute(compile_source(check_code, "<check>", "exec"), scope)
    except AssertionError as failure:
        return {"status": "fail", "message": str(failure) or "Assertion failed"}
    except BaseException as failure:
        return {"status": "fail", "message": f"{type(failure).__name__}: {failure}"}
    return {"status": "pass", "message": ""}
`

export function decodePythonVerdict(value: PythonCheckValue | null, outcome: RunOutcome | 'timeout'): CheckVerdict {
  return value ? verdictFrom(value.status, value.message) : verdictFrom(outcome, '')
}
