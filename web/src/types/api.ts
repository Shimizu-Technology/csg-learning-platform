import type { AttendanceSummary } from './attendance'
import type { components } from './api.generated';

// Saved caches and synthetic previews may omit newer metadata; wire schemas stay strict.
type Preview<T, K extends keyof T> = Omit<T, K> & Partial<Pick<T, K>>;

// ─── Shared / reusable types ─────────────────────────────────────────────────

export type User = Omit<components['schemas']['SessionUser'], 'clerk_id'>;

export type CommunityPolicy = components['schemas']['CommunityPolicy'];

export type UserWithMeta = components['schemas']['SessionUser'];

export type InviteState = 'not_sent' | 'queued' | 'sent' | 'failed' | 'expired' | 'accepted';

// Optional UI flags are read by old workspace previews; users endpoints omit them.
export type UserListItem = components['schemas']['UserListItem'] & Partial<Pick<UserSummary, 'is_admin' | 'is_staff'>>;

export type UserSummary = components['schemas']['UserSummary'];

// ─── Curriculum / Content hierarchy ──────────────────────────────────────────

export interface ContentBlock {
  id: number;
  lesson_id: number;
  block_type: string;
  position: number;
  title: string | null;
  body: string | null;
  video_url: string | null;
  solution: string | null;
  filename: string | null;
  submission_type?: string | null;
  effective_submission_type?: string | null;
  submission_type_explicit?: string | null;
  submission_config?: Record<string, unknown>;
  metadata: Record<string, unknown>;
  s3_video_key?: string | null;
  s3_video_content_type?: string | null;
  s3_video_size?: number | null;
  s3_video_duration_seconds?: number | null;
  s3_video_uploaded_at?: string | null;
  s3_video_uploaded_by?: string | null;
}

export type ContentBlockSummary = components['schemas']['ContentBlockSummary'];

export type RubricRating = 'exceeds' | 'meets' | 'developing' | 'redo';

export type RubricCriterion = components['schemas']['RubricCriterion'];

export type Rubric = components['schemas']['Rubric'];

export interface FeedbackSnippet {
  id: number;
  title: string;
  body: string;
  usage_count: number;
  created_by: string;
  can_manage: boolean;
}

export type KnowledgeCheckAttempt = components['schemas']['KnowledgeCheckAttempt'];

export type KnowledgeCheck = components['schemas']['KnowledgeCheck'];

export interface LearningObjective {
  id: number;
  curriculum_id: number;
  code: string;
  title: string;
  description: string | null;
  success_criteria: string;
  position: number;
  active: boolean;
  alignment_count?: number;
}

export type LessonObjective = components['schemas']['LessonObjective'];

export type LessonSummary = components['schemas']['LessonSummary'];

/** Enrollment-scoped permissions supplied by the API; missing permissions never authorize writes. */
export type LearnerCapabilities = components['schemas']['LearnerCapabilities'];

export type LessonDetail = components['schemas']['LessonDetail'];

/** The server's one learner status for a lesson (AS-10). Older payloads omit it. */
export type LearnerLessonStatus = components['schemas']['LearnerLessonStatus'];

export type HelpContextType = components['schemas']['HelpContextType'];
export type HelpContextSource = components['schemas']['HelpContextSource'];
export type HelpCategory = components['schemas']['HelpCategory'];
export type HelpUrgency = components['schemas']['HelpUrgency'];
export type HelpRequestStatus = components['schemas']['HelpRequestStatus'];

export type HelpRequest = components['schemas']['HelpRequest'];
export type HelpRequestReply = components['schemas']['HelpRequestReply'];
export type HelpRequestReplyResponse = components['schemas']['HelpRequestReplyResponse'];

export type AttentionAction = Preview<components['schemas']['AttentionAction'], 'web_handoff'>;

export type AttentionReason = Omit<components['schemas']['AttentionReason'], 'action'> & { action: AttentionAction };

/**
 * A learner's overall standing from the server's one definition (LearnerProgress):
 * steps handed in and whole lessons. Lesson counts are absent from payloads cached
 * before the server sent them.
 */
export type OverallProgress = Preview<NonNullable<components['schemas']['DashboardData']['overall_progress']>, 'completed_lessons' | 'total_lessons'>;

export type StaffAttention = Omit<components['schemas']['StaffAttention'], 'students'> & { students: SupportQueueStudent[] };

export type SupportQueueStudent = Omit<Pick<components['schemas']['SupportQueueStudent'], 'enrollment_id' | 'user_id' | 'cohort_id' | 'full_name' | 'email' | 'cohort_name' | 'progress_percentage' | 'completed_blocks' | 'total_blocks' | 'last_activity_at' | 'help_request_count' | 'urgent_help_count' | 'redo_count' | 'ungraded_count' | 'inactive' | 'active_intervention_id' | 'intervention_status' | 'follow_up_due' | 'recovery_plan_id' | 'recovery_check_in_due' | 'priority'> & Partial<Pick<components['schemas']['SupportQueueStudent'], 'needs_attention' | 'reasons' | 'next_action' | 'released_blocks' | 'released_unfinished_blocks' | 'completed_lessons' | 'total_lessons' | 'status_label'>>, 'reasons' | 'next_action'> & { reasons?: AttentionReason[]; next_action?: AttentionAction | null };

export type InterventionTrigger = 'manual' | 'help_request' | 'redo' | 'ungraded' | 'inactivity' | 'restart' | 'extended_absence' | 'attendance';
export type InterventionSeverity = 'normal' | 'urgent';
export type InterventionStatus = 'open' | 'contacted' | 'waiting_on_student' | 'monitoring' | 'resolved' | 'canceled';
export type InterventionOutcome = 're_engaged' | 'plan_completed' | 'support_resolved' | 'referred' | 'paused' | 'withdrawn' | 'no_change';

export interface InterventionNote {
  id: number;
  body: string;
  author: { id: number; full_name: string };
  created_at: string;
  updated_at: string;
}

export interface Intervention {
  id: number;
  trigger_type: InterventionTrigger;
  severity: InterventionSeverity;
  status: InterventionStatus;
  evidence_snapshot: Record<string, string | number | string[] | Record<string, number>>;
  action_summary: string | null;
  next_follow_up_at: string | null;
  follow_up_due: boolean;
  outcome: InterventionOutcome | null;
  resolution_summary: string | null;
  resolved_at: string | null;
  created_at: string;
  updated_at: string;
  enrollment: {
    id: number;
    status: string;
    student: { id: number; full_name: string; email: string };
    cohort: { id: number; name: string };
  };
  owner_valid?: boolean;
  owner: { id: number; full_name: string };
  created_by: { id: number; full_name: string };
  help_request_id: number | null;
  recovery_plan_id: number | null;
  notes?: InterventionNote[];
  /** Record pages only: the evidence ids that still open, as destinations (L-2.5). */
  evidence_links?: Array<{ key: 'submission_ids' | 'help_request_id' | 'context_id'; id: number; label: string; destination: components['schemas']['RecordDestination'] | null }>;
}

export interface RecoveryPlanCheckIn {
  id: number;
  body: string;
  next_check_in_at: string | null;
  author: { id: number; full_name: string };
  created_at: string;
}

export interface RecoveryPlan {
  id: number;
  source: 'restart' | 'extended_absence' | 'manual';
  status: 'active' | 'completed' | 'canceled';
  target_pace: string;
  required_scope: string;
  optional_scope: string | null;
  check_in_cadence: string;
  next_check_in_at: string;
  last_check_in_at: string | null;
  check_in_due: boolean;
  outcome: string | null;
  completed_at: string | null;
  created_at: string;
  updated_at: string;
  enrollment: Intervention['enrollment'];
  owner_valid?: boolean;
  owner: { id: number; full_name: string };
  created_by: { id: number; full_name: string };
  enrollment_restart_id: number | null;
  intervention_id: number | null;
  check_ins?: RecoveryPlanCheckIn[];
}

export interface SupportQueue {
  generated_at: string;
  summary: { open_help_count: number; acknowledged_help_count: number; urgent_help_count: number; student_count: number; active_intervention_count: number; due_follow_up_count: number; active_recovery_plan_count: number; due_recovery_check_in_count: number };
  help_requests: HelpRequest[];
  recently_resolved: HelpRequest[];
  students: SupportQueueStudent[];
  interventions: Intervention[];
  recovery_plans: RecoveryPlan[];
  /** The lesson or module the help lists are narrowed to (`lesson_id` / `module_id`); name is null outside the viewer's cohorts. */
  help_filter?: { type: 'lesson' | 'module'; id: number; name: string | null } | null;
}

export type ModuleSummary = components['schemas']['ModuleSummary'];

export type ModuleDetail = components['schemas']['ModuleDetail'];

export type CurriculumSummary = components['schemas']['CurriculumSummary'];

export type CurriculumDetail = components['schemas']['CurriculumDetail'];

// ─── Cohort / Enrollment ─────────────────────────────────────────────────────

export interface Announcement {
  unread?: boolean;
  id?: number;
  title: string;
  body: string;
  pinned: boolean;
  published_at?: string | null;
  audience?: 'cohort' | 'global' | 'staff';
  status?: 'draft' | 'published' | 'archived';
  cohort_id?: number | null;
  cohort_name?: string | null;
  read_at?: string | null;
  author?: {
    id: number;
    full_name: string;
    email: string;
  } | null;
  /** When a posted update's title or body last changed; readers see "Edited". */
  edited_at?: string | null;
  edited_by?: { id: number; full_name: string } | null;
  /** The viewer may edit, post or delete it (its author or an admin). */
  can_edit?: boolean;
  /** The viewer may archive this posted update: an admin, or staff on its cohort. */
  can_archive?: boolean;
  /** A scheduled draft's send time; the hourly tick posts it at the first run at or after it (U-3.6). */
  scheduled_for?: string | null;
  /** Why a scheduled send returned to Drafts. */
  schedule_failure?: string | null;
  scheduled_send_push?: boolean;
  /** The zone send times are chosen and shown in (the school's). */
  schedule_time_zone?: string;
  /** Update page only, for staff who manage a posted update: how many of the people it went to have read it. */
  read_summary?: { notified: number; read: number } | null;
  /** School admins only, while the school's cohort email is on: this update's "Also email" state. */
  cohort_email?: components['schemas']['CohortUpdateEmailStatus'];
  created_at?: string;
  updated_at?: string;
}

export type NotificationEntry = components['schemas']['NotificationEntry'];

export type PaginationMeta = components['schemas']['PaginationMeta'];

export type AnnouncementsResponse = components['schemas']['AnnouncementsResponse'];

export type AnnouncementResponse = components['schemas']['AnnouncementResponse'];

export type NotificationsResponse = components['schemas']['NotificationsResponse'];

export type NotificationResponse = components['schemas']['NotificationResponse'];

export type MarkAllNotificationsReadResponse = components['schemas']['MarkAllNotificationsReadResponse'];

export type PushConfigResponse = components['schemas']['PushConfigResponse'];

// Registration returns 200/201 without a JSON body.
export type PushSubscriptionResponse = void;

export type MessageNotificationPreferenceResponse = components['schemas']['MessageNotificationPreferenceResponse'];

export type WebPushNotificationPreferenceResponse = components['schemas']['WebPushNotificationPreferenceResponse'];

export type CableTokenResponse = components['schemas']['CableTokenResponse'];

export type WorkspaceSummary = components['schemas']['WorkspaceSummary'];

export type WorkspaceMember = components['schemas']['WorkspaceMember'];

export type WorkspaceDetail = components['schemas']['WorkspaceDetail'];

export type ChannelSummary = components['schemas']['ChannelSummary'];

export type MessageAttachment = components['schemas']['MessageAttachment'];

export type MessageReaction = components['schemas']['MessageReaction'];

export type ContentReport = components['schemas']['ContentReport'];

export type DataDeletionRequest = components['schemas']['DataDeletionRequest'];

export type BlockedUser = components['schemas']['BlockedUser'];

export type SafetyUserBlock = components['schemas']['SafetyUserBlock'];

export type TeamMember = components['schemas']['TeamMember'];

export type MessageSourceType = components['schemas']['MessageSourceType'];

export type MessageSourceSummary = components['schemas']['MessageSourceSummary'];

export type ChannelMessage = components['schemas']['ChannelMessage'];

export type DirectConversationSummary = components['schemas']['DirectConversationSummary'];

export type ChannelsResponse = components['schemas']['ChannelsResponse'];

export type ChannelResponse = components['schemas']['ChannelResponse'];

export type MessageWindowMeta = components['schemas']['MessageWindowMeta'];

export type MessageResponse = components['schemas']['MessageResponse'];

export interface ChannelMessageEvent {
  event: 'created' | 'updated' | 'deleted';
  channel_id: number | null;
  direct_conversation_id: number | null;
  message: ChannelMessage;
  channel?: ChannelSummary | null;
  direct_conversation?: DirectConversationSummary | null;
}

export interface MessageTypingEvent {
  event: 'typing';
  channel_id: number | null;
  direct_conversation_id: number | null;
  thread_root_id: number | null;
  active: boolean;
  user: Pick<UserSummary, 'id' | 'full_name' | 'avatar_url'>;
}

export type DirectConversationsResponse = components['schemas']['DirectConversationsResponse'];

export type DirectConversationResponse = components['schemas']['DirectConversationResponse'];

export type WorkspacesResponse = components['schemas']['WorkspacesResponse'];

export type WorkspaceResponse = components['schemas']['WorkspaceResponse'];

export type AvailableDirectUsersResponse = components['schemas']['AvailableDirectUsersResponse'];

export type MessageAttachmentPresignResponse = components['schemas']['MessageAttachmentPresignResponse'];

export type MessagePreferenceResponse = components['schemas']['MessagePreferenceResponse'];
export type EditorPreferences = components['schemas']['EditorPreferences'];
export type EditorPreferencesInput = components['schemas']['EditorPreferencesInput'];
export type EditorPreferencesResponse = components['schemas']['EditorPreferencesResponse'];

export type MessageSearchResponse = components['schemas']['MessageSearchResponse'];

export type SubmissionWindowStatus = components['schemas']['SubmissionWindowStatus'];

export type OfficeHourOccurrence = {
  office_hour_id: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['office_hour_id'], undefined>;
  title: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['title'], undefined>;
  description: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['description'], undefined>;
  starts_at: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['starts_at'], undefined>;
  ends_at: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['ends_at'], undefined>;
  meeting_url: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['meeting_url'], undefined>;
  timezone: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['timezone'], undefined>;
  recurrence: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['recurrence'], undefined>;
  event_kind: Exclude<NonNullable<components['schemas']['OfficeHourOccurrence']>['event_kind'], undefined>;
  optional_check_in?: components['schemas']['OfficeHourOccurrence']['optional_check_in'];
};

export interface OfficeHour {
  id: number;
  cohort_id: number;
  title: string;
  description: string | null;
  starts_at: string;
  ends_at: string;
  meeting_url: string;
  timezone: string;
  recurrence: 'once' | 'weekly';
  event_kind: 'office_hours' | 'live_class';
  active: boolean;
  occurrences: OfficeHourOccurrence[];
  attendance_occurrence?: components['schemas']['CohortOfficeHoursResponse']['office_hours'][number]['attendance_occurrence'];
  created_by?: {
    id: number;
    full_name: string;
    email: string;
  } | null;
}

export type WeeklyPlanLessonItem = Preview<components['schemas']['WeeklyPlanLessonItem'], 'review_status' | 'learner_status'>;

export type PersonalPlanLesson = Preview<components['schemas']['PersonalPlanLesson'], 'review_status' | 'learner_status'>;
export type PersonalLearningPlan = Omit<components['schemas']['PersonalLearningPlan'], 'submission_deadlines' | 'next_lesson' | 'milestones'> & { submission_deadlines?: components['schemas']['PersonalLearningPlan']['submission_deadlines']; next_lesson: PersonalPlanLesson | null; milestones: Array<Omit<components['schemas']['PersonalLearningPlan']['milestones'][number], 'lessons'> & { lessons: PersonalPlanLesson[] }> };

export type WeeklyPlan = Omit<components['schemas']['WeeklyPlan'], 'personal_plan' | 'required' | 'optional' | 'redos' | 'recording_catch_up'> & { personal_plan?: PersonalLearningPlan | null; required?: WeeklyPlanLessonItem[]; optional?: WeeklyPlanLessonItem[]; redos?: Array<Preview<NonNullable<components['schemas']['WeeklyPlan']['redos']>[number], 'content_block_id'>>; recording_catch_up?: Array<Preview<NonNullable<components['schemas']['WeeklyPlan']['recording_catch_up']>[number], 'cohort_id'>> };

type CohortSettingsFields = components['schemas']['CohortWorkspaceResponse']['cohort'];
export type ReviewAndGuidedTerms = Pick<CohortSettingsFields, 'guided_access_months' | 'guided_support_weeks' | 'review_sla_business_days'>;

export interface CohortSummary extends Partial<CourseOfferingTerms>, ReviewAndGuidedTerms {
  review_response_time?: string;
  course_delivery?: 'program' | 'guided' | 'self_paced';
  id: number;
  name: string;
  cohort_type: string;
  curriculum_id: number;
  curriculum_name: string;
  start_date: string;
  end_date: string | null;
  github_organization_name: string | null;
  repository_name: string | null;
  requires_github: boolean;
  status: string;
  settings: Record<string, unknown>;
  enrolled_count: number;
  active_count: number;
  announcements: Announcement[];
}

/** Staff attestation per learner per school. No age, birth date or ID; no under-13 value. */
export type StudyHelperReadiness = components['schemas']['StudyHelperReadiness'];
export type StudyHelperReadinessStatus = StudyHelperReadiness['status'];

export interface CohortStudent {
  attendance?: AttendanceSummary;
  /** Present on staff roster reads in an active school; null when not set there. */
  study_helper_readiness?: StudyHelperReadiness | null;
  time_zone?: string;
  invite_state?: InviteState;
  invite_expires_at?: string | null;
  last_seen_at?: string | null;
  /** The one "last active" (learning activity in this cohort), shared with every staff surface. */
  last_active_at?: string | null;
  enrollment_id: number;
  user_id: number;
  full_name: string;
  email: string;
  github_username: string | null;
  status: string;
  enrolled_at: string | null;
  invited_at: string | null;
  joined_at: string | null;
  last_sign_in_at: string | null;
  invite_pending?: boolean;
  invite_delivery_status?: 'not_sent' | 'queued' | 'sent' | 'failed' | 'accepted';
  invite_sent_at?: string | null;
  invite_last_error?: string | null;
  module_assignments: {
    id: number;
    module_id: number;
    module_name: string;
    unlocked: boolean;
    unlock_date_override: string | null;
  }[];
}

export type GithubAccessStatus = 'member' | 'invited' | 'not_invited' | 'username_missing';
export interface GithubAccessResponse {
  organization: string;
  checked_at: string;
  statuses: Record<string, GithubAccessStatus>;
}

export interface CohortModule {
  assigned_enrollment_ids?: components['schemas']['CohortModuleLearning']['assigned_enrollment_ids'];
  completed_lessons?: number;
  total_lessons?: number;
  progress_percentage?: number;
  id: number;
  name: string;
  module_type: string;
  position: number;
  lessons_count: number;
  assigned_count: number;
  assigned: boolean;
  unlocked_count: number;
  accessible_count: number;
  module_start_date: string;
  uses_default_start_date: boolean;
  requires_github?: boolean;
  repository_name?: string;
  week_count?: number;
  submission_windows?: SubmissionWindowStatus[];
}

export interface CohortDetail extends CohortSummary, Pick<CohortSettingsFields, 'grade_progress_csv_available' | 'review_offer' | 'instructor_response_target'> {
  class_setup_available?: boolean;
  study_helper_conversations_available?: boolean;
  features?: Record<string, boolean>;
  instructor_assigned?: boolean;
  students: CohortStudent[];
  modules: CohortModule[];
  uploaded_recordings_count?: number;
  recordings?: Array<{ title: string; url: string; date?: string; description?: string }>;
  class_resources?: Array<{ title: string; url: string; category?: string; description?: string }>;
  office_hours?: OfficeHour[];
  office_hour_occurrences?: OfficeHourOccurrence[];
}

export interface CourseOfferingTerms {
  course_sales?: CohortSettingsFields['course_sales'];
  public_slug?: string | null;
  public_outcomes?: string | null;
  public_duration?: string | null;
  public_prerequisites?: string | null;
  public_preview?: string | null;
  public_title?: string | null;
  public_description?: string | null;
  public_image_url?: string | null;
  public_checkout_enabled: boolean;
  unlisted?: boolean;
  seat_limit?: number | null;
  seats_taken?: number;
  occupied_enrollments_count?: number;
  pending_checkouts_count?: number;
  seats_remaining?: number | null;
  sold_out?: boolean;
  public_price_cents: number | null;
  stripe_price_id: string | null;
  offering_price_verified?: components['schemas']['OfferingPriceVerification'] | null;
  support_instructor_id: number | null;
  self_paced_access_months: number;
  self_paced_support_weeks: number;
  purchase_terms_text?: string | null;
  purchase_terms_version?: string | null;
  review_offer?: components['schemas']['ReviewOffer'];
  instructor_response_target?: string | null;
  course_review_work_marked?: boolean;
  course_review_work_block?: components['schemas']['CourseReviewWorkBlockSummary'] | null;
  offering_readiness: Record<'curriculum_assigned' | 'price_set' | 'price_verified' | 'support_instructor_set' | 'published_content' | 'cohort_active', boolean> & { purchase_terms_set?: boolean; review_response_time_set?: boolean };
}

export type DashboardData = Omit<components['schemas']['DashboardData'], 'user' | 'cohort' | 'modules' | 'action_items' | 'personal_plan' | 'attention' | 'overall_progress'> & { overall_progress?: OverallProgress; user: Pick<components['schemas']['UserSummary'], 'id' | 'full_name' | 'role'>; cohort?: Omit<NonNullable<components['schemas']['DashboardData']['cohort']>, 'announcements'> & { announcements?: Announcement[] }; modules?: Array<Omit<Preview<components['schemas']['StudentDashboardModule'], 'position' | 'completed_lessons' | 'total_lessons'>, 'lessons'> & { lessons: Array<Preview<components['schemas']['StudentDashboardLesson'], 'added_at' | 'release_day' | 'required' | 'review_status' | 'submission_window' | 'learner_status' | 'kind'>> }>; action_items?: Array<Preview<NonNullable<components['schemas']['DashboardData']['action_items']>[number], 'content_block_id' | 'submission_type' | 'cohort_id' | 'submission_window' | 'submissions_closed'>>; personal_plan?: PersonalLearningPlan | null; attention?: StaffAttention };

export interface CohortStudentViewLesson {
  id: number;
  title: string;
  lesson_type: string;
  position: number;
  release_day: number;
  required: boolean;
  unlock_date: string | null;
  available: boolean;
  content_blocks_count: number;
  completion_blocks_count: number;
  requires_submission: boolean;
  submission_type: string;
  submission_window?: SubmissionWindowStatus;
}

export interface CohortStudentViewModule {
  id: number;
  name: string;
  module_type: string;
  position: number;
  assigned: boolean;
  available: boolean;
  module_start_date: string | null;
  repository_name: string | null;
  requires_github: boolean;
  lessons_count: number;
  visible_lessons_count: number;
  locked_lessons_count: number;
  lessons: CohortStudentViewLesson[];
}

export interface CohortStudentView {
  cohort: {
    id: number;
    name: string;
    cohort_type: string;
    status: string;
    start_date: string;
    end_date: string | null;
    curriculum_name: string;
    active_count: number;
    /** The cohort's resolved feature switches. */
    features?: Record<string, boolean>;
  };
  read_only: boolean;
  generated_at: string;
  summary: {
    assigned_modules: number;
    available_modules: number;
    locked_modules: number;
    total_lessons: number;
    visible_lessons: number;
    locked_lessons: number;
  };
  modules: CohortStudentViewModule[];
  dashboard: DashboardData;
  weekly_plan?: WeeklyPlan | null;
  announcements: Announcement[];
  resources: Array<{ id: number; title: string; url: string; category: string; description: string | null }>;
  office_hours?: OfficeHourOccurrence[];
  recordings: {
    uploaded_count: number;
    legacy_count: number;
    items: Array<{
      id: number | string;
      title: string;
      description: string | null;
      source: 'uploaded' | 'youtube' | 'vimeo' | 'loom' | 'direct' | 'external';
      url?: string;
      date?: string | null;
      recorded_date?: string | null;
      duration_display?: string | null;
    }>;
  };
}

export interface EnrollmentSummary {
  id: number;
  user_id: number;
  cohort_id: number;
  user_name: string;
  user_email: string;
  status: string;
  enrolled_at: string | null;
  completed_at: string | null;
  module_assignments: {
    id: number;
    module_id: number;
    module_name: string;
    unlocked: boolean;
    unlock_date_override: string | null;
  }[];
  total_blocks?: number;
  completed_blocks?: number;
  progress_percentage?: number;
}

export interface ModuleAssignment {
  id: number;
  enrollment_id: number;
  module_id: number;
  module_name: string;
  module_type: string;
  unlocked: boolean;
  unlock_date_override: string | null;
  created_at: string;
  updated_at: string;
}

export interface LessonAssignment {
  id: number;
  enrollment_id: number;
  lesson_id: number;
  lesson_title: string;
  unlocked: boolean;
  unlock_date_override: string | null;
  created_at: string;
  updated_at: string;
}

// ─── Submissions / Progress ──────────────────────────────────────────────────

export type SubmissionBrief = components['schemas']['SubmissionBrief'];

export type GithubIssueDelivery = components['schemas']['GithubIssueDelivery'];

export type SubmissionGradeSuggestion = components['schemas']['SubmissionGradeSuggestion'];

export type Submission = components['schemas']['Submission'];

export type GithubCheckRun = components['schemas']['GithubCheckRun'];

export type GithubChecks = components['schemas']['GithubChecks'];

export type ProgressEntry = components['schemas']['ProgressEntry'];

// ─── Recordings / Resources ──────────────────────────────────────────────────

export type RecordingEntry = components['schemas']['RecordingEntry'];

export type RecordingItem = components['schemas']['RecordingItem'];

export interface ResourceEntry {
  id: number | string;
  title: string;
  url: string;
  category: string;
  description: string | null;
  download_id?: number;
  curriculum_id?: number;
  filename?: string;
  file_size?: number;
  ready?: boolean;
}

// First-class recording library entries (returned by /api/v1/cohorts/:id/recordings)
export type S3RecordingWatchProgress = components['schemas']['S3RecordingWatchProgress'];

export type S3Recording = components['schemas']['S3Recording'];

export type CohortRecordingsResponse = components['schemas']['CohortRecordingsResponse'];

export type RecordingResponse = components['schemas']['RecordingResponse'];

// ─── Watch progress ──────────────────────────────────────────────────────────

export type WatchProgressUpdate = components['schemas']['WatchProgressUpdate'];

export type WatchProgressUpdateResponse = components['schemas']['WatchProgressUpdateResponse'];

export type VideoProgressEntry = components['schemas']['VideoProgressEntry'];

export type VideoStreamResponse = components['schemas']['VideoStreamResponse'];

export type VideoProgressResponse = components['schemas']['VideoProgressResponse'];

// Per-recording progress row used by the cohort watch-progress matrix.
export interface CohortWatchProgressRow {
  recording_id: number;
  progress_percentage: number;
  completed: boolean;
  total_watched_seconds: number;
}

export interface CohortWatchProgressStudent {
  user_id: number;
  full_name: string;
  recordings: CohortWatchProgressRow[];
}

export interface CohortWatchProgressResponse {
  recordings: { id: number; title: string; duration_seconds: number | null }[];
  students: CohortWatchProgressStudent[];
}

// Per-video progress row used by the cohort lesson-video matrix.
export interface CohortLessonVideoProgressRow {
  content_block_id: number;
  progress_percentage: number;
  completed: boolean;
  total_watched_seconds: number;
}

export interface CohortLessonVideoProgressStudent {
  user_id: number;
  full_name: string;
  videos: CohortLessonVideoProgressRow[];
}

export interface CohortLessonVideoProgressResponse {
  videos: {
    id: number;
    title: string;
    lesson_title: string;
    module_title: string;
    duration_seconds: number | null;
  }[];
  students: CohortLessonVideoProgressStudent[];
}

// Per-student watch progress (cohort recordings).
export interface StudentRecordingProgress {
  recording_id: number;
  recording_title: string;
  cohort_id: number;
  cohort_name: string;
  last_position_seconds: number;
  total_watched_seconds: number;
  duration_seconds: number | null;
  progress_percentage: number;
  completed: boolean;
  last_watched_at: string | null;
}

export interface StudentWatchProgressResponse {
  watch_progresses: StudentRecordingProgress[];
}

// Per-student watch progress (in-lesson S3 video blocks).
export interface StudentLessonVideoProgress {
  content_block_id: number;
  title: string;
  lesson_title: string;
  module_title: string;
  cohort_id: number;
  cohort_name: string;
  duration_seconds: number | null;
  last_position_seconds: number;
  total_watched_seconds: number;
  progress_percentage: number;
  completed: boolean;
  completed_at: string | null;
  last_watched_at: string | null;
}

export interface StudentLessonVideoProgressResponse {
  lesson_videos: StudentLessonVideoProgress[];
}

export interface ReorderRecordingsResponse {
  recordings: S3Recording[];
}

// ─── Session ─────────────────────────────────────────────────────────────────

export type SessionEnrollment = components['schemas']['SessionEnrollment'];

export type ProfileEnrollment = components['schemas']['ProfileEnrollment'];

export type UserEnrollment = components['schemas']['UserEnrollment'];

// ─── Student progress (admin) ────────────────────────────────────────────────

export interface StudentProgressBlock {
  id: number;
  title: string;
  block_type: string;
  position: number;
  status: string;
  completed_at: string | null;
  submission: {
    id: number;
    grade: string | null;
    feedback: string | null;
    submitted_at: string;
    graded_at: string | null;
  } | null;
}

export interface StudentProgressLesson {
  submitted_without_review?: boolean;
  review_status?: 'awaiting_review' | 'redo_requested' | 'reviewed' | null;
  submission_window?: SubmissionWindowStatus;
  id: number;
  title: string;
  lesson_type: string;
  position: number;
  release_day: number;
  required: boolean;
  assigned?: boolean;
  available: boolean;
  unlock_date: string | null;
  total_blocks: number;
  completed_blocks: number;
  completed: boolean;
  learner_status?: LearnerLessonStatus | null;
  lesson_assignment: {
    id: number;
    unlocked: boolean;
    unlock_date_override: string | null;
  } | null;
  blocks: StudentProgressBlock[];
}

export interface StudentProgressModule {
  id: number;
  name: string;
  module_type: string;
  position: number;
  total_blocks: number;
  completed_blocks: number;
  progress_percentage: number;
  completed_lessons?: number;
  total_lessons?: number;
  lessons: StudentProgressLesson[];
}

export type StudentCommunication = components['schemas']['StudentCommunicationResponse']['communication'];

/** Compatibility view model; the complete current wire contract is StudentWorkspaceProgressResponse. */
export interface StudentProgressResponse {
  review_offer?: components['schemas']['ReviewOffer'];
  instructor_response_target?: string | null;
  review_response_time?: string;
  course_certificate?: components['schemas']['StaffCourseCertificate'];
  can_message?: boolean
  weekly_plan?: WeeklyPlan | null;
  personal_plan?: PersonalLearningPlan | null;
  /** The server's one next step (LearnerProgress). */
  continue_lesson?: { id: number; title: string } | null;
  /** The status staff see for this learner on the Students list, Today and peek cards. */
  status?: components['schemas']['StudentWorkspaceStatus'] | null;
  enrollments?: components['schemas']['StudentWorkspaceEnrollment'][];
  media_summary?: components['schemas']['StudentMediaSummary'];
  enrollment: {
    restart_version?: string | null;
    first_opened_at?: string | null;
    id: number;
    status: string;
    access_expires_at?: string | null;
    support_expires_at?: string | null;
    /** Present only for cohorts that set learner reminders themselves (W9.3): true while they send them. */
    learner_nudges_enabled?: boolean;
    module_assignments: {
      id: number;
      module_id: number;
      module_name: string;
      module_type: string;
      unlocked: boolean;
      unlock_date_override: string | null;
      available: boolean;
      next_unlock_date: string | null;
    }[];
  };
  user: {
    id: number;
    full_name: string;
    email: string;
    github_username: string | null;
    avatar_url: string | null;
    last_sign_in_at: string | null;
    last_seen_at: string | null;
    last_active_at?: string | null;
  };
  cohort: { id: number; name: string; start_date: string; status: string; course_delivery?: 'program' | 'guided' | 'self_paced' };
  learning_evidence_scope?: {
    kind: 'curriculum' | 'enrollment';
    curriculum_id: number;
    curriculum_name: string;
    enrollment_count: number;
    shared_across_enrollments: boolean;
  };
  overall_progress: OverallProgress;
  modules: StudentProgressModule[];
  recent_activity: {
    content_block_id: number;
    block_title: string;
    block_type: string;
    completed_at: string;
  }[];
}

export type LearningEvidenceStatus = 'demonstrated' | 'developing' | 'needs_revision' | 'not_evidenced';

export interface LearningEvidenceItem {
  lesson_title?: string;
  module_name?: string;
  id: string;
  kind: 'rubric_criterion' | 'aligned_submission' | 'knowledge_check';
  state: string;
  label: string;
  value: string;
  occurred_at: string;
  submission_id?: number;
  knowledge_check_id?: number;
  attempt_id?: number;
  attempt_count?: number;
  content_block_id: number;
  lesson_id: number;
  module_id: number;
  current_submission: boolean;
  github_checks: Pick<GithubChecks['summary'], 'total' | 'passed' | 'failed' | 'pending'> | null;
}

export interface LearningInsightStudent {
  enrollment_id: number;
  user: { id: number; full_name: string; email: string };
  status: LearningEvidenceStatus;
  evidence_count: number;
  last_evidence_at: string | null;
  evidence: LearningEvidenceItem[];
}

export interface LearningInsightObjective {
  id: number;
  code: string;
  title: string;
  description: string | null;
  success_criteria: string;
  demonstrated_count: number;
  learner_count: number;
  demonstrated_percentage: number;
  status_counts: Record<LearningEvidenceStatus, number>;
  students: LearningInsightStudent[];
}

export interface LearningRevisionPattern {
  content_block: { id: number; title: string };
  lesson: { id: number; title: string };
  module: { id: number; name: string };
  objective_ids: number[];
  learners_with_work: number;
  affected_learner_count: number;
  open_redo_count: number;
  redo_percentage: number;
  repeat_attempt_count: number;
  failed_check_count: number;
  records: Array<{
    submission_id: number;
    user: { id: number; full_name: string };
    grade: string | null;
    attempt_count: number;
    github_checks: Pick<GithubChecks['summary'], 'total' | 'passed' | 'failed' | 'pending'>;
    updated_at: string;
  }>;
}

export interface LearningInsights {
  generated_at: string;
  evidence_scope: { kind: 'curriculum' | 'enrollment'; curriculum_id: number; curriculum_name: string; completion_and_watch_time_excluded: boolean };
  cohort: { id: number; name: string };
  summary: {
    objective_count: number;
    learner_count: number;
    demonstrated_count: number;
    developing_count: number;
    needs_revision_count: number;
    not_evidenced_count: number;
    open_redo_count: number;
    revision_pattern_count: number;
  };
  rule: {
    version: string;
    demonstrated: string;
    needs_revision: string;
    developing: string;
    not_evidenced: string;
    automation_boundary: string;
  };
  objectives: LearningInsightObjective[];
  revision_patterns: LearningRevisionPattern[];
}

export interface LearningInsightsResponse { learning_insights: LearningInsights }
export type GithubChecksResponse = components['schemas']['GithubChecksResponse'];

// ─── API Response wrappers ───────────────────────────────────────────────────

export type SessionResponse = components['schemas']['SessionResponse'];
export type SelectableSchool = components['schemas']['SelectableSchool'];

export type DashboardResponse = { dashboard: DashboardData };

export type WeeklyPlanResponse = components['schemas']['WeeklyPlanResponse'];
export type CourseOutline = components['schemas']['CourseOutline'];
export type CourseOutlineGroup = components['schemas']['CourseOutlineGroup'];
export type CourseOutlineLesson = components['schemas']['CourseOutlineLesson'];
export type CourseOutlineResponse = components['schemas']['CourseOutlineResponse'];
export type LessonKind = components['schemas']['LessonKind'];
/** The redesigned student Today (W8 PR 8.2), sent only when the cohort's new student experience is on. */
export type StudentToday = components['schemas']['StudentToday'];
export type StudentTodayNeedsYou = StudentToday['needs_you']['items'][number];
export type MyWork = components['schemas']['MyWork'];
export type MyWorkItem = components['schemas']['MyWorkItem'];
export type MyWorkResponse = components['schemas']['MyWorkResponse'];

export type ProfileResponse = components['schemas']['ProfileResponse'];

export type ProfileUpdateResponse = components['schemas']['ProfileUpdateResponse'];

export type ModuleResponse = components['schemas']['ModuleResponse'];

export type LessonResponse = components['schemas']['LessonResponse'];
export type LessonBlockEditorResponse = components['schemas']['LessonBlockEditorResponse'];
export type LessonBlockEditorInput = components['schemas']['LessonBlockEditorInput'];
export type LessonBlockInput = components['schemas']['LessonBlockInput'];
export type BlockLearnerActivity = components['schemas']['BlockLearnerActivity'];
export type LessonEditorContext = components['schemas']['LessonEditorContext'];

/** Where a curriculum, module or lesson is used (staff record pages, L-3.2 / L-5). */
export type RecordUsageResponse = components['schemas']['RecordUsageResponse'];
export type CurriculumUsage = components['schemas']['CurriculumUsage'];
export type ModuleUsage = components['schemas']['ModuleUsage'];
export type LessonUsage = components['schemas']['LessonUsage'];
export type CurriculumUsageCohort = components['schemas']['CurriculumUsageCohort'];
export type ModuleUsageCohort = components['schemas']['ModuleUsageCohort'];
export type LessonUsageCohort = components['schemas']['LessonUsageCohort'];
export type UsageLessonRef = components['schemas']['UsageLessonRef'];
export type RecordDetailResponse = components['schemas']['RecordDetailResponse'];
export type RecordDetailPerson = components['schemas']['RecordDetailPerson'];
export type RecordDetailCohort = components['schemas']['RecordDetailCohort'];
export type RecordingDetail = components['schemas']['RecordingDetail'];
export type OfficeHourDetail = components['schemas']['OfficeHourDetail'];
export type PrivateMeetingDetail = components['schemas']['PrivateMeetingDetail'];
export type LearningPlanDetail = components['schemas']['LearningPlanDetail'];
export type ChannelDetail = components['schemas']['ChannelDetail'];
export type RubricDetail = components['schemas']['RubricDetail'];
export type ActivityEventDetail = components['schemas']['ActivityEventDetail'];
export type RecoveryPlanDetail = components['schemas']['RecoveryPlanDetail'];
export type ContentReportDetail = components['schemas']['ContentReportDetail'];
export type OfferingDetail = components['schemas']['OfferingDetail'];
export type PersonSafety = components['schemas']['PersonSafety'];
export type TeamMemberWorkload = components['schemas']['TeamMemberWorkload'];
export type LessonEditAccess = components['schemas']['LessonEditAccess'];
export type LessonEditGrant = components['schemas']['LessonEditGrant'];
export type CurriculumCopyPreview = components['schemas']['CurriculumCopyPreview'];
export type CurriculumCopyPreviewResponse = components['schemas']['CurriculumCopyPreviewResponse'];
export type CurriculumCopyResponse = components['schemas']['CurriculumCopyResponse'];
export type LessonMoveImpact = components['schemas']['LessonMoveImpact'];
export type LessonMoveResult = components['schemas']['LessonMoveResult'];

export type HelpRequestsResponse = components['schemas']['HelpRequestsResponse'];

export type HelpRequestResponse = components['schemas']['HelpRequestResponse'];

export interface SupportQueueResponse {
  support_queue: SupportQueue;
}

export interface InterventionsResponse {
  interventions: Intervention[];
}

export interface InterventionResponse {
  intervention: Intervention;
}

export interface RecoveryPlansResponse {
  recovery_plans: RecoveryPlan[];
}

export interface RecoveryPlanResponse {
  recovery_plan: RecoveryPlan;
}

export type SubmissionsListResponse = components['schemas']['SubmissionsListResponse'];
export type GradingQueueItem = components['schemas']['GradingQueueItem'];
export type BatchReview = components['schemas']['BatchReviewResponse'];
export type BatchReviewExercise = components['schemas']['BatchReviewExercise'];
export type BatchReviewSubmission = components['schemas']['BatchReviewSubmission'];
export type BatchGradeSkippedItem = components['schemas']['BatchGradeSkippedItem'];
export type GradingQueueResponse = components['schemas']['GradingQueueResponse'];
export type GradingQueueOption = components['schemas']['GradingQueueOption'];
export type GradingQueueModuleGrid = components['schemas']['GradingQueueModuleGrid'];

export type SubmissionResponse = components['schemas']['SubmissionResponse'];

export type ProgressListResponse = components['schemas']['ProgressListResponse'];

export type ProgressUpdateResponse = components['schemas']['ProgressUpdateResponse'];

export type RecordingsResponse = components['schemas']['RecordingsResponse'];

export interface ResourcesResponse {
  resources: ResourceEntry[];
}

export type UsersListResponse = Omit<components['schemas']['UsersListResponse'], 'users'> & { users: UserListItem[] };

export type UserDetailResponse = components['schemas']['UserDetailResponse'];

export type UserUpdateResponse = components['schemas']['UserUpdateResponse'];

export type CurriculaListResponse = components['schemas']['CurriculaListResponse'];

export type CurriculumResponse = components['schemas']['CurriculumResponse'];

export interface CohortsListResponse {
  cohorts: CohortSummary[];
}

export interface CohortResponse {
  cohort: CohortDetail;
}

export interface AccessibleCohort {
  available_features?: { recordings: boolean; resources: boolean };
  private_meetings_enabled?: boolean;
  has_upcoming_private_meeting?: boolean;
  curriculum_id?: number;
  review_response_time?: string;
  course_delivery?: 'program' | 'guided' | 'self_paced';
  capabilities?: LearnerCapabilities;
  features?: Record<string, boolean>;
  id: number;
  name: string;
  status: string;
  cohort_type: string;
  curriculum_name: string;
  workspace_id: number | null;
  enrollment_status?: string | null;
}

export interface AccessibleCohortsResponse {
  cohorts: AccessibleCohort[];
}

export interface CohortHomeStudent {
  user_id: number;
  enrollment_id: number;
  full_name: string;
  email: string;
  status: string;
  invited_at: string | null;
  joined_at: string | null;
  invite_delivery_status: 'not_sent' | 'queued' | 'sent' | 'failed' | 'accepted';
  progress_percentage: number;
  ungraded_count: number;
  redo_count: number;
  assigned_module_count?: number;
  last_seen_at: string | null;
}

export interface CohortHome {
  attention?: StaffAttention;
  cohort: {
    id: number;
    name: string;
    status: string;
    cohort_type?: string;
    curriculum_name: string;
    start_date: string | null;
    end_date: string | null;
    workspace_id: number | null;
  };
  permissions?: {
    can_manage_roster: boolean;
    can_manage_schedule: boolean;
    can_manage_learning_schedule: boolean;
    can_grade: boolean;
    can_announce: boolean;
  };
  counts?: {
    invited: number;
    joined: number;
    active_students: number;
    ungraded: number;
    redos: number;
    open_help: number;
    without_modules?: number;
  };
  students?: CohortHomeStudent[];
  upcoming_events: Array<{
    id: number | string;
    title: string;
    starts_at: string;
    ends_at?: string | null;
    timezone?: string;
    event_kind?: 'office_hours' | 'live_class';
    meeting_url?: string | null;
  }>;
  recent_announcements: Array<{ id: number; title: string; published_at: string | null; pinned: boolean }>;
  own_progress_percentage?: number;
}

export interface CohortHomeResponse {
  home: CohortHome;
}

export type CohortInstructorAssignment = components['schemas']['CohortInstructorAssignment'];
export type CohortInstructorAssignmentsResponse = components['schemas']['CohortInstructorAssignmentsResponse'];
export type CohortInstructorAssignmentResponse = components['schemas']['CohortInstructorAssignmentResponse'];

export interface CohortStudentViewResponse {
  student_view: CohortStudentView;
}

export interface SubmissionWindowsResponse {
  submission_windows: SubmissionWindowStatus[];
}

export interface OfficeHoursResponse {
  office_hours: OfficeHour[];
  upcoming: OfficeHourOccurrence[];
}

export interface OfficeHourResponse {
  office_hour: OfficeHour;
}

export interface PrivateMeetingSlot {
  instructor_time_zone?: string | null;
  id: number;
  starts_at: string;
  ends_at: string;
  instructor_id: number;
  instructor_name: string;
  available: boolean;
}

export interface PrivateMeetingBooking {
  instructor_time_zone?: string | null;
  id: number;
  cohort_id: number;
  student_name?: string;
  student_id?: number;
  instructor_name: string;
  starts_at: string;
  ends_at: string;
  zoom_url: string | null;
  status: string;
  week_number: number;
  reschedule_count: number;
}

export interface PrivateMeetingCohort {
  timezone?: string;
  duration_minutes?: number;
  id: number;
  name: string;
  start_date: string;
  end_date: string | null;
  instructor_id?: number;
  instructor_name: string;
  message_instructor_id?: number | null;
  message_instructor_name?: string | null;
  booking_enabled?: boolean;
  weeks: number;
  reschedule_cutoff_hours: number;
  max_student_changes: number;
  bookable_week_numbers: number[];
  bookings: PrivateMeetingBooking[];
  slots: PrivateMeetingSlot[];
}

export type StaffPrivateMeetingCohort = components['schemas']['StaffPrivateMeetingCohort'];
export type StaffMeetingOtherCohort = components['schemas']['StaffMeetingOtherCohort'];
export type StaffContact = components['schemas']['StaffContact'];

export interface PrivateMeetingsResponse {
  cohorts: PrivateMeetingCohort[];
}

export type StaffPrivateMeetingsResponse = components['schemas']['StaffPrivateMeetingsResponse'];

export interface PrivateMeetingResponse {
  booking: PrivateMeetingBooking;
}

export interface PrivateMeetingSlotResponse {
  slot: PrivateMeetingSlot;
}

export interface EnrollmentsListResponse {
  enrollments: EnrollmentSummary[];
}

export interface EnrollmentResponse {
  enrollment: EnrollmentSummary;
  invitation?: {
    status: 'not_sent' | 'queued' | 'sent' | 'failed' | 'accepted' | 'not_needed';
    error: string | null;
  };
}

export interface ModuleAssignmentsListResponse {
  module_assignments: ModuleAssignment[];
}

export interface ModuleAssignmentResponse {
  module_assignment: ModuleAssignment;
}

export interface LessonAssignmentsListResponse {
  lesson_assignments: LessonAssignment[];
}

export interface LessonAssignmentResponse {
  lesson_assignment: LessonAssignment;
}

export interface ContentBlockResponse {
  content_block: ContentBlock;
}

export interface ContentBlocksListResponse {
  content_blocks: ContentBlock[];
}
export type ActivityDestination = components['schemas']['ActivityDestination'];

export type ActivityEvent = components['schemas']['ActivityEvent'];

export type ActivityEventsResponse = components['schemas']['ActivityEventsResponse'];

export type MessageDestination = components['schemas']['MessageDestination'];
export interface ThreadWindowOptions {
  around_message_id?: number;
  before_message_id?: number;
  after_message_id?: number;
  message_limit?: number;
}

export type LearningPlanInput = Omit<components['schemas']['LearningPlanSnapshot'], 'source' | 'pace_weeks'> & { lock_version?: number };
export type LearningPlanManagement = components['schemas']['LearningPlanManagement'];
export type LearningPlanEditorLesson = components['schemas']['LearningPlanEditorLesson'];
export type PersonalPace = components['schemas']['PersonalPace'];
export type PersonalPaceResponse = components['schemas']['PersonalPaceResponse'];
export type PersonalPaceUpdateRequest = components['schemas']['PersonalPaceUpdateRequest'];

export type AgentPostingToken = components['schemas']['AgentPostingToken'];
export type SchoolSending = components['schemas']['SchoolSending'];
export type SchoolSendHold = components['schemas']['SchoolSendHold'];

export type StudentLibraryRecording = components['schemas']['StudentLibraryRecording'];

export type VideoProgressInput = components['schemas']['VideoProgressInput'];
export type WatchProgressInput = components['schemas']['WatchProgressInput'];

// Local optimistic messages and persisted failed sends predate server-only metadata.
export type MessageView = Omit<ChannelMessage, 'blocked' | 'reply_count' | 'sent_via_label' | 'source' | 'author'> & Partial<Pick<ChannelMessage, 'blocked' | 'reply_count' | 'sent_via_label' | 'source'>> & { author: ChannelMessage['author'] & { email?: string } };

// User discovery can be populated by session summaries or users#index (which omits role flags).
export type DirectoryUserSummary = Omit<UserSummary, 'is_admin' | 'is_staff'> & Partial<Pick<UserSummary, 'is_admin' | 'is_staff'>>;

export type InstructorTodayData = components['schemas']['InstructorToday'];

/** What a course package import reaches (L-3.2): the curriculum it updates and the cohorts and offerings using it. */
export type CoursePackagePreview = components['schemas']['CoursePackagePreview'];
export type CoursePackageCurriculum = components['schemas']['CoursePackageCurriculum'];
export type CoursePackageCohort = components['schemas']['CoursePackageCohort'];

export type LearnerExtension = components['schemas']['LearnerExtension'];
export type LearnerExtensionInput = components['schemas']['LearnerExtensionInput'];
export type LearnerNudge = components['schemas']['LearnerNudge'];
export type LearnerNudgesResponse = components['schemas']['LearnerNudgesResponse'];

export type ReleaseCommunications = components['schemas']['ReleaseCommunications'];
export type ReleaseCommunicationsDelivery = components['schemas']['ReleaseCommunicationsDelivery'];
export type ReleaseCommunicationsUpcomingRelease = components['schemas']['ReleaseCommunicationsUpcomingRelease'];
export type CohortReleaseCommunicationsResponse = components['schemas']['CohortReleaseCommunicationsResponse'];

export type QuietWindow = { days: number[]; start_time: string; end_time: string; ends_next_day: boolean }

export type CalendarSubscriptionStatus = components['schemas']['CalendarSubscriptionStatus'];
export type CalendarSubscriptionLink = components['schemas']['CalendarSubscriptionLink'];

export type LearningSkipDateItem = components['schemas']['LearningSkipDateItem'];
export type LearningSkipDateCohortProjection = components['schemas']['LearningSkipDateCohortProjection'];
export type LearningSkipDateModuleProjection = components['schemas']['LearningSkipDateModuleProjection'];
export type LearningSkipDateConflict = components['schemas']['LearningSkipDateConflict'];
export type LearningSkipDateShorteningWarning = components['schemas']['LearningSkipDateShorteningWarning'];
export type LearningSkipDateSummary = components['schemas']['LearningSkipDateSummary'];
export type LearningSkipDatesIndexResponse = components['schemas']['LearningSkipDatesIndexResponse'];
export type LearningSkipDatesPreviewResponse = components['schemas']['LearningSkipDatesPreviewResponse'];
export type LearningSkipDatesApplyResponse = components['schemas']['LearningSkipDatesApplyResponse'];

export type AiPublicDisclosure = components['schemas']['AiPublicDisclosure'];
export type AiPublicDisclosuresResponse = components['schemas']['AiPublicDisclosuresResponse'];
