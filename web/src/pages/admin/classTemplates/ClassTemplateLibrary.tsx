import { useState } from 'react'
import { Link } from 'react-router-dom'
import { LoadError } from '../../../components/shared/LoadError'
import { LoadingSpinner } from '../../../components/shared/LoadingSpinner'
import { Button } from '../../../components/ui/Button'
import { useConfirm } from '../../../contexts/ConfirmContext'
import { api } from '../../../lib/api'
import { useStaffResource } from '../../../lib/useStaffResource'
import type { CurriculumSummary } from '../../../types/api'
import type { components } from '../../../types/api.generated'
import { ClassTemplateEditor } from './ClassTemplateEditor'
import type { EmailOptions } from './ClassTemplateEmailSection'
import { DELIVERY_LABELS } from './CreateClassTemplateCohort'

type Template = components['schemas']['ClassTemplate']

export function ClassTemplateLibrary() {
  const [editor, setEditor] = useState<{ template: Template | null } | null>(null)
  const [archiving, setArchiving] = useState(0)
  const [archiveError, setArchiveError] = useState('')
  const confirm = useConfirm()
  const { data, error, loading, reload } = useStaffResource<{ templates: Template[]; curricula: CurriculumSummary[]; email?: EmailOptions }>(
    'class-template-library',
    async () => {
      const [library, curricula] = await Promise.all([api.getClassTemplates(), api.getCurricula()])
      if (!library.data || !curricula.data) return { error: library.error || curricula.error }
      return { data: { templates: library.data.templates, curricula: curricula.data.curricula, email: library.data.email } }
    },
  )

  async function archive(template: Template) {
    if (!await confirm({
      title: 'Archive class template?',
      description: `${template.name} will be removed from the library for future cohorts.`,
      confirmLabel: 'Archive',
    })) return

    setArchiving(template.id)
    setArchiveError('')
    try {
      const result = await api.archiveClassTemplate(template.id)
      if (result.error) setArchiveError(result.error)
      await reload()
    } finally {
      setArchiving(0)
    }
  }

  if (loading && !data) return <LoadingSpinner message="Loading class templates…" />
  if (!data) return <LoadError error={error || 'Class templates unavailable.'} retry={() => void reload()} />

  return (
    <section className="app-surface space-y-4 p-4 sm:p-5" aria-labelledby="class-template-library">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="space-y-1">
          <h2 id="class-template-library" className="text-lg font-bold text-ink">Class template library</h2>
          <p className="text-sm text-ink-secondary">Save repeatable setup for future cohorts.</p>
        </div>
        <Button onClick={() => setEditor({ template: null })}>New class template</Button>
      </div>
      {error && <LoadError error={error} stale retry={() => void reload()} />}
      {archiveError && <p role="alert" className="text-sm text-danger-ink">{archiveError}</p>}
      {data.templates.length === 0 ? <p className="rounded-xl border border-line p-4 text-sm text-ink-secondary">There are no class templates yet.</p> : (
        <ul className="divide-y divide-line border-y border-line">
          {data.templates.map(template => <li key={template.id} className="flex flex-wrap items-center justify-between gap-2 py-3">
            <div className="min-w-0 max-w-full break-words">
              <h3 className="font-semibold text-ink">{template.name}</h3>
              <p className="text-sm text-ink-secondary">
                {DELIVERY_LABELS[template.defaults.course_delivery]} · Version {template.version}
                {data.curricula.find(row => row.id === template.curriculum_id) ? ` · ${data.curricula.find(row => row.id === template.curriculum_id)?.name}` : ''}
              </p>
            </div>
            <div className="flex flex-wrap gap-2">
              <Button variant="secondary" aria-label={`Edit ${template.name}`} onClick={() => setEditor({ template })}>Edit</Button>
              <Button variant="quiet" aria-label={`Archive ${template.name}`} disabled={archiving !== 0} onClick={() => void archive(template)}>{archiving === template.id ? 'Archiving…' : 'Archive'}</Button>
            </div>
          </li>)}
        </ul>
      )}
      {data.templates.length > 0 && <Link to="/admin/cohorts" className="app-link inline-flex min-h-11 items-center text-sm font-semibold">Open cohorts</Link>}
      {editor && <ClassTemplateEditor template={editor.template} curricula={data.curricula} email={data.email} onClose={() => setEditor(null)} onSaved={() => {
        setEditor(null)
        void reload()
      }} />}
    </section>
  )
}
