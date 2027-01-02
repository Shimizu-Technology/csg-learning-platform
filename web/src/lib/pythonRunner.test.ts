// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { PythonRequest } from '../python/pythonRunner'

vi.mock('../python/pythonFrame', () => ({ PythonFrame: WorkerStub }))

class WorkerStub {
  static all: WorkerStub[] = []
  requests: PythonRequest[] = []
  terminate = vi.fn()
  onmessage?: (event: { data: object }) => void
  onerror?: () => void
  constructor() { WorkerStub.all.push(this) }
  postMessage(request: PythonRequest) { this.requests.push(request) }
  send(type: string, id = this.requests.at(-1)?.id) {
    this.onmessage?.({ data: { id, type, stdout: 'hello', stderr: '' } })
  }
}

beforeEach(() => {
  vi.resetModules()
  vi.useFakeTimers()
  WorkerStub.all = []
})
afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
})

it('queues Run and Check on one lazy worker, ignores unrelated results and excludes load time', async () => {
  const { runPython } = await import('../python/pythonRunner')
  const { runCodeChecks } = await import('./codeChecks')
  expect(WorkerStub.all).toHaveLength(0)
  const run = runPython({ code: 'print(1)' })
  const checks = runCodeChecks({ code: 'print(2)', language: 'python', checks: [{ id: '1', name: 'One', code: 'assert True' }] })
  await vi.advanceTimersByTimeAsync(45_000)
  const [worker] = WorkerStub.all
  worker.send('started')
  worker.send('result', 'wrong')
  expect(worker.requests).toHaveLength(1)
  worker.send('result')
  expect(await run).toMatchObject({ stdout: 'hello', timedOut: false })
  await vi.advanceTimersByTimeAsync(0)
  expect(worker.requests[1].check).toBe('assert True')
  worker.send('started')
  worker.send('checking')
  worker.send('result')
  expect(await checks).toMatchObject({ passed: 1 })
  expect(WorkerStub.all).toHaveLength(1)
})

it('replaces a timed out or failed worker and continues queued work', async () => {
  const { runPython } = await import('../python/pythonRunner')
  const run = runPython({ code: 'while True: pass' })
  const next = runPython({ code: 'print(1)' })
  await vi.advanceTimersByTimeAsync(0)
  WorkerStub.all[0].send('started')
  await vi.advanceTimersByTimeAsync(5000)
  expect(await run).toMatchObject({ timedOut: true, stderr: expect.stringContaining('Your code ran too long and was stopped after 5 seconds. Check your loop.') })
  expect(WorkerStub.all[0].terminate).toHaveBeenCalledOnce()
  WorkerStub.all[1].onerror?.()
  expect((await next).stderr).toContain('try again')
  const retry = runPython({ code: 'print(1)' })
  await vi.advanceTimersByTimeAsync(0)
  WorkerStub.all[2].send('started')
  WorkerStub.all[2].send('result')
  expect((await retry).stdout).toBe('hello')
})

it('counts a skipped check separately from a pass or failure', async () => {
  const { runCodeChecks, codeChecksSummary } = await import('./codeChecks')
  const run = runCodeChecks({ language: 'python', code: '1/0', checks: [{ id: 'x', name: 'X', code: 'assert False' }] })
  await vi.advanceTimersByTimeAsync(0)
  const [worker] = WorkerStub.all
  worker.send('started')
  worker.send('checking')
  worker.onmessage?.({ data: { id: worker.requests[0].id, type: 'result', skipped: true, stdout: '', stderr: '', traceback: 'ZeroDivisionError' } })
  const result = await run
  expect(result).toMatchObject({ passed: 0, failed: 0, total: 1, results: [{ skipped: true, passed: false, error: null }] })
  expect(codeChecksSummary(result)).toContain('1 not run')
})

it('coalesces editor activity and queues Run behind a single warmup without executing the draft', async () => {
  const { runPython, warmPython, PYTHON_LOADING } = await import('../python/pythonRunner')
  expect(WorkerStub.all).toHaveLength(0)
  const loading = warmPython()
  expect(warmPython()).toBe(loading)
  const onStatus = vi.fn()
  const run = runPython({ code: 'print(1)', onStatus })
  expect(onStatus).toHaveBeenCalledWith(PYTHON_LOADING)
  await vi.advanceTimersByTimeAsync(10_000)
  const [worker] = WorkerStub.all
  expect(worker.requests).toMatchObject([{ warmup: true, code: '' }])
  worker.send('result')
  await loading
  await vi.advanceTimersByTimeAsync(0)
  expect(worker.requests[1].code).toBe('print(1)')
  worker.send('started')
  worker.send('result')
  expect((await run).stdout).toBe('hello')
  expect(warmPython()).toBeUndefined()
  expect(WorkerStub.all).toHaveLength(1)
})

it('retries on Run if the background download failed', async () => {
  const { runPython, warmPython } = await import('../python/pythonRunner')
  const loading = warmPython()
  await vi.advanceTimersByTimeAsync(0)
  WorkerStub.all[0].onerror?.()
  await loading
  expect(WorkerStub.all[0].terminate).toHaveBeenCalledOnce()
  const run = runPython({ code: 'print(1)' })
  await vi.advanceTimersByTimeAsync(0)
  WorkerStub.all[1].send('started')
  WorkerStub.all[1].send('result')
  expect((await run).stdout).toBe('hello')
})

it('serializes isolated submissions, retires their frames and ignores late responses', async () => {
  const { runPython } = await import('../python/pythonRunner')
  const first = runPython({ code: 'print(1)' }, true)
  const second = runPython({ code: 'print(2)' }, true)
  await vi.advanceTimersByTimeAsync(0)
  expect(WorkerStub.all).toHaveLength(1)
  const [a] = WorkerStub.all
  a.send('started')
  a.send('result')
  await first
  expect(a.terminate).toHaveBeenCalledOnce()
  await vi.advanceTimersByTimeAsync(0)
  const b = WorkerStub.all[1]
  expect(a.requests.map(request => request.code)).toEqual(['print(1)'])
  expect(b.requests.map(request => request.code)).toEqual(['print(2)'])
  a.send('failed', b.requests[0].id)
  b.send('started')
  b.send('result')
  expect((await second).stdout).toBe('hello')
  expect(b.terminate).toHaveBeenCalledOnce()
})
