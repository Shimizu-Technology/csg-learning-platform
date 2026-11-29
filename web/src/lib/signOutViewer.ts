import { clearPlaybackRate } from './playbackRate'

export async function signOutViewer(userId: number | null, signOut: () => Promise<void>) {
  clearPlaybackRate(userId)
  try {
    await signOut()
  } finally {
    // An embedded player can report a final change while Clerk signs out.
    clearPlaybackRate(userId)
  }
}
