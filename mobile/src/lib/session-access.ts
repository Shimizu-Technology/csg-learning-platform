import { type SchoolTimeConfig } from './school-time';
import { ApiError } from './api';
import {
  COMMUNITY_POLICY_NOT_CONFIGURED_CODE,
  isImplicitCsgScope,
  normalizeSchoolScope,
  SCHOOL_ACCESS_REQUIRED_CODE,
  SCHOOL_ACTION_UNAVAILABLE_CODE,
  SCHOOL_SELECTION_REQUIRED_CODE,
  type SchoolScope,
} from './school-context';
import type { SessionEnrollment, SessionUser } from './types';

const ACCESS_DENIED_CODES = new Set([
  'account_not_authorized',
  'account_archived',
  'identity_unverified',
  'identity_conflict',
  'school_invite_invalid',
]);
const SESSION_CACHE_VERSION = 4;

export interface CachedSchoolConfig extends SchoolTimeConfig {
  id?: number;
  slug?: string;
}

interface CachedSession {
  version: typeof SESSION_CACHE_VERSION;
  subject: string;
  school?: CachedSchoolConfig;
  user: SessionUser;
  enrollments: SessionEnrollment[];
}

export interface CachedSessionData {
  school?: CachedSchoolConfig;
  user: SessionUser;
  enrollments: SessionEnrollment[];
}

function validSchool(value: unknown): value is CachedSchoolConfig {
  if (!value || typeof value !== "object") return false;
  const school = value as Record<string, unknown>;
  if (typeof school.time_zone !== "string" || typeof school.time_zone_label !== "string") return false;
  if (school.id !== undefined && (!Number.isInteger(school.id) || (school.id as number) <= 0)) return false;
  if (school.slug !== undefined && typeof school.slug !== 'string') return false;
  try { new Intl.DateTimeFormat("en", { timeZone: school.time_zone }); return true; } catch { return false; }
}

function nullableString(value: unknown) {
  return value === null || typeof value === 'string';
}

function validCommunityPolicy(value: unknown) {
  if (value === undefined || value === null) return true;
  if (typeof value !== 'object') return false;
  const policy = value as Record<string, unknown>;
  return typeof policy.version === 'string'
    && typeof policy.accepted === 'boolean'
    && nullableString(policy.accepted_at)
    && typeof policy.privacy_url === 'string'
    && typeof policy.terms_url === 'string'
    && typeof policy.deletion_url === 'string';
}

export function isSessionAccessDenied(error: unknown) {
  return error instanceof ApiError
    && error.status === 403
    && Boolean(error.code && ACCESS_DENIED_CODES.has(error.code));
}

export function isSchoolSelectionRequired(error: unknown): error is ApiError {
  return error instanceof ApiError
    && error.status === 403
    && error.code === SCHOOL_SELECTION_REQUIRED_CODE;
}

export function isSchoolActionUnavailable(error: unknown): error is ApiError {
  return error instanceof ApiError
    && error.status === 403
    && (error.code === SCHOOL_ACTION_UNAVAILABLE_CODE || error.code === COMMUNITY_POLICY_NOT_CONFIGURED_CODE);
}

export function isSchoolAccessDenied(error: unknown): error is ApiError {
  return error instanceof ApiError
    && error.status === 403
    && error.code === SCHOOL_ACCESS_REQUIRED_CODE;
}

export function sessionCacheKey(subject: string, school?: SchoolScope | null): string {
  const scope = normalizeSchoolScope(school);
  return isImplicitCsgScope(scope)
    ? `csg.session.user.${subject}`
    : `csg.session.user.${subject}.school.${scope}`;
}

export function canUseCachedSession(error: unknown) {
  if (!(error instanceof ApiError)) return false;
  return error.status === undefined || error.status === 408 || error.status === 429 || error.status >= 500;
}

function validSessionUser(value: unknown): value is SessionUser {
  if (!value || typeof value !== 'object') return false;
  const user = value as Record<string, unknown>;
  if (!Number.isInteger(user.id) || (user.id as number) <= 0) return false;
  if (!['full_name', 'email', 'role', 'clerk_id', 'first_name', 'last_name'].every((field) => typeof user[field] === 'string')) return false;
  if (!nullableString(user.avatar_url) || !nullableString(user.github_username)) return false;
  if (typeof user.is_admin !== 'boolean' || typeof user.is_staff !== 'boolean') return false;
  return validCommunityPolicy(user.community_policy);
}

function validSessionEnrollment(value: unknown): value is SessionEnrollment {
  if (!value || typeof value !== 'object') return false;
  const enrollment = value as Record<string, unknown>;
  if (!Number.isInteger(enrollment.id) || (enrollment.id as number) <= 0) return false;
  if (typeof enrollment.status !== 'string' || !nullableString(enrollment.enrolled_at)) return false;
  if (!nullableString(enrollment.access_expires_at)) return false;
  if (!enrollment.cohort || typeof enrollment.cohort !== 'object') return false;
  const cohort = enrollment.cohort as Record<string, unknown>;
  return Number.isInteger(cohort.id)
    && (cohort.id as number) > 0
    && ['name', 'cohort_type', 'start_date', 'status'].every((field) => typeof cohort[field] === 'string');
}

function validSessionEnrollments(value: unknown): value is SessionEnrollment[] {
  return Array.isArray(value) && value.every(validSessionEnrollment);
}

// A missing or invalid deadline cannot establish offline read access. Older
// session caches retain the user but must fetch enrollment deadlines online.
export function canReadCachedEnrollment(enrollment: SessionEnrollment, now = Date.now()) {
  return ['active', 'completed'].includes(enrollment.status)
    && (enrollment.access_expires_at === null
      || (typeof enrollment.access_expires_at === 'string' && Date.parse(enrollment.access_expires_at) > now));
}

export function serializeCachedSession(user: SessionUser, enrollments: SessionEnrollment[], subject: string, school?: CachedSchoolConfig) {
  const safeSchool: CachedSchoolConfig | undefined = school
    ? {
        ...(school.id !== undefined ? { id: school.id } : {}),
        ...(school.slug !== undefined ? { slug: school.slug } : {}),
        ...(school.name !== undefined ? { name: school.name } : {}),
        ...(school.product_name !== undefined ? { product_name: school.product_name } : {}),
        ...(school.support_email !== undefined ? { support_email: school.support_email } : {}),
        ...(school.site_url !== undefined ? { site_url: school.site_url } : {}),
        time_zone: school.time_zone,
        time_zone_label: school.time_zone_label,
      }
    : undefined;
  const session: CachedSession = { version: SESSION_CACHE_VERSION, subject, user, enrollments, ...(safeSchool ? { school: safeSchool } : {}) };
  return JSON.stringify(session);
}

export function parseCachedSession(value: string, expectedSubject: string, expectedSchool?: SchoolScope | null): CachedSessionData | null {
  if (!expectedSubject) return null;
  const targetSchool = expectedSchool != null ? normalizeSchoolScope(expectedSchool) : null;
  try {
    const parsed: unknown = JSON.parse(value);
    if (!parsed || typeof parsed !== 'object') return null;
    const cached = parsed as Record<string, unknown>;

    if (cached.version === SESSION_CACHE_VERSION) {
      if (cached.subject !== expectedSubject || !validSessionUser(cached.user) || !validSessionEnrollments(cached.enrollments)) {
        return null;
      }
      const parsedSchool = validSchool(cached.school) ? cached.school : undefined;
      if (targetSchool !== null && normalizeSchoolScope(parsedSchool) !== targetSchool) {
        return null;
      }
      return { user: cached.user, enrollments: cached.enrollments, school: parsedSchool };
    }

    if (targetSchool !== null && !isImplicitCsgScope(targetSchool)) {
      return null;
    }

    if (cached.version === 2 || cached.version === 3) {
      return cached.subject === expectedSubject && validSessionUser(cached.user)
        ? { user: cached.user, enrollments: [] }
        : null;
    }

    // Build 15 and earlier stored the user object directly. That legacy cache
    // is safe to migrate only when its persisted Clerk id matches the subject.
    return validSessionUser(parsed) && parsed.clerk_id === expectedSubject
      ? { user: parsed, enrollments: [] }
      : null;
  } catch {
    return null;
  }
}

export function serializeCachedSessionUser(user: SessionUser, subject: string) {
  return serializeCachedSession(user, [], subject);
}

export function parseCachedSessionUser(value: string, expectedSubject: string): SessionUser | null {
  return parseCachedSession(value, expectedSubject)?.user || null;
}
