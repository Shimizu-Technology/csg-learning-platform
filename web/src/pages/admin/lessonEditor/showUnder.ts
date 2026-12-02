import { clearVideoPlacement, placeVideoUnder, showUnderHeadings, videoPlacementIn, type ShowUnderHeading } from '../../../lib/lessonVideoShowUnder'
import { BLOCK_LABELS, type BlockDraft } from './blockDraft'

/** "Show under:" for the "With the steps" layout. Values: "top", "text", or "<block key>:<heading index>". */
export type ShowUnderGroup = { key: string; label: string; headings: ShowUnderHeading[] }

const holdsSteps = (block: BlockDraft) => block.block_type === 'text' || block.block_type === 'exercise' || block.block_type === 'code_challenge'

export const videoMarkerId = (video: BlockDraft) => video.id ? String(video.id) : `draft-${video.key}`

export function showUnderGroups(blocks: BlockDraft[]): ShowUnderGroup[] {
  return blocks.flatMap((block, index) => {
    if (!holdsSteps(block)) return []
    const headings = showUnderHeadings(block.body)
    if (!headings.length) return []
    return [{ key: block.key, label: `${index + 1}. ${block.title.trim() || `${BLOCK_LABELS[block.block_type]} block`}`, headings }]
  })
}

export function showUnderValue(blocks: BlockDraft[], id: string): string {
  for (const block of blocks) {
    if (block.block_type === 'video' || block.block_type === 'recording') continue
    const placement = videoPlacementIn(block.body, id)
    if (placement === 'text') return 'text'
    if (placement !== null) return holdsSteps(block) ? `${block.key}:${placement}` : 'text'
  }
  return 'top'
}

/** Moves the video's marker: out of every body, then under the chosen heading. */
export function applyShowUnder(blocks: BlockDraft[], id: string, value: string): BlockDraft[] {
  const split = value.lastIndexOf(':')
  const target = split > 0 ? value.slice(0, split) : null
  const heading = Number(value.slice(split + 1))
  return blocks.map((block) => {
    if (block.block_type === 'video' || block.block_type === 'recording') return block
    let body = clearVideoPlacement(block.body, id)
    if (block.key === target && holdsSteps(block)) body = placeVideoUnder(body, id, heading)
    return body === block.body ? block : { ...block, body }
  })
}
