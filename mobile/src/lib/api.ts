import type {
  components,
  operations,
} from './api.generated';
import {
  brand,
} from './brand';
import {
  clearMaintenanceStateIfEpoch,
  DEFAULT_MAINTENANCE_MESSAGE,
  getMaintenanceEpoch,
  getMaintenanceState,
  isMaintenanceErrorPayload,
  maintenanceMessageFromPayload,
  maintenanceRetryAfterSeconds,
  recordActiveMaintenanceHeader,
  setMaintenanceState,
} from './maintenance-mode';
import {
  normalizeSchoolSlug,
  parseSelectableSchools,
  SCHOOL_ACTION_UNAVAILABLE_CODE,
  SCHOOL_ACTION_UNAVAILABLE_MESSAGE,
  SCHOOL_SELECTOR_HEADER,
  type SelectableSchool,
} from './school-context';
import type {
  PrivateMeetingBooking,
  PrivateMeetingsResponse,
} from './private-meetings';
import type {
  MessageDestination,
  ThreadWindowOptions,
  ActivityEventsResponse,
  AccessibleCohort,
  CohortHome,
  CohortOfficeHour,
  Announcement,
  AppNotification,
  FeedbackSnippet,
  MessageEvent,
  MobilePushConfig,
  PaginationMeta,
  ProfilePayload,
  LearningResource,
  LessonDetail,
  LessonEditorInput,
  RecordingItem,
  ContentVideoProgress,
  ProgressEntry,
  PushConfig,
  StaffDashboard,
  StaffCurriculum,
  StaffCurriculumSummary,
  StaffVideoProgress,
  StudentProgressDetail,
  StudentDashboard,
  Submission,
  SubmissionInput,
  UploadAttachmentInput,
  UserSummary,
  VideoProgressInput,
  WatchProgress,
  WeeklyPlan,
  HelpCategory,
  HelpContextSource,
  HelpContextType,
  HelpRequest,
  HelpRequestReply,
  HelpUrgency,
  SupportQueue,
  Intervention,
  InterventionOutcome,
  InterventionStatus,
  ContentReport,
  CurriculumModuleInput,
  ExerciseCreateInput,
  LearningObjective,
  LearningObjectiveCreateInput,
  Rubric,
  RubricCreateInput,
} from './types';
import {
  fetch as expoFetch,
} from 'expo/fetch';
import {
  File,
} from 'expo-file-system';
import * as LegacyFileSystem from 'expo-file-system/legacy';
import type {
  VoiceSurface,
} from './analytics';

export type StudentContextEnrollment = components['schemas']['UserEnrollment'];

export type TokenGetter = (options?: { skipCache?: boolean }) => Promise<string | null>;

const API_URL = (process.env.EXPO_PUBLIC_API_URL || 'http://localhost:3000').replace(/\/$/, '');
const EDITOR_VIDEO_COMPLETION_PATH = '/api/v1/video_upload_complete';
const RETRYABLE = new Set([429, 500, 502, 503, 504]);
// Active ZIP export directories (downloading or open in the share sheet) are
// excluded from pruning; Android post-share retention begins when sharing ends.
const activeZipExportDirs = new Set<string>();
const retainedZipExportAt = new Map<string, number>();

function zipExportEntryName(directory: string): string {
  const trimmed = directory.replace(/\/+$/, '');
  const idx = trimmed.lastIndexOf('/');
  return idx >= 0 ? trimmed.slice(idx + 1) : trimmed;
}

export class ApiError extends Error {
  constructor(
    message: string,
    readonly status?: number,
    readonly code?: string,
    readonly schools?: SelectableSchool[],
    readonly retryAfter?: number,
    readonly endsAt?: string | null,
  ) {
    super(message);
  }
}

type ApiErrorPayload = {
  error?: string;
  message?: string;
  retry_after?: number;
  ends_at?: string | null;
  errors?: string[];
  code?: string;
  schools?: unknown;
  available_schools?: unknown;
};

function apiErrorFromPayload(payload: ApiErrorPayload, status: number, retryAfterHeader?: string | null): ApiError {
  if (isMaintenanceErrorPayload(payload, status)) {
    const retryAfter = maintenanceRetryAfterSeconds(retryAfterHeader, payload.retry_after);
    const endsAt = typeof payload.ends_at === 'string' ? payload.ends_at : null;
    setMaintenanceState({
      active: true,
      message: typeof payload.message === 'string' ? payload.message : DEFAULT_MAINTENANCE_MESSAGE,
      endsAt,
      retryAfter: retryAfter ?? null,
    });
    const message = maintenanceMessageFromPayload(payload);
    return new ApiError(message, status, 'maintenance', undefined, retryAfter, endsAt);
  }
  const schools = parseSelectableSchools(payload.schools ?? payload.available_schools);
  const rawMessage = payload.error || payload.errors?.join(', ') || `Request failed (${status})`;
  const message = payload.code === SCHOOL_ACTION_UNAVAILABLE_CODE
    && (!payload.error || payload.error === 'School access is unavailable for this action')
    ? SCHOOL_ACTION_UNAVAILABLE_MESSAGE
    : rawMessage;
  return new ApiError(message, status, payload.code, schools.length ? schools : undefined);
}

type MessageInput = {
  body: string;
  parent_message_id?: number | null;
  client_message_id?: string;
  mention_user_ids?: number[];
  attachments?: UploadAttachmentInput[];
  send_push?: boolean;
};

type ConversationOptions = {
  message_limit?: number;
  around_message_id?: number;
  before_message_id?: number;
  after_message_id?: number;
};

function queryString(values: Record<string, string | number | boolean | null | undefined>) {
  const query = Object.entries(values)
    .filter(([, value]) => value !== undefined && value !== null && value !== '')
    .map(([key, value]) => `${encodeURIComponent(key)}=${encodeURIComponent(String(value))}`)
    .join('&');
  return query ? `?${query}` : '';
}

export class CsgApi {
  constructor(private readonly getToken: TokenGetter) {}

  private cohortContextReadOnly = false;
  private schoolSlug: string | null = null;
  setCohortContextReadOnly(readOnly: boolean) { this.cohortContextReadOnly = readOnly; }
  setSchoolSlug(slug: string | null) { this.schoolSlug = normalizeSchoolSlug(slug); }
  getSchoolSlug() { return this.schoolSlug; }
  private schoolHeaders(): Record<string, string> {
    return this.schoolSlug ? { [SCHOOL_SELECTOR_HEADER]: this.schoolSlug } : {};
  }
  private requireWritableContext() {
    if (this.cohortContextReadOnly) throw new ApiError('Saved cohort is read-only. Reconnect to refresh access before saving changes.', undefined, 'stale_cohort_context');
  }

  async request<T>(path: string, init: RequestInit = {}, attempt = 0, timeoutMs = 12_000,
    parse: (response: Response) => Promise<T> = (response) => response.json() as Promise<T>): Promise<T> {
    // Session, school membership, and device operations can be independent
    // of a selected cohort's access.
    if (init.method && !['GET', 'HEAD', 'OPTIONS'].includes(init.method.toUpperCase()) &&
        path !== '/api/v1/sessions' && path !== '/api/v1/observer_acknowledgement/accept' &&
        path !== '/api/v1/cohort_email_preference' &&
        path.split('?')[0] !== '/api/v1/mobile_push_tokens') this.requireWritableContext();
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), timeoutMs);
    const cancel = () => controller.abort();
    init.signal?.addEventListener('abort', cancel, { once: true });
    if (init.signal?.aborted) cancel();
    try {
      const token = await this.getToken({ skipCache: attempt > 0 });
      const maintenanceEpoch = getMaintenanceEpoch();
      const response = await fetch(`${API_URL}${path}`, {
        ...init, signal: controller.signal,
        headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}), ...this.schoolHeaders(), ...(init.headers || {}) },
      });
      if (!response.ok) {
        const payload = await response.json().catch(() => ({})) as ApiErrorPayload;
        const maintenance = isMaintenanceErrorPayload(payload, response.status);
        const getRequest = !init.method || init.method === 'GET';
        if (attempt === 0 && (response.status === 401 || (getRequest && RETRYABLE.has(response.status) && !maintenance))) {
          return this.request<T>(path, init, attempt + 1, timeoutMs, parse);
        }
        throw apiErrorFromPayload(payload, response.status, response.headers?.get?.('Retry-After'));
      }
      const maintenanceHeader = response.headers?.get?.('X-Maintenance-Mode');
      if (maintenanceHeader === 'true') {
        recordActiveMaintenanceHeader(maintenanceEpoch);
      } else if (getMaintenanceState().active && path !== '/api/v1/maintenance' && path.startsWith('/api/v1/')) {
        clearMaintenanceStateIfEpoch(maintenanceEpoch);
      }
      if (response.status === 204) return undefined as T;
      return parse(response);
    } catch (error) {
      if (error instanceof ApiError) throw error;
      if ((error as Error).name === 'AbortError' && init.signal?.aborted) throw error;
      if ((error as Error).name === 'AbortError') throw new ApiError('The request timed out. Check your connection and try again.');
      throw new ApiError(`Could not reach ${brand.schoolShortName}. Check your connection and try again.`);
    } finally {
      clearTimeout(timeout);
      init.signal?.removeEventListener('abort', cancel);
    }
  }

  async transcribeVoice(uri: string, surface: VoiceSurface = 'message', signal?: AbortSignal, attempt = 0, cohortId?: number | null): Promise<{ raw_text: string; suggested_text: string; duration_seconds: number; warnings: string[] }> {
    this.requireWritableContext();
    const controller = new AbortController();
    // Five-minute recordings need more processing time than the old 90-second drafts.
    const timeout = setTimeout(() => controller.abort(), 150_000);
    const cancel = () => controller.abort();
    signal?.addEventListener('abort', cancel, { once: true });
    if (signal?.aborted) cancel();
    try {
      const token = await this.getToken({ skipCache: attempt > 0 });
      const form = new FormData();
      form.append('audio', new File(uri));
      form.append('surface', surface);
      form.append('cleanup', 'conservative');
      if (cohortId != null) form.append('cohort_id', String(cohortId));
      const response = await expoFetch(`${API_URL}/api/v1/transcriptions`, {
        method: 'POST', body: form, signal: controller.signal,
        headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...this.schoolHeaders() },
      });
      if (!response.ok) {
        const payload = await response.json().catch(() => ({})) as ApiErrorPayload;
        if (attempt === 0 && response.status === 401) return this.transcribeVoice(uri, surface, signal, attempt + 1, ...(cohortId == null ? [] as const : [cohortId] as const));
        throw apiErrorFromPayload(payload, response.status, response.headers?.get?.('Retry-After'));
      }
      return response.json();
    } catch (error) {
      if (error instanceof ApiError) throw error;
      if ((error as Error).name === 'AbortError' && signal?.aborted) throw error;
      if ((error as Error).name === 'AbortError') throw new ApiError('Transcription timed out. Your recording is still available to retry.');
      throw new ApiError(`Could not reach ${brand.schoolShortName}. Your recording is still available to retry.`);
    } finally {
      clearTimeout(timeout);
      signal?.removeEventListener('abort', cancel);
    }
  }

  /**
   * A cohort folder as one ZIP (`my_files` for learners; `class` or one
   * `student` for staff), streamed by the native resumable downloader straight
   * to a fresh, private directory in the app's cache (never held in JS memory,
   * never shared between exports) with a bounded timeout and cancellation. The
   * file keeps the API's name for the share sheet. Never retried or cached.
   */
  async exportCohortFilesZip(
    cohortId: number,
    options: { scope: 'my_files' | 'class' | 'student'; studentId?: number; folder?: string; signal?: AbortSignal; timeoutMs?: number },
    attempt = 0,
  ): Promise<{ uri: string; filename: string; directory: string }> {
    if (!LegacyFileSystem.cacheDirectory) throw new ApiError('This device has no room for downloads right now.');
    if (attempt === 0) await this.pruneExpiredCohortFilesZips();
    const entry = `${Date.now()}-${Math.random().toString(36).slice(2, 12)}`;
    const directory = `${LegacyFileSystem.cacheDirectory}cohort-zip-exports/${entry}/`;
    activeZipExportDirs.add(entry);
    const timeoutMs = options.timeoutMs ?? 60_000;
    let retry = false;
    try {
      if (options.signal?.aborted) throw new ApiError('The download was cancelled.');
      await LegacyFileSystem.makeDirectoryAsync(directory, { intermediates: true });
      const token = await this.getToken({ skipCache: attempt > 0 });
      if (options.signal?.aborted) throw new ApiError('The download was cancelled.');
      const url = `${API_URL}/api/v1/cohorts/${cohortId}/files/export_zip${queryString({ scope: options.scope, student_id: options.studentId, folder: options.folder })}`;
      const resumable = LegacyFileSystem.createDownloadResumable(url, `${directory}download.zip`, { headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...this.schoolHeaders() } });
      let timer: ReturnType<typeof setTimeout> | null = null;
      let onAbort: (() => void) | null = null;
      const download = await new Promise<LegacyFileSystem.FileSystemDownloadResult | undefined>((resolve, reject) => {
        let settled = false;
        const finish = (fn: () => void) => {
          if (settled) return;
          settled = true;
          if (timer) clearTimeout(timer);
          if (onAbort) options.signal?.removeEventListener('abort', onAbort);
          fn();
        };
        timer = setTimeout(() => {
          void resumable.cancelAsync().catch(() => undefined);
          finish(() => reject(new ApiError('The download timed out. Check your connection and try again.')));
        }, timeoutMs);
        onAbort = () => {
          void resumable.cancelAsync().catch(() => undefined);
          finish(() => reject(new ApiError('The download was cancelled.')));
        };
        options.signal?.addEventListener('abort', onAbort, { once: true });
        resumable.downloadAsync().then(
          (result) => finish(() => resolve(result)),
          (err) => finish(() => reject(err)),
        );
      });
      if (!download) throw new ApiError('The download was interrupted. Check your connection and try again.');
      if (download.status !== 200) {
        // The body of a refused export is the API's JSON error, saved in place of the archive.
        const text = await LegacyFileSystem.readAsStringAsync(download.uri).catch(() => '');
        let payload: ApiErrorPayload = {};
        try { payload = JSON.parse(text) as ApiErrorPayload; } catch { payload = {}; }
        if (attempt === 0 && download.status === 401) {
          retry = true;
        } else {
          throw apiErrorFromPayload(payload, download.status);
        }
      } else {
        const disposition = Object.entries(download.headers || {}).find(([name]) => name.toLowerCase() === 'content-disposition')?.[1] || '';
        const named = /filename="([^"]+)"/.exec(disposition)?.[1];
        // The API names exports with letters, digits and dashes only; anything else falls back.
        const filename = named && /^[a-z0-9-]+\.zip$/.test(named) ? named : 'files.zip';
        const uri = `${directory}${filename}`;
        await LegacyFileSystem.moveAsync({ from: download.uri, to: uri });
        return { uri, filename, directory };
      }
    } catch (error) {
      await this.discardCohortFilesZip(directory);
      if (error instanceof ApiError) throw error;
      throw new ApiError(`Could not reach ${brand.schoolShortName}. Check your connection and try again.`);
    }
    await this.discardCohortFilesZip(directory);
    if (retry) return this.exportCohortFilesZip(cohortId, options, attempt + 1);
    throw new ApiError('Could not export these files.');
  }

  /** Removes an exported ZIP and its directory; never throws. */
  async discardCohortFilesZip(directory: string) {
    const entry = zipExportEntryName(directory);
    activeZipExportDirs.delete(entry);
    retainedZipExportAt.delete(entry);
    await LegacyFileSystem.deleteAsync(directory, { idempotent: true }).catch(() => undefined);
  }

  /** Marks an Android-shared ZIP as finished with the chooser so retention starts now (persisted across restarts). */
  async markCohortFilesZipShared(directory: string) {
    const entry = zipExportEntryName(directory);
    const sharedAt = Date.now();
    retainedZipExportAt.set(entry, sharedAt);
    const dir = directory.endsWith('/') ? directory : `${directory}/`;
    await LegacyFileSystem.writeAsStringAsync(`${dir}.shared-at`, String(sharedAt)).catch(() => undefined);
    activeZipExportDirs.delete(entry);
  }

  /** Removes expired exported ZIP directories (used to retire deferred Android shares). */
  async pruneExpiredCohortFilesZips(maxAgeMs = 10 * 60_000) {
    if (!LegacyFileSystem.cacheDirectory) return;
    const root = `${LegacyFileSystem.cacheDirectory}cohort-zip-exports/`;
    const entries = await LegacyFileSystem.readDirectoryAsync(root).catch(() => null);
    if (!entries) return;
    const cutoff = Date.now() - maxAgeMs;
    await Promise.all(entries.map(async (entry) => {
      if (activeZipExportDirs.has(entry)) return;
      let timestamp = retainedZipExportAt.get(entry);
      if (timestamp === undefined) {
        const persisted = await LegacyFileSystem.readAsStringAsync(`${root}${entry}/.shared-at`).catch(() => null);
        const parsed = persisted ? Number(persisted.trim()) : Number.NaN;
        if (Number.isFinite(parsed) && parsed > 0) {
          timestamp = parsed;
          retainedZipExportAt.set(entry, parsed);
        } else {
          timestamp = Number(entry.split('-')[0]);
        }
      }
      if (!Number.isFinite(timestamp) || timestamp <= cutoff) {
        retainedZipExportAt.delete(entry);
        await LegacyFileSystem.deleteAsync(`${root}${entry}`, { idempotent: true }).catch(() => undefined);
      }
    }));
  }

  /** Removes all cached exported ZIP directories (e.g. on sign-out or account switch). */
  async clearCohortFilesZips() {
    activeZipExportDirs.clear();
    retainedZipExportAt.clear();
    if (!LegacyFileSystem.cacheDirectory) return;
    await LegacyFileSystem.deleteAsync(`${LegacyFileSystem.cacheDirectory}cohort-zip-exports/`, { idempotent: true }).catch(() => undefined);
  }

  privateMeetings = (signal?: AbortSignal) => this.request<PrivateMeetingsResponse>('/api/v1/private_meetings', { signal });
  bookPrivateMeeting = (slotId: number) => this.request<{ booking: PrivateMeetingBooking }>('/api/v1/private_meetings', { method: 'POST', body: JSON.stringify({ slot_id: slotId }) });
  reschedulePrivateMeeting = (bookingId: number, slotId: number) => this.request<{ booking: PrivateMeetingBooking }>(`/api/v1/private_meetings/${bookingId}`, { method: 'PATCH', body: JSON.stringify({ slot_id: slotId }) });
  cancelPrivateMeeting = (bookingId: number) => this.request<{ booking: PrivateMeetingBooking }>(`/api/v1/private_meetings/${bookingId}`, { method: 'DELETE' });
  staffPrivateMeetings = (params?: { cohort_id?: number; student_id?: number }, signal?: AbortSignal) => this.request<components['schemas']['StaffPrivateMeetingsResponse']>(`/api/v1/staff/private_meetings${queryString(params || {})}`, { signal });
  updateStaffPrivateMeeting = (bookingId: number, input: { slot_id?: number; zoom_url?: string | null; status?: 'canceled' }) => this.request<{ booking: components['schemas']['StaffPrivateMeetingBooking'] }>(`/api/v1/staff/private_meetings/${bookingId}`, { method: 'PATCH', body: JSON.stringify(input) });

  maintenanceStatus = (signal?: AbortSignal) => this.request<components['schemas']['MaintenanceStatusResponse']>('/api/v1/maintenance', { signal });
  session = (schoolSlug?: string, schoolInvite?: string) => this.request<components['schemas']['SessionResponse'] & { available_schools?: SelectableSchool[] }>('/api/v1/sessions', {
    method: 'POST',
    headers: schoolSlug ? { [SCHOOL_SELECTOR_HEADER]: schoolSlug, ...(schoolInvite ? { 'X-School-Invite': schoolInvite } : {}) } : undefined,
  });
  readSession = (schoolSlug?: string) => this.request<components['schemas']['SessionResponse'] & { available_schools?: SelectableSchool[] }>('/api/v1/session', {
    method: 'GET',
    headers: schoolSlug ? { [SCHOOL_SELECTOR_HEADER]: schoolSlug } : undefined,
  });
  schoolIdentity = () => this.request<components['schemas']['SchoolIdentityResponse']>('/api/v1/school_identity');
  mySchools = () => this.request<components['schemas']['MySchoolsResponse']>('/api/v1/my_schools');
  schools = () => this.request<components['schemas']['SchoolsResponse']>('/api/v1/schools');
  presence = (signal?: AbortSignal) => this.request<{ last_seen_at: string }>('/api/v1/presence', { method: 'POST', signal });
  courseOutline = (cohortId?: number | null, signal?: AbortSignal) => this.request<components['schemas']['CourseOutlineResponse']>(`/api/v1/course_outline${queryString({ cohort_id: cohortId })}`, { signal });
  resendInvite = (userId: number) => this.request<{ message: string; invitation: { status: string; sent_at: string | null; error: string | null } }>(`/api/v1/users/${userId}/resend_invite`, { method: 'POST' });
  activityEvents = (params?: { feed?: 'cohort' | 'school'; user_id?: number; cohort_id?: number; category?: string; before_id?: number }, signal?: AbortSignal) => this.request<ActivityEventsResponse>(`/api/v1/activity_events${queryString(params || {})}`, { signal });
  communityPolicy = () => this.request<components['schemas']['CommunityPolicyResponse']>('/api/v1/community_policy');
  acceptCommunityPolicy = (version: string) => this.request<components['schemas']['CommunityPolicyResponse']>('/api/v1/community_policy/accept', { method: 'POST', body: JSON.stringify({ version, accepted: true }) });
  acceptObserverAcknowledgement = (version: string) => this.request<components['schemas']['ObserverAcknowledgementResponse']>('/api/v1/observer_acknowledgement/accept', { method: 'POST', body: JSON.stringify({ version, accepted: true }) });
  reportContent = (input: { message_id?: number; reported_user_id?: number; reason: ContentReport['reason']; details?: string }) => this.request<components['schemas']['ContentReportResponse']>('/api/v1/content_reports', { method: 'POST', body: JSON.stringify({ content_report: input }) });
  blockUser = (blockedUserId: number) => this.request<components['schemas']['BlockedUserResponse']>('/api/v1/user_blocks', { method: 'POST', body: JSON.stringify({ blocked_user_id: blockedUserId }) });
  blockedUsers = () => this.request<components['schemas']['BlockedUsersResponse']>('/api/v1/user_blocks');
  unblockUser = (blockedUserId: number) => this.request<void>(`/api/v1/user_blocks/${blockedUserId}`, { method: 'DELETE' });
  requestDataDeletion = () => this.request<components['schemas']['DataDeletionRequestResponse']>('/api/v1/data_deletion_requests', { method: 'POST' });
  dashboard = (signal?: AbortSignal, cohortId?: number | null) => this.request<{ dashboard: StudentDashboard | StaffDashboard }>(`/api/v1/dashboard${queryString({ cohort_id: cohortId })}`, { signal });
  accessibleCohorts = (signal?: AbortSignal) => this.request<{ cohorts: AccessibleCohort[] }>('/api/v1/cohorts/accessible', { signal });
  cohortHome = (cohortId: number, signal?: AbortSignal) => this.request<{ home: CohortHome }>(`/api/v1/cohorts/${cohortId}/home`, { signal });
  cohortOfficeHours = (cohortId: number, signal?: AbortSignal) => this.request<{ office_hours: CohortOfficeHour[]; upcoming: CohortHome['upcoming_events'] }>(`/api/v1/cohorts/${cohortId}/office_hours`, { signal });
  createCohortOfficeHour = (cohortId: number, input: Pick<CohortOfficeHour, 'title' | 'starts_at' | 'ends_at' | 'meeting_url' | 'timezone' | 'recurrence' | 'event_kind'> & { description?: string }) => this.request<{ office_hour: CohortOfficeHour }>(`/api/v1/cohorts/${cohortId}/office_hours`, { method: 'POST', body: JSON.stringify(input) });
  updateCohortOfficeHour = (cohortId: number, officeHourId: number, input: Partial<Pick<CohortOfficeHour, 'title' | 'description' | 'starts_at' | 'ends_at' | 'meeting_url' | 'timezone' | 'recurrence' | 'event_kind' | 'active'>>) => this.request<{ office_hour: CohortOfficeHour }>(`/api/v1/cohorts/${cohortId}/office_hours/${officeHourId}`, { method: 'PATCH', body: JSON.stringify(input) });
  weeklyPlan = (signal?: AbortSignal, cohortId?: number | null) => this.request<{ weekly_plan: WeeklyPlan }>(`/api/v1/weekly_plan${queryString({ cohort_id: cohortId })}`, { signal });
  myAttendance = (cohortId: number, signal?: AbortSignal) => this.request<components['schemas']['AttendanceHistory']>(
    `/api/v1/me/attendance${queryString({ cohort_id: cohortId })}`, { signal },
  );
  profile = (signal?: AbortSignal) => this.request<ProfilePayload>('/api/v1/profile', { signal });
  getLearnerWorkExport = (signal?: AbortSignal) => this.request<components['schemas']['LearnerWorkExportStatus']>('/api/v1/learner_work_export', { signal });
  requestLearnerWorkExport = (signal?: AbortSignal) => this.request<components['schemas']['LearnerWorkExportQueued']>('/api/v1/learner_work_export', { method: 'POST', signal });
  updateTimeZone = (preferences: { time_zone: string | null; time_zone_source: 'auto' | 'manual'; explicit?: boolean }, signal?: AbortSignal) =>
    this.request<components['schemas']['TimeZonePreference']>('/api/v1/time_zone_preferences', { method: 'PATCH', body: JSON.stringify(preferences), signal });

  updateProfile = (data: { github_username?: string | null; handle?: string | null }) => this.request<components['schemas']['ProfileUpdateResponse']>('/api/v1/profile', { method: 'PATCH', body: JSON.stringify(data) });
  checkoutReceipt = (purchaseId: number) => this.request<operations['getCourseReceipt']['responses']['200']['content']['application/json']>(`/api/v1/course_checkouts/${purchaseId}/receipt`);
  gradeProgressCsv = (cohortId: number) => this.request<string>(
    `/api/v1/cohorts/${cohortId}/grade_progress.csv`, {}, 0, 60_000, (response) => response.text(),
  );
  gradingQueue = (filter: 'ungraded' | 'redo', cohortId?: number | null, page = 1, signal?: AbortSignal, moduleId?: number) => this.request<components['schemas']['GradingQueueResponse']>(`/api/v1/grading_queue?filter=${filter}&page=${page}${cohortId ? `&cohort_id=${cohortId}` : ''}${moduleId ? `&module_id=${moduleId}` : ''}`, { signal });
  syncCohortModuleGithub = (cohortId: number, moduleId: number) => this.request<{ synced: number; errors: string[] }>(`/api/v1/cohorts/${cohortId}/modules/${moduleId}/sync_github`, { method: 'POST' });
  retryGithubIssue = (id: number) => this.request<components['schemas']['RetryGithubIssueResponse']>(`/api/v1/submissions/${id}/retry_github_issue`, { method: 'POST' });
  githubBindings = (id: number, signal?: AbortSignal) => this.request<components['schemas']['GithubRepositoryBindingsResponse']>(`/api/v1/enrollments/${id}/github_repository_bindings`, { signal });
  choosePace = (id: number, weeks: number) => this.request<components['schemas']['PersonalPaceResponse']>(`/api/v1/enrollments/${id}/pace`, { method: 'PUT', body: JSON.stringify({ weeks }) });
  myWork = (cohortId: number, signal?: AbortSignal) => this.request<components['schemas']['MyWorkResponse']>(`/api/v1/my_work?cohort_id=${cohortId}`, { signal });
  webHandoff = (destination: string) => this.request<{ url: string }>('/api/v1/web_handoffs', { method: 'POST', body: JSON.stringify({ destination }) });
  downloadCurriculumResource = (curriculumId: number, resourceId: number) => this.request<{ url: string; expires_in: number }>(`/api/v1/curricula/${curriculumId}/resources/${resourceId}/download`, { method: 'POST' });
  resources = (signal?: AbortSignal) => this.request<{ resources: LearningResource[] }>('/api/v1/resources?include_course_files=true', { signal });
  // Class files and private student folders. Signed download links are requested per tap.
  cohortFiles = (cohortId: number, signal?: AbortSignal) => this.request<components['schemas']['CohortFilesResponse']>(`/api/v1/cohorts/${cohortId}/files`, { signal });
  createCohortFile = (cohortId: number, input: components['schemas']['CohortFileUploadInput']) => this.request<components['schemas']['CohortFileUploadResponse']>(`/api/v1/cohorts/${cohortId}/files`, { method: 'POST', body: JSON.stringify(input) });
  createCohortLink = (cohortId: number, input: Omit<components['schemas']['CohortLinkCreateInput'], 'kind'>) => this.request<components['schemas']['CohortFileResponse']>(`/api/v1/cohorts/${cohortId}/files`, { method: 'POST', body: JSON.stringify({ ...input, kind: 'link' }) });
  completeCohortFile = (cohortId: number, fileId: number) => this.request<components['schemas']['CohortFileResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/complete`, { method: 'POST' });
  updateCohortFile = (cohortId: number, fileId: number, input: components['schemas']['CohortFileUpdateInput']) => this.request<components['schemas']['CohortFileResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}`, { method: 'PATCH', body: JSON.stringify(input) });
  deleteCohortFile = (cohortId: number, fileId: number, options: { pendingOnly?: boolean } = {}) => this.request<void>(`/api/v1/cohorts/${cohortId}/files/${fileId}${options.pendingOnly ? '?pending_only=true' : ''}`, { method: 'DELETE' });
  downloadCohortFile = (cohortId: number, fileId: number, versionId?: number) => this.request<components['schemas']['CohortFileDownloadResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/download${queryString({ version_id: versionId })}`);
  previewCohortFile = (cohortId: number, fileId: number, versionId?: number) => this.request<components['schemas']['CohortFilePreviewResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/preview${queryString({ version_id: versionId })}`);
  cohortFileVersions = (cohortId: number, fileId: number, signal?: AbortSignal) => this.request<components['schemas']['CohortFileVersionsResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/versions`, { signal });
  createCohortFileVersion = (cohortId: number, fileId: number, input: components['schemas']['CohortFileVersionCreateInput']) => this.request<components['schemas']['CohortFileVersionUploadResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/versions`, { method: 'POST', body: JSON.stringify(input) });
  completeCohortFileVersion = (cohortId: number, fileId: number, versionId: number) => this.request<components['schemas']['CohortFileVersionCompleteResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/versions/${versionId}/complete`, { method: 'POST' });
  copyCohortFileToStudents = (cohortId: number, fileId: number, folder?: string) => this.request<components['schemas']['CohortFileCopyResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/copy_to_students`, { method: 'POST', body: JSON.stringify(folder ? { folder } : {}) });
  renameCohortFolder = (cohortId: number, input: { from_folder: string; to_folder: string }) => this.request<{ updated_count: number; folder: string }>(`/api/v1/cohorts/${cohortId}/files/rename_folder`, { method: 'PATCH', body: JSON.stringify(input) });
  /** Learn Docs are saved ready in one step and work without file storage. */
  createCohortDoc = (cohortId: number, input: Omit<components['schemas']['CohortDocCreateInput'], 'kind'>) => this.request<components['schemas']['CohortFileResponse']>(`/api/v1/cohorts/${cohortId}/files`, { method: 'POST', body: JSON.stringify({ ...input, kind: 'doc' }) });
  cohortDoc = (cohortId: number, fileId: number) => this.request<components['schemas']['CohortDocResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/doc`);
  /** Throws ApiError 409 when someone else saved since `base_updated_at`; nothing is saved then. */
  saveCohortDoc = (cohortId: number, fileId: number, input: components['schemas']['CohortDocUpdateInput']) => this.request<components['schemas']['CohortDocResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/doc`, { method: 'PATCH', body: JSON.stringify(input) });
  setCohortFileReview = (cohortId: number, fileId: number, reviewStatus: components['schemas']['CohortFileReviewInput']['review_status']) => this.request<components['schemas']['CohortFileResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/review`, { method: 'PATCH', body: JSON.stringify({ review_status: reviewStatus }) });
  cohortFileComments = (cohortId: number, fileId: number) => this.request<components['schemas']['CohortFileCommentsResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/comments`);
  createCohortFileComment = (cohortId: number, fileId: number, body: string) => this.request<components['schemas']['CohortFileCommentResponse']>(`/api/v1/cohorts/${cohortId}/files/${fileId}/comments`, { method: 'POST', body: JSON.stringify({ body }) });
  deleteCohortFileComment = (cohortId: number, fileId: number, commentId: number) => this.request<void>(`/api/v1/cohorts/${cohortId}/files/${fileId}/comments/${commentId}`, { method: 'DELETE' });
  curricula = (signal?: AbortSignal) => this.request<{ curricula: StaffCurriculumSummary[] }>('/api/v1/curricula', { signal });
  curriculum = (id: number, signal?: AbortSignal) => this.request<{ curriculum: StaffCurriculum }>(`/api/v1/curricula/${id}`, { signal });
  lesson = (id: number, signal?: AbortSignal, cohortId?: number | null) => this.request<{ lesson: LessonDetail }>(`/api/v1/lessons/${id}${queryString({ cohort_id: cohortId })}`, { signal });
  updateLessonEditor = (id: number, input: LessonEditorInput) => this.request<{ lesson: LessonDetail }>(`/api/v1/lessons/${id}/editor`, { method: 'PATCH', body: JSON.stringify({ editor: input }) });
  createExercise = (moduleId: number, input: ExerciseCreateInput) => this.request<{ lesson: LessonDetail }>(`/api/v1/modules/${moduleId}/exercises`, { method: 'POST', body: JSON.stringify(input) });
  updateLessonSchedule = (id: number, releaseDay: number, baseUpdatedAt: string) => this.request<{ lesson: LessonDetail }>(`/api/v1/lessons/${id}`, { method: 'PATCH', body: JSON.stringify({ release_day: releaseDay, base_updated_at: baseUpdatedAt }) });
  archiveLesson = (id: number, baseUpdatedAt: string) => this.request<{ lesson: LessonDetail }>(`/api/v1/lessons/${id}/archive`, { method: 'PATCH', body: JSON.stringify({ base_updated_at: baseUpdatedAt }) });
  restoreLesson = (id: number, baseUpdatedAt: string) => this.request<{ lesson: LessonDetail }>(`/api/v1/lessons/${id}/restore`, { method: 'PATCH', body: JSON.stringify({ base_updated_at: baseUpdatedAt }) });
  createCurriculumModule = (curriculumId: number, input: CurriculumModuleInput) => this.request<{ module: components['schemas']['ModuleDetailMutation'] & { lessons?: never } }>(`/api/v1/curricula/${curriculumId}/modules`, { method: 'POST', body: JSON.stringify(input) });
  updateCurriculumModule = (id: number, input: CurriculumModuleInput) => this.request<{ module: components['schemas']['ModuleDetailMutation'] & { lessons?: never } }>(`/api/v1/modules/${id}`, { method: 'PATCH', body: JSON.stringify(input) });
  learningObjectives = (curriculumId: number, signal?: AbortSignal) => this.request<{ learning_objectives: LearningObjective[] }>(`/api/v1/learning_objectives?curriculum_id=${curriculumId}`, { signal });
  createLearningObjective = (input: LearningObjectiveCreateInput) => this.request<{ learning_objective: LearningObjective }>('/api/v1/learning_objectives', { method: 'POST', body: JSON.stringify({ learning_objective: input }) });
  rubrics = (curriculumId: number, signal?: AbortSignal) => this.request<{ rubrics: Rubric[] }>(`/api/v1/rubrics?curriculum_id=${curriculumId}`, { signal });
  createRubric = (input: RubricCreateInput) => this.request<{ rubric: Rubric }>('/api/v1/rubrics', { method: 'POST', body: JSON.stringify({ rubric: input }) });
  helpRequests = (params: { student_id?: number; cohort_id?: number; status?: string; context_type?: HelpContextType } = {}, signal?: AbortSignal) => this.request<{ help_requests: HelpRequest[] }>(`/api/v1/help_requests${queryString(params)}`, { signal });
  helpRequest = (id: number, signal?: AbortSignal) => this.request<{ help_request: HelpRequest }>(`/api/v1/help_requests/${id}`, { signal });
  createHelpRequest = (input: { cohort_id: number; context_type: HelpContextType; context_source?: HelpContextSource; context_id: number; category: HelpCategory; urgency: HelpUrgency; message: string }) => this.request<{ help_request: HelpRequest; created: boolean }>('/api/v1/help_requests', { method: 'POST', body: JSON.stringify({ help_request: input }) });
  updateHelpRequest = (id: number, input: { status: 'acknowledged' | 'resolved' | 'canceled'; staff_response?: string }) => this.request<{ help_request: HelpRequest; status_changed: boolean }>(`/api/v1/help_requests/${id}`, { method: 'PATCH', body: JSON.stringify({ help_request: input }) });
  /** Reply (U-4.7): `resolve: false` keeps the request open; `true` is Reply & resolve. `client_request_id`: one per reply attempt, reused on retry, so a resend never answers twice. */
  replyToHelpRequest = (id: number, input: { body: string; resolve: boolean; client_request_id?: string }) => this.request<{ help_request: HelpRequest; reply: HelpRequestReply; replayed?: boolean }>(`/api/v1/help_requests/${id}/replies`, { method: 'POST', body: JSON.stringify({ reply: input }) });
  supportQueue = (signal?: AbortSignal, cohortId?: number | null) => this.request<{ support_queue: SupportQueue }>(`/api/v1/support_queue${queryString({ cohort_id: cohortId })}`, { signal });
  intervention = (id: number, signal?: AbortSignal) => this.request<{ intervention: Intervention }>(`/api/v1/interventions/${id}`, { signal });
  createIntervention = (input: { enrollment_id: number; trigger_type: import('./types').InterventionTrigger; severity?: import('./types').InterventionSeverity; action_summary?: string; next_follow_up_at?: string; help_request_id?: number }) => this.request<{ intervention: Intervention }>('/api/v1/interventions', { method: 'POST', body: JSON.stringify({ intervention: input }) });
  updateIntervention = (id: number, input: { owner_id?: number; status?: InterventionStatus; action_summary?: string; next_follow_up_at?: string; outcome?: InterventionOutcome; resolution_summary?: string }) => this.request<{ intervention: Intervention }>(`/api/v1/interventions/${id}`, { method: 'PATCH', body: JSON.stringify({ intervention: input }) });
  createInterventionNote = (interventionId: number, body: string) => this.request<{ note: import('./types').InterventionNote }>(`/api/v1/interventions/${interventionId}/notes`, { method: 'POST', body: JSON.stringify({ note: { body } }) });
  /** A module a learner can open; an id from before a cohort copy returns the copy's module. */
  learnerModule = (id: number, signal?: AbortSignal, cohortId?: number | null) => this.request<components['schemas']['ModuleResponse']>(`/api/v1/modules/${id}${queryString({ cohort_id: cohortId })}`, { signal });
  progress = (lessonId: number, signal?: AbortSignal, cohortId?: number | null) => this.request<{ progress: ProgressEntry[] }>(`/api/v1/progress${queryString({ lesson_id: lessonId, cohort_id: cohortId })}`, { signal });
  updateProgress = (contentBlockId: number, status: string, cohortId?: number | null, videoSource?: string) => this.request<{ progress: ProgressEntry }>('/api/v1/progress', { method: 'PATCH', body: JSON.stringify({ content_block_id: contentBlockId, status, video_source: videoSource, ...(cohortId != null ? { cohort_id: cohortId } : {}) }) });
  createSubmission = (input: SubmissionInput, cohortId?: number | null) => this.request<{ submission: Submission }>('/api/v1/submissions', { method: 'POST', body: JSON.stringify({ ...input, ...(cohortId != null ? { cohort_id: cohortId } : {}) }) });
  updateSubmission = (id: number, input: Omit<SubmissionInput, 'content_block_id'>, cohortId?: number | null) => this.request<{ submission: Submission }>(`/api/v1/submissions/${id}`, { method: 'PATCH', body: JSON.stringify({ ...input, ...(cohortId != null ? { cohort_id: cohortId } : {}) }) });
  submissions = (params: { user_id?: number; ungraded?: boolean; module_id?: number; cohort_id?: number } = {}, signal?: AbortSignal) => this.request<{ submissions: Submission[] }>(`/api/v1/submissions${queryString(params)}`, { signal });
  submission = (id: number, signal?: AbortSignal) => this.request<{ submission: Submission }>(`/api/v1/submissions/${id}`, { signal });
  gradeSubmission = (id: number, grade: 'A' | 'B' | 'C' | 'R' | 'P', feedback: string, baseSubmissionUpdatedAt: string, criterionResults?: { rubric_criterion_id: number; rating: import('./types').RubricRating; feedback?: string }[]) => this.request<{ submission: Submission }>(`/api/v1/submissions/${id}/grade`, { method: 'PATCH', body: JSON.stringify({ grade, feedback, base_submission_updated_at: baseSubmissionUpdatedAt, criterion_results: criterionResults }) });
  feedbackSnippets = (signal?: AbortSignal) => this.request<{ feedback_snippets: FeedbackSnippet[] }>('/api/v1/feedback_snippets', { signal });
  createFeedbackSnippet = (body: string) => this.request<{ feedback_snippet: FeedbackSnippet }>('/api/v1/feedback_snippets', { method: 'POST', body: JSON.stringify({ feedback_snippet: { body } }) });
  useFeedbackSnippet = (id: number) => this.request<{ feedback_snippet: FeedbackSnippet }>(`/api/v1/feedback_snippets/${id}/use`, { method: 'POST' });
  attemptKnowledgeCheck = (id: number, selectedOption: number, cohortId?: number | null) => this.request<{ knowledge_check: import('./types').KnowledgeCheck; progress: { status: string; completed_at: string | null } | null }>(`/api/v1/knowledge_checks/${id}/attempts`, { method: 'POST', body: JSON.stringify({ selected_option: selectedOption, ...(cohortId != null ? { cohort_id: cohortId } : {}) }) });
  studentProgress = (studentId: number, cohortId?: number, signal?: AbortSignal) => this.request<StudentProgressDetail>(`/api/v1/progress/student/${studentId}${queryString({ cohort_id: cohortId })}`, { signal });
  restartEnrollment = (enrollmentId: number, confirmation: string, reason?: string) => this.request<{
    message: string;
    restart: { id: number; student_id: number; cohort_id: number; records_removed: Record<string, number>; created_at: string };
    recovery_plan: import('./types').RecoveryPlan;
  }>(`/api/v1/enrollments/${enrollmentId}/restart`, { method: 'POST', body: JSON.stringify({ confirmation, reason }) });
  studentRecordingProgress = (studentId: number, cohortId?: number, signal?: AbortSignal) => this.request<{ watch_progresses: StaffVideoProgress[] }>(`/api/v1/watch_progress/student/${studentId}${queryString({ cohort_id: cohortId })}`, { signal });
  studentLessonVideoProgress = (studentId: number, cohortId?: number, signal?: AbortSignal) => this.request<{ lesson_videos: StaffVideoProgress[] }>(`/api/v1/watch_progress/student/${studentId}/lesson_videos${queryString({ cohort_id: cohortId })}`, { signal });
  contentVideoStream = (id: number, signal?: AbortSignal, cohortId?: number | null, versionId?: string | null) => this.request<components['schemas']['VideoStreamResponse']>(`/api/v1/content_blocks/${id}/video_stream${queryString({ cohort_id: cohortId, version_id: versionId })}`, { signal });
  updateContentVideoProgress = (id: number, input: VideoProgressInput, cohortId?: number | null) => this.request<{ video_progress: ContentVideoProgress & { content_block_id: number; completed: boolean } }>(`/api/v1/content_blocks/${id}/video_progress`, { method: 'PATCH', body: JSON.stringify({ ...input, watch_credit_version: 2, ...(cohortId != null ? { cohort_id: cohortId } : {}) }) });
  recordings = (signal?: AbortSignal, cohortId?: number | null) => this.request<{ recordings: RecordingItem[]; s3_recordings: RecordingItem[]; items: RecordingItem[] }>(`/api/v1/recordings${queryString({ cohort_id: cohortId })}`, { signal });
  cohorts = (signal?: AbortSignal) => this.request<{ cohorts: { id: number; name: string; status: string; start_date: string }[] }>('/api/v1/cohorts', { signal });
  cohortAccess = (cohortId: number, signal?: AbortSignal) => this.request<{ cohort: { id: number; name: string; github_organization_name: string | null; students: { user_id: number; full_name: string; email: string; github_username: string | null; last_sign_in_at: string | null; invited_at: string | null; joined_at: string | null; invite_pending: boolean; invite_delivery_status: string }[] } }>(`/api/v1/cohorts/${cohortId}`, { signal });
  cohortGithubAccess = (cohortId: number, signal?: AbortSignal) => this.request<{ organization: string; checked_at: string; statuses: Record<string, 'member' | 'invited' | 'not_invited' | 'username_missing'> }>(`/api/v1/cohorts/${cohortId}/github_access`, { signal }, 0, 30_000);
  presignRecordingUpload = (cohortId: number, filename: string, contentType: string) => this.request<{ upload_url: string; fields: Record<string, string>; s3_key: string }>(`/api/v1/cohorts/${cohortId}/recordings_presign`, { method: 'POST', body: JSON.stringify({ filename, content_type: contentType }) });
  presignContentVideoUpload = (contentBlockId: number | undefined, filename: string, contentType: string, lessonId?: number) => this.request<{ upload_url: string; fields: Record<string, string>; s3_key: string; complete_upload?: boolean }>(contentBlockId ? `/api/v1/content_blocks/${contentBlockId}/video_presign` : '/api/v1/video_presign', { method: 'POST', body: JSON.stringify({ filename, content_type: contentType, lesson_id: contentBlockId ? undefined : lessonId }) });
  initiateMultipartUpload = (cohortId: number, filename: string, contentType: string, fileSize: number) => this.request<{ s3_key: string; upload_id: string }>('/api/v1/uploads/multipart/initiate', { method: 'POST', body: JSON.stringify({ cohort_id: cohortId, filename, content_type: contentType, file_size: fileSize }) });
  initiateContentVideoMultipartUpload = (contentBlockId: number | undefined, filename: string, contentType: string, fileSize: number, lessonId?: number) => this.request<{ s3_key: string; upload_id: string }>('/api/v1/uploads/multipart/initiate', { method: 'POST', body: JSON.stringify({ ...(contentBlockId ? { content_block_id: contentBlockId } : {}), lesson_id: contentBlockId ? undefined : lessonId, filename, content_type: contentType, file_size: fileSize }) });
  completeEditorVideoUpload = (s3Key: string, signal?: AbortSignal) => this.request<void>(EDITOR_VIDEO_COMPLETION_PATH, { method: 'POST', body: JSON.stringify({ s3_key: s3Key }), signal });
  multipartPartUrl = (s3Key: string, uploadId: string, partNumber: number) => this.request<{ upload_url: string }>('/api/v1/uploads/multipart/part_url', { method: 'POST', body: JSON.stringify({ s3_key: s3Key, upload_id: uploadId, part_number: partNumber }) });
  completeMultipartUpload = (s3Key: string, uploadId: string, parts: { part_number: number; etag: string }[]) => this.request<void>('/api/v1/uploads/multipart/complete', { method: 'POST', body: JSON.stringify({ s3_key: s3Key, upload_id: uploadId, parts }) });
  abortMultipartUpload = (s3Key: string, uploadId: string) => this.request<void>('/api/v1/uploads/multipart/abort', { method: 'DELETE', body: JSON.stringify({ s3_key: s3Key, upload_id: uploadId }) });
  abandonUpload = (s3Key: string) => this.request<void>(`/api/v1/uploads/abandon?s3_key=${encodeURIComponent(s3Key)}`, { method: 'DELETE' });
  createRecording = (cohortId: number, input: { title: string; description?: string; recorded_date?: string; s3_key: string; content_type: string; file_size: number; publish_immediately?: boolean }) => this.request<{ recording: RecordingItem }>(`/api/v1/cohorts/${cohortId}/recordings`, { method: 'POST', body: JSON.stringify(input) });
  createExternalRecording = (cohortId: number, input: { title: string; source_url: string; description?: string; recorded_date?: string; publish_immediately?: boolean }) => this.request<{ recording: RecordingItem }>(`/api/v1/cohorts/${cohortId}/recordings`, { method: 'POST', body: JSON.stringify(input) });
  publishRecording = (cohortId: number, recordingId: number) => this.request<{ recording: RecordingItem }>(`/api/v1/cohorts/${cohortId}/recordings/${recordingId}`, { method: 'PATCH', body: JSON.stringify({ status: 'published' }) });
  updateRecording = (cohortId: number, recordingId: number, input: components['schemas']['UpdateRecordingInput']) => this.request<{ recording: RecordingItem }>(`/api/v1/cohorts/${cohortId}/recordings/${recordingId}`, { method: 'PATCH', body: JSON.stringify(input) });
  deleteRecording = (cohortId: number, recordingId: number) => this.request<void>(`/api/v1/cohorts/${cohortId}/recordings/${recordingId}`, { method: 'DELETE' });
  recordingStream = (cohortId: number, recordingId: number, signal?: AbortSignal) => this.request<{ stream_url: string; expires_at: string }>(`/api/v1/cohorts/${cohortId}/recordings/${recordingId}/stream_url`, { signal });
  updateWatchProgress = (recordingId: number, input: VideoProgressInput) => this.request<{ watch_progress: WatchProgress }>('/api/v1/watch_progress', { method: 'PATCH', body: JSON.stringify({ recording_id: recordingId, ...input, watch_credit_version: 2 }) });
  workspaces = () => this.request<components['schemas']['WorkspacesResponse']>('/api/v1/workspaces');
  workspace = (id: number) => this.request<components['schemas']['WorkspaceResponse']>(`/api/v1/workspaces/${id}`);
  createWorkspace = (data: { name: string; description?: string; user_ids?: number[] }) => this.request<components['schemas']['WorkspaceResponse']>('/api/v1/workspaces', { method: 'POST', body: JSON.stringify(data) });
  updateWorkspace = (id: number, data: { name?: string; description?: string; status?: 'active' | 'archived' }) => this.request<components['schemas']['WorkspaceResponse']>(`/api/v1/workspaces/${id}`, { method: 'PATCH', body: JSON.stringify(data) });
  addWorkspaceMembers = (id: number, userIds: number[]) => this.request<components['schemas']['WorkspaceResponse']>(`/api/v1/workspaces/${id}/memberships`, { method: 'POST', body: JSON.stringify({ user_ids: userIds }) });
  removeWorkspaceMember = (id: number, userId: number) => this.request<components['schemas']['WorkspaceResponse']>(`/api/v1/workspaces/${id}/memberships/${userId}`, { method: 'DELETE' });
  users = (params?: { role?: string; include_enrollments?: boolean; people_search?: boolean }) => this.request<components['schemas']['UsersListResponse']>(`/api/v1/users${queryString(params || {})}`);
  studentContext = (studentId: number) => this.request<components['schemas']['UserDetailResponse']>(`/api/v1/users/${studentId}`);
  channels = () => this.request<components['schemas']['ChannelsResponse']>('/api/v1/channels');
  createChannel = (data: { workspace_id: number; name: string; description?: string; visibility?: 'cohort' | 'staff_only' }) => this.request<components['schemas']['ChannelResponse']>('/api/v1/channels', { method: 'POST', body: JSON.stringify(data) });
  updateChannel = (id: number, data: { name?: string; description?: string; visibility?: 'cohort' | 'staff_only'; status?: 'active' | 'archived' }) => this.request<components['schemas']['ChannelResponse']>(`/api/v1/channels/${id}`, { method: 'PATCH', body: JSON.stringify(data) });
  archiveChannel = (id: number) => this.request<components['schemas']['ChannelResponse']>(`/api/v1/channels/${id}`, { method: 'DELETE' });
  directConversations = () => this.request<components['schemas']['DirectConversationsResponse']>('/api/v1/direct_conversations');
  announcements = (params: { scope?: 'manage'; page?: number; per_page?: number; audience?: Announcement['audience']; status?: Announcement['status']; cohort_id?: number; read?: 'read' | 'unread'; sort?: string } = {}) => this.request<{ announcements: Announcement[]; unread_count: number; meta: PaginationMeta }>(`/api/v1/announcements${queryString(params)}`);
  announcement = (id: number) => this.request<{ announcement: Announcement }>(`/api/v1/announcements/${id}`);
  createAnnouncement = (data: components['schemas']['AnnouncementCreateRequest']) => this.request<{ announcement: Announcement }>('/api/v1/announcements', { method: 'POST', body: JSON.stringify(data) });
  updateAnnouncement = (id: number, data: Partial<Pick<Announcement, 'title' | 'body' | 'audience' | 'cohort_id' | 'status' | 'pinned'>> & { send_push?: boolean; scheduled_for?: string | null }) => this.request<{ announcement: Announcement }>(`/api/v1/announcements/${id}`, { method: 'PATCH', body: JSON.stringify(data) });
  archiveAnnouncement = (id: number) => this.request<{ announcement: Announcement }>(`/api/v1/announcements/${id}`, { method: 'DELETE' });
  markAnnouncementsRead = () => this.request<{ unread_count: number }>('/api/v1/notifications/mark_all_read?notification_type=announcement', { method: 'PATCH' });
  notifications = (params: { page?: number; per_page?: number; notification_type?: string; category?: 'messages' | 'files' | 'updates'; read?: 'read' | 'unread'; sort?: string } = {}) => this.request<{ notifications: AppNotification[]; unread_count: number; meta: PaginationMeta }>(`/api/v1/notifications${queryString(params)}`);
  markNotificationRead = (id: number) => this.request<{ notification: AppNotification; unread_count: number }>(`/api/v1/notifications/${id}/read`, { method: 'PATCH' });
  markAllNotificationsRead = (notificationType?: string) => this.request<{ unread_count: number }>(`/api/v1/notifications/mark_all_read${queryString({ notification_type: notificationType })}`, { method: 'PATCH' });
  pushConfig = () => this.request<PushConfig>('/api/v1/push_subscriptions/config');
  updateGlobalNotifications = (enabled: boolean) => this.request<components['schemas']['MessageNotificationPreferenceResponse']>('/api/v1/push_subscriptions/preferences', { method: 'PATCH', body: JSON.stringify({ notifications_enabled: enabled }) });
  channel = (id: number, options: ConversationOptions = { message_limit: 100 }) => this.request<components['schemas']['ChannelShowResponse']>(`/api/v1/channels/${id}${queryString(options)}`);
  directConversation = (id: number, options: ConversationOptions = { message_limit: 100 }) => this.request<components['schemas']['DirectConversationShowResponse']>(`/api/v1/direct_conversations/${id}${queryString(options)}`);
  markRead = (kind: 'channel' | 'dm', id: number, messageId?: number) => this.request(kind === 'channel' ? `/api/v1/channels/${id}/read` : `/api/v1/direct_conversations/${id}/read`, { method: 'PATCH', ...(messageId ? { body: JSON.stringify({ message_id: messageId }) } : {}) });
  sendMessage = (kind: 'channel' | 'dm', id: number, input: string | MessageInput) => this.request<components['schemas']['MessageResponse']>(kind === 'channel' ? `/api/v1/channels/${id}/messages` : `/api/v1/direct_conversations/${id}/messages`, { method: 'POST', body: JSON.stringify(typeof input === 'string' ? { body: input, send_push: true } : input) });
  updateMessage = (id: number, body: string, mentionUserIds: number[] = []) => this.request<components['schemas']['MessageResponse']>(`/api/v1/messages/${id}`, { method: 'PATCH', body: JSON.stringify({ body, mention_user_ids: mentionUserIds }) });
  messageDestination = (id: number) => this.request<MessageDestination>(`/api/v1/messages/${id}/destination`);
  messageThread = (id: number, options: ThreadWindowOptions = {}) => this.request<components['schemas']['ThreadResponse']>(`/api/v1/messages/${id}/thread${queryString({ window: 1, ...options })}`);
  deleteMessage = (id: number) => this.request<components['schemas']['MessageResponse']>(`/api/v1/messages/${id}`, { method: 'DELETE' });
  pinMessage = (id: number, remove = false) => this.request<components['schemas']['MessageResponse']>(`/api/v1/messages/${id}/pin`, { method: remove ? 'DELETE' : 'PATCH' });
  react = (id: number, emoji: string, remove = false) => this.request<components['schemas']['MessageResponse']>(`/api/v1/messages/${id}/reactions`, { method: remove ? 'DELETE' : 'POST', body: JSON.stringify({ emoji }) });
  updatePreference = (kind: 'channel' | 'dm', id: number, muted: boolean) => this.request<components['schemas']['MessagePreferenceResponse']>('/api/v1/message_preferences', { method: 'PATCH', body: JSON.stringify({ target_type: kind === 'channel' ? 'Channel' : 'DirectConversation', target_id: id, muted }) });
  presignAttachment = (kind: 'channel' | 'dm', id: number, filename: string, contentType: string) => this.request<components['schemas']['MessageAttachmentPresignResponse']>('/api/v1/message_attachments/presign', { method: 'POST', body: JSON.stringify({ ...(kind === 'channel' ? { channel_id: id } : { direct_conversation_id: id }), filename, content_type: contentType }) });
  availableUsers = (workspaceId: number) => this.request<components['schemas']['AvailableDirectUsersResponse']>(`/api/v1/direct_conversations/available_users?workspace_id=${workspaceId}`);
  createDm = (workspaceId: number, userIds: number[]) => this.request<components['schemas']['DirectConversationResponse']>('/api/v1/direct_conversations', { method: 'POST', body: JSON.stringify({ workspace_id: workspaceId, user_ids: userIds }) });
  createCohortDm = (cohortId: number, userIds: number[]) => this.request<components['schemas']['DirectConversationResponse']>('/api/v1/direct_conversations', { method: 'POST', body: JSON.stringify({ cohort_id: cohortId, user_ids: userIds }) });
  cableToken = () => this.request<components['schemas']['CableTokenResponse']>('/api/v1/cable_token', { method: 'POST' });
  registerDevice = (token: string, platform: string, deviceId: string | null, appVersion: string | null) => this.request<components['schemas']['MobilePushTokenResponse']>('/api/v1/mobile_push_tokens', { method: 'POST', body: JSON.stringify({ token, platform, device_id: deviceId, app_version: appVersion }) });
  unregisterDevice = (token: string) => this.request<void>(`/api/v1/mobile_push_tokens?token=${encodeURIComponent(token)}`, { method: 'DELETE' });
  mobilePushConfig = () => this.request<MobilePushConfig>('/api/v1/mobile_push_tokens/config');
  // Optional course reminders (W9.3). Access-ending reminders are essential and arrive either way.
  cohortEmailPreference = (schoolSlug: string, signal?: AbortSignal) =>
    this.request<components['schemas']['CohortEmailPreferenceResponse']>('/api/v1/cohort_email_preference', {
      signal, cache: 'no-store', headers: { [SCHOOL_SELECTOR_HEADER]: schoolSlug },
    });
  updateCohortEmailPreference = (schoolSlug: string, enabled: boolean) =>
    this.request<components['schemas']['CohortEmailPreferenceResponse']>('/api/v1/cohort_email_preference', {
      method: 'PATCH', headers: { [SCHOOL_SELECTOR_HEADER]: schoolSlug },
      body: JSON.stringify({ optional_cohort_email_enabled: enabled }),
    });
  nudgePreference = (signal?: AbortSignal) => this.request<components['schemas']['NudgePreferenceResponse']>('/api/v1/nudge_preferences', { signal });
  updateNudgePreference = (enabled: boolean) => this.request<components['schemas']['NudgePreferenceResponse']>('/api/v1/nudge_preferences', { method: 'PATCH', body: JSON.stringify({ learner_nudges_enabled: enabled }) });
  updateMobilePushPreference = (enabled: boolean) => this.request<MobilePushConfig>('/api/v1/mobile_push_tokens/preferences', { method: 'PATCH', body: JSON.stringify({ notifications_enabled: enabled }) });
  searchEverything = (query: string) => this.request<components['schemas']['SearchResponse']>(`/api/v1/search?q=${encodeURIComponent(query)}`);
  search = (query: string) => this.request<components['schemas']['MessageSearchResponse']>(`/api/v1/messages/search?q=${encodeURIComponent(query)}&limit=30`);
  // Private learner calendar subscription: never persist status or bearer URLs.
  calendarSubscription = (signal?: AbortSignal) =>
    this.request<components['schemas']['CalendarSubscriptionStatus']>('/api/v1/calendar_subscription', { signal });
  issueCalendarSubscription = (generation: string, signal?: AbortSignal) =>
    this.request<components['schemas']['CalendarSubscriptionLink']>('/api/v1/calendar_subscription', {
      method: 'POST',
      body: JSON.stringify({ generation }),
      signal,
    });
  rotateCalendarSubscription = (generation: string, signal?: AbortSignal) =>
    this.request<components['schemas']['CalendarSubscriptionLink']>('/api/v1/calendar_subscription/rotate', {
      method: 'POST',
      body: JSON.stringify({ generation }),
      signal,
    });
  revokeCalendarSubscription = (generation: string, signal?: AbortSignal) =>
    this.request<components['schemas']['CalendarSubscriptionStatus']>('/api/v1/calendar_subscription', {
      method: 'DELETE',
      body: JSON.stringify({ generation }),
      signal,
    });
}

export function websocketUrl(token: string) {
  const base = API_URL.replace(/^http:/, 'ws:').replace(/^https:/, 'wss:');
  return `${base}/cable?token=${encodeURIComponent(token)}`;
}

export function websocketOrigin() { return API_URL; }

export type { MessageEvent };
