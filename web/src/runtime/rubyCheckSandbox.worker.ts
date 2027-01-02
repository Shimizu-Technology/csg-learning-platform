// Ruby with no JavaScript bridge: checks, and one-shot runs on staff pages.
import { splitAuthoredInputLines } from '@shimizu/hafa-runtime/stdin'
import { loadRubyModule, runRubyHarness, runRubyOneShot } from '@shimizu/hafa-runtime/workers/ruby'
import { decodeRubyVerdict, RUBY_HARNESS } from './harness/ruby'
import { randomHex, serveLanguage } from './workerHost'

serveLanguage({
  kind: 'ruby-check',
  load: ({ wasmUrl }) => loadRubyModule(wasmUrl!),
  run: runRubyOneShot,
  async check(ruby, request, check) {
    // The verdict's secret. It is made here, for one check, and never leaves this worker.
    const nonce = randomHex(32)
    const { stdout, fd2Raw } = await runRubyHarness(ruby, request, {
      source: RUBY_HARNESS,
      nonce,
      extraFiles: {
        'check.rb': check.code,
        'check.json': JSON.stringify({ entry_path: request.entryPath, reads_error: check.readsError }),
        'files.json': JSON.stringify(Object.fromEntries(request.files.map(({ path, content }) => [path, content]))),
        'authored_stdin.json': JSON.stringify(splitAuthoredInputLines(request.stdin)),
      },
    })
    return { verdict: decodeRubyVerdict(fd2Raw, nonce), stdout }
  },
})
