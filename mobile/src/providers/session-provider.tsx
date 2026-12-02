import { clearPlaybackRate } from '@/lib/playback-rate';
import { clearIncomingLink } from '@/lib/incoming-link';
import { clearHeldNotifications } from '@/lib/held-notification';
import { useViewerTimeZone } from '@/lib/use-viewer-time-zone';
import { configureSchoolTime, configureViewerTime } from '../lib/school-time';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { createContext, type PropsWithChildren, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';

import { Alert, AppState } from 'react-native';

import { ApiError, CsgApi } from '@/lib/api';
import {
  clearMaintenanceStateIfEpoch,
  getMaintenanceEpoch,
  getMaintenanceState,
  maintenanceRetryDelayMs,
  setMaintenanceExempt,
  setMaintenanceStateIfEpoch,
  subscribeMaintenance,
} from '@/lib/maintenance-mode';
import { clearSchoolInvitation, loadSchoolInvitation, peekSchoolInvitation, subscribeSchoolInvitation, type SchoolInvitation } from '@/lib/school-invitation';
import { demoUser } from '@/lib/demo-data';
import { PUSH_TOKEN_KEY, registerPushNotifications } from '@/lib/push-notifications';
import { clearLearningCache } from '@/lib/learning-cache';
import { activateUserConversationStorage, clearUserConversationStorage } from '@/lib/conversation-storage';
import {
  canUseCachedSession,
  isSchoolAccessDenied,
  isSchoolActionUnavailable,
  isSchoolSelectionRequired,
  isSessionAccessDenied,
  parseCachedSession,
  serializeCachedSession,
  sessionCacheKey,
} from '@/lib/session-access';
import {
  activeSchoolFromSession,
  activeSchoolStorageKey,
  clearStoredActiveSchool,
  headerSlugForActiveSchool,
  IMPLICIT_CSG_SCHOOL_SLUG,
  loadStoredActiveSchool,
  matchesUserExactScopedStorageKey,
  normalizeSchoolScope,
  normalizeSchoolSlug,
  parseSelectableSchools,
  resetActiveSchoolScope,
  saveStoredActiveSchool,
  SCHOOL_ACCESS_REJECTED_MESSAGE,
  SCHOOL_ACTION_UNAVAILABLE_MESSAGE,
  setActiveSchoolScope,
  type ActiveSchool,
  type SchoolScope,
  type SelectableSchool,
} from '@/lib/school-context';
import { applySchoolBrand, resetSchoolBrand } from '@/lib/school-brand';
import { clearUserSubmissionDrafts } from '@/lib/submission-storage';
import { clearUserLessonEditorDrafts } from '@/lib/curriculum-draft-storage';
import { beginUserStorageCleanup } from '@/lib/user-storage-lifecycle';
import type { SessionEnrollment, SessionUser } from '@/lib/types';
import { useCsgAuth } from './auth-provider';

interface SessionValue {
  deviceZone?: string;
  schoolActivationOn?: boolean;
  updateTimeZone?: (zone: string | null, source: 'auto' | 'manual') => Promise<void>;
  api: CsgApi;
  user: SessionUser | null;
  enrollments: SessionEnrollment[];
  school: ActiveSchool | null;
  schoolScope: SchoolScope;
  availableSchools: SelectableSchool[];
  schoolSelectionRequired: boolean;
  schoolActionUnavailable: boolean;
  loading: boolean;
  error: string | null;
  accessDenied: boolean;
  accessRefreshError: boolean;
  refresh: () => Promise<void>;
  requestSchoolSelection: () => void;
  selectSchool: (slug: string, options?: { id?: number | null; name?: string | null; shortName?: string | null }) => Promise<void>;
  signOut: () => Promise<void>;
}

const SessionContext = createContext<SessionValue | null>(null);

async function allUserSessionCacheKeys(subject: string): Promise<string[]> {
  const legacyKey = `csg.session.user.${subject}`;
  const prefix = `csg.session.user.${subject}.school.`;
  const keys = new Set<string>([legacyKey, activeSchoolStorageKey(subject)]);
  const storedKeys = await AsyncStorage.getAllKeys().catch(() => [] as string[]);
  // Settled-fallback markers are intentionally kept across sign-out: they are
  // keyed per user, hold only key names, and keep preserved legacy items (like
  // recent searches) from resurfacing after sign-out and sign-in.
  for (const key of storedKeys) {
    if (key.startsWith(prefix)) {
      keys.add(key);
    }
  }
  return Array.from(keys);
}

async function allUserScopedProviderKeys(userId: number): Promise<string[]> {
  const kinds = ['inbox', 'workspaces', 'workspace.active', 'cohort.active'];
  const keys = new Set<string>(kinds.map((kind) => `csg.${kind}.${userId}`));
  const storedKeys = await AsyncStorage.getAllKeys().catch(() => [] as string[]);
  for (const key of storedKeys) {
    if (kinds.some((kind) => matchesUserExactScopedStorageKey(key, kind, userId))) {
      keys.add(key);
    }
  }
  return Array.from(keys);
}

async function fetchSelectableSchools(api: CsgApi): Promise<SelectableSchool[]> {
  try {
    const response = await api.mySchools();
    return parseSelectableSchools(response?.schools);
  } catch {
    return []; // The picker also supports manual school code entry.
  }
}

export function SessionProvider({ children }: PropsWithChildren) {
  const auth = useCsgAuth();
  const api = useMemo(() => new CsgApi(auth.getToken), [auth.getToken]);
  const [user, setUser] = useState<SessionUser | null>(auth.demo ? demoUser : null);
  const [enrollments, setEnrollments] = useState<SessionEnrollment[]>([]);
  const [schoolActivationOn, setSchoolActivationOn] = useState(false);
  const [school, setSchool] = useState<ActiveSchool | null>(null);
  const [schoolScope, setSchoolScope] = useState<SchoolScope>(IMPLICIT_CSG_SCHOOL_SLUG);
  const [availableSchools, setAvailableSchools] = useState<SelectableSchool[]>([]);
  const [schoolSelectionRequired, setSchoolSelectionRequired] = useState(false);
  const [schoolActionUnavailable, setSchoolActionUnavailable] = useState(false);
  const [sessionSubject, setSessionSubject] = useState<string | null>(auth.demo ? 'demo' : null);
  const [loading, setLoading] = useState(!auth.demo);
  const [error, setError] = useState<string | null>(null);
  const [accessDenied, setAccessDenied] = useState(false);
  const [sessionRefreshFailed, setSessionRefreshFailed] = useState(false);
  const userIdRef = useRef<number | null>(user?.id ?? null);
  const userRoleRef = useRef<SessionUser['role'] | null>(user?.role ?? null);
  const lastUserIdRef = useRef<number | null>(user?.id ?? null);
  const activeSchoolRef = useRef<ActiveSchool | null>(null);
  const storedSchoolLoadedSubjectRef = useRef<string | null>(null);
  const storedSchoolPromiseRef = useRef<{ subject: string; promise: Promise<ActiveSchool | null> } | null>(null);
  const confirmedBrandRef = useRef(false);
  const refreshGenerationRef = useRef(0);
  const inviteRequestRef = useRef<{ subject: string; invitation: SchoolInvitation; result: ReturnType<CsgApi['session']> } | null>(null);
  const sessionCacheWriteRef = useRef<Promise<void>>(Promise.resolve());
  const pushRegistrationRef = useRef<Promise<void>>(Promise.resolve());
  const pushRegistrationPendingMaintenanceRef = useRef(false);
  const authSubjectRef = useRef(auth.subject);
  const lastLoadedIdentity = useRef({ subject: auth.loaded ? auth.subject : null, signedIn: auth.loaded && auth.signedIn });

  useLayoutEffect(() => {
    if (auth.loaded) {
      const previous = lastLoadedIdentity.current;
      if ((previous.signedIn && !auth.signedIn) || (previous.subject && previous.subject !== auth.subject)) {
        clearIncomingLink();
        void clearHeldNotifications();
        void api.clearCohortFilesZips?.();
        api.setSchoolSlug?.(null);
        activeSchoolRef.current = null;
        confirmedBrandRef.current = false;
        resetActiveSchoolScope();
        resetSchoolBrand();
        setSchool(null);
        setSchoolScope(IMPLICIT_CSG_SCHOOL_SLUG);
        setAvailableSchools([]);
        setSchoolSelectionRequired(false);
        setSchoolActionUnavailable(false);
      }
      lastLoadedIdentity.current = { subject: auth.subject, signedIn: auth.signedIn };
    }
    if (authSubjectRef.current === auth.subject) return;
    authSubjectRef.current = auth.subject;
    userIdRef.current = null;
    userRoleRef.current = null;
    pushRegistrationPendingMaintenanceRef.current = false;
    lastUserIdRef.current = null;
    activeSchoolRef.current = null;
    storedSchoolLoadedSubjectRef.current = null;
    storedSchoolPromiseRef.current = null;
    confirmedBrandRef.current = false;
    api.setSchoolSlug?.(null);
    resetActiveSchoolScope();
    resetSchoolBrand();
    setEnrollments([]);
    setSchool(null);
    setSchoolScope(IMPLICIT_CSG_SCHOOL_SLUG);
    setAvailableSchools([]);
    setSchoolSelectionRequired(false);
    setSchoolActionUnavailable(false);
    refreshGenerationRef.current += 1;
  }, [api, auth.subject, auth.signedIn, auth.loaded]);

  useEffect(() => {
    userIdRef.current = user?.id ?? null;
    userRoleRef.current = user?.role ?? null;
    if (user?.id) lastUserIdRef.current = user.id;
  }, [user?.id, user?.role]);

  // Preload the subject's remembered school so subsequent refreshes can attach
  // X-School-Slug synchronously without an extra async hop.
  useEffect(() => {
    const subject = auth.signedIn && !auth.demo ? auth.subject : null;
    if (!subject) {
      storedSchoolLoadedSubjectRef.current = null;
      storedSchoolPromiseRef.current = null;
      return;
    }
    if (storedSchoolLoadedSubjectRef.current === subject) return;
    let active = true;
    const promise = loadStoredActiveSchool(subject).then((loaded) => {
      if (active && authSubjectRef.current === subject) {
        storedSchoolLoadedSubjectRef.current = subject;
        if (activeSchoolRef.current === null && loaded) activeSchoolRef.current = loaded;
      }
      return loaded;
    });
    storedSchoolPromiseRef.current = { subject, promise };
    return () => { active = false; };
  }, [auth.demo, auth.signedIn, auth.subject]);

  const isMaintenancePushError = (error: unknown) =>
    error instanceof ApiError && error.status === 503 && error.code === 'maintenance';

  const retryDeferredPushRegistration = useCallback((initialAllowImmediateRetry = true) => {
    const scheduleRetry = (allowImmediateRetry: boolean) => {
      if (!pushRegistrationPendingMaintenanceRef.current) return;
      if (!auth.signedIn || auth.demo || userIdRef.current === null || userRoleRef.current === 'observer') return;
      if (getMaintenanceState().active) return;

      const generation = refreshGenerationRef.current;
      const subject = authSubjectRef.current;
      const isCurrent = () => refreshGenerationRef.current === generation && authSubjectRef.current === subject;
      pushRegistrationPendingMaintenanceRef.current = false;

      const retry = pushRegistrationRef.current.catch(() => undefined).then(async () => {
        if (!isCurrent() || userRoleRef.current === 'observer') return;
        if (getMaintenanceState().active) {
          pushRegistrationPendingMaintenanceRef.current = true;
          return;
        }
        try {
          await registerPushNotifications(api, isCurrent);
        } catch (pushError) {
          if (isCurrent() && isMaintenancePushError(pushError)) {
            pushRegistrationPendingMaintenanceRef.current = true;
            if (allowImmediateRetry && !getMaintenanceState().active) {
              queueMicrotask(() => scheduleRetry(false));
            }
          }
          throw pushError;
        }
      });
      pushRegistrationRef.current = retry.catch(() => undefined);
    };

    scheduleRetry(initialAllowImmediateRetry);
  }, [api, auth.demo, auth.signedIn]);

  const runRefresh = useCallback(async (
    initialOverrideSelection?: ActiveSchool | null,
    switchingSchool = false,
  ) => {
    const executeRefresh = async (
      overrideSelection?: ActiveSchool | null,
      retryFlags: { retriedWithoutHeader?: boolean; retriedStoredSchool?: boolean; rejectedSchoolAccess?: boolean } = {},
    ): Promise<void> => {
      const refreshGeneration = ++refreshGenerationRef.current;
    const refreshSubject = auth.subject;
    const isCurrentRefresh = () => refreshGenerationRef.current === refreshGeneration && authSubjectRef.current === refreshSubject;
    setSessionRefreshFailed(false);
    if (!auth.signedIn) {
      if (!isCurrentRefresh()) return;
      api.setSchoolSlug?.(null);
      activeSchoolRef.current = null;
      confirmedBrandRef.current = false;
      resetActiveSchoolScope();
      resetSchoolBrand();
      setUser(null);
      setEnrollments([]);
      setSchool(null);
      setSchoolScope(IMPLICIT_CSG_SCHOOL_SLUG);
      setAvailableSchools([]);
      setSchoolSelectionRequired(false);
      setSchoolActionUnavailable(false);
      setSessionSubject(null);
      setError(null);
      setAccessDenied(false);
      setLoading(false);
      return;
    }
    if (auth.demo) {
      api.setSchoolSlug?.(null);
      activeSchoolRef.current = null;
      confirmedBrandRef.current = false;
      resetActiveSchoolScope();
      resetSchoolBrand();
      setUser(demoUser);
      setEnrollments([]);
      setSchool(null);
      setSchoolScope(IMPLICIT_CSG_SCHOOL_SLUG);
      setAvailableSchools([]);
      setSchoolSelectionRequired(false);
      setSchoolActionUnavailable(false);
      setSessionSubject('demo');
      setError(null);
      setAccessDenied(false);
      setLoading(false);
      return;
    }
    if (!refreshSubject) {
      api.setSchoolSlug?.(null);
      activeSchoolRef.current = null;
      confirmedBrandRef.current = false;
      resetActiveSchoolScope();
      resetSchoolBrand();
      setUser(null);
      setEnrollments([]);
      setSchool(null);
      setSchoolScope(IMPLICIT_CSG_SCHOOL_SLUG);
      setAvailableSchools([]);
      setSchoolSelectionRequired(false);
      setSchoolActionUnavailable(false);
      setSessionSubject(null);
      setError('We could not verify the signed-in account. Please sign in again.');
      setAccessDenied(false);
      setLoading(false);
      return;
    }
    // Session validation after the first successful load is background work.
    // Keeping the existing user mounted prevents token refreshes and foreground
    // revalidation from tearing down the active navigation stack.
    setLoading(!switchingSchool && (userIdRef.current === null || overrideSelection !== undefined));

    const selection: ActiveSchool | null = overrideSelection !== undefined
      ? overrideSelection
      : activeSchoolRef.current;

    const storedInvitation = switchingSchool ? null : peekSchoolInvitation();
    const invitation = storedInvitation === undefined ? await loadSchoolInvitation() : storedInvitation;
    if (!isCurrentRefresh()) return;
    const sentHeaderSlug = headerSlugForActiveSchool(selection);
    if (!switchingSchool) api.setSchoolSlug?.(sentHeaderSlug);

    try {
      // Validate a Profile switch with a request-local selector. Existing
      // screens keep their session, header and offline state until it succeeds.
      let result;
      if (invitation) {
        // Foreground and auth refreshes can overlap. Share redemption so a
        // refresh cannot replay a grant that the previous request just used.
        let request = inviteRequestRef.current;
        if (request?.subject !== refreshSubject || request.invitation !== invitation) {
          request = { subject: refreshSubject, invitation, result: api.session(invitation.slug, invitation.token) };
          inviteRequestRef.current = request;
        }
        try {
          result = await request.result;
        } finally {
          if (inviteRequestRef.current === request) inviteRequestRef.current = null;
        }
      } else {
        try {
          result = switchingSchool && sentHeaderSlug ? await api.session(sentHeaderSlug) : await api.session();
        } catch (sessionError) {
          if (
            sessionError instanceof ApiError
            && sessionError.status === 503
            && sessionError.code === 'maintenance'
            && typeof api.readSession === 'function'
          ) {
            // Writes are paused for maintenance: try the read-only session endpoint
            // so the user stays signed in with fresh read data and intact caches.
            result = await api.readSession(switchingSchool && sentHeaderSlug ? sentHeaderSlug : undefined);
          } else {
            throw sessionError;
          }
        }
      }
      if (!isCurrentRefresh()) {
        if (switchingSchool) throw new Error('The session changed. Choose a school again.');
        return;
      }
      if (invitation) clearSchoolInvitation(invitation);
      if (switchingSchool) {
        if (result.school?.slug !== sentHeaderSlug) throw new Error('This school is no longer available.');
        void api.clearCohortFilesZips?.();
      }
      if (lastUserIdRef.current !== null && lastUserIdRef.current !== result.user.id) {
        clearIncomingLink();
        void clearHeldNotifications();
      }
      const hasExplicitSessionSchools = Array.isArray(result.schools) || Array.isArray(result.available_schools);
      const sessionSchools = parseSelectableSchools(result.schools ?? result.available_schools);
      const isLegacyFlagOffSession = !hasExplicitSessionSchools
        && result.school?.id == null
        && !normalizeSchoolSlug(result.school?.slug ?? result.school?.brand?.slug ?? null)
        && result.school?.brand?.school_id == null;
      const resolvedSchool = activeSchoolFromSession(result.school, Boolean(invitation || selection?.explicit) && !isLegacyFlagOffSession);
      const resolvedScope = normalizeSchoolScope(resolvedSchool);
      const resolvedHeaderSlug = headerSlugForActiveSchool(resolvedSchool);
      activeSchoolRef.current = resolvedSchool;
      api.setSchoolSlug?.(resolvedHeaderSlug);
      setActiveSchoolScope(resolvedSchool ?? resolvedScope, {
        allowLegacyFallback: !resolvedSchool?.explicit && sessionSchools.length <= 1,
      });
      activateUserConversationStorage(result.user.id);
      configureSchoolTime(result.school);
      setSchoolActivationOn(Boolean(result.school?.id && result.school.slug));
      applySchoolBrand(result.school?.brand);
      confirmedBrandRef.current = true;
      void api.pruneExpiredCohortFilesZips?.();

      if (hasExplicitSessionSchools) {
        setAvailableSchools(sessionSchools);
      } else if (isLegacyFlagOffSession) {
        setAvailableSchools([]);
      }

      setSchool(resolvedSchool);
      setSchoolScope(resolvedScope);
      setSchoolSelectionRequired(false);
      setSchoolActionUnavailable(false);
      userIdRef.current = result.user.id;
      userRoleRef.current = result.user.role;
      setUser(result.user);
      setEnrollments(result.enrollments || []);
      setSessionSubject(refreshSubject);
      setError(null);
      setAccessDenied(false);

      // The authenticated server session is authoritative. A device-storage
      // failure must not turn a valid sign-in into a session failure.
      const resolvedCacheKey = sessionCacheKey(refreshSubject, resolvedScope);
      const serializedUser = serializeCachedSession(result.user, result.enrollments || [], refreshSubject, result.school);
      const cacheWrite = sessionCacheWriteRef.current.catch(() => undefined).then(async () => {
        if (!isCurrentRefresh()) return;
        await saveStoredActiveSchool(refreshSubject, resolvedSchool);
        if (!isCurrentRefresh()) {
          await clearStoredActiveSchool(refreshSubject);
          return;
        }
        await AsyncStorage.setItem(resolvedCacheKey, serializedUser);
        if (!isCurrentRefresh()) await AsyncStorage.removeItem(resolvedCacheKey);
      });
      sessionCacheWriteRef.current = cacheWrite.catch(() => undefined);

      const pushRegistration = pushRegistrationRef.current.catch(() => undefined).then(async () => {
        if (!isCurrentRefresh() || result.user.role === 'observer') return;
        if (getMaintenanceState().active) {
          pushRegistrationPendingMaintenanceRef.current = true;
          return;
        }
        pushRegistrationPendingMaintenanceRef.current = false;
        try {
          await registerPushNotifications(api, isCurrentRefresh);
        } catch (pushError) {
          if (isCurrentRefresh() && isMaintenancePushError(pushError)) {
            pushRegistrationPendingMaintenanceRef.current = true;
            if (!getMaintenanceState().active) {
              queueMicrotask(() => retryDeferredPushRegistration(false));
            }
          }
          throw pushError;
        }
      });
      pushRegistrationRef.current = pushRegistration.catch(() => undefined);
    } catch (requestError) {
      if (switchingSchool) throw requestError;
      if (!isCurrentRefresh()) return;
      if (invitation && requestError instanceof ApiError && requestError.code === 'school_invite_invalid') {
        void clearSchoolInvitation(invitation);
        Alert.alert('This invite link has expired or was already used');
        await executeRefresh(selection, retryFlags);
        return;
      }
      if (invitation && isSessionAccessDenied(requestError)) void clearSchoolInvitation(invitation);

      // If a stored/explicit school selector is stale (e.g. membership revoked),
      // drop it and retry once without the header so single-school users recover
      // automatically and multi-school users see the picker.
      if (!invitation && sentHeaderSlug && !retryFlags.retriedWithoutHeader && isSchoolAccessDenied(requestError)) {
        activeSchoolRef.current = null;
        api.setSchoolSlug?.(null);
        resetActiveSchoolScope();
        resetSchoolBrand();
        confirmedBrandRef.current = false;
        await clearStoredActiveSchool(refreshSubject);
        if (!isCurrentRefresh()) return;
        await executeRefresh(null, { retriedWithoutHeader: true, retriedStoredSchool: true, rejectedSchoolAccess: true });
        return;
      }

      if (isSchoolSelectionRequired(requestError)) {
        // If a remembered school wasn't preloaded before this refresh started,
        // apply it now and retry once before asking the user to pick again.
        if (!sentHeaderSlug && !retryFlags.retriedStoredSchool) {
          const stored = storedSchoolPromiseRef.current?.subject === refreshSubject
            ? await storedSchoolPromiseRef.current.promise
            : await loadStoredActiveSchool(refreshSubject);
          if (!isCurrentRefresh()) return;
          storedSchoolLoadedSubjectRef.current = refreshSubject;
          if (stored && headerSlugForActiveSchool(stored)) {
            activeSchoolRef.current = stored;
            await executeRefresh(stored, { retriedStoredSchool: true });
            return;
          }
        }

        activeSchoolRef.current = null;
        api.setSchoolSlug?.(null);
        resetActiveSchoolScope();
        resetSchoolBrand();
        confirmedBrandRef.current = false;
        void clearStoredActiveSchool(refreshSubject);

        const choices = requestError.schools?.length ? requestError.schools : await fetchSelectableSchools(api);
        if (!isCurrentRefresh()) return;
        setAvailableSchools(choices);
        setSchool(null);
        setSchoolScope(IMPLICIT_CSG_SCHOOL_SLUG);
        setSchoolSelectionRequired(true);
        setSchoolActionUnavailable(false);
        setUser(null);
        setEnrollments([]);
        setSessionSubject(null);
        setAccessDenied(false);
        setError(retryFlags.rejectedSchoolAccess ? SCHOOL_ACCESS_REJECTED_MESSAGE : requestError.message || 'Select a school to continue');
        return;
      }

      if (isSchoolActionUnavailable(requestError)) {
        const choices = await fetchSelectableSchools(api);
        if (!isCurrentRefresh()) return;
        if (choices.length > 0) setAvailableSchools(choices);
        resetSchoolBrand();
        confirmedBrandRef.current = false;
        setSchoolSelectionRequired(false);
        setSchoolActionUnavailable(true);
        setUser(null);
        setEnrollments([]);
        setSessionSubject(null);
        setAccessDenied(false);
        setError(requestError.message || SCHOOL_ACTION_UNAVAILABLE_MESSAGE);
        return;
      }

      let fallbackSelection = selection;
      if (fallbackSelection === null && storedSchoolLoadedSubjectRef.current !== refreshSubject) {
        const stored = storedSchoolPromiseRef.current?.subject === refreshSubject
          ? await storedSchoolPromiseRef.current.promise
          : await loadStoredActiveSchool(refreshSubject);
        if (!isCurrentRefresh()) return;
        storedSchoolLoadedSubjectRef.current = refreshSubject;
        if (stored) {
          fallbackSelection = stored;
          activeSchoolRef.current = stored;
        }
      }
      const expectedScope = normalizeSchoolScope(fallbackSelection);
      const currentUserCacheKey = sessionCacheKey(refreshSubject, expectedScope);
      const cached = await AsyncStorage.getItem(currentUserCacheKey).catch(() => null);
      // A superseded denial must not delete credentials or caches written by a
      // newer refresh for the same subject.
      if (!isCurrentRefresh()) return;
      const cachedSession = cached ? parseCachedSession(cached, refreshSubject, expectedScope) : null;
      const cachedUser = cachedSession?.user || null;

      if (isSessionAccessDenied(requestError)) {
        await clearHeldNotifications();
        if (!isCurrentRefresh()) return;
        await api.clearCohortFilesZips?.();
        if (!isCurrentRefresh()) return;
        api.setSchoolSlug?.(null);
        activeSchoolRef.current = null;
        confirmedBrandRef.current = false;
        resetActiveSchoolScope();
        resetSchoolBrand();
        const cleanupUserId = userIdRef.current || cachedUser?.id || null;
        const keys = [PUSH_TOKEN_KEY, ...(await allUserSessionCacheKeys(refreshSubject))];
        if (cleanupUserId) {
          const cleanup = beginUserStorageCleanup(cleanupUserId);
          keys.push(...(await allUserScopedProviderKeys(cleanupUserId)));
          await Promise.all([
            clearLearningCache(cleanupUserId, cleanup),
            clearUserConversationStorage(cleanupUserId, cleanup),
            clearUserSubmissionDrafts(cleanupUserId, cleanup),
            clearUserLessonEditorDrafts(cleanupUserId, cleanup),
            clearPlaybackRate(cleanup),
          ].map((operation) => operation.catch(() => undefined)));
        }
        if (!isCurrentRefresh()) return;
        await sessionCacheWriteRef.current;
      await AsyncStorage.multiRemove(keys).catch(() => undefined);
        if (!isCurrentRefresh()) return;
        setUser(null);
        setEnrollments([]);
        setSchool(null);
        setSchoolScope(IMPLICIT_CSG_SCHOOL_SLUG);
        setAvailableSchools([]);
        setSchoolSelectionRequired(false);
        setSchoolActionUnavailable(false);
        setSessionSubject(null);
        setAccessDenied(true);
      } else if (canUseCachedSession(requestError)) {
        setSessionRefreshFailed(true);
        // An observer must confirm the school's current acknowledgement online.
        if (cachedUser && cachedUser.role !== 'observer') {
          setActiveSchoolScope(fallbackSelection ?? expectedScope);
          activateUserConversationStorage(cachedUser.id);
          configureSchoolTime(cachedSession?.school);
          setSchoolActivationOn(Boolean(cachedSession?.school?.id && cachedSession.school.slug));
          if (!confirmedBrandRef.current) resetSchoolBrand();
          setSchool(fallbackSelection);
          setSchoolScope(expectedScope);
          setSchoolSelectionRequired(false);
          setSchoolActionUnavailable(false);
          userIdRef.current = cachedUser.id;
          setUser(cachedUser);
          setEnrollments(cachedSession?.enrollments || []);
          setSessionSubject(refreshSubject);
        } else {
          if (cached && !cachedUser) await AsyncStorage.removeItem(currentUserCacheKey).catch(() => undefined);
          if (!isCurrentRefresh()) return;
          resetSchoolBrand();
          confirmedBrandRef.current = false;
          setUser(null);
          setEnrollments([]);
          setSessionSubject(null);
        }
      } else {
        resetSchoolBrand();
        confirmedBrandRef.current = false;
        setUser(null);
        setEnrollments([]);
        setSchoolSelectionRequired(false);
        setSchoolActionUnavailable(false);
        setSessionSubject(null);
        if (!(requestError instanceof ApiError)) setSessionRefreshFailed(true);
      }
      setError((requestError as Error).message);
    } finally {
      if (isCurrentRefresh()) setLoading(false);
    }
    };

    await executeRefresh(initialOverrideSelection);
  }, [api, auth.demo, auth.signedIn, auth.subject, retryDeferredPushRegistration]);

  const refresh = useCallback(async () => {
    await runRefresh();
  }, [runRefresh]);

  useEffect(() => {
    if (!auth.loaded || !auth.signedIn) return;
    return subscribeSchoolInvitation(() => void refresh());
  }, [auth.loaded, auth.signedIn, refresh]);

  useLayoutEffect(() => {
    setMaintenanceExempt(Boolean(auth.signedIn && user?.maintenance_exempt));
    return () => setMaintenanceExempt(false);
  }, [auth.signedIn, user?.maintenance_exempt]);

  useEffect(() => {
    if (!auth.loaded || !auth.signedIn || auth.demo) return;

    let disposed = false;
    let foreground = AppState.currentState === 'active';
    let pollTimer: ReturnType<typeof setTimeout> | undefined;
    let pollPending = false;
    const cancelPoll = () => {
      clearTimeout(pollTimer);
      pollTimer = undefined;
    };
    const schedulePoll = () => {
      const { active, retryAfter } = getMaintenanceState();
      if (!foreground || !active) {
        cancelPoll();
        return;
      }
      if (pollPending || pollTimer !== undefined || typeof api.maintenanceStatus !== 'function') return;
      pollTimer = setTimeout(pollMaintenance, maintenanceRetryDelayMs(retryAfter));
    };

    function pollMaintenance() {
      cancelPoll();
      if (!foreground || pollPending || !getMaintenanceState().active || typeof api.maintenanceStatus !== 'function') return;
      pollPending = true;
      const startedEpoch = getMaintenanceEpoch();
      void api.maintenanceStatus()
        .then((status) => {
          if (disposed) return;
          if (status?.active) {
            setMaintenanceStateIfEpoch(startedEpoch, {
              active: true,
              message: status.message,
              endsAt: status.ends_at,
              retryAfter: status.retry_after,
            });
          } else if (status) {
            if (clearMaintenanceStateIfEpoch(startedEpoch) && !getMaintenanceState().active) {
              retryDeferredPushRegistration();
            }
          }
        })
        .catch(() => undefined)
        .finally(() => {
          pollPending = false;
          schedulePoll();
        });
    }

    const unsubscribeMaintenance = subscribeMaintenance(() => {
      if (!getMaintenanceState().active) retryDeferredPushRegistration();
      schedulePoll();
    });
    const appStateSubscription = AppState.addEventListener('change', (nextState) => {
      foreground = nextState === 'active';
      if (!foreground) {
        cancelPoll();
      } else if (getMaintenanceState().active) {
        pollMaintenance();
      } else {
        retryDeferredPushRegistration();
      }
    });
    schedulePoll();

    return () => {
      disposed = true;
      foreground = false;
      cancelPoll();
      unsubscribeMaintenance();
      appStateSubscription?.remove?.();
    };
  }, [api, auth.demo, auth.loaded, auth.signedIn, retryDeferredPushRegistration]);

  const requestSchoolSelection = useCallback(() => {
    setSchoolActionUnavailable(false);
    setSchoolSelectionRequired(true);
  }, []);

  const selectSchool = useCallback(async (
    slug: string,
    options?: { id?: number | null; name?: string | null; shortName?: string | null },
  ) => {
    const normalized = normalizeSchoolSlug(slug);
    if (!normalized) return;
    const nextSelection: ActiveSchool = {
      id: options?.id ?? null,
      slug: normalized,
      name: options?.name ?? null,
      shortName: options?.shortName ?? null,
      explicit: true,
    };
    if (userIdRef.current !== null && auth.signedIn && authSubjectRef.current === auth.subject) {
      await runRefresh(nextSelection, true);
      return;
    }

    void api.clearCohortFilesZips?.();
    activeSchoolRef.current = nextSelection;
    confirmedBrandRef.current = false;
    resetSchoolBrand();
    const nextScope = setActiveSchoolScope(nextSelection);
    api.setSchoolSlug?.(headerSlugForActiveSchool(nextSelection));
    setSchool(nextSelection);
    setSchoolScope(nextScope);
    setSchoolSelectionRequired(false);
    setSchoolActionUnavailable(false);
    setUser(null);
    setEnrollments([]);
    setSessionSubject(null);
    setError(null);
    setLoading(true);
    if (auth.subject) {
      await saveStoredActiveSchool(auth.subject, nextSelection);
    }
    await runRefresh(nextSelection);
  }, [api, auth.signedIn, auth.subject, runRefresh]);

  useEffect(() => {
    if (!auth.loaded) return undefined;
    const frame = requestAnimationFrame(() => void refresh());
    return () => {
      cancelAnimationFrame(frame);
      refreshGenerationRef.current += 1;
    };
  }, [auth.loaded, auth.signedIn, auth.subject, refresh]);

  const signOut = useCallback(async () => {
    clearIncomingLink();
    pushRegistrationPendingMaintenanceRef.current = false;
    refreshGenerationRef.current += 1;
    try {
      await clearSchoolInvitation();
      await clearHeldNotifications();
      await api.clearCohortFilesZips?.();
      const pushToken = await AsyncStorage.getItem(PUSH_TOKEN_KEY).catch(() => null);
      if (pushToken && !auth.demo) await api.unregisterDevice(pushToken).catch(() => undefined);
      await clearHeldNotifications();
      api.setSchoolSlug?.(null);
      activeSchoolRef.current = null;
      confirmedBrandRef.current = false;
      resetActiveSchoolScope();
      resetSchoolBrand();

      let cleanupUserId = (auth.demo || sessionSubject === auth.subject ? user?.id : null) || lastUserIdRef.current;
      if (!cleanupUserId && auth.subject) {
        const currentCacheKey = sessionCacheKey(auth.subject, schoolScope);
        const cached = await AsyncStorage.getItem(currentCacheKey).catch(() => null);
        const cachedUser = cached ? parseCachedSession(cached, auth.subject)?.user : null;
        if (cachedUser) cleanupUserId = cachedUser.id;
      }
      const keys = [PUSH_TOKEN_KEY];
      if (auth.subject) keys.push(...(await allUserSessionCacheKeys(auth.subject)));
      if (cleanupUserId) {
        keys.push(...(await allUserScopedProviderKeys(cleanupUserId)));
        const cleanup = beginUserStorageCleanup(cleanupUserId);
        await Promise.all([
          clearLearningCache(cleanupUserId, cleanup),
          clearUserConversationStorage(cleanupUserId, cleanup),
          clearUserSubmissionDrafts(cleanupUserId, cleanup),
          clearUserLessonEditorDrafts(cleanupUserId, cleanup),
          clearPlaybackRate(cleanup),
        ].map((operation) => operation.catch(() => undefined)));
      }
      await AsyncStorage.multiRemove(keys).catch(() => undefined);
    } finally {
      await auth.signOut();
      setEnrollments([]);
      setSchool(null);
      setSchoolScope(IMPLICIT_CSG_SCHOOL_SLUG);
      setAvailableSchools([]);
      setSchoolSelectionRequired(false);
      setSchoolActionUnavailable(false);
      lastUserIdRef.current = null;
    }
  }, [api, auth, schoolScope, sessionSubject, user]);

  const visibleUser = auth.demo || (auth.subject !== null && sessionSubject === auth.subject) ? user : null;
  const saveTimeZone = useCallback(async (zone: string | null, source: 'auto' | 'manual', explicit: boolean, signal: AbortSignal) => {
    const subject = authSubjectRef.current;
    const userId = userIdRef.current;
    const scope = normalizeSchoolScope(activeSchoolRef.current);
    const generation = refreshGenerationRef.current;
    if (!subject || !userId) return;

    const isCurrent = () => !signal.aborted && authSubjectRef.current === subject &&
      userIdRef.current === userId && normalizeSchoolScope(activeSchoolRef.current) === scope &&
      refreshGenerationRef.current === generation;

    const response = await api.updateTimeZone({ time_zone: zone, time_zone_source: source, explicit }, signal);
    if (!isCurrent()) return;
    const preference = { time_zone: response.time_zone, time_zone_source: response.time_zone_source };
    setUser((current) => current?.id === userId ? { ...current, ...preference } : current);

    const key = sessionCacheKey(subject, scope);
    sessionCacheWriteRef.current = sessionCacheWriteRef.current.then(async () => {
      if (!isCurrent()) return;
      const stored = await AsyncStorage.getItem(key);
      const cached = stored ? parseCachedSession(stored, subject, scope) : null;
      if (!isCurrent() || cached?.user.id !== userId) return;
      await AsyncStorage.setItem(key, serializeCachedSession({ ...cached.user, ...preference }, cached.enrollments, subject, cached.school));
    }).catch(() => undefined);
    await sessionCacheWriteRef.current;
  }, [api]);
  const { deviceZone, updateTimeZone } = useViewerTimeZone(visibleUser, auth.demo ? null : auth.subject, saveTimeZone);
  configureViewerTime(visibleUser);
  const value = useMemo(() => ({
    api,
    deviceZone,
    schoolActivationOn,
    updateTimeZone,
    user: visibleUser,
    enrollments: visibleUser ? enrollments : [],
    school,
    schoolScope,
    availableSchools,
    schoolSelectionRequired,
    schoolActionUnavailable,
    loading,
    error,
    accessDenied,
    accessRefreshError: accessDenied && sessionRefreshFailed,
    refresh,
    requestSchoolSelection,
    selectSchool,
    signOut,
  }), [
    api,
    deviceZone,
    schoolActivationOn,
    updateTimeZone,
    visibleUser,
    enrollments,
    school,
    schoolScope,
    availableSchools,
    schoolSelectionRequired,
    schoolActionUnavailable,
    loading,
    error,
    accessDenied,
    sessionRefreshFailed,
    refresh,
    requestSchoolSelection,
    selectSchool,
    signOut,
  ]);
  return <SessionContext.Provider value={value}>{children}</SessionContext.Provider>;
}

export function useSession() {
  const value = useContext(SessionContext);
  if (!value) throw new Error('useSession must be used within SessionProvider');
  return value;
}
