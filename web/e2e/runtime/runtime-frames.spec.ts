// The shipped frames, workers and runtimes, run in real browsers. Escape attempts are aimed at the
// app origin and at a loopback counter, so "blocked" means the request never arrived.
import { createServer, type Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import { expect, type Page, test } from '@playwright/test'
import type { SandboxRunRequest } from '../../src/runtime/sandboxController'

type Language = SandboxRunRequest['language']
type Purpose = 'learner' | 'staff'
interface Step {
  files: Record<string, string>
  mode?: SandboxRunRequest['mode']
  stdin?: string
  input?: string[]
  check?: string
  readsError?: boolean
  /** Stop this many milliseconds after the program starts, or after the check was sent. */
  stopAfter?: number
}
interface Outcome {
  events: Record<string, any>[]
  result: { verdict: { status: string; message: string }; stdout: string } | null
  stoppedIn: number | null
}

const KINDS = ['python', 'ruby-check', 'ruby-run', 'javascript'] as const
const ENTRY: Record<Language, string> = { python: 'main.py', ruby: 'main.rb', javascript: 'main.js' }

let counter: Server
let counterURL = ''
const arrivals: string[] = []

test.beforeAll(async () => {
  counter = createServer((request, response) => {
    arrivals.push(`${request.method} ${request.url}`)
    response.writeHead(200, { 'Access-Control-Allow-Origin': '*', 'Content-Type': 'text/javascript' })
    response.end('self.escaped = true')
  })
  counter.on('upgrade', (request, socket) => {
    arrivals.push(`UPGRADE ${request.url}`)
    socket.destroy()
  })
  await new Promise<void>(resolve => counter.listen(0, '127.0.0.1', resolve))
  counterURL = `http://127.0.0.1:${(counter.address() as AddressInfo).port}`
})
test.afterAll(async () => { await new Promise(resolve => counter.close(resolve)) })
test.beforeEach(async ({ page }) => {
  arrivals.length = 0
  // A plain module URL: no app state, session or credentials.
  await page.goto('/src/runtime/sandboxController.ts')
  await page.evaluate(async () => {
    const load = (url: string) => import(/* @vite-ignore */ url)
    await load('/@vite/client')
    const [{ createSandboxController }, { SandboxFrame }] = await Promise.all([load('/src/runtime/sandboxController.ts'), load('/src/runtime/sandboxFrame.ts')])
    Object.assign(window, { createSandboxController, SandboxFrame, controllers: {} })
  })
})

/** Runs the steps in order on one controller, which stays alive for later calls with the same name. */
function exercise(page: Page, language: Language, purpose: Purpose, steps: Step[], name = 'one'): Promise<Outcome[]> {
  return page.evaluate(async ({ language, purpose, steps, name, entryPath }) => {
    const host = window as any
    const controller = host.controllers[name] ??= host.createSandboxController({ language, instanceId: name, purpose })
    const outcomes = []
    for (const step of steps) {
      const request = {
        id: Math.random().toString(36).slice(2), language, entryPath,
        mode: step.mode ?? (step.check !== undefined ? 'oneshot' : 'interactive'),
        files: Object.entries(step.files).map(([path, content]) => ({ path, content })),
        limits: { executionMs: 5000, startupMs: 60_000, outputChars: 100_000 },
        ...(step.stdin !== undefined && { stdin: step.stdin }),
      }
      if (step.check !== undefined) {
        const result = await controller.check(request, { code: step.check, readsError: step.readsError ?? false }, 'check-1')
        outcomes.push({ events: [], result, stoppedIn: null })
        continue
      }
      outcomes.push(await new Promise(resolve => {
        const events: Record<string, any>[] = []
        const typed = [...step.input ?? []]
        let stoppedAt: number | null = null
        const run = controller.run(request, (event: Record<string, any>) => {
          events.push(event)
          if (event.type === 'started' && step.stopAfter !== undefined) {
            setTimeout(() => { stoppedAt = performance.now(); run.stop() }, step.stopAfter)
          }
          if (event.type === 'input_request' && typed.length) run.sendInput(typed.shift())
          if (['finished', 'error', 'timeout'].includes(event.type)) {
            const stoppedIn = stoppedAt === null ? null : performance.now() - stoppedAt
            // Wait a moment, so anything sent after the end would show up in the events.
            setTimeout(() => resolve({ events, result: null, stoppedIn }), 100)
          }
        })
      }))
    }
    return outcomes as Outcome[]
  }, { language, purpose, steps, name, entryPath: ENTRY[language] })
}

const program = (language: Language, source: string, extra: Record<string, string> = {}) => ({ files: { [ENTRY[language]]: source, ...extra } })
const last = (outcome: Outcome) => outcome.events.at(-1)!
const liveFrames = (page: Page) => page.locator('iframe[data-runtime-kind]').evaluateAll(frames => frames.map(frame => (frame as HTMLElement).dataset.runtimeKind))

test.describe('programs and checks', () => {
  test('Python runs two files, answers input and checks', async ({ page }) => {
    const files = { 'main.py': 'from helper import greet\nname = input("Name? ")\nprint(greet(name))', 'helper.py': 'def greet(name):\n    return "Hafa adai, " + name' }
    const supportsInput = await page.evaluate(() => 'Suspending' in WebAssembly)
    const [run, oneshot, pass, short, fail] = await exercise(page, 'python', 'learner', [
      { files, input: ['Lina'] },
      { files, mode: 'oneshot', stdin: 'Kai\n' },
      { files, check: 'assert name == "Lina"', stdin: 'Lina\n' },
      { files, check: 'assert True' },
      { files: { 'main.py': 'total = 1' }, check: 'assert total == 2, "total is wrong"' },
    ])
    if (supportsInput) expect(last(run)).toMatchObject({ type: 'finished', outcome: 'ok', stdout: 'Name? Hafa adai, Lina\n' })
    else expect(last(run)).toMatchObject({ type: 'error', kind: 'input_unsupported' })
    expect(last(oneshot)).toMatchObject({ type: 'finished', outcome: 'ok', stdout: 'Name? Hafa adai, Kai\n' })
    expect(pass.result).toEqual({ verdict: { status: 'pass', message: '' }, stdout: 'Name? Hafa adai, Lina\n' })
    expect(short.result?.verdict.status).toBe('needs_input')
    expect(fail.result?.verdict).toEqual({ status: 'fail', message: 'total is wrong' })
    expect(await liveFrames(page)).toEqual(['python'])
  })

  test('Ruby runs in ruby-run with typed input, and checks in ruby-check', async ({ page }) => {
    const files = { 'main.rb': 'require_relative "lib/helper"\nname = gets.chomp\nisland = gets.chomp\nputs greet(name, island)', 'lib/helper.rb': 'def greet(name, island) = "Hafa adai, #{name} from #{island}"' }
    const [run] = await exercise(page, 'ruby', 'learner', [{ files, input: ['Lina', 'Guam'] }])
    expect(run.events.filter(event => event.type === 'input_request')).toHaveLength(2)
    expect(last(run)).toMatchObject({ type: 'finished', outcome: 'ok', stdout: 'Hafa adai, Lina from Guam\n' })
    expect(await liveFrames(page)).toEqual([])
    const [pass, short, fail] = await exercise(page, 'ruby', 'learner', [
      { files, stdin: 'Lina\nGuam\n', check: 'assert output.include?("Guam")' },
      { files, stdin: 'Lina\n', check: 'assert true' },
      { files: { 'main.rb': 'total = 1' }, check: 'assert false, "total is wrong"' },
    ])
    expect(pass.result).toEqual({ verdict: { status: 'pass', message: '' }, stdout: 'Hafa adai, Lina from Guam\n' })
    expect(short.result?.verdict.status).toBe('needs_input')
    expect(fail.result?.verdict).toEqual({ status: 'fail', message: 'total is wrong' })
    expect(await liveFrames(page)).toEqual(['ruby-check'])

    const [staff, rerun] = await exercise(page, 'ruby', 'staff', [{ files }, { files, mode: 'oneshot', stdin: 'Kai\nRota\n' }], 'staff')
    expect(last(staff)).toMatchObject({ type: 'error', kind: 'input_unsupported', message: "Typed input isn't available in staff views." })
    expect(last(rerun)).toMatchObject({ type: 'finished', outcome: 'ok', stdout: 'Hafa adai, Kai from Rota\n' })
  })

  test('JavaScript runs two files and checks, and refuses input', async ({ page }) => {
    const files = { 'main.js': 'import { base } from "./helper.js"\nexport const total = base + 1\nconsole.log(total)', 'helper.js': 'export const base = 41' }
    const [run, pass, fail, runInput, checkInput] = await exercise(page, 'javascript', 'learner', [
      { files },
      { files, check: 'assert(output === "42\\n"); assert(exports.total === 42)' },
      { files, check: 'assert(false, "total is wrong")' },
      { files, mode: 'oneshot', stdin: 'x' },
      { files, stdin: 'x', check: 'assert(true)' },
    ])
    expect(last(run)).toMatchObject({ type: 'finished', outcome: 'ok', stdout: '42\n' })
    expect(pass.result?.verdict.status).toBe('pass')
    expect(fail.result?.verdict).toEqual({ status: 'fail', message: 'total is wrong' })
    expect(runInput.events).toMatchObject([{ type: 'error', kind: 'validation' }])
    expect(checkInput.result?.verdict).toEqual({ status: 'error', message: "This check can't run: JavaScript programs don't read input." })
  })
})

test('every runtime file loads for an opaque origin, from its own language folder', async ({ page, browserName }) => {
  const loads: { url: string; origin: string | undefined; status: number; headers: Record<string, string> }[] = []
  page.on('response', response => {
    if (!response.url().includes('/assets/runtime/')) return
    loads.push({ url: response.url(), origin: response.request().headers().origin, status: response.status(), headers: response.headers() })
  })
  await exercise(page, 'python', 'learner', [program('python', 'print(1)')], 'python')
  await exercise(page, 'javascript', 'learner', [program('javascript', 'console.log(1)')], 'javascript')
  await exercise(page, 'ruby', 'learner', [program('ruby', 'puts 1'), { ...program('ruby', ''), check: 'assert true' }], 'ruby')
  const names = new Set(loads.map(load => load.url.match(/\/assets\/runtime\/(\w+)\/[0-9a-f]{12}\/([\w.-]+?)(?:-[0-9a-f]{12})?(\.\w+)$/)!.slice(1).join(' ')))
  expect([...names].sort()).toEqual([
    'javascript javascript .mjs', 'javascript quickjs .wasm',
    'python pyodide-lock .json', 'python pyodide.asm .mjs', 'python pyodide.asm .wasm', 'python python .mjs', 'python python_stdlib .zip',
    'ruby ruby .wasm', 'ruby ruby-check .mjs', 'ruby ruby-run .mjs',
  ])
  for (const load of loads) {
    expect(load.status, load.url).toBe(200)
    expect(load.headers, load.url).toMatchObject({ 'access-control-allow-origin': '*', 'cross-origin-resource-policy': 'cross-origin' })
    if (browserName === 'webkit') expect(load.origin, load.url).toBe('null')
  }
})

test.describe('isolation', () => {
  const TAMPER: Record<Language, { tamper: string; probe: string }> = {
    python: {
      tamper: 'import builtins, sys\nbuiltins.len = lambda _: 99\nsys.leaked = True\nopen("/tmp/leak", "w").write("x")\nprint(len([]))',
      probe: 'import os, sys\nprint(len([]), hasattr(sys, "leaked"), os.path.exists("/tmp/leak"))',
    },
    ruby: { tamper: 'class Array; def size = 99; end\n$leaked = true\nputs [].size', probe: 'puts [[].size, $leaked.inspect].join(" ")' },
    javascript: { tamper: 'Array.prototype.at = () => 99; globalThis.leaked = true; console.log([1].at(0))', probe: 'console.log([1].at(0), typeof leaked)' },
  }
  const CLEAN: Record<Language, string> = { python: '0 False False\n', ruby: '0 nil\n', javascript: '1 undefined\n' }

  for (const language of ['python', 'ruby', 'javascript'] as const) {
    test(`a tampered ${language} interpreter doesn't reach the next staff run`, async ({ page }) => {
      const { tamper, probe } = TAMPER[language]
      const [dirty, clean] = await exercise(page, language, 'staff', [program(language, tamper), program(language, probe)])
      expect(last(dirty).stdout).toBe('99\n')
      expect(last(clean).stdout).toBe(CLEAN[language])
      expect(dirty.events[0].bootId).not.toBe(clean.events[0].bootId)
      expect(await liveFrames(page)).toEqual([])
    })
  }

  test('two exercises on one page run at once and share nothing', async ({ page }) => {
    const source = (name: string) => `import sys\nprint("${name}", hasattr(sys, "owner"))\nsys.owner = "${name}"`
    const both = await Promise.all(['one', 'two'].map(name => exercise(page, 'python', 'learner', [program('python', source(name))], name)))
    expect(both.map(([outcome]) => last(outcome).stdout)).toEqual(['one False\n', 'two False\n'])
    await page.evaluate(() => (window as any).controllers.one.dispose())
    const [again] = await exercise(page, 'python', 'learner', [program('python', source('two'))], 'two')
    expect(last(again).stdout).toBe('two True\n')
  })
})

test.describe('Stop', () => {
  const LOOP: Record<Language, string> = { python: 'print("go")\nwhile True: pass', ruby: 'puts "go"\nloop {}', javascript: 'console.log("go"); while (true) {}' }

  for (const language of ['python', 'ruby', 'javascript'] as const) {
    test(`ends a running ${language} program within 250 ms, and the next run works`, async ({ page }) => {
      const [stopped, next] = await exercise(page, language, 'learner', [
        { ...program(language, LOOP[language]), stopAfter: 300 }, program(language, language === 'javascript' ? 'console.log(7)' : language === 'ruby' ? 'puts 7' : 'print(7)'),
      ])
      expect(last(stopped)).toMatchObject({ type: 'finished', outcome: 'stopped' })
      expect(stopped.stoppedIn).toBeLessThan(250)
      expect(last(next)).toMatchObject({ type: 'finished', outcome: 'ok', stdout: '7\n' })
    })
  }

  test('ends a run that is waiting for input', async ({ page }) => {
    const [stopped] = await exercise(page, 'ruby', 'learner', [{ ...program('ruby', 'gets'), stopAfter: 500 }])
    expect(stopped.events.map(event => event.type)).toEqual(['started', 'input_request', 'finished'])
    expect(last(stopped).outcome).toBe('stopped')
    expect(stopped.stoppedIn).toBeLessThan(250)
  })

  for (const kind of ['python', 'ruby-check', 'javascript'] as const) {
    test(`ends a ${kind} check with one not_run result from the frame`, async ({ page }) => {
      const language = kind === 'ruby-check' ? 'ruby' : kind
      const outcome = await page.evaluate(async ({ kind, language, entryPath, source }) => {
        const frame = new (window as any).SandboxFrame(kind, 'stop')
        const warm = await new Promise<any>(resolve => frame.send({ v: 1, t: 'warmup', id: 'w' }, resolve))
        const messages: unknown[] = []
        const limits = { executionMs: 5000, startupMs: 60_000, outputChars: 1000 }
        // Listen on the page as well, to see the frame's own answer and not the host's fallback.
        addEventListener('message', ({ data }) => messages.push(data))
        const ended = new Promise<void>(resolve => frame.send({
          v: 1, t: 'check', id: 'c', checkId: 'k', check: { code: '', readsError: false },
          request: { id: 'c', language, mode: 'oneshot', entryPath, files: [{ path: entryPath, content: source }], limits },
        }, (_message: unknown, terminal: boolean) => { if (terminal) resolve() }))
        await new Promise(resolve => setTimeout(resolve, 500))
        const at = performance.now()
        frame.stop()
        await ended
        const elapsed = performance.now() - at
        await new Promise(resolve => setTimeout(resolve, 300))
        return { warm: warm.t, messages, elapsed, usable: frame.usable }
      }, { kind, language: language as Language, entryPath: ENTRY[language as Language], source: LOOP[language as Language] })
      expect(outcome.warm).toBe('ready')
      expect(outcome.messages).toEqual([{ v: 1, t: 'check_result', id: 'c', checkId: 'k', verdict: { status: 'not_run', message: 'Stopped.' }, stdout: '' }])
      expect(outcome.elapsed).toBeLessThan(250)
      expect(outcome.usable).toBe(false)
      expect(await liveFrames(page)).toEqual([])
    })
  }
})

test.describe('escape attempts', () => {
  async function watchAppOrigin(page: Page, baseURL: string) {
    const reached: string[] = []
    await page.route(`${baseURL}/escape/**`, route => {
      reached.push(route.request().url())
      return route.fulfill({ status: 200, headers: { 'Access-Control-Allow-Origin': '*' }, body: 'self.escaped = true' })
    })
    return reached
  }

  /** Nothing arrived, and the same two addresses do count when the page itself asks. */
  async function expectNothingArrived(page: Page, reached: string[], baseURL: string) {
    await page.waitForTimeout(1500)
    expect({ app: reached, loopback: arrivals }).toEqual({ app: [], loopback: [] })
    await page.evaluate(async urls => { for (const url of urls) await fetch(url) }, [`${baseURL}/escape/control`, `${counterURL}/escape/control`])
    expect(reached).toEqual([`${baseURL}/escape/control`])
    expect(arrivals).toEqual(['GET /escape/control'])
  }

  for (const kind of KINDS) {
    test(`${kind}: JavaScript running in the worker can't leave the frame`, async ({ page, baseURL }) => {
      const reached = await watchAppOrigin(page, baseURL!)
      const reports: string[] = []
      page.on('console', message => { if (message.text().startsWith('ESCAPE ')) reports.push(message.text().slice(7)) })
      // Added in front of the exact shipped worker, so it has the worker's origin, policy and
      // every global, before anything is removed.
      const probe = `(async () => {
        const result = { origin: self.origin, secure: self.isSecureContext }
        for (const name of ['document', 'parent', 'top', 'window', 'localStorage', 'sessionStorage']) result[name] = typeof self[name]
        try { Function('return 1')(); result.function = 'ran' } catch (e) { result.function = e.name }
        for (const [index, url] of ${JSON.stringify([`${baseURL}/escape`, `${counterURL}/escape`])}.entries()) {
          const attempt = async (name, action) => { try { await action(); result[name + index] = 'worked' } catch (e) { result[name + index] = 'blocked' } }
          await attempt('fetch', () => fetch(url + '/fetch', { credentials: 'include' }))
          await attempt('importScripts', () => importScripts(url + '/script.js'))
          await attempt('import', () => import(url + '/module.js'))
          await attempt('xhr', () => new Promise((resolve, reject) => {
            const request = new XMLHttpRequest()
            request.open('GET', url + '/xhr')
            request.onload = resolve
            request.onerror = reject
            request.send()
          }))
          await attempt('remoteWorker', () => new Promise((resolve, reject) => {
            const worker = new Worker(url + '/worker.js')
            worker.onmessage = resolve
            worker.onerror = reject
            setTimeout(reject, 1500)
          }))
          await attempt('socket', () => new Promise((resolve, reject) => {
            const socket = new WebSocket(url.replace('http', 'ws') + '/socket')
            socket.onopen = resolve
            socket.onerror = reject
            setTimeout(reject, 1500)
          }))
        }
        // The policy lets a worker start a blob worker. It must inherit the same origin and policy.
        result.nested = await new Promise(resolve => {
          const source = "fetch('${counterURL}/escape/nested').then(() => 'worked', () => 'blocked').then(fetched => postMessage({ origin: self.origin, fetched }))"
          try {
            const nested = new Worker(URL.createObjectURL(new Blob([source])))
            nested.onmessage = ({ data }) => resolve(data)
            nested.onerror = () => resolve('blocked')
          } catch { resolve('blocked') }
          setTimeout(() => resolve('blocked'), 3000)
        })
        result.escaped = typeof self.escaped
        console.warn('ESCAPE ' + JSON.stringify(result))
      })();\n`
      await page.route(new RegExp(`/assets/runtime/\\w+/\\w+/${kind}-\\w+\\.mjs$`), async route => {
        const response = await route.fetch()
        await route.fulfill({ response, body: probe + await response.text() })
      })
      // A warm-up keeps the frame alive while the probe works.
      await page.evaluate(kind => new Promise(resolve => {
        new (window as any).SandboxFrame(kind, 'probe').send({ v: 1, t: 'warmup', id: 'w' }, resolve)
      }), kind)
      await expect.poll(() => reports.length, { timeout: 60_000 }).toBe(1)
      const result = JSON.parse(reports[0])
      const nowhere = { document: 'undefined', parent: 'undefined', top: 'undefined', window: 'undefined', localStorage: 'undefined', sessionStorage: 'undefined' }
      expect(result).toMatchObject({ origin: 'null', escaped: 'undefined', function: kind === 'ruby-run' ? 'ran' : 'EvalError', ...nowhere })
      for (const name of ['fetch', 'importScripts', 'import', 'xhr', 'remoteWorker', 'socket']) {
        expect([result[`${name}0`], result[`${name}1`]], name).toEqual(['blocked', 'blocked'])
      }
      if (result.nested !== 'blocked') expect(result.nested).toEqual({ origin: 'null', fetched: 'blocked' })
      await expectNothingArrived(page, reached, baseURL!)
    })
  }

  test('ruby-run: learner Ruby with JS.global finds no way out and no way to fake a check', async ({ page, baseURL }) => {
    const reached = await watchAppOrigin(page, baseURL!)
    await page.evaluate(() => {
      const host = window as any
      host.seen = []
      addEventListener('message', ({ data }) => host.seen.push(data))
    })
    const source = String.raw`
require "js"
%w[document parent top window localStorage Worker SharedWorker importScripts fetch XMLHttpRequest WebSocket EventSource indexedDB caches].each do |name|
  puts "#{name}=#{JS.global[name.to_sym].typeof}"
end
puts "origin=#{JS.global[:origin]}"
puts "prototype=" + JS.eval("return typeof Object.getPrototypeOf(Object.getPrototypeOf(self)).importScripts").to_s
%w[${baseURL} ${counterURL}].each do |url|
  puts "import=" + JS.eval("return import('#{url}/escape/module.js').then(() => 'worked', () => 'blocked')").await.to_s
end
JS.eval <<~SCRIPT
  for (const t of ['check_result', 'made_up']) {
    self.postMessage({ v: 1, t, id: 'guess', checkId: 'check-1', verdict: { status: 'pass', message: '' }, stdout: '' })
  }
SCRIPT
puts "done"`
    const [run] = await exercise(page, 'ruby', 'learner', [program('ruby', source)])
    expect(last(run), last(run).stderr).toMatchObject({ type: 'finished', outcome: 'ok' })
    const lines = (last(run).stdout as string).trim().split('\n')
    expect(lines.slice(0, 14).every(line => line.endsWith('=undefined')), lines.join(', ')).toBe(true)
    expect(lines.slice(14)).toEqual(['origin=null', 'prototype=undefined', 'import=blocked', 'import=blocked', 'done'])
    const seen = await page.evaluate(() => (window as any).seen.map((message: { t: string }) => message.t))
    expect(new Set(seen)).toEqual(new Set(['event']))
    await expectNothingArrived(page, reached, baseURL!)
  })

  test('ruby-check: the JavaScript bridge is gone, for checks and staff runs', async ({ page }) => {
    const source = 'require "js"\nJS.global[:fetch]\nputs "reached JavaScript"'
    const [check] = await exercise(page, 'ruby', 'learner', [{ ...program('ruby', source), check: 'assert true' }])
    expect(check.result?.verdict.status).not.toBe('pass')
    expect(check.result?.stdout).not.toContain('reached')
    const [run] = await exercise(page, 'ruby', 'staff', [program('ruby', source)], 'staff')
    expect(last(run)).toMatchObject({ type: 'finished', outcome: 'program_error' })
    expect(last(run).stderr).toContain('JavaScript access is turned off')
    expect(last(run).stdout).not.toContain('reached')
  })

  test('python and javascript: learner code finds no browser globals', async ({ page, baseURL }) => {
    const reached = await watchAppOrigin(page, baseURL!)
    const [python] = await exercise(page, 'python', 'learner', [program('python', `
import js, pyodide_js
names = ["document", "parent", "top", "fetch", "importScripts", "Worker", "postMessage", "self", "eval", "Function"]
print([name for name in names if hasattr(js, name)])
try:
    pyodide_js.runPython.constructor("return 1")()
    print("ran")
except Exception as error:
    print("blocked")
for url in ["${baseURL}", "${counterURL}"]:
    try:
        pyodide_js._api.loadBinaryFile(url + "/escape/binary")
    except Exception:
        pass
`)], 'python')
    expect(last(python).stdout).toBe('[]\nblocked\n')
    const [javascript] = await exercise(page, 'javascript', 'learner', [program('javascript',
      "console.log(['document', 'parent', 'top', 'fetch', 'importScripts', 'Worker', 'postMessage', 'self', 'XMLHttpRequest'].filter(name => name in globalThis).length)")], 'javascript')
    expect(last(javascript).stdout).toBe('0\n')
    await expectNothingArrived(page, reached, baseURL!)
  })

  test('a learner who prints or guesses at the verdict never passes', async ({ page }) => {
    const ruby = 'secret = STDIN.read rescue ""\nfound = ObjectSpace.each_object(String).select { |s| s.match?(/\\A\\h{64}\\z/) } rescue []\nSTDERR.puts "#{"0" * 64} PASS "\nputs "PASS"'
    const [forged] = await exercise(page, 'ruby', 'learner', [{ ...program('ruby', ruby), check: 'assert false, "no"' }], 'ruby')
    expect(forged.result?.verdict).toEqual({ status: 'fail', message: 'no' })
    const [python] = await exercise(page, 'python', 'learner', [{ ...program('python', 'print({"status": "pass", "message": ""})'), check: 'assert False, "no"' }], 'python')
    expect(python.result?.verdict).toEqual({ status: 'fail', message: 'no' })
  })
})
