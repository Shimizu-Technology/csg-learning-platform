import { useCallback, useEffect, useId, useRef, useState } from 'react'
import { Plus } from 'lucide-react'
import { useConfirm } from '../../../contexts/ConfirmContext'
import { api } from '../../../lib/api'
import { Badge } from '../../ui/Badge'
import { Button } from '../../ui/Button'
import { EmailTemplateEditor } from './EmailTemplateEditor'
import { SchoolEmailAuthoringDefaults } from './SchoolEmailAuthoringDefaults'
import { progressFollowUpTemplate, type TemplateLibrary, type TemplateVersion } from './templateAuthoring'

type EditorSession = { id: number; version?: TemplateVersion; starter?: ReturnType<typeof progressFollowUpTemplate> }

export function EmailTemplateLibrary() {
  const heading = useId()
  const editorRegion = useRef<HTMLDivElement>(null)
  const nextEditorId = useRef(0)
  const editorDirty = useRef(false)
  const confirm = useConfirm()
  const [library, setLibrary] = useState<TemplateLibrary | null>(null)
  const [editor, setEditor] = useState<EditorSession | null>(null)
  const [confirmArchive, setConfirmArchive] = useState<TemplateVersion | null>(null)
  const [archiving, setArchiving] = useState(false)
  const [revision, setRevision] = useState(0)
  const [loadError, setLoadError] = useState('')
  const [actionError, setActionError] = useState('')
  const [status, setStatus] = useState('')

  useEffect(() => {
    const request = new AbortController()
    void api.getCohortEmailTemplates(request.signal).then(result => {
      if (request.signal.aborted) return
      if (result.data) {
        setLibrary(result.data)
        setLoadError('')
      } else {
        setLoadError(result.error || 'Could not load the school email template library.')
      }
    })
    return () => request.abort()
  }, [revision])

  const trackDirty = useCallback((dirty: boolean) => { editorDirty.current = dirty }, [])

  const confirmDiscard = () => confirm({
    title: 'Discard unsaved template changes?',
    description: 'The template you’re editing has changes that haven’t been saved.',
    confirmLabel: 'Discard changes', cancelLabel: 'Keep editing', tone: 'danger',
  })

  async function openEditor(version?: TemplateVersion, starter?: EditorSession['starter']) {
    const keep = editor && !starter && !editor.starter && editor.version?.id === version?.id
    if (editor && !keep && editorDirty.current && !(await confirmDiscard())) return

    const id = ++nextEditorId.current
    if (!keep) editorDirty.current = false
    setEditor(current => current && !starter && !current.starter && current.version?.id === version?.id ? current : { id, version, starter })
    setStatus('')
    setActionError('')
    requestAnimationFrame(() => editorRegion.current?.focus())
  }

  async function closeEditor() {
    if (editorDirty.current && !(await confirmDiscard())) return
    editorDirty.current = false
    setEditor(null)
  }

  function saved(sessionId: number, version: TemplateVersion) {
    setLibrary(current => current && ({
      ...current, templates: [...current.templates.filter(item => item.template_key !== version.template_key), version],
    }))
    // A saved starter is now that version, so editing it from the list keeps this session.
    setEditor(current => current?.id === sessionId ? { id: current.id, version } : current)
    setStatus(`${version.name} saved as version ${version.version}.`)
  }

  async function archive(version: TemplateVersion) {
    setArchiving(true)
    setActionError('')
    try {
      const result = await api.archiveCohortEmailTemplate(version.id)
      if (result.data) {
        setConfirmArchive(null)
        setEditor(current => current?.version?.template_key === version.template_key ? null : current)
        setStatus(`${version.name} archived.`)
        setLibrary(current => current && ({ ...current, templates: current.templates.filter(item => item.id !== version.id) }))
        setRevision(value => value + 1)
      } else {
        setActionError(result.error || 'Could not archive the template. Try again.')
      }
    } finally {
      setArchiving(false)
    }
  }

  return (
    <section className="app-surface min-w-0 space-y-4 p-5 sm:p-6" aria-labelledby={heading}>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 id={heading} className="text-lg font-bold tracking-tight text-ink">Email template library</h2>
        {library && <div className="flex flex-wrap gap-2">
          <Button size="sm" variant="secondary" onClick={() => void openEditor(undefined, progressFollowUpTemplate())}>
            <Plus className="size-4" aria-hidden="true" /> New progress follow-up
          </Button>
          <Button size="sm" onClick={() => void openEditor()}><Plus className="size-4" aria-hidden="true" /> New template</Button>
        </div>}
      </div>
      {status && <p role="status" className="break-words text-sm text-success-ink">{status}</p>}
      {actionError && <p role="alert" className="text-sm text-danger-ink">{actionError}</p>}
      {loadError && (
        <div className="flex flex-wrap items-center gap-2">
          <p role="alert" className="text-sm text-danger-ink">{loadError}</p>
          <Button variant="secondary" size="sm" onClick={() => setRevision(value => value + 1)}>Try again</Button>
        </div>
      )}
      {!library && !loadError && <p role="status" className="text-sm text-ink-muted">Loading email templates…</p>}
      {library && (
        <>
          <SchoolEmailAuthoringDefaults defaults={library.school_defaults} onSaved={() => setRevision(value => value + 1)} />
          {editor && (
            <div ref={editorRegion} tabIndex={-1} role="region" aria-label="Template editor" className="min-w-0">
              <EmailTemplateEditor key={`${editor.id}:${editor.version?.id ?? 'new'}`} version={editor.version} starter={editor.starter} onDirtyChange={trackDirty}
                fields={library.merge_field_catalog} roles={library.school_defaults.roles}
                onSaved={version => saved(editor.id, version)} onClose={() => void closeEditor()} />
            </div>
          )}
          {library.templates.length === 0 && !editor && <p className="text-sm text-ink-secondary">Create a template to reuse it across the school’s cohorts.</p>}
          {library.templates.length > 0 && (
            <ul className="divide-y divide-line overflow-hidden rounded-2xl border border-line">
              {[...library.templates].sort((a, b) => a.name.localeCompare(b.name)).map(version => (
                <li key={version.id} className="min-w-0 space-y-3 px-4 py-3">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div className="min-w-0 flex-1 basis-40">
                      <p className="break-words text-sm font-semibold text-ink">{version.name}</p>
                      <div className="mt-1 flex flex-wrap gap-2">
                        <Badge tone="neutral">Version {version.version}</Badge>
                        {version.validation_errors.length > 0 && <Badge tone="warning">Needs changes</Badge>}
                      </div>
                    </div>
                    <div className="flex flex-wrap gap-1">
                      <Button variant="secondary" size="sm" aria-label={`Edit ${version.name}`} onClick={() => void openEditor(version)}>Edit</Button>
                      <Button variant="quiet" size="sm" aria-label={`Archive ${version.name}`}
                        onClick={() => setConfirmArchive(version)}>Archive</Button>
                    </div>
                  </div>
                  {confirmArchive?.id === version.id && (
                    <div className="flex flex-wrap items-center gap-2 rounded-xl bg-surface-sunken p-3">
                      <p className="w-full text-sm text-ink">Archive this template? Approved versions remain available to existing schedules.</p>
                      <Button variant="danger" size="sm" disabled={archiving} onClick={() => void archive(version)}>Confirm archive</Button>
                      <Button variant="quiet" size="sm" disabled={archiving} onClick={() => setConfirmArchive(null)}>Cancel</Button>
                    </div>
                  )}
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </section>
  )
}
