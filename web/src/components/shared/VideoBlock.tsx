import { ExternalLink } from 'lucide-react'
import { AnchorButton } from '../ui/Button'
import { SegmentedControl, SegmentButton } from '../ui/Choice'
import { getYouTubeId, getVimeoEmbed } from '../../lib/videoUrls'
import { sanitizeUrl } from '../../lib/sanitizeUrl'
import type { ContentBlockRendererProps } from './contentBlockTypes'
import type { ContentBlockController } from './useContentBlockController'
import { VideoPlayer } from './VideoPlayer'
import { VideoSegmentControls } from './VideoSegmentControls'

export function VideoBlock({ controller, ...props }: ContentBlockRendererProps & { controller: ContentBlockController }) {
  const { activeVideoSegment, selectedVideoSegment, isExternalVideo, completedRanges, saveNotice, rejectedSection, retryProgress, onPlaybackSample, onPlaybackStateChange, handleUserSeek, vimeoContainerRef, ytIframeRef, s3VideoRef, videoSegments, initialVideoPosition, finishActiveVideoSegment, fetchBlockStreamUrl, onSaveProgress, handleVideoSegmentSelect } = controller
  const { block, isStaff, readOnly } = props
  const sources = block.video_progress_sources
  // Preserve the element while the learner switches between known versions.
  // When the lesson refreshes with different files, never keep playing an
  // old stream against the new source identity.
  const hostedKey = JSON.stringify([block.id, props.cohortId, block.s3_video_key, sources?.default, Object.entries(sources?.versions ?? {}).sort()])
  const isMediaBlock = block.block_type === 'video' || block.block_type === 'recording'
  return (
    <>
      {controller.versions.length >= 2 && (
        <SegmentedControl label="Video version" className="mb-3">
          {controller.versions.map((version) => <SegmentButton key={version.id} selected={controller.versionId === version.id} onClick={() => controller.selectVideoVersion(version.id)}>{version.label}</SegmentButton>)}
        </SegmentedControl>
      )}
      {isMediaBlock && block.s3_video_key && (
        <VideoPlayer
          ref={s3VideoRef}
          key={hostedKey}
          title={block.title || 'Video'}
          initialPosition={initialVideoPosition}
          initialTotalWatched={block.progress?.video_total_watched || 0}
          fetchStreamUrl={fetchBlockStreamUrl}
          onSaveProgress={onSaveProgress}
          onPlaybackSample={onPlaybackSample}
          onPlaybackStateChange={onPlaybackStateChange}
          onUserSeek={handleUserSeek}
          stopAtSeconds={selectedVideoSegment?.end_seconds ?? null}
          onStopAtReached={finishActiveVideoSegment}
          onEnded={props.onVideoEnded ? controller.finishPlaylistPart : undefined}
          onSeeking={props.onVideoEnded ? controller.cancelPlaylistAdvance : undefined}
          autoPlay={props.autoPlay}
          trackProgress={!isStaff && !readOnly}
          enablePageShortcuts={props.enableVideoPageShortcuts}
          anchorProgress={!!sources?.default}
        />
      )}

      {isMediaBlock && block.video_url && !block.s3_video_key && (() => {
        const ytId = getYouTubeId(block.video_url!)
        if (ytId) {
          return (
            <div className="aspect-video rounded-xl overflow-hidden bg-media">
              <iframe
                ref={ytIframeRef}
                src={`https://www.youtube.com/embed/${ytId}?enablejsapi=1&origin=${typeof window === 'undefined' ? '' : window.location.origin}&start=${initialVideoPosition}${props.autoPlay ? '&autoplay=1' : ''}`}
                className="w-full h-full"
                title={block.title || "YouTube video"}
                allowFullScreen
                allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture"
              />
            </div>
          )
        }
        const vimeo = getVimeoEmbed(block.video_url!)
        if (vimeo) {
          return (
            <div className="aspect-video rounded-xl overflow-hidden bg-media">
              <div ref={vimeoContainerRef} className="w-full h-full" />
            </div>
          )
        }
        const sanitizedUrl = sanitizeUrl(block.video_url!)
        const safeUrl = sanitizedUrl !== '#' ? sanitizedUrl : null
        const isRecording = block.block_type === 'recording'
        const externalLabel = isRecording ? 'Open recording' : 'Open video'
        return (
          <div className="rounded-2xl border border-line bg-surface-sunken p-4 sm:p-5">
            <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
              <div className="min-w-0">
                <p className="text-sm font-semibold text-ink">
                  {safeUrl
                    ? (isRecording ? 'This recording opens in a new tab' : 'This video opens in a new tab')
                    : (isRecording ? 'This recording link is unavailable' : 'This video link is unavailable')}
                </p>
                <p className="mt-1 text-sm text-ink-secondary">
                  {safeUrl
                    ? (isStaff || readOnly
                      ? 'Automatic watch progress isn’t tracked for external links.'
                      : 'Automatic watch progress isn’t tracked for external links. Watch it there, then mark this step complete when you finish.')
                    : 'This link is unavailable. Ask your instructor for an updated link.'}
                </p>
              </div>
              {safeUrl && (
                <AnchorButton
                  href={safeUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                  variant="secondary"
                  className="w-full shrink-0 sm:w-auto"
                >
                  <span>{externalLabel}</span>
                  <ExternalLink className="h-4 w-4 shrink-0" aria-hidden="true" />
                </AnchorButton>
              )}
            </div>
          </div>
        )
      })()}

      {isMediaBlock && (
        <VideoSegmentControls
          segments={videoSegments}
          activeSegment={activeVideoSegment}
          completedRanges={completedRanges}
          onSelect={handleVideoSegmentSelect}
          interactive={!isExternalVideo}
        />
      )}
      {rejectedSection && <p role="status" className="mt-2 text-sm text-ink-secondary">A section could not be confirmed. Reload the lesson to check its current timestamps.</p>}
      {saveNotice && <div className="mt-2 flex flex-wrap items-center gap-2 text-sm text-ink-secondary">
        <p role="status">{{
          retry: 'Recording progress could not be saved.',
          waiting: 'Your watch time is still syncing.',
          stale: 'The recording or class access changed. Reload the lesson before saving.',
        }[saveNotice]}</p>
        {(saveNotice === 'retry' || saveNotice === 'waiting') && (
          <button type="button" className="min-h-11 rounded-lg px-2 font-semibold underline" onClick={retryProgress}>Retry saving progress</button>
        )}
      </div>}
    </>
  )
}
