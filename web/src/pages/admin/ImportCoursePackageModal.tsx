import { useState } from 'react'
import { Modal } from '../../components/shared/Modal'
import { Button } from '../../components/ui/Button'
import { Badge } from '../../components/ui/Badge'
import { RecordLink } from '../../components/shared/RecordLink'
import { api } from '../../lib/api'
import { studyHelperSettingLabel } from './lessonEditor/studyHelperSetting'

type Preview = NonNullable<Awaited<ReturnType<typeof api.previewCoursePackage>>['data']>['preview']

export function ImportCoursePackageModal({ onClose, onImported }: { onClose: () => void; onImported: (curriculumId: number) => Promise<void> }) {
  const [packageData, setPackageData] = useState<unknown>(null)
  const [preview, setPreview] = useState<Preview | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  const loadFile = async (file: File | undefined) => {
    setPackageData(null)
    setPreview(null)
    setError('')
    if (!file) return
    if (file.size > 2 * 1024 * 1024) {
      setError('Choose a course package smaller than 2 MB.')
      return
    }
    setBusy(true)
    try {
      const data: unknown = JSON.parse(await file.text())
      const response = await api.previewCoursePackage(data)
      if (!response.data) throw new Error(response.error || 'Could not check this course package.')
      setPackageData(data)
      setPreview(response.data.preview)
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'Could not read this course package.')
    } finally {
      setBusy(false)
    }
  }

  const importPackage = async () => {
    if (!preview || !packageData) return
    setBusy(true)
    setError('')
    try {
      const response = await api.importCoursePackage(packageData)
      if (!response.data) throw new Error(response.error || 'The package was not imported.')
      await onImported(response.data.import.curriculum_id)
      onClose()
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'The package was not imported.')
    } finally {
      setBusy(false)
    }
  }

  const footer = (
    <div className="flex flex-col-reverse gap-3 sm:flex-row sm:justify-end">
      <Button variant="secondary" disabled={busy} onClick={onClose}>Cancel</Button>
      <Button disabled={busy || !preview} onClick={() => { void importPackage() }}>{preview?.unchanged ? 'Confirm existing course' : 'Import draft'}</Button>
    </div>
  )

  return (
    <Modal open title="Import course package" subtitle="Prepare lessons and exercises together, then attach recordings in the lesson editor." size="md" onClose={() => { if (!busy) onClose() }} footer={footer}>
      <div className="space-y-4">
        <p className="text-sm text-ink-secondary">Imported courses stay in draft and are not assigned to a cohort. Staff answers remain restricted to staff. Existing bootcamp and alumni courses are separate.</p>
        <div>
          <label htmlFor="course-package-file" className="mb-2 block text-sm font-medium text-ink-secondary">Course package file (.json)</label>
          <input id="course-package-file" type="file" accept=".json,application/json" disabled={busy} onChange={(event) => { void loadFile(event.target.files?.[0]) }} className="app-control min-h-11 w-full" />
        </div>
        {busy && <p role="status" className="rounded-xl border border-info-line bg-info-soft px-3 py-2 text-sm text-info-ink">Working on the course package...</p>}
        {error && <p role="alert" className="rounded-xl border border-danger-line bg-danger-soft px-3 py-2 text-sm text-danger-ink">{error}</p>}
        {preview && (
          <div className="app-surface-muted p-4">
            <div className="flex flex-wrap items-start justify-between gap-2">
              <h3 className="min-w-0 truncate text-base font-semibold text-ink" title={preview.title}>{preview.title}</h3>
              <div className="flex flex-wrap gap-1.5">
                {preview.unchanged
                  ? <Badge tone="neutral">Already imported</Badge>
                  : preview.existing_curriculum_id
                    ? <Badge tone="warning">Revises draft</Badge>
                    : <Badge tone="success">New draft</Badge>}
                <Badge tone={preview.status === 'active' ? 'success' : 'neutral'}>{preview.status.charAt(0).toUpperCase() + preview.status.slice(1)}</Badge>
                <Badge tone="neutral">{preview.assigned ? 'Assigned' : 'Unassigned'}</Badge>
              </div>
            </div>
            <ul className="mt-3 grid grid-cols-3 gap-2 text-sm text-ink-secondary">
              <li className="rounded-xl border border-line bg-surface-raised px-3 py-2"><span className="block text-lg font-semibold tabular-nums text-ink">{preview.modules}</span> modules</li>
              <li className="rounded-xl border border-line bg-surface-raised px-3 py-2"><span className="block text-lg font-semibold tabular-nums text-ink">{preview.lessons}</span> lessons</li>
              <li className="rounded-xl border border-line bg-surface-raised px-3 py-2"><span className="block text-lg font-semibold tabular-nums text-ink">{preview.blocks}</span> content blocks</li>
            </ul>
            <p className="mt-3 text-sm text-ink-secondary">{preview.unchanged ? `This exact package is already imported. Current status: ${preview.status}${preview.assigned ? ', assigned to a cohort' : ', unassigned'}.` : preview.existing_curriculum_id ? 'This revises the unassigned draft previously imported from this package.' : 'A new, unassigned draft will be created.'}</p>
            {preview.skipped_study_helper_changes.length > 0 && (
              <div className="mt-3 rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-sm text-warning-ink" data-skipped-study-helper="">
                <p className="font-semibold">Some AI study helper settings won't change:</p>
                <ul className="mt-1.5 list-disc space-y-1 pl-5 text-xs leading-5">
                  {preview.skipped_study_helper_changes.map((item) => (
                    <li key={`${item.lesson_key}:${item.block_key}`}>
                      <span className="font-semibold">{item.lesson_title} · {item.block_title}</span>: stays {studyHelperSettingLabel(item.current)} (package requested {studyHelperSettingLabel(item.requested)})
                    </li>
                  ))}
                </ul>
              </div>
            )}
            {preview.skipped_final_project_mark && (() => {
              const skippedMark = preview.skipped_final_project_mark
              return (
                <p className="mt-3 rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-sm text-warning-ink" data-skipped-final-project="">
                  The final project mark stays on <RecordLink record={{ type: 'lesson', id: skippedMark.marked_lesson_id }} variant="inline" peek={false}>{skippedMark.marked_lesson_title}</RecordLink> · {skippedMark.marked_block_title}. The package marks <span className="font-semibold">{skippedMark.lesson_title} · {skippedMark.block_title}</span>, and an import never moves the mark.
                </p>
              )
            })()}
            {preview.curriculum && <div className="mt-3 border-t border-line pt-3 text-sm text-ink-secondary" data-package-where-used="">
              <p>Imported as <RecordLink record={{ type: 'curriculum', id: preview.curriculum.id }} variant="inline" peek={false}>{preview.curriculum.name}</RecordLink>{preview.curriculum.revision ? `, revision ${preview.curriculum.revision}` : ''}.</p>
              {preview.cohorts.length > 0 ? <>
                <p className="mt-1">Used by {preview.cohorts.length === 1 ? 'one cohort' : `${preview.cohorts.length} cohorts`}{preview.cohorts.some((cohort) => cohort.on_sale) ? `, ${preview.cohorts.filter((cohort) => cohort.on_sale).length} on sale` : ''}:</p>
                <ul className="mt-1 flex flex-wrap gap-x-3 gap-y-1">
                  {preview.cohorts.map((cohort) => <li key={cohort.id} className="inline-flex items-center gap-1.5">
                    <RecordLink record={{ type: 'cohort', id: cohort.id }} variant="inline" touchTarget peek={false}>{cohort.name}</RecordLink>
                    {cohort.on_sale && <Badge tone="success">On sale</Badge>}
                  </li>)}
                </ul>
              </> : <p className="mt-1">No cohort uses it yet.</p>}
            </div>}
          </div>
        )}
      </div>
    </Modal>
  )
}
