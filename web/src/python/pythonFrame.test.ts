// @vitest-environment jsdom
import { runInNewContext } from 'node:vm'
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
  const detached = vi.spyOn(frame, 'contentWindow', 'get').mockReturnValue(null)
  send(result, null)
  detached.mockRestore()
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

it('accepts commands only from the parent at the configured asset origin', async () => {
  vi.stubGlobal('__HAFA_PYODIDE_ASSET_DIRECTORY__', 'assets/pyodide/test/')
  vi.stubGlobal('__HAFA_PYTHON_WORKER__', 'python-test.mjs')
  const runner = new PythonFrame()
  const html = document.querySelector('iframe')!.srcdoc
  runner.terminate()
  const script = new DOMParser().parseFromString(html, 'text/html').querySelector('script')!
  const parent = { postMessage: vi.fn() }
  const fetch = vi.fn().mockResolvedValue({ ok: false })
  const receive = runInNewContext(script.textContent + '\nonmessage', { parent, fetch, URL, addEventListener: vi.fn() })
  const data = { id: 'request', code: 'print(1)', filename: 'test.py' }
  await receive({ source: parent, origin: 'https://other.invalid', data })
  await receive({ source: {}, origin: location.origin, data })
  expect(fetch).not.toHaveBeenCalled()
  await receive({ source: parent, origin: location.origin, data })
  expect(fetch).toHaveBeenCalledOnce()
})
