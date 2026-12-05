import { useCallback, useEffect, useId, useRef, useState } from 'react'
import { AlertTriangle, PlayCircle } from 'lucide-react'
import { api, type OptionalExtrasFilter, type OptionalExtrasResult } from '../../lib/api'
import { plural } from '../../lib/recordUsage'
import { useToast } from '../../contexts/ToastContext'
import { Modal } from '../shared/Modal'
import { Button } from '../ui/Button'
import { RecordLink } from '../shared/RecordLink'
import { LessonTitle } from '../shared/LessonTitle'

const FILTERS: Array<{ value: OptionalExtrasFilter; label: string; description: string }> = [
  { value: 'class_recordings', label: 'Class recordings', description: 'Videos added with a link, such as a recorded class.' },
  { value: 'all', label: 'All videos', description: 'Every video and recording, including uploads.' },
]

/** "N videos in M lessons will become optional". */
export function optionalExtrasSummary(result: Pick<OptionalExtrasResult, 'video_count' | 'lesson_count'>) {
  if (!result.video_count) return 'No videos will change.'
  return `${plural(result.video_count, 'video')} in ${plural(result.lesson_count, 'lesson')} will become optional`
}

const nowOptional = (count: number) => `${plural(count, 'video')} ${count === 1 ? 'is' : 'are'} now optional`
const BUSY = 'Someone else is editing these lessons. Nothing was changed. Try again.'
const tooMany = (max: number) => `That's more than ${max} videos at once. Choose one module at a time.`

/** What a save did when something was left alone: "N videos changed; M lessons skipped", or that nothing changed. */
export function optionalExtrasOutcome(result: Pick<OptionalExtrasResult, 'video_count' | 'skipped' | 'unavailable_video_count'>) {
  const left = [
    ...(result.skipped.length ? [plural(result.skipped.length, 'lesson')] : []),
    ...(result.unavailable_video_count ? [plural(result.unavailable_video_count, 'video')] : []),
  ]
  if (!result.video_count) return 'No videos were changed'
  return left.length ? `${plural(result.video_count, 'video')} changed; ${left.join(' and ')} skipped` : nowOptional(result.video_count)
}

/**
 * Bulk "Optional extra" for a curriculum or one module (staff who may edit
 * its lessons). Previews the change, then applies exactly the videos shown.
 * Required lessons keep at least one required block; the server skips any
 * lesson that would lose it and the dialog says which.
 */
export function BulkOptionalExtrasAction(props: { curriculumId: number; moduleId?: number; scope: string }) {
  const triggerRef = useRef<HTMLButtonElement>(null)
  const [open, setOpen] = useState(false)
  return <>
    <Button ref={triggerRef} variant="secondary" size="sm" onClick={() => setOpen(true)}>
      <PlayCircle className="h-4 w-4" aria-hidden="true" />Make videos optional
    </Button>
    {open && <BulkOptionalExtrasDialog {...props} onClose={() => {
      setOpen(false)
      requestAnimationFrame(() => triggerRef.current?.focus())
    }} />}
  </>
}

function BulkOptionalExtrasDialog({ curriculumId, moduleId, scope, onClose }: { curriculumId: number; moduleId?: number; scope: string; onClose: () => void }) {
  const toast = useToast()
  const filterName = useId()
  const [filter, setFilter] = useState<OptionalExtrasFilter>('class_recordings')
  const [preview, setPreview] = useState<OptionalExtrasResult | null>(null)
  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  /** Set after a save that left some lessons alone: the dialog then shows the result. */
  const [applied, setApplied] = useState(false)
  const request = useRef(0)

  const load = useCallback(async (next: OptionalExtrasFilter) => {
    const id = ++request.current
    setLoading(true)
    setError('')
    setApplied(false)
    const result = await api.previewOptionalExtras(curriculumId, { module_id: moduleId, filter: next })
    if (id !== request.current) return
    setLoading(false)
    if (result.error || !result.data) {
      setPreview(null)
      setError(result.error || "Couldn't load the videos. Try again.")
      return
    }
    setPreview(result.data.optional_extras)
  }, [curriculumId, moduleId])

  useEffect(() => {
    void load(filter)
  }, [filter, load])

  const close = () => {
    if (saving) return
    request.current += 1
    onClose()
  }

  const apply = async () => {
    if (!preview?.video_count) return
    setSaving(true)
    setError('')
    const blockIds = preview.lessons.flatMap((lesson) => lesson.blocks.map((block) => block.id))
    const result = await api.applyOptionalExtras(curriculumId, { block_ids: blockIds, module_id: moduleId, filter })
    setSaving(false)
    if (result.error || !result.data) {
      setError(result.error || "Couldn't save. Nothing was changed. Try again.")
      return
    }
    const saved = result.data.optional_extras
    if (saved.busy) {
      // Nothing was saved: keep the preview so they can try again.
      setError(BUSY)
      return
    }
    if (saved.skipped.length || saved.unavailable_video_count) {
      // Something changed since the preview: show what changed and why the rest was left alone.
      setPreview(saved)
      setApplied(true)
      return
    }
    toast.success(nowOptional(saved.video_count))
    onClose()
  }

  const count = preview?.video_count ?? 0
  const max = preview?.max_video_count
  const overLimit = !applied && Boolean(max && count > max)
  return (
    <Modal open onClose={close} size="md" title="Make videos optional extras"
      subtitle={`In ${scope}. Students can still watch them, in an optional section, and they no longer count toward finishing a lesson.`}
      footer={applied ? <Button onClick={close}>Done</Button> : <div className="flex flex-wrap gap-2">
        <Button variant="secondary" onClick={close} disabled={saving}>Cancel</Button>
        <Button onClick={() => void apply()} disabled={!count || overLimit || loading || saving}>
          {saving ? 'Saving…' : count ? `Make ${plural(count, 'video')} optional` : 'Nothing to change'}
        </Button>
      </div>}>
      <div className="space-y-4">
        <fieldset className="grid gap-2 sm:grid-cols-2">
          <legend className="mb-2 text-sm font-semibold">Which videos?</legend>
          {FILTERS.map((option) => (
            <label key={option.value} className="flex min-h-11 items-start gap-2 rounded-xl border border-line p-3 text-sm">
              <input type="radio" name={filterName} className="mt-0.5" checked={filter === option.value} disabled={saving}
                onChange={() => setFilter(option.value)} />
              <span className="min-w-0"><strong className="block">{option.label}</strong>{option.description}</span>
            </label>
          ))}
        </fieldset>

        {error && <p role="alert" className="rounded-xl border border-danger-line bg-danger-soft px-3 py-2 text-sm text-danger-ink">{error}</p>}
        <p role="status" aria-live="polite" className={`text-base font-semibold tabular-nums ${applied && !count ? 'text-warning-ink' : ''}`}>
          {loading ? 'Counting videos…' : preview ? (applied ? optionalExtrasOutcome(preview) : optionalExtrasSummary(preview)) : ''}
        </p>
        {!loading && overLimit && max && (
          <p className="rounded-xl border border-warning-line bg-warning-soft px-3 py-2 text-sm text-warning-ink">{tooMany(max)}</p>
        )}

        {!loading && preview && preview.lessons.length > 0 && (
          <ul aria-label={applied ? 'Videos now optional' : 'Videos that will become optional'} className="max-h-64 divide-y divide-line overflow-y-auto rounded-xl border border-line">
            {preview.lessons.map((lesson) => (
              <li key={lesson.id} className="px-3 py-2 text-sm">
                <RecordLink record={{ type: 'lesson', id: lesson.id }} variant="plain" touchTarget className="font-semibold [overflow-wrap:anywhere]"><LessonTitle id={lesson.id}>{lesson.title}</LessonTitle></RecordLink>
                <p className="text-xs text-ink-muted [overflow-wrap:anywhere]">
                  {!moduleId && <><RecordLink record={{ type: 'module', id: lesson.module.id }} variant="plain" className="font-normal text-ink-muted">{lesson.module.name}</RecordLink>{' · '}</>}
                  {lesson.blocks.map((block) => block.title || 'Untitled video').join(', ')}
                </p>
              </li>
            ))}
          </ul>
        )}

        {!loading && preview?.unavailable_video_count && (
          <p className="rounded-xl border border-warning-line bg-warning-soft px-3 py-2 text-sm text-warning-ink">
            {plural(preview.unavailable_video_count, 'video')} from the preview {preview.unavailable_video_count === 1 ? 'is' : 'are'} no longer in this curriculum, so {preview.unavailable_video_count === 1 ? 'it was' : 'they were'} left alone.
          </p>
        )}
        {!loading && preview && preview.skipped.length > 0 && (
          <section aria-label="Lessons left as they are" className="rounded-xl border border-warning-line bg-warning-soft px-3 py-2 text-sm text-warning-ink">
            <p className="flex items-center gap-2 font-semibold">
              <AlertTriangle className="h-4 w-4 shrink-0" aria-hidden="true" />
              {plural(preview.skipped.length, 'lesson')} left as {preview.skipped.length === 1 ? 'it is' : 'they are'}
            </p>
            <ul className="mt-1 space-y-1">
              {preview.skipped.map((lesson) => (
                <li key={lesson.id} className="[overflow-wrap:anywhere]">
                  <RecordLink record={{ type: 'lesson', id: lesson.id }} variant="plain" className="font-bold text-warning-ink"><LessonTitle id={lesson.id}>{lesson.title}</LessonTitle></RecordLink>: {lesson.reason}
                </li>
              ))}
            </ul>
          </section>
        )}
      </div>
    </Modal>
  )
}
