import type { BlockType } from './blockDraft'

export const BLOCK_LABELS: Record<BlockType, string> = {
  text: 'Text',
  video: 'Video',
  recording: 'Recording',
  exercise: 'Exercise',
  code_challenge: 'Code challenge',
  checkpoint: 'Checkpoint',
}
