import { beginGradingDraftSignOut } from './gradingDrafts'
import { beginSchoolBrandSignOut } from './schoolBrand'

/**
 * Every sign-out goes through here. This browser's unsaved grading drafts and its remembered school
 * brand are removed first, synchronously, so Clerk's full-page redirect can't leave either behind
 * for the next person. If the sign-out fails, the viewer can keep drafts again (the removed ones
 * stay removed), the brand comes back, and the error goes back to the caller to show.
 */
export async function signOutViewer(clerkSignOut: (options: { redirectUrl: string }) => Promise<unknown>, redirectUrl = '/sign-in') {
  const undo = beginGradingDraftSignOut()
  const undoBrand = beginSchoolBrandSignOut()
  try {
    return await clerkSignOut({ redirectUrl })
  } catch (error) {
    undo()
    undoBrand()
    throw error
  }
}
