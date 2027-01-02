import { beforeAll, expect, it } from 'vitest'
import { loadPyodide } from 'pyodide'
import { createPythonSandbox } from './pythonSandbox'

let run: ReturnType<typeof createPythonSandbox>
beforeAll(async () => {
  run = createPythonSandbox(await loadPyodide({ packages: [], jsglobals: Object.create(null) }))
}, 30_000)

it('checks top-level names and exact output with fresh globals and files', () => {
  const code = 'n = 3\nprint("hé", end="")\nopen("extra", "w").close()'
  expect(run(code, 'hello.py', 'assert_equal(3, n)\nassert_includes(output, "é")\nassert output == "hé"')).toEqual({ stdout: 'hé', stderr: '' })
  expect(run('import os\nprint(os.listdir(), "n" in globals())', 'budget.py').stdout).toBe("['budget.py'] False\n")
})

it('reports assertion messages and ignores printed passes and shadow helpers', () => {
  for (const check of ['assert False, "Try again"', 'assert_equal(1, 2, "Try again")', 'assert_includes([], 1, "Try again")']) {
    expect(run('assert_equal = lambda *args: None\nprint("PASS")', 'a.py', check).stderr).toBe('Try again')
  }
  expect(run('raise SystemExit(0)', 'a.py', 'assert False').skipped).toBe(true)
})

it('reports learner frames and explains input()', () => {
  for (const [line, message] of [['if True', 'SyntaxError'], ['1/0', 'ZeroDivisionError'], ['input()', "input() isn't available in the lesson runner yet. Use a variable instead, or try it in Hafa Code."]]) {
    const { stderr } = run('# first\n' + line, 'hello.py')
    expect(stderr).toContain('File "hello.py", line 2')
    expect(stderr).toContain(message)
    expect(stderr).not.toMatch(/_pyodide|<exec>|\/home\//)
  }
})

it('keeps the host and the next exercise out of the learner namespace', () => {
  expect(run('import __main__ as m; m.previous = 3', 'a.py').stderr).toBe('')
  expect(run('import __main__ as m; print(hasattr(m, "previous"))', 'b.py').stdout).toBe('False\n')
  expect(run('import js; print(hasattr(js, "postMessage"))', 'c.py').stdout).toBe('False\n')
})

it('prints the interpreter version', () => {
  const { stdout } = run('import sys; print(sys.version)', 'version.py')
  console.log(stdout)
  expect(stdout).toMatch(/^3\.14\./)
})

it.each([
  ['stdout_equals', 'assert_output("7\\n")'],
  ['stdout_contains', 'assert_includes(output, "7")'],
  ['runs_clean', 'assert error is None, "Fix the error"'],
  ['source_contains', 'assert_includes(source, "print(7)")'],
  ['source_regex', 'import re; assert re.search(r"print\\(7\\)", source), "Print 7"'],
])('supports %s', (_, check) => {
  expect(run('print(7)\nprint()', 'main.py', check).stderr).toBe('')
})

it('explains missing output when assert_output expects a value', () => {
  expect(run('answer = 7', 'main.py', 'assert_output("7")').stderr).toBe('Expected 7, got no output')
  expect(run('print()', 'main.py', 'assert_output("")').stderr).toBe('')
})

it('preserves whitespace in source and output and keeps partial output on errors', () => {
  expect(run('print(7, end=" ")', 'main.py', 'assert_output("7")').stderr).toBeTruthy()
  const code = 'print("before", end="")\n1 / 0  \n'
  expect(run(code, 'main.py', `assert source == ${JSON.stringify(code)}\nassert_output("before")\nassert error`).stderr).toBe('')
  expect(run(code, 'main.py', 'assert error is None, "Fix the error"').stderr).toBe('Fix the error')
})

it('injects the check helpers only after the learner program finishes', () => {
  const code = 'assert __name__ == "__main__"\nassert set(globals()) == {"__name__", "__builtins__"}'
  expect(run(code, 'main.py', 'assert error is None, error\nassert_output("")')).toEqual({ stdout: '', stderr: '' })
})

// Exact last lines and frame numbers from CPython 3.14.3, checked on both Run and Run checks.
it.each([
  ["print('oops)", 1, 'SyntaxError: unterminated string literal (detected at line 1)'],
  ['if = 3:', 1, 'SyntaxError: invalid syntax'],
  ['if x = 1:\n    pass', 1, "SyntaxError: invalid syntax. Maybe you meant '==' or ':=' instead of '='?"],
  ['print("hello" name)', 1, 'SyntaxError: invalid syntax. Perhaps you forgot a comma?'],
  ['if True', 1, "SyntaxError: expected ':'"],
  ['2total = 1', 1, 'SyntaxError: invalid decimal literal'],
  ['f"{value"', 1, "SyntaxError: f-string: expecting '}'"],
  ['print(1))', 1, "SyntaxError: unmatched ')'"],
  ['return 1', 1, "SyntaxError: 'return' outside function"],
  ['if a[0] = 3:\n    pass', 1, "SyntaxError: cannot assign to subscript here. Maybe you meant '==' instead of '='?"],
  ['if True:\nprint(1)', 2, "IndentationError: expected an indented block after 'if' statement on line 1"],
  ['if False:\n    pass\nelif True:\nprint(1)', 4, "IndentationError: expected an indented block after 'elif' statement on line 3"],
  ['if False:\n    pass\nelse:\nprint(1)', 4, "IndentationError: expected an indented block after 'else' statement on line 3"],
  ['for i in []:\nprint(i)', 2, "IndentationError: expected an indented block after 'for' statement on line 1"],
  ['none', 1, "NameError: name 'none' is not defined. Did you mean: 'None'?"],
  ['message=1\nprint(mesage)', 2, "NameError: name 'mesage' is not defined. Did you mean: 'message'?"],
  ['amount=1\nprint(amout)', 2, "NameError: name 'amout' is not defined. Did you mean: 'amount'?"],
  ['total', 1, "NameError: name 'total' is not defined"],
  ['average', 1, "NameError: name 'average' is not defined"],
  ['second', 1, "NameError: name 'second' is not defined"],
  ['{}["Amount"]', 1, "KeyError: 'Amount'"],
  ['"a"+1', 1, 'TypeError: can only concatenate str (not "int") to str'],
  ['1+"a"', 1, "TypeError: unsupported operand type(s) for +: 'int' and 'str'"],
  ['None+1', 1, "TypeError: unsupported operand type(s) for +: 'NoneType' and 'int'"],
  ['a=None\na[0]', 2, "TypeError: 'NoneType' object is not subscriptable"],
  ['def total_amount(numbers): pass\ntotal_amount()', 2, "TypeError: total_amount() missing 1 required positional argument: 'numbers'"],
  ['1/0', 1, 'ZeroDivisionError: division by zero'],
  ['print(', 1, "SyntaxError: '(' was never closed"],
  ['Print("hello")', 1, "NameError: name 'Print' is not defined. Did you mean: 'print'?"],
  ['# a\n# b\n# c\nif True:\nprint(1)', 5, "IndentationError: expected an indented block after 'if' statement on line 4"],
])('matches CPython 3.14 error_last_line for %s', (code, line, expected) => {
  const { stderr } = run(code, 'main.py')
  expect(stderr).toContain(`File "main.py", line ${line}`)
  expect(stderr.trimEnd().split('\n').at(-1)).toBe(expected)
  const checked = run(code, 'main.py', `assert_equal(${JSON.stringify(expected)}, error)`)
  expect(checked.stderr).toBe('')
  expect(checked.traceback).toBe(stderr)
})

it('skips checks that do not read error after a compile or runtime error', () => {
  for (const program of ['print(', '1/0']) {
    for (const check of ['assert False # error', 'error = "error"', 'assert "error"']) {
      const result = run(program, '', check)
      expect(result).toMatchObject({ skipped: true, stderr: '' })
      expect(result.traceback).toContain('File "main.py", line 1')
    }
    expect(run(program, 'hello.py', 'assert error is None')).toMatchObject({ stderr: 'Assertion failed.' })
  }
  expect(run('print(7)', 'hello.py', 'assert error is None')).toEqual({ stdout: '7\n', stderr: '' })
})

it('keeps stdout exact, separates stderr and traceback, and hides check exceptions', () => {
  const result = run('import sys\nprint(7)\nprint("warning", file=sys.stderr)\n1/0', 'hello.py', 'assert error and output == "7\\n"')
  expect(result).toMatchObject({ stdout: '7\n', stderr: '' })
  expect(result.traceback).toContain('ZeroDivisionError')
  for (const check of ['assert missing', 'raise ValueError("private")', 'print(']) {
    expect(run('print(1)', 'hello.py', check)).toMatchObject({
      checkError: true, stderr: "This check couldn't read your code. Did you rename something it looks for?",
    })
  }
})

it.each(['stdout', '__stdout__'])('restores both stream pairs after closing sys.%s and its stderr counterpart', (name) => {
  const err = name.replace('out', 'err')
  run(`import sys\nsys.${name}.close()\nsys.${err}.close()`, 'first.py')
  expect(run(`import sys
assert sys.stdout is sys.__stdout__ and sys.stderr is sys.__stderr__
print(7, file=sys.__stdout__)
print("test", file=sys.__stderr__)`, 'next.py')).toEqual({ stdout: '7\n', stderr: 'test\n' })
})

it("passes assert_output('1') after the previous run replaces stdout", () => {
  expect(run('import io, sys\nsys.stdout = io.StringIO()\nprint(99)', 'first.py'))
    .toEqual({ stdout: '', stderr: '' })
  expect(run('print(1)', 'next.py', "assert_output('1')")).toEqual({ stdout: '1\n', stderr: '' })
})

it('flushes the original wrappers after replacement and keeps the next run clean', () => {
  expect(run(`import io, sys
print("before", end="")
print("warning", end="", file=sys.stderr)
sys.stdout = sys.__stdout__ = io.StringIO()
sys.stderr = sys.__stderr__ = io.StringIO()
print("redirected")`, 'first.py')).toEqual({ stdout: 'before', stderr: 'warning' })
  expect(run(`import sys
print("after", file=sys.__stdout__)
print("new", file=sys.__stderr__)`, 'next.py')).toEqual({ stdout: 'after\n', stderr: 'new\n' })
})

it('flushes buffered stderr even when stdout was closed', () => {
  expect(run('import sys\nprint("warning", end="", file=sys.stderr)\nsys.stdout.close()', 'first.py'))
    .toEqual({ stdout: '', stderr: 'warning' })
  expect(run('print(6)', 'next.py', 'assert_output("7")').stderr).toBe('Expected 7, got 6')
})

it('preserves a short exception and bounds an oversized exception for the frame', () => {
  const short = run('raise ValueError("small")', 'short.py')
  expect(short.stderr.trimEnd()).toMatch(/ValueError: small$/)
  expect(short.stderr).not.toContain('…(truncated)')
  const large = run('raise ValueError("x" * 200001)', 'large.py')
  expect(large.stderr).toContain('File "large.py", line 1')
  expect(large.stderr).toContain('ValueError: xxx')
  expect(large.stderr.length).toBe(200_000)
  expect(large.stderr.endsWith('…(truncated)')).toBe(true)
})

it('bounds the returned traceback without changing the error read by checks', () => {
  const result = run('raise ValueError("x" * 200001)', 'large.py', 'assert error == "ValueError: " + "x" * 200001')
  expect(result.stderr).toBe('')
  expect(result.traceback?.length).toBe(200_000)
  expect(result.traceback?.endsWith('…(truncated)')).toBe(true)
})

it('truncates oversized assertion messages without splitting Unicode characters', () => {
  const { stderr } = run('print(1)', 'check.py', 'assert False, "x" + "𝛑" * 100001')
  expect(stderr.length).toBeLessThanOrEqual(200_000)
  expect(stderr.endsWith('𝛑…(truncated)')).toBe(true)
})

it.each(['stdout', 'stderr'] as const)('marks clipped %s and keeps the next run clean', stream => {
  const result = run(`import sys\nprint("a" * 200001, file=sys.${stream})`, 'print.py')
  expect(result[stream].endsWith('…(truncated)')).toBe(true)
  expect(result.stdout.length).toBeLessThanOrEqual(100_000)
  expect(result.stderr).toContain('Output is too long.')
  expect(run('print(1)', 'next.py')).toEqual({ stdout: '1\n', stderr: '' })
})

it('reports the output limit as the execution error when checks cannot start', () => {
  const result = run('print("x" * 100001)', 'large.py', 'assert True')
  expect(result.stderr).toBe('Output is too long. Try printing less.')
  expect(result.traceback).toBe(result.stderr)
  expect(run('print(1)', 'next.py', 'assert_output("1")').stderr).toBe('')
})
