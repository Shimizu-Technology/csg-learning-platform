import { beginGradingDraftSignOut } from './gradingDrafts'

/**
 * Every sign-out goes through here. This browser's unsaved grading drafts are removed first,
 * synchronously, so Clerk's full-page redirect can't leave one behind for the next person. If the
 * sign-out fails, the viewer can keep drafts again (the removed ones stay removed) and the error
 * goes back to the caller to show.
 */
export async function signOutViewer(clerkSignOut: (options: { redirectUrl: string }) => Promise<unknown>, redirectUrl = '/sign-in') {
  const undo = beginGradingDraftSignOut()
  try {
    return await clerkSignOut({ redirectUrl })
  } catch (error) {
    undo()
    throw error
  }
}
