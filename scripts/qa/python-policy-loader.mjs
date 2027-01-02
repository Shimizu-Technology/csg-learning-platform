// Playwright-only esbuild alias. Keep the real Pyodide loader and its empty
// jsglobals. Python can request only the fixed report, with no URL arguments.
import { loadPyodide as loadRuntime } from '../../web/node_modules/pyodide/pyodide.mjs'

// WebKit can retire the worker as soon as Batch Review receives its result.
// Let the asynchronous diagnostics finish before forwarding that same result.
const send = self.postMessage.bind(self)
let pending
self.postMessage = async message => {
  if (message.type === 'result') await pending
  send(message)
}

export async function loadPyodide(options) {
  const py = await loadRuntime(options)
  py.registerJsModule('qa_policy', {
    report() { pending = self.reportPolicy() },
  })
  return py
}
