import { Sun, Layers3, Users, ClipboardCheck, LifeBuoy, Library, MessageCircle, Bell, PlayCircle, CalendarDays, Activity, ShieldAlert, Contact, BookOpenText, Link2, Ellipsis, Settings, SlidersHorizontal, FileCheck2 } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import type { AccessibleCohort } from '../types/api'
import { learnerCohortPath } from './routes'

export interface ShellNavItem { to: string; icon: LucideIcon; label: string; exact?: boolean }
interface Options { staff: boolean; admin: boolean; cohort: AccessibleCohort | null; cohorts?: AccessibleCohort[]; schoolFeatures?: Record<string, boolean>; loading?: boolean; alumniOnly?: boolean }

export function cohortOffersMeetings(item: AccessibleCohort): boolean {
  const itemFeatures = item.capabilities?.features || item.features
  if (itemFeatures?.private_meetings === false) return false
  if (typeof item.private_meetings_enabled === 'boolean') return item.private_meetings_enabled
  // Rollout fallback while an older API payload omits private_meetings_enabled:
  // preserve live-cohort navigation so existing cohorts never lose My meetings.
  return item.capabilities?.live_support === true
}

export function cohortShowsMeetingsNav(item: AccessibleCohort): boolean {
  return item.has_upcoming_private_meeting === true || cohortOffersMeetings(item)
}

/** Staff management is always reachable; learner features follow enrollment capabilities. */
export function shellNavigation({ staff, admin, cohort, cohorts, schoolFeatures, alumniOnly }: Options): Record<'primary' | 'more' | 'admin', ShellNavItem[]> {
  const features = cohort?.capabilities?.features || cohort?.features || schoolFeatures
  const enabled = (key: string) => features?.[key] !== false
  if (staff) return {
    primary: [
      { to: '/admin', icon: Sun, label: 'Today', exact: true },
      { to: '/admin/cohorts', icon: Layers3, label: 'Cohorts' },
      { to: '/admin/students', icon: Users, label: 'Students' },
      { to: '/admin/grading', icon: ClipboardCheck, label: 'Grading' },
      { to: '/admin/support', icon: LifeBuoy, label: 'Support' },
      { to: '/admin/content', icon: Library, label: 'Content' },
      { to: '/messages', icon: MessageCircle, label: 'Messages' },
    ],
    more: [
      { to: '/announcements', icon: Bell, label: 'Updates' },
      { to: '/recordings', icon: PlayCircle, label: 'Recordings' },
      { to: '/admin/meetings', icon: CalendarDays, label: 'Meetings' },
    ],
    admin: admin ? [
      { to: '/admin/activity', icon: Activity, label: 'School activity' },
      { to: '/admin/team', icon: Contact, label: 'Team' },
      { to: '/admin/moderation', icon: ShieldAlert, label: 'Safety' },
      { to: '/admin/settings', icon: SlidersHorizontal, label: 'School settings' },
    ] : [],
  }
  const redesigned = (cohort?.capabilities?.features || cohort?.features)?.student_experience_v2 === true
  const available = (key: 'recordings' | 'resources') => !redesigned || cohort?.available_features?.[key] === true
  const live = !cohort || cohort.capabilities?.live_support === true
  const meetingCohort = cohort && cohortShowsMeetingsNav(cohort)
    ? cohort
    : cohorts?.find(cohortShowsMeetingsNav)
  return {
    primary: [
      { to: '/dashboard', icon: Sun, label: 'Today', exact: true },
      { to: '/materials', icon: BookOpenText, label: 'Learn' },
      // My work is part of the redesign (L-1.2); only an explicit on shows it.
      // Only the cohort's own resolved switch counts, never the school default: a link that redirects away is no link.
      ...(cohort && (cohort.capabilities?.features || cohort.features)?.student_experience_v2 === true ? [{ to: `/my-work?cohort_id=${cohort.id}`, icon: FileCheck2, label: 'My work' }] : []),
      // The badge counts every cohort and community, so the inbox opens on all of them, never just the selected cohort's.
      { to: '/messages', icon: MessageCircle, label: 'Messages' },
    ],
    more: [
      // The redesign folds cohort home into Learn (C-2), so the item goes with it. Only an explicit on does.
      ...(live && cohort && features?.student_experience_v2 !== true ? [{ to: learnerCohortPath(cohort.id), icon: Layers3, label: 'My cohort' }] : []),
      ...(meetingCohort ? [{ to: `/meetings?cohort_id=${meetingCohort.id}`, icon: CalendarDays, label: 'My meetings' }] : []),
      ...((redesigned || live) && enabled('recordings') && available('recordings') && !alumniOnly ? [{ to: '/recordings', icon: PlayCircle, label: 'Recordings' }] : []),
      ...(available('resources') ? [{ to: '/resources', icon: Link2, label: 'Resources' }] : []),
      ...(enabled('announcements') ? [{ to: cohort ? `/announcements?cohort_id=${cohort.id}` : '/announcements', icon: Bell, label: 'Updates' }] : []),
    ], admin: [],
  }
}
// Reserved disclosure icons stay distinct from every destination icon.
export const moreIcon = Ellipsis
export const adminIcon = Settings
