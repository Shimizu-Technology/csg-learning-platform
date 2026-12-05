import { useState, type ReactNode } from 'react'
import { Check } from 'lucide-react'
import type { ContentBlock as RenderableBlock } from '../shared/contentBlockTypes'
import { LessonVideoPlacementContext } from '../shared/LessonVideoPlacement'
import { lessonVideoIds } from '../../lib/lessonVideoMarkdown'
import type { LessonVideoLayout as Layout } from '../../lib/lessonVideoMarkers'

type ContentBlock = RenderableBlock & { s3_video_duration_seconds?: number | null }

export type PlaylistPlayback = { autoPlay: boolean; onVideoEnded: () => void }
type RenderBlock<T extends ContentBlock = ContentBlock> = (block: T, playback?: PlaylistPlayback) => ReactNode

const isVideo = (block: ContentBlock) => block.block_type === 'video' || block.block_type === 'recording'
const isWatched = (block: ContentBlock) => block.progress?.status === 'completed'
const isExtra = (block: ContentBlock) => isVideo(block) && block.metadata?.optional_extra === true

function duration(block: ContentBlock) {
  const seconds = block.s3_video_duration_seconds
  if (!seconds || seconds < 0) return ''
  const minutes = Math.floor(seconds / 60)
  return minutes >= 60 ? `${Math.floor(minutes / 60)} h ${minutes % 60} min` : `${minutes}:${String(Math.floor(seconds % 60)).padStart(2, '0')}`
}

function PartLabel({ block, title }: { block: ContentBlock; title: string }) {
  return <>
    <span className="min-w-0 flex-1 break-words">{title}</span>
    {duration(block) && <span className="text-xs tabular-nums text-ink-muted">{duration(block)}</span>}
    {isWatched(block) && <Check className="size-4 shrink-0 text-success-ink" aria-label="Watched" role="img" />}
  </>
}

function FoldedVideo<T extends ContentBlock>({ block, title, render, initiallyOpen = false }: { block: T; title: string; render: RenderBlock<T>; initiallyOpen?: boolean }) {
  const [open, setOpen] = useState(initiallyOpen)
  return <details open={open} className="rounded-xl border border-line bg-surface-raised" onToggle={(event) => setOpen(event.currentTarget.open)}>
    <summary className="min-h-11 cursor-pointer px-3 py-2.5 font-semibold">
      <span className="ml-1 inline-flex max-w-[calc(100%-1.5rem)] items-center gap-2 align-middle"><PartLabel block={block} title={title} /></span>
    </summary>
    {open && <div className="p-3">{render(block)}</div>}
  </details>
}

export function LessonVideoLayout<T extends ContentBlock>({ blocks, layout, render, staff, anchor, anchorKey = anchor }: {
  blocks: T[]
  layout?: Layout
  render: RenderBlock<T>
  staff?: boolean
  anchor?: string
  anchorKey?: string
}) {
  const videos = blocks.filter(isVideo)
  const parts = videos.filter((block) => !isExtra(block))
  const extra = videos.filter(isExtra)
  const [selection, setSelection] = useState<{ id: number; autoPlay: boolean; anchorKey?: string }>()
  if (selection && selection.anchorKey !== anchorKey) setSelection(undefined)
  const manual = selection?.anchorKey === anchorKey ? selection : undefined
  const mode = videos.length > 1 ? layout : 'stacked'

  if ((!mode || mode === 'stacked') && extra.length === 0) {
    return blocks.map((block) => render(block))
  }

  const content = blocks.filter((block) => !isVideo(block))
  const title = (block: T) => block.title || `Video ${videos.indexOf(block) + 1}`
  const placements = new Map<string, number>()
  if (mode === 'steps') {
    content.forEach((block) => lessonVideoIds(block.body).forEach((id) => {
      if (!placements.has(id)) placements.set(id, block.id)
    }))
  }
  const partAt = (block: T) => (
    <section key={block.id} id={`video-part-${block.id}`} aria-label={title(block)} tabIndex={-1} className="my-4 scroll-mt-24">
      <FoldedVideo block={block} title={title(block)} render={render} initiallyOpen={!isWatched(block)} />
    </section>
  )
  const anchoredId = /^#block-(\d+)$/.exec(anchor || '')?.[1]
  const active = parts.find((block) => block.id === manual?.id)
    ?? parts.find((block) => String(block.id) === anchoredId)
    ?? parts[0]
  const next = active && parts[parts.indexOf(active) + 1]

  return <>
    {mode === 'playlist' && active && (
      <div className="space-y-3">
        <div aria-live="polite" className="sr-only">Selected video {title(active)}</div>
        {render(active, { autoPlay: manual?.id === active.id && manual.autoPlay, onVideoEnded: () => {
          if (next) setSelection({ id: next.id, autoPlay: true, anchorKey })
        } })}
        <nav aria-label="Lesson video playlist">
          <ol className="divide-y divide-line overflow-hidden rounded-xl border border-line">
            {parts.map((block, index) => <li key={block.id}>
              <button type="button" aria-current={block.id === active.id ? 'true' : undefined}
                className="flex min-h-11 w-full items-center gap-3 px-3 py-2 text-left text-sm aria-current:bg-surface-sunken hover:bg-surface-sunken"
                onClick={() => { if (block.id !== active.id) setSelection({ id: block.id, autoPlay: false, anchorKey }) }}>
                <span className="tabular-nums text-ink-muted">{index + 1}</span>
                <PartLabel block={block} title={title(block)} />
              </button>
            </li>)}
          </ol>
        </nav>
      </div>
    )}
    {mode === 'steps' && <>
      {parts.length > 0 && <nav aria-label="Lesson video parts" className="rounded-xl border border-line px-3 py-2">
        <ol className="divide-y divide-line">
          {parts.map((block, index) => <li key={block.id}>
            <a href={`#video-part-${block.id}`} className="flex min-h-11 items-center gap-3 py-2 text-sm font-medium hover:underline"
              onClick={(event) => {
                if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
                const target = document.getElementById(`video-part-${block.id}`)
                target?.focus({ preventScroll: true })
                target?.scrollIntoView({ block: 'start' })
              }}>
              <span className="tabular-nums text-ink-muted">{index + 1}</span>
              <PartLabel block={block} title={title(block)} />
            </a>
          </li>)}
        </ol>
      </nav>}
      {parts.filter((block) => !placements.has(String(block.id))).map(partAt)}
    </>}
    {(mode === 'playlist' || mode === 'steps' ? content : blocks.filter((block) => !isExtra(block))).map((block) => (
      <LessonVideoPlacementContext.Provider key={block.id} value={(id) => {
        const video = videos.find((item) => String(item.id) === id)
        if (!video) return staff ? <span className="text-sm text-ink-muted">Video removed</span> : null
        return mode === 'steps' && !isExtra(video) && placements.get(id) === block.id
          ? <LessonVideoPlacementContext.Provider value={null}>{partAt(video)}</LessonVideoPlacementContext.Provider>
          : null
      }}>
        {render(block)}
      </LessonVideoPlacementContext.Provider>
    ))}
    {extra.map((block) => <FoldedVideo key={block.id} block={block} title={`Optional: ${title(block)}`} render={render} />)}
  </>
}
