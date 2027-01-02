// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { PythonRequest } from '../python/pythonRunner'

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
  vi.stubGlobal('Worker', WorkerStub)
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
