// A learner's own interactive Ruby Run. Its frame allows 'unsafe-eval', which Ruby's JavaScript
// bridge needs to wait for typed input. It has no check entry, so it can't report a verdict.
import { loadRubyModule, runRubyInteractive } from '@shimizu/hafa-runtime/workers/ruby'
import { serveLanguage } from './workerHost'

serveLanguage({
  kind: 'ruby-run',
  load: ({ wasmUrl }) => loadRubyModule(wasmUrl!),
  run: runRubyInteractive,
})
