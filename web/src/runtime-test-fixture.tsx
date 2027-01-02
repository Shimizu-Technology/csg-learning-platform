import { useRef, useState } from 'react'
import { createRoot } from 'react-dom/client'
import type { RuntimeFile, RuntimeLanguage } from '@shimizu/hafa-runtime'
import type { CodeRunnerCheck } from './lib/codeRunner'
import { getRuntimeAssetsManifest } from './runtime/opaqueSandboxFrame'
import {
  disposeAllSharedFrames,
  runChecksInSandbox,
  runInteractiveInSandbox,
  type CheckSequenceResult,
  type InteractiveRunResult,
} from './runtime/sandboxController'

interface FixturePreset {
  language: RuntimeLanguage
  entryPath: string
  files: RuntimeFile[]
  checks: CodeRunnerCheck[]
  authoredInput?: string
}

const PRESETS: Record<RuntimeLanguage, FixturePreset> = {
  python: {
    language: 'python',
    entryPath: 'main.py',
    files: [
      {
        path: 'main.py',
        language: 'python',
        content: 'import helper\n\ntotal = helper.VALUE\ndef doubled():\n    return total * 2\n\nprint(f"Python result: {total}")\n',
      },
      {
        path: 'helper.py',
        language: 'python',
        content: 'VALUE = 42\n',
      },
    ],
    checks: [
      { id: 'py-scope', name: 'Reads helper and scope', code: 'assert_equal(43, total)\nassert_equal(86, doubled())' },
      { id: 'py-output', name: 'Matches printed output', code: 'assert_output("Python result: 43")' },
      { id: 'py-fail', name: 'Intentional fail check', code: 'assert_equal(999, total, "Expected total to equal 999")' },
    ],
  },
  ruby: {
    language: 'ruby',
    entryPath: 'main.rb',
    files: [
      {
        path: 'main.rb',
        language: 'ruby',
        content: 'require_relative "helper"\n\ndef doubled\n  HELPER_VALUE * 2\nend\n\nputs "Ruby result: #{HELPER_VALUE}"\n',
      },
      {
        path: 'helper.rb',
        language: 'ruby',
        content: 'HELPER_VALUE = 42\n',
      },
    ],
    checks: [
      { id: 'rb-helper', name: 'Reads helper and method', code: 'assert_equal 43, HELPER_VALUE\nassert_equal 86, doubled' },
      { id: 'rb-output', name: 'Matches printed output', code: 'assert_includes output, "Ruby result: 43"' },
      { id: 'rb-fail', name: 'Intentional fail check', code: 'assert_equal 999, HELPER_VALUE, "Expected HELPER_VALUE to equal 999"' },
    ],
  },
  javascript: {
    language: 'javascript',
    entryPath: 'main.js',
    files: [
      {
        path: 'main.js',
        language: 'javascript',
        content: 'import { baseValue } from "./helper.js"\n\nfunction secretLocal() {\n  return "private"\n}\n\nexport const total = baseValue\nexport function doubled() {\n  return baseValue * 2\n}\nexport default function label() {\n  return `JS:${baseValue}:${secretLocal()}`\n}\n\nconsole.log(`JS result: ${total}`)\n',
      },
      {
        path: 'helper.js',
        language: 'javascript',
        content: 'export const baseValue = 42\n',
      },
    ],
    checks: [
      {
        id: 'js-exports',
        name: 'Sees named and default exports; hides unexported locals',
        code: [
          'assertEqual(43, total)',
          'assertEqual(86, doubled())',
          'assertEqual(43, exports.total)',
          'assertEqual("JS:43:private", exports.default())',
          'assertEqual("undefined", typeof secretLocal)',
          'assertEqual("undefined", typeof baseValue)',
        ].join('\n'),
      },
      { id: 'js-output', name: 'Matches printed output', code: 'assertIncludes(output, "JS result: 43")' },
      { id: 'js-fail', name: 'Intentional fail check', code: 'assertEqual(999, total, "Expected total to equal 999")' },
    ],
  },
}

declare global {
  interface Window {
    __RUNTIME_TEST__?: {
      manifest: ReturnType<typeof getRuntimeAssetsManifest>
      runInteractive: typeof runInteractiveInSandbox
      runChecks: typeof runChecksInSandbox
      disposeAll: typeof disposeAllSharedFrames
      getHostFiles: () => RuntimeFile[]
    }
  }
}

function RuntimeTestFixture() {
  const [language, setLanguage] = useState<RuntimeLanguage>('python')
  const [files, setFiles] = useState<RuntimeFile[]>(() => PRESETS.python.files.map((f) => ({ ...f })))
  const [activePath, setActivePath] = useState<string>(PRESETS.python.entryPath)
  const [phase, setPhase] = useState<'idle' | 'loading' | 'executing' | 'input'>('idle')
  const [stdout, setStdout] = useState('')
  const [stderr, setStderr] = useState('')
  const [statusText, setStatusText] = useState('Ready')
  const [stdinValue, setStdinValue] = useState('')
  const [checkResult, setCheckResult] = useState<CheckSequenceResult | null>(null)
  const [lastRun, setLastRun] = useState<InteractiveRunResult | null>(null)
  const [submittedSnapshot, setSubmittedSnapshot] = useState<RuntimeFile[] | null>(null)

  const sendInputRef = useRef<((value: string) => void) | null>(null)
  const abortRef = useRef<AbortController | null>(null)
  const filesRef = useRef<RuntimeFile[]>(files)
  filesRef.current = files

  window.__RUNTIME_TEST__ = {
    manifest: getRuntimeAssetsManifest(),
    runInteractive: runInteractiveInSandbox,
    runChecks: runChecksInSandbox,
    disposeAll: disposeAllSharedFrames,
    getHostFiles: () => filesRef.current.map((f) => ({ ...f })),
  }

  const switchLanguage = (next: RuntimeLanguage) => {
    abortRef.current?.abort()
    const preset = PRESETS[next]
    setLanguage(next)
    setFiles(preset.files.map((f) => ({ ...f })))
    setActivePath(preset.entryPath)
    setStdout('')
    setStderr('')
    setCheckResult(null)
    setLastRun(null)
    setStatusText('Ready')
    setPhase('idle')
  }

  const activeFile = files.find((f) => f.path === activePath) ?? files[0]

  const updateActiveContent = (content: string) => {
    setFiles((prev) => prev.map((f) => (f.path === activeFile.path ? { ...f, content } : f)))
  }

  const handleRun = async () => {
    abortRef.current?.abort()
    const controller = new AbortController()
    abortRef.current = controller
    setStdout('')
    setStderr('')
    setCheckResult(null)
    setStatusText('Running…')
    const result = await runInteractiveInSandbox({
      language,
      files: filesRef.current,
      entryPath: PRESETS[language].entryPath,
      signal: controller.signal,
      onPhaseChange: (nextPhase) => {
        setPhase(nextPhase)
        if (nextPhase === 'input') setStatusText('Waiting for input')
        else if (nextPhase === 'executing') setStatusText('Running…')
        else if (nextPhase === 'loading') setStatusText('Loading runtime…')
      },
      onOutput: (stream, text) => {
        if (stream === 'stdout') setStdout((prev) => prev + text)
        else setStderr((prev) => prev + text)
      },
      onInputRequest: (send) => {
        sendInputRef.current = send
      },
    })
    sendInputRef.current = null
    setLastRun(result)
    setStdout(result.stdout)
    setStderr(result.stderr)
    setStatusText(result.stopped ? 'Stopped' : result.timedOut ? 'Timed out' : result.status === 'success' ? 'Done' : 'Error')
  }

  const handleStop = () => {
    abortRef.current?.abort()
  }

  const handleCheck = async (isolated = false) => {
    setStatusText(isolated ? 'Running isolated staff checks…' : 'Running checks…')
    const res = await runChecksInSandbox({
      language,
      files: filesRef.current,
      entryPath: PRESETS[language].entryPath,
      checks: PRESETS[language].checks,
      isolated,
    })
    setCheckResult(res)
    setStatusText(`${res.passed} of ${res.total} checks passed`)
  }

  const handleSubmitInput = (event: React.FormEvent) => {
    event.preventDefault()
    if (!sendInputRef.current) return
    const val = stdinValue
    setStdinValue('')
    const send = sendInputRef.current
    sendInputRef.current = null
    send(val)
  }

  return (
    <div style={{ maxWidth: 820, margin: '0 auto', display: 'grid', gap: 12 }}>
      <header style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
        <h1 style={{ fontSize: 18, margin: 0 }}>Hafa Class — Shared Runtime Test Fixture</h1>
        <div style={{ display: 'flex', gap: 6 }}>
          {(['python', 'ruby', 'javascript'] as const).map((lang) => (
            <button
              key={lang}
              type="button"
              data-testid={`lang-${lang}`}
              onClick={() => switchLanguage(lang)}
              style={{
                padding: '6px 12px',
                borderRadius: 6,
                border: '1px solid #cbd5e1',
                background: language === lang ? '#0f172a' : '#fff',
                color: language === lang ? '#fff' : '#0f172a',
                cursor: 'pointer',
              }}
            >
              {lang}
            </button>
          ))}
        </div>
      </header>

      <div style={{ display: 'flex', gap: 6, borderBottom: '1px solid #cbd5e1', paddingBottom: 6 }}>
        {files.map((file) => (
          <button
            key={file.path}
            type="button"
            data-testid={`tab-${file.path}`}
            onClick={() => setActivePath(file.path)}
            style={{
              padding: '4px 10px',
              borderRadius: 4,
              border: '1px solid #cbd5e1',
              background: file.path === activeFile.path ? '#e2e8f0' : '#fff',
              fontFamily: 'monospace',
              cursor: 'pointer',
            }}
          >
            {file.path}
          </button>
        ))}
      </div>

      <textarea
        data-testid="code-editor"
        aria-label={`Edit ${activeFile.path}`}
        value={activeFile.content}
        onChange={(e) => updateActiveContent(e.target.value)}
        rows={10}
        style={{
          width: '100%',
          boxSizing: 'border-box',
          fontFamily: 'ui-monospace, SFMono-Regular, Menlo, monospace',
          fontSize: 13,
          padding: 10,
          borderRadius: 6,
          border: '1px solid #cbd5e1',
        }}
      />

      <div style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
        <button type="button" data-testid="btn-run" onClick={handleRun} disabled={phase !== 'idle'}>
          Run
        </button>
        <button type="button" data-testid="btn-stop" onClick={handleStop} disabled={phase === 'idle'}>
          Stop
        </button>
        <button type="button" data-testid="btn-checks" onClick={() => handleCheck(false)} disabled={phase !== 'idle'}>
          Run checks
        </button>
        <button type="button" data-testid="btn-staff" onClick={() => handleCheck(true)} disabled={phase !== 'idle'}>
          Staff re-run (isolated)
        </button>
        <button
          type="button"
          data-testid="btn-submit"
          onClick={() => setSubmittedSnapshot(filesRef.current.map((f) => ({ ...f })))}
        >
          Capture host files
        </button>
        <span data-testid="status-label" style={{ marginLeft: 'auto', fontSize: 13, color: '#475569' }}>
          {statusText}
        </span>
      </div>

      <section style={{ background: '#0f172a', color: '#f8fafc', padding: 12, borderRadius: 8, minHeight: 100 }}>
        <div style={{ fontSize: 12, color: '#94a3b8', marginBottom: 6 }}>Output</div>
        <pre data-testid="output-stdout" style={{ margin: 0, whiteSpace: 'pre-wrap', fontFamily: 'monospace' }}>{stdout}</pre>
        {stderr && (
          <pre data-testid="output-stderr" style={{ margin: '8px 0 0', whiteSpace: 'pre-wrap', color: '#fca5a5', fontFamily: 'monospace' }}>
            {stderr}
          </pre>
        )}
        {phase === 'input' && (
          <form onSubmit={handleSubmitInput} data-testid="stdin-form" style={{ marginTop: 8, display: 'flex', gap: 6 }}>
            <input
              data-testid="stdin-input"
              value={stdinValue}
              onChange={(e) => setStdinValue(e.target.value)}
              placeholder="Type program input…"
              autoFocus
              style={{ flex: 1, padding: '6px 8px', borderRadius: 4, border: '1px solid #475569', background: '#1e293b', color: '#fff' }}
            />
            <button type="submit" data-testid="stdin-send">Send</button>
          </form>
        )}
      </section>

      {checkResult && (
        <section data-testid="check-results" style={{ background: '#fff', border: '1px solid #cbd5e1', borderRadius: 8, padding: 12 }}>
          <div style={{ fontWeight: 600, marginBottom: 8 }}>
            Checks: {checkResult.passed} passed, {checkResult.failed} failed, {checkResult.needsInputCount} needs input
          </div>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {checkResult.results.map((item) => (
              <li key={item.id} data-testid={`check-${item.id}`}>
                <strong>{item.name}</strong>:{' '}
                {item.needsInput ? 'Needs input' : item.passed ? 'PASS' : `FAIL (${item.error})`}
              </li>
            ))}
          </ul>
        </section>
      )}

      {lastRun && (
        <pre data-testid="run-meta" style={{ fontSize: 12, background: '#e2e8f0', padding: 8, borderRadius: 6, margin: 0 }}>
          {JSON.stringify({
            status: lastRun.status,
            durationMs: lastRun.durationMs,
            pausedCount: lastRun.pausedCount,
            totalPausedMs: lastRun.totalPausedMs,
            frameInstanceId: lastRun.frameInstanceId,
            workerBootId: lastRun.workerBootId,
          })}
        </pre>
      )}

      {submittedSnapshot && (
        <pre data-testid="host-snapshot" style={{ fontSize: 12, background: '#ecfdf5', padding: 8, borderRadius: 6, margin: 0 }}>
          {JSON.stringify(submittedSnapshot)}
        </pre>
      )}
    </div>
  )
}

createRoot(document.getElementById('root')!).render(<RuntimeTestFixture />)
