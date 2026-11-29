import { forgetAllGradingDrafts } from './gradingDrafts'

/**
 * Every sign-out goes through here. This browser's unsaved grading drafts are removed first,
 * synchronously, so Clerk's full-page redirect can't leave one behind for the next person.
 */
export function signOutViewer(clerkSignOut: (options: { redirectUrl: string }) => Promise<unknown>, redirectUrl = '/sign-in') {
  forgetAllGradingDrafts()
  return clerkSignOut({ redirectUrl })
}
