import { splitAuthoredInputLines } from '@shimizu/hafa-runtime/stdin'
import { loadPythonRuntime, runPython, runPythonHarness } from '@shimizu/hafa-runtime/workers/python'
import { decodePythonVerdict, PYTHON_HARNESS } from './harness/python'
import { serveLanguage } from './workerHost'

serveLanguage({
  kind: 'python',
  load: ({ indexURL }) => loadPythonRuntime({ indexURL: indexURL! }),
  run: runPython,
  async check(python, request, check) {
    const { value, stdout, outcome } = await runPythonHarness(python, request, {
      source: PYTHON_HARNESS, check, stdinLines: splitAuthoredInputLines(request.stdin),
    })
    return { verdict: decodePythonVerdict(value, outcome), stdout }
  },
})
