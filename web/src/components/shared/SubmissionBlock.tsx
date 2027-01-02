import { useEffect, useId, useLayoutEffect, useRef, useState } from 'react'
import { useExerciseFullSize } from './useExerciseFullSize'
import { preparePython } from '../../lib/pythonPreload'
import { downloadPythonFile } from '../../lib/downloadPythonFile'
import { pythonFilename } from '../../python/pythonFilename'
import { ViewerTimeText } from './ViewerTimeText'
import { CheckCircle2, ChevronDown, ChevronUp, Code, Download, History, Lock, RefreshCw, RotateCcw, Send } from 'lucide-react'
import { activeRunnerChecks, CODE_RUNNER_TIMEOUT_MS } from '../../lib/codeRunner'
import { formatShortDate, formatViewerDateTime } from '../../lib/format'
import { lessonReviewPromise, lessonWaitingReviewText } from '../../lib/reviewCopy'
import { sanitizeUrl } from '../../lib/sanitizeUrl'
import { Button } from '../ui/Button'
import { CodeBlock } from './CodeBlock'
import { CodeEditor } from './CodeEditor'
import { CodeRunner } from './CodeRunner'
import type { ContentBlockRendererProps } from './contentBlockTypes'
import { FeedbackBody } from './FeedbackBody'
import { LazyMarkdownEditor } from './LazyMarkdownEditor'
import { MarkdownRenderer } from './MarkdownRenderer'
import type { ContentBlockController } from './useContentBlockController'

export function SubmissionBlock({ controller, ...props }: ContentBlockRendererProps & { controller: ContentBlockController }) {
  const { v2, setRevisionOpen, reviewMode, reviewResponseTime, submissions, latestSubmission, hasRedoRequest, canEditSubmission, submissionText, setSubmissionText, repoUrl, setRepoUrl, prUrl, setPrUrl, liveUrl, setLiveUrl, branchName, setBranchName, commitSha, setCommitSha, submissionNotes, setSubmissionNotes, showAdvancedRepoFields, setShowAdvancedRepoFields, isSubmitting, isSubmissionCheckpoint, isWorkBlock, detectedLang, runnerConfig, writtenSubmission, submissionType, usesGithubSyncSubmission, usesTextSubmission, usesRepoArtifactSubmission, requiresLiveUrl, workLocked, latestStatus, editAnswer, lockCopy, handleDraftChange, handleSubmit, submissionArtifacts, submissionStatusMessage } = controller
  const { submissionTextRevision, resetStarterCode } = controller
  const { block, isStaff, repositoryName, githubSetupShown, readOnly, submissionsCloseAt, reviewerName, courseReview, studentPreview, submissionsLocked, aiGradingNoticeActive } = props
  const { pythonRunner } = controller
  const [tabMovesFocus, setTabMovesFocus] = useState(false)
  const { frame, toggleRef, fullSize, toggleFullSize } = useExerciseFullSize(pythonRunner && editAnswer && canEditSubmission && !readOnly && usesTextSubmission)
  const editorFilename = pythonRunner ? pythonFilename(block.filename) : block.filename
  const showSubmissionDownload = pythonRunner && usesTextSubmission && !writtenSubmission && (!canEditSubmission || readOnly || workLocked)
  const starterCode = runnerConfig.enabled ? runnerConfig.starterCode ?? '' : ''
  // Only before the first submission: later attempts start from the student's own work.
  const canResetStarter = Boolean(starterCode) && !latestSubmission && submissionText !== starterCode && !workLocked && !isSubmitting
  const isNewRepoAttempt = v2 && hasRedoRequest
  const unreviewed = reviewMode === 'unreviewed'
  const preSubmitReviewPromise = !isStaff && (!readOnly || studentPreview) && !submissionsLocked && reviewMode === 'included' && courseReview && latestStatus !== 'awaiting_review' && canEditSubmission && isWorkBlock && submissionType !== 'manual_complete'
    ? lessonReviewPromise(courseReview, { reviewerName: v2 ? reviewerName : undefined })
    : null
  const waitingReview = latestStatus === 'awaiting_review'
    ? lessonWaitingReviewText({
        course: courseReview,
        courseReviewIncluded: block.course_review_included,
        v2,
        reviewerName,
        legacyResponseTime: reviewResponseTime,
        canUpdate: !workLocked && (usesTextSubmission || usesRepoArtifactSubmission),
      })
    : null
  const aiGradingDisclosure = aiGradingNoticeActive && !readOnly && isWorkBlock && submissionType !== 'manual_complete' ? (
    <p data-testid="ai-grading-disclosure" className="text-xs leading-5 text-ink-muted">
      {unreviewed ? 'If your instructor looks at this work, they may use AI assistance.' : 'Your instructor may use AI assistance when reviewing submissions.'}{' '}
      <a
        href="/privacy#ai-feature-disclosures"
        target="_blank"
        rel="noopener noreferrer"
        className="app-link"
      >
        Read the privacy disclosure
      </a>
      .
    </p>
  ) : null
  return (
    <>
      {!isStaff && ((isWorkBlock && submissionType !== 'manual_complete') || submissions.some((submission) => submission.grade)) && (
        <div className="mt-4 space-y-3">
          {workLocked && (
            <div className="rounded-xl border border-line bg-surface-sunken/60 px-4 py-3">
              <div className="flex items-start gap-2">
                <Lock className="mt-0.5 h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
                <div>
                  <p className="text-sm font-semibold text-ink">{lockCopy}</p>
                  <p className="mt-1 text-sm leading-6 text-ink-secondary">
                    <ViewerTimeText value={readOnly ? 'Existing submissions and feedback remain visible. This course is available for review only.' : `Closed ${formatViewerDateTime(submissionsCloseAt, 'the close time')}. Existing submissions and feedback remain visible, but new submissions and redo resubmissions are disabled.`} />
                  </p>
                </div>
              </div>
            </div>
          )}
          {waitingReview && (
            <div className={v2 ? 'flex items-start gap-2 rounded-xl border border-success-line bg-success-soft px-4 py-3 text-sm text-success-ink' : 'flex items-start gap-2 rounded-xl border border-line bg-surface-sunken px-4 py-3 text-sm text-ink-secondary'} role="status">
              {v2 || !waitingReview.waitingForReview ? <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" /> : <History className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />}
              <p className={reviewMode === 'legacy' ? undefined : '[overflow-wrap:anywhere]'}><span className="font-semibold">{waitingReview.heading}</span>{waitingReview.body ? ` ${waitingReview.body}` : ''}</p>
            </div>
          )}
          {preSubmitReviewPromise && (
            <div data-testid="course-review-notice" className="rounded-xl border border-line bg-surface-sunken/70 px-4 py-3 text-sm text-ink-secondary [overflow-wrap:anywhere]">
              {preSubmitReviewPromise}
            </div>
          )}
          {v2 && submissions.length > 0 && <div className="min-w-0 space-y-2">{submissions.map((sub, index) => <details key={sub.id} className="min-w-0 rounded-xl border border-line bg-surface-raised">
            <summary className="min-h-11 cursor-pointer px-4 py-3 text-sm font-semibold text-ink">View attempt {sub.num_submissions}</summary>
            <div className="min-w-0 space-y-3 px-4 pb-4">{sub.text && (writtenSubmission ? <MarkdownRenderer content={sub.text} variant="written" /> : showSubmissionDownload ? <SubmittedPythonCode code={sub.text} filename={editorFilename || 'main.py'} /> : <CodeBlock code={sub.text} label={pythonRunner ? editorFilename ?? undefined : undefined} language={detectedLang} surface="submission" lineNumbers className="my-0" />)}{submissionArtifacts(sub)}{index > 0 && sub.feedback && <FeedbackBody feedback={sub.feedback} />}</div>
          </details>)}{canEditSubmission && !workLocked && !editAnswer && (usesTextSubmission || usesRepoArtifactSubmission) && <Button variant="secondary" onClick={() => setRevisionOpen(true)}>Edit and resubmit</Button>}</div>}
          {!v2 && block.submissions && block.submissions.some((sub) => submissionType !== 'manual_complete' || sub.text || sub.repo_url || sub.live_url || sub.pr_url || sub.github_code_url || sub.notes) && (
            <div className="space-y-3">
              <h3 className="text-sm font-semibold text-ink">
                {block.submissions.length === 1 ? 'Your submission' : <>Your submissions <span className="font-normal tabular-nums text-ink-muted">({block.submissions.length})</span></>}
              </h3>
              {block.submissions.map((sub, idx) => {
                const isLatest = idx === 0
                const isRedo = sub.grade === 'R'
                const isGraded = sub.grade !== null
                return (
                  <div
                    key={sub.id}
                    className={`rounded-xl border border-line p-4 ${isLatest ? 'bg-surface-raised' : 'bg-surface-sunken/60'}`}
                  >
                    <p className="mb-3 text-xs text-ink-muted">
                      <span className="font-semibold text-ink-secondary tabular-nums">Attempt {sub.num_submissions}</span>
                      {' · '}<span className="tabular-nums">{formatShortDate(sub.created_at)}</span>
                      {' · '}{isLatest ? 'Latest' : 'Earlier'}
                      {isGraded && <>{' · '}{isRedo ? 'Redo requested' : sub.grade === 'P' ? 'Passed' : `Grade ${sub.grade}`}</>}
                    </p>

                    <div className="mt-2">
                      {sub.text ? (
                        showSubmissionDownload ? (
                          <SubmittedPythonCode code={sub.text} filename={editorFilename || 'main.py'} />
                        ) : (
                          <CodeBlock code={sub.text} label={pythonRunner ? editorFilename ?? undefined : undefined} language={detectedLang} surface="submission" lineNumbers className="my-0" />
                        )
                      ) : (
                        <div className="rounded-lg border border-line bg-surface-raised px-3 py-2 text-sm text-ink-muted">
                          No inline code text submitted.
                        </div>
                      )}
                    </div>

                    {submissionArtifacts(sub)}

                    {/* The latest feedback is shown once, in the card above. */}
                    {!isLatest && isGraded && (sub.feedback || isRedo) && (
                      <div className="mt-3 rounded-lg border border-line bg-surface-raised p-3">
                        <div className="mb-1 flex items-center justify-between gap-2">
                          <p className="text-xs font-semibold text-ink-secondary">
                            {isRedo ? 'Earlier feedback · redo requested' : 'Earlier feedback'}
                          </p>
                          {sub.graded_at && (
                            <p className="text-xs tabular-nums text-ink-muted">
                              {formatShortDate(sub.graded_at)}
                            </p>
                          )}
                        </div>
                        {sub.feedback ? (
                          <FeedbackBody feedback={sub.feedback} />
                        ) : (
                          <p className="text-sm italic text-ink-muted">No written feedback.</p>
                        )}
                      </div>
                    )}
                  </div>
                )
              })}
            </div>
          )}

          {readOnly ? <p className="text-sm text-ink-secondary">Your submitted work and feedback remain available above.</p> : usesGithubSyncSubmission ? (
            <div className="space-y-2 rounded-xl border border-line bg-surface-sunken/60 p-4">
              <p className="text-sm font-semibold text-ink">Submit via GitHub</p>
              {githubSetupShown ? <p className="text-sm text-ink-secondary">
                Write your solution{block.filename && <> in <strong>{block.filename}</strong></>}. Check GitHub submission status above for where to push your work.
              </p> : <p className="text-sm text-ink-secondary">
                Complete this exercise in your local environment{block.filename ? ` in the file ${block.filename}` : ''}, then push your changes to your{' '}
                <span className="font-semibold text-ink">{repositoryName || 'exercises'}</span> repository on GitHub.
              </p>}
              <p className="text-sm text-ink-muted">
                {workLocked
                  ? (readOnly ? 'This lesson is available for review. GitHub sync is disabled.' : 'GitHub sync is disabled after the submission window closes.')
                  : unreviewed
                    ? 'Push your code to GitHub to save your work.'
                    : 'Your instructor will sync and review your code from GitHub.'}
              </p>
              {aiGradingDisclosure}
            </div>
          ) : submissionType === 'manual_complete' ? null : !canEditSubmission ? (
            <p className="text-sm text-ink-secondary">{unreviewed ? 'Your work and feedback are above.' : 'Exercise reviewed. Your work and feedback are above.'}</p>
          ) : !editAnswer ? null : usesTextSubmission ? (
            <div
              ref={frame}
              role={fullSize ? 'dialog' : undefined}
              aria-modal={fullSize || undefined}
              aria-label={fullSize ? editorFilename ?? 'Code editor' : undefined}
              onKeyDown={(event) => {
                if (fullSize && event.key === 'Escape' && !event.defaultPrevented) {
                  // Monaco handles its widgets and moving focus out of the editor first.
                  if ((event.target as HTMLElement).closest('.monaco-editor')) return
                  event.preventDefault()
                  event.stopPropagation()
                  toggleFullSize()
                }
              }}
              className={fullSize
                ? 'fixed inset-0 z-[49] m-0! space-y-3 overflow-auto overscroll-contain bg-surface-raised p-3 sm:p-6'
                : 'space-y-3 rounded-xl border border-line bg-surface-sunken/60 p-3'}
            >
              <div className={pythonRunner
                ? '-mb-px flex h-9 min-w-0 items-center rounded-t-xl border border-code-line bg-code-header px-3'
                : 'flex flex-wrap items-center justify-between gap-2'}>
                <h3 className={pythonRunner ? 'sr-only' : 'text-sm font-semibold text-ink'}>
                  {hasRedoRequest ? 'Revise and resubmit' : block.submissions && block.submissions.length > 0 ? 'Revise your answer' : 'Write your solution'}
                </h3>
                {editorFilename && (
                  <span data-testid={pythonRunner ? 'code-workspace-filename' : undefined} className={pythonRunner
                    ? 'flex min-w-0 items-center gap-2 font-mono text-sm text-code-ink'
                    : 'inline-flex min-w-0 items-center gap-1.5 rounded-md bg-line/60 px-2 py-1 font-mono text-xs text-ink-secondary [overflow-wrap:anywhere]'}>
                    <Code className="h-3 w-3 shrink-0" aria-hidden="true" />
                    {pythonRunner ? <span className="truncate">{editorFilename}</span> : editorFilename}
                  </span>
                )}
              </div>
              {writtenSubmission ? (
                <LazyMarkdownEditor
                  label="Your answer"
                  value={submissionText}
                  onChange={(value) => handleDraftChange(() => setSubmissionText(value))}
                  placeholder="Write your answer"
                  // Freeze the draft while it is being sent so a later edit can't be dropped on success.
                  disabled={workLocked || isSubmitting}
                  minHeight={200}
                  maxHeight={560}
                />
              ) : (
                <CodeEditor
                  ariaLabel="Your code"
                  value={submissionText}
                  resetKey={submissionTextRevision}
                  onChange={(value) => handleDraftChange(() => setSubmissionText(value))}
                  language={detectedLang}
                  monacoOnTouch={pythonRunner}
                  onEditorActivity={pythonRunner && !workLocked ? preparePython : undefined}
                  minHeight={240}
                  height={fullSize ? 'max(240px, calc(100dvh - 420px))' : undefined}
                  wordWrap={v2 && !pythonRunner ? 'off' : 'on'}
                  readOnly={workLocked}
                  // Freeze the draft while it is being sent so a later edit can't be dropped on success.
                  busy={isSubmitting}
                  showKeyboardHelp={!pythonRunner}
                  tabMovesFocusOverride={pythonRunner ? tabMovesFocus : undefined}
                />
              )}
              {!pythonRunner && canResetStarter && (
                <div className="flex justify-end">
                  <Button variant="quiet" size="sm" onClick={resetStarterCode}>
                    <RotateCcw className="h-3.5 w-3.5" aria-hidden="true" />
                    Reset starter code
                  </Button>
                </div>
              )}
              {runnerConfig.enabled && (
                <CodeRunner
                  code={submissionText}
                  language={runnerConfig.language}
                  filename={editorFilename}
                  workspace={pythonRunner ? {
                    fullSize, toggleRef, toggleFullSize, tabMovesFocus,
                    exerciseName: block.title || `exercise ${block.position + 1}`,
                    toggleTabMode: () => setTabMovesFocus(current => !current),
                    resetStarter: canResetStarter ? resetStarterCode : undefined,
                  } : undefined}
                  timeoutMs={CODE_RUNNER_TIMEOUT_MS}
                  checks={activeRunnerChecks(runnerConfig)}
                />
              )}
              {pythonRunner && (
                <PythonExplanation
                  value={submissionNotes}
                  onChange={(value) => handleDraftChange(() => setSubmissionNotes(value))}
                  disabled={workLocked || isSubmitting}
                />
              )}
              {submissionStatusMessage}
              <div className={aiGradingDisclosure ? 'flex flex-wrap items-center justify-between gap-3' : 'flex items-center justify-end'}>
                {aiGradingDisclosure}
                <Button
                  className={aiGradingDisclosure ? 'ml-auto' : undefined}
                  data-testid={pythonRunner ? 'code-workspace-submit' : undefined}
                  onClick={() => void handleSubmit()}
                  disabled={workLocked || isSubmitting || !submissionText.trim()}
                >
                  <Send className="h-4 w-4" aria-hidden="true" />
                  {workLocked ? 'Closed' : isSubmitting ? 'Submitting…' : latestSubmission ? (hasRedoRequest ? (isSubmissionCheckpoint ? 'Resubmit checkpoint' : 'Resubmit') : 'Update submission') : (isSubmissionCheckpoint ? 'Submit checkpoint' : 'Submit')}
                </Button>
              </div>
            </div>
          ) : usesRepoArtifactSubmission ? (
            <div className="space-y-3 rounded-xl border border-line bg-surface-sunken/60 p-4">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <h3 className="text-sm font-semibold text-ink">
                  {hasRedoRequest ? 'Revise and resubmit' : latestSubmission ? 'Update submission' : 'Submit project'}
                </h3>
                <span className="text-xs text-ink-muted">
                  {requiresLiveUrl ? 'Repo + live URL required' : 'Repository URL required'}
                </span>
              </div>
              <div className={isNewRepoAttempt ? 'grid gap-3' : 'grid gap-3 md:grid-cols-2'}>
                <label className="block">
                  <span className="mb-1 block text-sm font-medium text-ink-secondary">Repository URL</span>
                  <input
                    value={repoUrl}
                    onChange={(e) => handleDraftChange(() => setRepoUrl(e.target.value))}
                    disabled={workLocked || isSubmitting}
                    placeholder="https://github.com/username/project"
                    className="app-control w-full"
                  />
                </label>
                {isNewRepoAttempt && latestSubmission?.repo_url && (
                  <p className="text-xs text-ink-muted [overflow-wrap:anywhere]">
                    Previous repository: <a href={sanitizeUrl(latestSubmission.repo_url)} target="_blank" rel="noopener noreferrer" className="app-link">{latestSubmission.repo_url}</a>
                  </p>
                )}
                {requiresLiveUrl && (
                  <label className="block">
                    <span className="mb-1 block text-sm font-medium text-ink-secondary">Live URL</span>
                    <input
                      value={liveUrl}
                      onChange={(e) => handleDraftChange(() => setLiveUrl(e.target.value))}
                      disabled={workLocked || isSubmitting}
                      placeholder="https://your-app.example.com"
                      className="app-control w-full"
                    />
                  </label>
                )}
              </div>
              <label className="block">
                <span className="mb-1 block text-sm font-medium text-ink-secondary">Notes (optional)</span>
                <textarea
                  value={submissionNotes}
                  onChange={(e) => handleDraftChange(() => setSubmissionNotes(e.target.value))}
                  disabled={workLocked || isSubmitting}
                  rows={4}
                  placeholder={unreviewed ? 'Optional notes about your submission.' : 'Anything your instructor should know about this submission.'}
                  className="app-control w-full"
                />
              </label>
              <div className="space-y-3">
                <Button
                  variant="quiet"
                  size="sm"
                  aria-expanded={showAdvancedRepoFields}
                  onClick={() => setShowAdvancedRepoFields((current) => !current)}
                  className="-ml-2"
                >
                  {showAdvancedRepoFields ? <ChevronUp className="h-4 w-4" aria-hidden="true" /> : <ChevronDown className="h-4 w-4" aria-hidden="true" />}
                  Technical details
                </Button>
                {showAdvancedRepoFields && (
                  <div className="grid gap-3 md:grid-cols-2">
                    {!requiresLiveUrl && (
                      <label className="block">
                        <span className="mb-1 block text-sm font-medium text-ink-secondary">Live URL (optional)</span>
                        <input
                          value={liveUrl}
                          onChange={(e) => handleDraftChange(() => setLiveUrl(e.target.value))}
                          disabled={workLocked || isSubmitting}
                          placeholder="https://your-app.example.com"
                          className="app-control w-full"
                        />
                      </label>
                    )}
                    <label className="block">
                      <span className="mb-1 block text-sm font-medium text-ink-secondary">Pull request URL (optional)</span>
                      <input
                        value={prUrl}
                        onChange={(e) => handleDraftChange(() => setPrUrl(e.target.value))}
                        disabled={workLocked || isSubmitting}
                        placeholder="https://github.com/.../pull/123"
                        className="app-control w-full"
                      />
                    </label>
                    <label className="block">
                      <span className="mb-1 block text-sm font-medium text-ink-secondary">Branch (optional)</span>
                      <input
                        value={branchName}
                        onChange={(e) => handleDraftChange(() => setBranchName(e.target.value))}
                        disabled={workLocked || isSubmitting}
                        placeholder="main"
                        className="app-control w-full"
                      />
                    </label>
                    <label className="block">
                      <span className="mb-1 block text-sm font-medium text-ink-secondary">Commit SHA (optional)</span>
                      <input
                        value={commitSha}
                        onChange={(e) => handleDraftChange(() => setCommitSha(e.target.value))}
                        disabled={workLocked || isSubmitting}
                        placeholder="abc1234"
                        className="app-control w-full"
                      />
                    </label>
                  </div>
                )}
              </div>
              {submissionStatusMessage}
              <div className="flex flex-wrap items-center justify-between gap-3">
                <p className="text-sm text-ink-muted">
                  {unreviewed
                    ? (requiresLiveUrl
                      ? 'Share your repository and deployed app links.'
                      : 'Share your repository link. Notes are optional.')
                    : (requiresLiveUrl
                      ? 'Share the repo and deployed app you want reviewed.'
                      : 'Share the repo you want reviewed. Notes are optional.')}
                </p>
                <Button
                  onClick={() => void handleSubmit()}
                  disabled={workLocked || isSubmitting || !repoUrl.trim() || (requiresLiveUrl && !liveUrl.trim())}
                >
                  <Send className="h-4 w-4" aria-hidden="true" />
                  {workLocked ? 'Closed' : isSubmitting ? 'Submitting…' : latestSubmission ? (hasRedoRequest ? 'Resubmit links' : 'Update links') : 'Submit links'}
                </Button>
              </div>
              {aiGradingDisclosure}
            </div>
          ) : null}
        </div>
      )}
    </>
  )
}

function SubmittedPythonCode({ code, filename }: { code: string; filename: string }) {
  const [downloadError, setDownloadError] = useState<string | null>(null)
  useEffect(() => { setDownloadError(null) }, [code, filename])

  const handleDownload = () => {
    const result = downloadPythonFile(code, filename)
    setDownloadError(result.ok ? null : result.error ?? `Couldn't download ${filename}.`)
  }

  return (
    <div className="space-y-2">
      <CodeBlock
        code={code}
        label={filename}
        language="python"
        surface="submission"
        lineNumbers
        className="my-0"
        headerAction={(
          <button
            type="button"
            onClick={handleDownload}
            aria-label={`Download ${filename}`}
            className="relative inline-flex min-h-8 shrink-0 items-center gap-1.5 rounded-lg px-2 text-xs font-semibold text-ink-secondary transition-colors after:absolute after:-inset-y-1.5 after:inset-x-0 after:content-[''] hover:bg-ink/5 hover:text-ink focus-visible:outline-2 focus-visible:outline-focus"
          >
            <Download className="h-3.5 w-3.5" aria-hidden="true" />
            <span>Download</span>
          </button>
        )}
      />
      {downloadError && (
        <div role="alert" className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-danger-line bg-danger-soft py-1 pl-3 pr-1 text-xs text-danger-ink">
          <p className="min-w-0 flex-1 py-1">{downloadError}</p>
          <Button variant="danger" size="sm" onClick={handleDownload}>
            <RefreshCw className="h-3.5 w-3.5" aria-hidden="true" />
            Retry
          </Button>
        </div>
      )}
    </div>
  )
}

const EXPLANATION_LIMIT = 5000

function PythonExplanation({ value, onChange, disabled }: { value: string; onChange: (value: string) => void; disabled: boolean }) {
  const field = useRef<HTMLTextAreaElement>(null)
  const counterId = useId()
  const showCounter = value.length >= EXPLANATION_LIMIT - 500

  // Older WebKit needs an explicit height for typed text and restored drafts.
  useLayoutEffect(() => {
    const input = field.current
    if (!input || window.CSS?.supports?.('field-sizing', 'content')) return
    input.style.height = 'auto'
    if (input.scrollHeight > input.clientHeight) {
      input.style.height = `${input.scrollHeight + input.offsetHeight - input.clientHeight}px`
    }
  }, [value])

  return (
    <div>
      <label className="block">
        <span className="mb-1 block text-sm font-semibold text-ink">Your explanation</span>
        <textarea
          ref={field}
          data-testid="code-workspace-explanation"
          aria-describedby={showCounter ? counterId : undefined}
          value={value}
          onChange={(event) => onChange(event.target.value)}
          disabled={disabled}
          rows={5}
          maxLength={EXPLANATION_LIMIT}
          placeholder="Include any output or explanation the exercise asks for."
          className="app-control block min-h-[calc(5lh+1.25rem+2px)] w-full field-sizing-content resize-none text-base sm:resize-y sm:text-sm"
        />
      </label>
      {showCounter && (
        <p id={counterId} className="mt-1 text-right text-xs tabular-nums text-ink-muted">
          {value.length.toLocaleString('en-US')} / {EXPLANATION_LIMIT.toLocaleString('en-US')} characters
        </p>
      )}
    </div>
  )
}
