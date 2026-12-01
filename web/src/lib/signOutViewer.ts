import { clearSchoolInvitation } from './schoolInvitation'
import { beginGradingDraftSignOut } from './gradingDrafts'
import { clearPlaybackRate } from './playbackRate'
import { beginSchoolBrandSignOut } from './schoolBrand'

/**
 * Clear viewer data before Clerk can redirect. On failure the viewer can write
 * drafts again and can recover the brand if the session is still current.
 * Clear playback speed again after Clerk in case a player reported a late change.
 */
export async function signOutViewer(clerkSignOut: (options: { redirectUrl: string }) => Promise<unknown>, redirectUrl = '/sign-in') {
  clearSchoolInvitation()
  const undo = beginGradingDraftSignOut()
  const undoBrand = beginSchoolBrandSignOut()
  clearPlaybackRate(null)
  try {
    return await clerkSignOut({ redirectUrl })
  } catch (error) {
    undo()
    undoBrand()
    throw error
  } finally {
    clearPlaybackRate(null)
  }
}
