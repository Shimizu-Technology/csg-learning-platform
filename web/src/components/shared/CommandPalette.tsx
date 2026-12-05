import { useEffect, useMemo, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { Link } from 'react-router-dom'
import {
  BookOpen,
  Compass,
  FileCheck2,
  FileText,
  FolderOpen,
  HelpCircle,
  Megaphone,
  MessageSquare,
  Search,
  Sparkles,
  Users,
  Video,
  X,
} from 'lucide-react'
import { api } from '../../lib/api'
import { lockBodyScroll } from '../../lib/bodyScrollLock'
import { parseLessonNumberQuery } from '../../lib/lessonTitle'
import { searchDestinationPath } from '../../lib/searchDestination'
import { shellNavigation } from '../../lib/shellNavigation'
import { cohortPath } from '../../lib/routes'
import { useAuthContext } from '../../contexts/AuthContext'
import { useCohortContext } from '../../contexts/CohortContext'
import { IconButton } from '../ui/Button'
import { LessonTitle } from './LessonTitle'

interface CommandPaletteProps { open: boolean; isStaff: boolean; onClose: () => void }
type CategoryFilter = 'all' | 'files' | 'learning' | 'messages' | 'people' | 'pages'
interface Item {
  id: string
  recordId?: string
  label: string
  detail: string
  path: string
  section: string
  category: Exclude<CategoryFilter, 'all'>
  kind: string
  query?: string
}
interface Recent { id: string; query: string }

const labels: Record<string, string> = {
  student: 'Students',
  staff: 'Team',
  cohort: 'Cohorts',
  curriculum: 'Curricula',
  module: 'Modules',
  lesson: 'Lessons',
  submission: 'Submissions',
  help_request: 'Help requests',
  follow_up: 'Follow-up plans',
  channel: 'Channels',
  dm: 'Direct messages',
  message: 'Messages',
  announcement: 'Updates',
  recording: 'Recordings',
  resource: 'Resources',
  cohort_file: 'Files & docs',
}

const FILTER_OPTIONS: { value: CategoryFilter; label: string }[] = [
  { value: 'all', label: 'All' },
  { value: 'files', label: 'Files' },
  { value: 'learning', label: 'Learning' },
  { value: 'messages', label: 'Messages' },
  { value: 'people', label: 'People' },
  { value: 'pages', label: 'Pages' },
]

function categoryForGroup(type: string): Exclude<CategoryFilter, 'all'> {
  if (type === 'cohort_file' || type === 'resource') return 'files'
  if (type === 'channel' || type === 'dm' || type === 'message' || type === 'announcement') return 'messages'
  if (type === 'student' || type === 'staff') return 'people'
  if (type === 'page' || type === 'action') return 'pages'
  return 'learning'
}

function itemIcon(kind: string) {
  switch (kind) {
    case 'cohort_file':
    case 'resource':
      return FolderOpen
    case 'lesson':
    case 'module':
    case 'curriculum':
    case 'cohort':
      return BookOpen
    case 'submission':
      return FileCheck2
    case 'help_request':
    case 'follow_up':
      return HelpCircle
    case 'channel':
    case 'dm':
    case 'message':
      return MessageSquare
    case 'announcement':
      return Megaphone
    case 'recording':
      return Video
    case 'student':
    case 'staff':
      return Users
    case 'action':
      return Sparkles
    case 'page':
      return Compass
    default:
      return FileText
  }
}

export function Highlight({ text, query }: { text: string; query: string }) {
  const terms = query.trim().toLowerCase().split(/\s+/).filter(Boolean)
  if (!terms.length) return <>{text}</>
  const pattern = new RegExp(`(${terms.map(term => term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|')})`, 'gi')
  return <>{text.split(pattern).map((part, i) => terms.includes(part.toLowerCase()) ? <mark key={i} className="rounded bg-surface-sunken text-ink">{part}</mark> : part)}</>
}

export function CommandPalette({ open, isStaff, onClose }: CommandPaletteProps) {
  const { user, schoolFeatures, enrollments } = useAuthContext()
  const { selectedCohort, cohorts } = useCohortContext()
  const [query, setQuery] = useState('')
  const [category, setCategory] = useState<CategoryFilter>('all')
  const [records, setRecords] = useState<Item[]>([])
  const [recents, setRecents] = useState<Item[]>([])
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState('')
  const [partial, setPartial] = useState(false)
  const [selected, setSelected] = useState(0)
  const dialogRef = useRef<HTMLElement>(null)
  const onCloseRef = useRef(onClose)
  onCloseRef.current = onClose
  const input = useRef<HTMLInputElement>(null)
  const list = useRef<HTMLDivElement>(null)
  const storageKey = `csg-search-recent:${user?.id}`
  const nav = shellNavigation({ staff: isStaff, admin: Boolean(user?.is_admin), cohort: selectedCohort, cohorts, schoolFeatures, alumniOnly: enrollments.length > 0 && enrollments.every(e => e.cohort.cohort_type === 'alumni') })
  const navItems = Object.values(nav).flat()
  const navPaths = new Set(navItems.map(item => item.to.split('?')[0]))
  const pages: Item[] = navItems.map(item => ({
    id: item.to,
    label: item.label,
    path: item.to,
    detail: 'Go to page',
    section: 'Pages',
    category: 'pages',
    kind: 'page',
  }))
  const actions: Item[] = [
    ...(user?.is_admin ? [{ id: 'new-cohort', label: 'New cohort', path: '/admin/cohorts?create=true', detail: 'Create a cohort', section: 'Actions', category: 'pages' as const, kind: 'action' }] : []),
    ...(isStaff ? [
      { id: 'post-update', label: 'Post update', path: '/announcements?scope=manage', detail: 'Write an update', section: 'Actions', category: 'pages' as const, kind: 'action' },
      ...(selectedCohort ? [{ id: 'open-cohort-files', label: 'Open cohort files', path: cohortPath(selectedCohort.id, 'files'), detail: `Manage files for ${selectedCohort.name}`, section: 'Actions', category: 'files' as const, kind: 'cohort_file' }] : []),
      { id: 'open-grading', label: 'Open grading queue', path: '/admin/grading', detail: 'Review learner submissions', section: 'Actions', category: 'learning' as const, kind: 'submission' },
    ] : [
      ...(navPaths.has('/resources') ? [{ id: 'open-resources', label: 'Open files and resources', path: selectedCohort ? `/resources?cohort_id=${selectedCohort.id}` : '/resources', detail: 'Browse your files and class resources', section: 'Actions', category: 'files' as const, kind: 'cohort_file' }] : []),
      ...(navPaths.has('/recordings') ? [{ id: 'open-recordings', label: 'Open recordings', path: selectedCohort ? `/recordings?cohort_id=${selectedCohort.id}` : '/recordings', detail: 'Watch class sessions', section: 'Actions', category: 'learning' as const, kind: 'recording' }] : []),
    ]),
  ]

  useEffect(() => {
    if (!open) return
    let active = true
    const dialog = dialogRef.current
    const previousFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null
    const releaseScrollLock = lockBodyScroll()
    setQuery(''); setCategory('all'); setRecords([]); setRecents([]); setPartial(false); setError(''); setSelected(0)
    const handleFocusIn = (event: FocusEvent) => {
      const currentDialog = dialogRef.current
      if (!currentDialog || !(event.target instanceof Node) || currentDialog.contains(event.target)) return
      const openDialogs = Array.from(document.querySelectorAll<HTMLElement>('[data-app-modal]'))
      if (openDialogs.at(-1) !== currentDialog) return
      input.current?.focus()
    }
    const handleDocEscape = (event: KeyboardEvent) => {
      if (event.key !== 'Escape' || event.defaultPrevented) return
      const openDialogs = Array.from(document.querySelectorAll<HTMLElement>('[data-app-modal]'))
      if (openDialogs.at(-1) !== dialogRef.current) return
      event.preventDefault()
      onCloseRef.current()
    }
    document.addEventListener('focusin', handleFocusIn)
    document.addEventListener('keydown', handleDocEscape)
    const frame = requestAnimationFrame(() => input.current?.focus())
    let saved: Recent[] = []
    try { saved = JSON.parse(localStorage.getItem(storageKey) || '[]') as Recent[] } catch { /* Storage may be unavailable. */ }
    if (Array.isArray(saved)) void Promise.allSettled(saved.slice(0, 5).filter(r => typeof r.query === 'string' && typeof r.id === 'string').map(async r => {
      const response = await api.searchEverything(r.query)
      return (response.data?.groups || []).flatMap(group => group.results.map(record => ({
        id: `${group.type}-${record.id}`,
        recordId: record.id,
        query: r.query,
        label: record.title,
        detail: record.snippet,
        path: searchDestinationPath(record.destination, { is_staff: isStaff, is_admin: Boolean(user?.is_admin) }) || '',
        section: 'Recent',
        category: categoryForGroup(group.type),
        kind: group.type,
      }))).find(item => item.id === r.id && item.path)
    })).then(items => { if (active) setRecents(items.flatMap(item => item.status === 'fulfilled' && item.value ? [item.value] : [])) })
    return () => {
      active = false
      cancelAnimationFrame(frame)
      document.removeEventListener('focusin', handleFocusIn)
      document.removeEventListener('keydown', handleDocEscape)
      releaseScrollLock()
      const remainingModals = Array.from(document.querySelectorAll<HTMLElement>('[data-app-modal]')).filter((el) => el !== dialog)
      if (previousFocus && previousFocus.isConnected && (remainingModals.length === 0 || remainingModals.at(-1)?.contains(previousFocus))) {
        previousFocus.focus()
      }
    }
  }, [open, storageKey, isStaff, user?.is_admin])

  useEffect(() => {
    const trimmed = query.trim()
    if (!open || (trimmed.length < 2 && parseLessonNumberQuery(trimmed) === null)) { setPartial(false); setRecords([]); setError(''); setLoading(false); return }
    let active = true
    setPartial(false); setRecords([]); setLoading(true); setError('')
    const timer = window.setTimeout(() => {
      void api.searchEverything(trimmed).then(response => {
        if (!active) return
        setRecords((response.data?.groups || []).flatMap(group => group.results.map(record => ({
          id: `${group.type}-${record.id}`,
          recordId: record.id,
          query: trimmed,
          label: record.title,
          detail: record.snippet,
          path: searchDestinationPath(record.destination, { is_staff: isStaff, is_admin: Boolean(user?.is_admin) }) || '',
          section: `Records · ${labels[group.type] || group.type}`,
          category: categoryForGroup(group.type),
          kind: group.type,
        }))).filter(item => item.path))
        setPartial(Boolean(response.data?.partial))
        setError(response.error || ''); setLoading(false)
      }).catch(() => { if (active) { setError('Search is unavailable. Try again.'); setLoading(false) } })
    }, 250)
    return () => { active = false; window.clearTimeout(timer) }
  }, [open, query, user?.id, isStaff, user?.is_admin])

  const unfilteredResults = useMemo(() => {
    const q = query.trim().toLowerCase()
    return [
      ...(q ? records : recents),
      ...pages.filter(item => !q || item.label.toLowerCase().includes(q)),
      ...actions.filter(item => !q || item.label.toLowerCase().includes(q) || item.detail.toLowerCase().includes(q)),
    ]
  }, [query, records, recents, pages, actions])

  const results = useMemo(
    () => (category === 'all' ? unfilteredResults : unfilteredResults.filter((item) => item.category === category)),
    [category, unfilteredResults],
  )

  useEffect(() => { setSelected(0) }, [query, category])
  const selectedIndex = Math.min(selected, Math.max(0, results.length - 1))
  useEffect(() => { list.current?.querySelector(`[data-index="${selectedIndex}"]`)?.scrollIntoView?.({ block: 'nearest' }) }, [selectedIndex])
  const remember = (item: Item) => {
    if (item.query) try {
      const saved = JSON.parse(localStorage.getItem(storageKey) || '[]') as Recent[]
      localStorage.setItem(storageKey, JSON.stringify([{ id: item.id, query: item.query }, ...(Array.isArray(saved) ? saved.filter(r => r.id !== item.id) : [])].slice(0, 5)))
    } catch { /* Navigation works without storage. */ }
    onClose()
  }
  if (!open) return null
  return createPortal(<div className="fixed inset-0 z-[100] flex items-start justify-center bg-scrim p-2 pt-[max(0.75rem,env(safe-area-inset-top))] sm:px-3 sm:pt-[8vh]" onMouseDown={e => { if (e.target === e.currentTarget) onClose() }}>
    <section ref={dialogRef} data-app-modal role="dialog" aria-modal="true" aria-label="Search and go" className="flex max-h-[calc(100dvh-1.5rem)] w-full max-w-2xl flex-col overflow-hidden rounded-2xl border border-line bg-surface-overlay shadow-overlay sm:max-h-[82dvh]" onKeyDown={event => {
      if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); onClose() }
      if (event.key === 'Tab') {
        const focusable = [...event.currentTarget.querySelectorAll<HTMLElement>('input, button')]
        const next = focusable[(focusable.indexOf(document.activeElement as HTMLElement) + (event.shiftKey ? -1 : 1) + focusable.length) % focusable.length]
        event.preventDefault(); next?.focus()
      }
      if (event.key === 'ArrowDown' || event.key === 'ArrowUp') { event.preventDefault(); setSelected(results.length ? (selectedIndex + (event.key === 'ArrowDown' ? 1 : -1) + results.length) % results.length : 0) }
      if (event.key === 'Enter' && event.target === input.current && results[selectedIndex]) { event.preventDefault(); (list.current?.querySelector(`[data-index="${selectedIndex}"]`) as HTMLAnchorElement)?.click() }
    }}>
      <div className="flex min-h-14 shrink-0 items-center gap-3 border-b border-line px-4 sm:min-h-16">
        <Search className="h-5 w-5 shrink-0 text-ink-muted" aria-hidden="true" />
        <input ref={input} value={query} onChange={e => setQuery(e.target.value)} role="combobox" aria-expanded="true" aria-autocomplete="list" aria-controls="command-palette-results" aria-activedescendant={results[selectedIndex] ? `command-${selectedIndex}` : undefined} placeholder="Search files, lessons, messages, people, and pages…" aria-label="Search and go" className="min-h-14 min-w-0 flex-1 bg-transparent text-base text-ink outline-none" />
        <IconButton label="Close search" onClick={onClose}><X className="h-5 w-5" /></IconButton>
      </div>
      <div className="flex shrink-0 flex-wrap items-center gap-1.5 border-b border-line bg-surface-sunken/40 px-4 py-2" role="group" aria-label="Filter search results">
        {FILTER_OPTIONS.map((option) => {
          const active = category === option.value
          return (
            <button
              key={option.value}
              type="button"
              aria-pressed={active}
              onClick={() => setCategory(option.value)}
              className={`inline-flex min-h-11 min-w-11 items-center justify-center rounded-full border px-3.5 text-xs font-semibold transition-colors ${active ? 'border-primary-soft-line bg-primary-soft text-primary-ink' : 'border-line bg-surface-raised text-ink-secondary hover:border-line-strong hover:text-ink'}`}
            >
              {option.label}
            </button>
          )
        })}
      </div>
      <div aria-live="polite" className="shrink-0 text-sm text-ink-secondary">{!loading && !error && <p className="sr-only">{results.length} results available</p>}{loading && <p className="px-4 py-2">Searching…</p>}{partial && <p className="px-4 py-2">Some results took too long. Showing what we found.</p>}{error && <p role="alert" className="px-4 py-2">{error}</p>}</div>
      <div ref={list} id="command-palette-results" role="listbox" aria-label="Search results" className="min-h-0 flex-1 overflow-y-auto overscroll-contain p-2 sm:max-h-[56dvh]">
        {!results.length && !loading && <p className="px-3 py-8 text-center text-sm text-ink-secondary">{category !== 'all' ? 'No results in this category. Switch to All to broaden your search.' : query.trim().length < 2 ? 'Type at least two characters to search your files, learning, and conversations.' : 'No results. Try a name, handle, file title, or different words.'}</p>}
        {results.map((item, index) => {
          const Icon = itemIcon(item.kind)
          return (
            <div key={`${item.section}-${item.id}`}>
              {results[index - 1]?.section !== item.section && <p className="px-3 py-2 text-xs font-semibold text-ink-muted">{item.section}</p>}
              <Link
                id={`command-${index}`}
                data-index={index}
                role="option"
                aria-selected={selectedIndex === index}
                tabIndex={-1}
                to={item.path}
                onMouseMove={() => setSelected(index)}
                onClick={() => remember(item)}
                className={`flex min-h-14 items-center gap-3 rounded-xl px-3 py-2 ${selectedIndex === index ? 'nav-selected' : 'hover:bg-surface-sunken'}`}
              >
                <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg border border-line bg-surface-sunken text-ink-muted">
                  <Icon className="h-4 w-4" aria-hidden="true" />
                </span>
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-sm font-semibold text-ink">
                    {item.kind === 'lesson' && item.recordId ? (
                      <LessonTitle
                        id={item.recordId}
                        renderNumber={(idText) => <Highlight text={idText} query={query.replace(/^#/, '').replace(/^lesson\s+#?/i, '')} />}
                      >
                        <Highlight text={item.label} query={query} />
                      </LessonTitle>
                    ) : (
                      <Highlight text={item.label} query={query} />
                    )}
                  </span>
                  <span className="block truncate text-xs text-ink-secondary"><Highlight text={item.detail} query={query} /></span>
                </span>
              </Link>
            </div>
          )
        })}
      </div>
      <footer className="hidden shrink-0 border-t border-line px-4 py-2 text-xs text-ink-secondary sm:block">↑↓ to choose · Enter to open · Esc to close</footer>
    </section>
  </div>, document.body)
}
