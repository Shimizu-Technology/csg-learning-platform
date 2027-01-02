import { ConsoleStdout, Directory, Fd, File, type Inode, OpenFile, PreopenDirectory, WASI, wasi as wasiDefs } from '@bjorn3/browser_wasi_shim'
import { RubyVM } from '@ruby/wasm-wasi'
import { RUBY_REQUIRE_RELATIVE_RESOLVER, stageProjectFiles } from '../fileStaging.ts'
import { createRunOutput } from '../limits.ts'
import type { RunEvent, RunOutcome, RunRequest, RuntimeFile } from '../protocol.ts'
import { createStdinBridge, splitAuthoredInputLines, type StdinBridge } from '../stdin.ts'

const JS_BRIDGE_DISABLED = 'JavaScript access is turned off in the code runner.'
const ARGS = ['ruby.wasm', '--disable-gems', '-EUTF-8', '-W0', '-e_=0']
const modules = new Map<string, Promise<WebAssembly.Module>>()

export function loadRubyModule(wasmUrl: string): Promise<WebAssembly.Module> {
  let module = modules.get(wasmUrl)
  if (!module) {
    module = fetch(wasmUrl, { credentials: 'omit' }).then(async response => {
      if (!response.ok) throw new Error(`Could not load Ruby (HTTP ${response.status}).`)
      return WebAssembly.compile(await response.arrayBuffer())
    })
    modules.set(wasmUrl, module)
    module.catch(() => modules.delete(wasmUrl))
  }
  return module
}

/** A stdin that hands out its bytes once and can't be rewound or re-read. */
class OneShotStdin extends Fd {
  private data: Uint8Array
  constructor(text: string) {
    super()
    this.data = new TextEncoder().encode(text)
  }
  fd_fdstat_get() {
    return { ret: 0, fdstat: new wasiDefs.Fdstat(wasiDefs.FILETYPE_CHARACTER_DEVICE, 0) }
  }
  fd_read(size: number) {
    const slice = this.data.slice(0, size)
    this.data = this.data.subarray(slice.length)
    return { ret: 0, data: slice }
  }
}

/** The project under /csg/project, and everything else directly under /csg. */
function layout(files: RuntimeFile[], extraFiles: Record<string, string>) {
  const encode = (text: string) => new File(new TextEncoder().encode(text), { readonly: true })
  const project = new Map<string, Inode>()
  for (const { path, content } of files) {
    const segments = path.split('/')
    let directory = project
    for (const segment of segments.slice(0, -1)) {
      const existing = directory.get(segment)
      const next = existing instanceof Directory ? existing : new Directory(new Map())
      directory.set(segment, next)
      directory = next.contents
    }
    directory.set(segments.at(-1)!, encode(content))
  }
  const root = new Map<string, Inode>(Object.entries(extraFiles).map(([name, text]) => [name, encode(text)]))
  root.set('project', new Directory(project))
  return root
}

/** A fresh Ruby VM. Without `bridge`, every call Ruby could make into JavaScript throws. */
async function startRuby(module: WebAssembly.Module, options: {
  root: Map<string, Inode>
  stdin: string
  stdout: Fd
  stderr: Fd
  bridge: boolean
}) {
  const wasi = new WASI(ARGS, [], [new OneShotStdin(options.stdin), options.stdout, options.stderr, new PreopenDirectory('/csg', options.root)], { debug: false })
  const { vm } = await RubyVM.instantiateModule({
    module,
    wasip1: wasi,
    args: ARGS,
    addToImports(imports: WebAssembly.Imports) {
      if (options.bridge) return
      const host = imports['rb-js-abi-host'] as Record<string, unknown>
      for (const name of Object.keys(host)) {
        // Raised by Ruby itself for an unsafe VM operation. It reaches nothing outside the VM.
        if (name === 'rb_wasm_throw_prohibit_rewind_exception') continue
        host[name] = () => { throw new Error(JS_BRIDGE_DISABLED) }
      }
    },
  } as Parameters<typeof RubyVM.instantiateModule>[0])
  return vm
}

function decoded(write: (text: string) => void) {
  const decoder = new TextDecoder()
  return new ConsoleStdout(bytes => write(decoder.decode(bytes, { stream: true })))
}

const errorText = (error: unknown) => {
  const message = error instanceof Error ? error.message : String(error)
  return message.includes(JS_BRIDGE_DISABLED) ? JS_BRIDGE_DISABLED : message
}

/** Runs a check harness in a VM with no JavaScript bridge. fd 2 is returned raw, to this worker only. */
export async function runRubyHarness(module: WebAssembly.Module, request: RunRequest, harness: {
  source: string
  nonce: string
  extraFiles: Record<string, string>
}): Promise<{ stdout: string; fd2Raw: string; outcome: RunOutcome | 'timeout' }> {
  const { files } = stageProjectFiles(request.files, request.entryPath)
  const stdout = new File([])
  const root = layout(files, harness.extraFiles)
  root.set('stdout.txt', stdout)
  let fd2Raw = ''
  let outcome: RunOutcome = 'ok'
  try {
    const vm = await startRuby(module, { root, stdin: harness.nonce, stdout: new OpenFile(stdout), stderr: decoded(text => { fd2Raw += text }), bridge: false })
    vm.eval(harness.source)
  } catch {
    outcome = 'program_error'
  }
  return { stdout: new TextDecoder().decode(stdout.data).slice(0, request.limits.outputChars), fd2Raw, outcome }
}

/** Defines `require_relative` over the project and runs the entry. `$hafa_gets` supplies typed input. */
const PROGRAM = String.raw`
STDOUT.sync = true
STDERR.sync = true
${RUBY_REQUIRE_RELATIVE_RESOLVER}
$hafa_loaded = {}
module Kernel
  def gets(*) = $hafa_gets.call
  def require_relative(path)
    from = caller_locations(1, 1)&.first&.path.to_s
    # Ruby's own libraries use this too, and load from their own folders.
    return require(File.expand_path(path, File.dirname(from))) if from.start_with?("/")
    candidate = $hafa_code_resolve_path.call(from, path)
    full = "/csg/project/#{candidate}"
    raise LoadError, "cannot load such file -- #{path}" unless File.file?(full)
    return false if $hafa_loaded[candidate]
    $hafa_loaded[candidate] = true
    TOPLEVEL_BINDING.eval(File.read(full, encoding: "UTF-8"), candidate, 1)
    true
  end
end
class << STDIN
  def gets(*) = $hafa_gets.call
end
class HafaNeedsInput < Exception; end
$hafa_run = ->(entry) {
  begin
    TOPLEVEL_BINDING.eval(File.read("/csg/project/#{entry}", encoding: "UTF-8"), entry, 1)
    "ok"
  rescue HafaNeedsInput
    "needs_input"
  rescue SystemExit => error
    error.success? ? "ok" : "program_error"
  rescue Exception => error
    STDERR.puts error.full_message(highlight: false, order: :top)
    "program_error"
  end
}
`

const AUTHORED_INPUT = String.raw`
require "json"
$hafa_lines = JSON.parse(File.read("/csg/authored_stdin.json", encoding: "UTF-8"))
$hafa_gets = -> { $hafa_lines.empty? ? raise(HafaNeedsInput) : "#{$hafa_lines.shift}\n" }
`

const TYPED_INPUT = String.raw`
require "js"
$hafa_gets = -> { STDOUT.flush; JS.global.__hafa_gets.await.to_s }
`

async function runProgram(module: WebAssembly.Module, request: RunRequest, post: (event: RunEvent) => void, input: {
  bridge: boolean
  setup: string
  extraFiles: Record<string, string>
  onOutput?: (output: ReturnType<typeof createRunOutput>) => void
}) {
  const { id, entryPath, limits } = request
  const { files } = stageProjectFiles(request.files, entryPath)
  const output = createRunOutput(id, post, limits)
  input.onOutput?.(output)
  let outcome: RunOutcome = 'program_error'
  let startedAt = performance.now()
  try {
    const vm = await startRuby(module, {
      root: layout(files, { ...input.extraFiles, 'entry.txt': entryPath }),
      stdin: '',
      stdout: decoded(text => output.write('stdout', text)),
      stderr: decoded(text => output.write('stderr', text)),
      bridge: input.bridge,
    })
    vm.eval(PROGRAM + input.setup)
    post({ type: 'started', id, bootId: 'ruby' })
    startedAt = performance.now()
    const run = '$hafa_run.call(File.read("/csg/entry.txt", encoding: "UTF-8"))'
    const result = input.bridge ? await vm.evalAsync(run) : vm.eval(run)
    const text = result.toString()
    if (text === 'ok' || text === 'needs_input') outcome = text
  } catch (error) {
    // The VM itself stopped: the output limit, a blocked bridge call, or a crash.
    if (!output.limited) {
      try { output.write('stderr', errorText(error) + '\n') } catch { /* at the output limit */ }
    }
  }
  output.flush()
  if (output.limited) outcome = 'output_limit'
  const location = outcome === 'program_error' ? output.stderr.match(/^([^\s:][^:\n]*\.rb):(\d+):/m) : null
  post({
    type: 'finished', id, outcome, exitCode: outcome === 'ok' ? 0 : 1, stdout: output.stdout, stderr: output.stderr,
    ...(location && { location: { path: location[1], line: Number(location[2]) } }),
    durationMs: Math.round(performance.now() - startedAt),
  })
}

/** Staff runs: no JavaScript bridge, and input only from the request. */
export async function runRubyOneShot(module: WebAssembly.Module, request: RunRequest, { post }: { post(event: RunEvent): void }): Promise<void> {
  await runProgram(module, request, post, {
    bridge: false,
    setup: AUTHORED_INPUT,
    extraFiles: { 'authored_stdin.json': JSON.stringify(splitAuthoredInputLines(request.stdin)) },
  })
}

/** A learner's own Run. `require "js"` needs 'unsafe-eval', so this only works in the ruby-run frame. */
export async function runRubyInteractive(module: WebAssembly.Module, request: RunRequest, { post, onInputBridge }: {
  post(event: RunEvent): void
  onInputBridge?(bridge: StdinBridge): void
}): Promise<void> {
  let flush = () => {}
  const bridge = createStdinBridge(prompt => {
    flush()
    post({ type: 'input_request', id: request.id, prompt })
  })
  onInputBridge?.(bridge)
  const scope = globalThis as { __hafa_gets?: () => Promise<string> }
  scope.__hafa_gets = () => bridge.read().then(value => (value.endsWith('\n') ? value : `${value}\n`))
  try {
    await runProgram(module, request, post, { bridge: true, setup: TYPED_INPUT, extraFiles: {}, onOutput: output => { flush = output.flush } })
  } finally {
    delete scope.__hafa_gets
  }
}
