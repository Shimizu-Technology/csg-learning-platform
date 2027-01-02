import { loadQuickJs, runJavaScript, runJavaScriptHarness } from '@shimizu/hafa-runtime/workers/javascript'
import { javascriptHarness } from './harness/javascript'
import { serveLanguage } from './workerHost'

serveLanguage({
  kind: 'javascript',
  load: ({ wasmUrl }) => loadQuickJs(wasmUrl!),
  run: runJavaScript,
  async check(quickjs, request, check) {
    if (request.stdin !== undefined) {
      return { verdict: { status: 'error', message: "This check can't run: JavaScript programs don't read input." }, stdout: '' }
    }
    return runJavaScriptHarness(quickjs, request, javascriptHarness(check))
  },
})
