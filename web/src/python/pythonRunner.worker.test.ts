import { afterEach, expect, it, vi } from 'vitest'
import type { PythonRequest } from './pythonRunner'

// Node loads the installed files directly. Exercise the worker protocol with the real interpreter.
vi.mock('pyodide', async (importOriginal) => {
  const { loadPyodide } = await importOriginal<typeof import('pyodide')>()
  return { loadPyodide: vi.fn((options) => loadPyodide({ ...options, indexURL: undefined })) }
})

afterEach(() => vi.unstubAllGlobals())

it('signals startup, reuses the runtime, and only reports a check result after both phases', async () => {
  const { loadPyodide } = await import('pyodide')
  const send = vi.fn()
  const worker = { location: { origin: 'https://lesson.invalid' }, postMessage: send,
    onmessage: vi.fn<(event: { data: PythonRequest }) => Promise<void>>() }
  vi.stubGlobal('self', worker)
  vi.stubGlobal('__HAFA_PYODIDE_ASSET_DIRECTORY__', 'assets/pyodide/test/')
  await import('./pythonRunner.worker')
  const request = { id: 'one', code: 'print("PASS")', filename: 'test.py', check: 'assert False, "Try again"' }
  await worker.onmessage({ data: { ...request, warmup: true } })
  expect(send).toHaveBeenCalledExactlyOnceWith({ id: 'one', type: 'result', stdout: '', stderr: '' })
  send.mockClear()
  await worker.onmessage({ data: request })
  expect(send.mock.calls.map(([message]) => message)).toEqual([
    { id: 'one', type: 'started' },
    { id: 'one', type: 'checking' },
    { id: 'one', type: 'result', stdout: 'PASS\n', stderr: 'Try again' },
  ])
  await worker.onmessage({ data: { id: 'two', code: 'print(2)', filename: 'test.py' } })
  expect(send).toHaveBeenLastCalledWith({ id: 'two', type: 'result', stdout: '2\n', stderr: '' })
  expect(loadPyodide).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({
    indexURL: 'https://lesson.invalid/assets/pyodide/test/', packages: [],
  }))
}, 30_000)
