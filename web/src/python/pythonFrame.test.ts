// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import { PythonFrame } from './pythonFrame'

afterEach(() => vi.unstubAllGlobals())

it('accepts only exact replies from the current opaque document with the active id', () => {
  vi.stubGlobal('__HAFA_PYODIDE_ASSET_DIRECTORY__', 'assets/pyodide/test/')
  vi.stubGlobal('__HAFA_PYTHON_WORKER__', 'python-test.mjs')
  const runner = new PythonFrame()
  const frame = document.querySelector('iframe')!
  expect(frame.getAttribute('sandbox')).toBe('allow-scripts')
  expect(frame.srcdoc).toContain("default-src 'none'")
  expect(frame.srcdoc).not.toContain("'unsafe-eval'")
  const receive = vi.fn()
  runner.onmessage = receive
  runner.postMessage({ id: 'current', code: 'print(7)', filename: 'test.py' })
  const result = { id: 'current', type: 'result', stdout: '7', stderr: '' }
  const send = (data: unknown, source = frame.contentWindow, origin = 'null') =>
    window.dispatchEvent(new MessageEvent('message', { data, source, origin }))
  send(result, window)
  send(result, frame.contentWindow, location.origin)
  for (const bad of [null, { ...result, id: 'old' }, { ...result, stdout: 7 }, { ...result, type: 'started' },
    { ...result, skipped: 'true' }, { ...result, extra: 1 }]) send(bad)
  for (const field of ['stdout', 'stderr', 'traceback']) send({ ...result, [field]: 'x'.repeat(200001) })
  expect(receive).not.toHaveBeenCalled()
  send(result)
  expect(receive).toHaveBeenCalledOnce()
  runner.terminate()
  expect(frame.isConnected).toBe(false)
})
