import { brand } from '../lib/brand'
import { useGlobalSearchParams, usePathname } from 'expo-router';
import { AccessibilityInfo, AppState, Platform, Text, View } from 'react-native';
import * as Network from 'expo-network';
import { canReadCachedEnrollment, canUseCachedSession } from '@/lib/session-access';
import { useTheme } from './theme-provider';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { createContext, type PropsWithChildren, useCallback, useContext, useEffect, useLayoutEffect, useRef, useState } from 'react';

import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { CohortNoticeClearance } from '@/hooks/use-cohort-notice-clearance';
import { useKeyboardOpen } from '@/hooks/use-keyboard-open';
import { demoDashboard } from '@/lib/demo-learning';
import { demoStaffDashboard } from '@/lib/demo-staff';
import { onWebHandoffClosed } from '@/lib/external-links';
import {
  legacyStorageKey,
  markScopedKeyWritten,
  readWithLegacyFallback,
  resolveSchoolScope,
  scopedStorageKey,
  type SchoolScope,
} from '@/lib/school-context';
import type { AccessibleCohort, SessionEnrollment } from '@/lib/types';
import { useCsgAuth } from './auth-provider';
import { useSession } from './session-provider';

type CohortContextValue = {
  cohorts: AccessibleCohort[];
  selectedCohortId: number | null;
  selectedCohort: AccessibleCohort | null;
  loading: boolean;
  error: string | null;
  stale: boolean;
  refresh: () => Promise<void>;
  selectCohort: (cohortId: number | null) => Promise<void>;
};

type CohortContextState = Omit<CohortContextValue, 'selectedCohort'> & {
  cachedEnrollments: SessionEnrollment[] | null;
};

// Evaluate deadlines at the point of use, including consumer-only renders after
// background suspension. A timer merely prompts a render; it never grants access.
function readableCohorts(cohorts: AccessibleCohort[], cachedEnrollments: SessionEnrollment[] | null) {
  if (cachedEnrollments === null) return cohorts;
  const now = Date.now();
  return cohorts.filter(cohort => {
    const enrollment = cachedEnrollments.find(item => item.cohort.id === cohort.id);
    // Fresh server access can include a cohort absent from the session snapshot.
    // Every known enrollment still constrains access, even after validation.
    return !enrollment || canReadCachedEnrollment(enrollment, now);
  });
}

function accessEndedNotice(enrollments: SessionEnrollment[], cohortId: number | null) {
  const enrollment = enrollments.find(item => item.cohort.id === cohortId);
  const deadline = enrollment?.access_expires_at;
  return deadline && Date.parse(deadline) <= Date.now()
    ? `Your access to ${enrollment.cohort.name} ended on ${new Date(deadline).toLocaleDateString()}.`
    : null;
}

const CohortContext = createContext<CohortContextState | null>(null);
const COHORT_NOTICE_BOTTOM = 90;
// A link that changes the learner's cohort must never do so silently.
const SWITCH_NOTICE_MS = 7000;
export const legacySelectedCohortStorageKey = (userId: number) => legacyStorageKey('cohort.active', String(userId));
export const selectedCohortStorageKey = (userId: number, school?: SchoolScope | null) => scopedStorageKey('cohort.active', String(userId), school);

function defaultCohortId(cohorts: AccessibleCohort[], isAdmin: boolean): number | null {
  if (isAdmin) return null;
  return cohorts.find((cohort) => cohort.status === 'active' && cohort.cohort_type !== 'alumni')?.id
    ?? cohorts.find((cohort) => cohort.status === 'upcoming')?.id
    ?? cohorts.find((cohort) => cohort.status === 'active')?.id
    ?? cohorts[0]?.id ?? null;
}

function demoCohorts(isStaff: boolean): AccessibleCohort[] {
  if (isStaff) return demoStaffDashboard.cohorts.map(({ cohort }) => ({
    id: cohort.id, name: cohort.name, status: cohort.status, cohort_type: cohort.id === 5 ? 'alumni' : 'bootcamp',
    curriculum_name: `${brand.schoolShortName} curriculum`, workspace_id: cohort.id === 4 ? 1 : cohort.id === 5 ? 3 : null, enrollment_status: null,
  }));
  return demoDashboard.cohort ? [{
    id: demoDashboard.cohort.id, name: demoDashboard.cohort.name,
    status: demoDashboard.cohort.status, cohort_type: demoDashboard.cohort.cohort_type,
    curriculum_name: `${brand.schoolShortName} curriculum`, workspace_id: demoDashboard.cohort.id === 4 ? 1 : null, enrollment_status: 'active',
  }] : [];
}

export function CohortProvider({ children }: PropsWithChildren) {
  const auth = useCsgAuth();
  const { colors: c } = useTheme();
  const params = useGlobalSearchParams<{ cohort_id?: string }>();
  const pathname = usePathname();
  const pathId = pathname.match(/^\/cohort\/([1-9]\d*)$/)?.[1];
  const explicitValue = pathId ?? params.cohort_id;
  const explicitId = typeof explicitValue === 'string' && /^[1-9]\d*$/.test(explicitValue) ? Number(explicitValue) : null;
  const [switchNotice, setSwitchNotice] = useState<string | null>(null);
  const [switchNoticeShownAt, setSwitchNoticeShownAt] = useState<number | null>(null);
  const [noticeHeight, setNoticeHeight] = useState(0);
  const keyboardOpen = useKeyboardOpen();
  // Only the latest link switch may start the notice clock; an older one can finish late.
  const switchSequenceRef = useRef(0);
  const { api, user, enrollments, schoolScope: sessionSchoolScope, refresh: refreshSession } = useSession();
  const schoolScope = resolveSchoolScope(sessionSchoolScope);
  const cachedEnrollmentsRef = useRef(enrollments);
  useLayoutEffect(() => { cachedEnrollmentsRef.current = enrollments; }, [enrollments]);
  // Observer screens fetch their own records after the acknowledgement gate.
  const userId = user?.role === 'observer' ? null : user?.id ?? null;
  const contextIdentity = userId ? `${schoolScope}:${userId}` : null;
  const isAdmin = Boolean(user?.is_admin);
  const isStaff = Boolean(user?.is_staff);
  const [contextKey, setContextKey] = useState<string | null>(null);
  const [cohorts, setCohorts] = useState<AccessibleCohort[]>([]);
  const [selectedCohortId, setSelectedCohortId] = useState<number | null>(null);
  const [loading, setLoading] = useState(true);
  const [deadlineTick, setDeadlineTick] = useState(0);
  const [validationFailures, setValidationFailures] = useState(0);
  const needsRevalidation = validationFailures > 0;
  const [error, setError] = useState<string | null>(null);
  const validationGenerationRef = useRef(0);
  const activeContextKeyRef = useRef(contextIdentity);
  const selectionRef = useRef<number | null | undefined>(undefined);
  const validationRequestRef = useRef<{ generation: number; promise: Promise<void> } | null>(null);
  const visibleCohorts = readableCohorts(cohorts, isStaff ? null : enrollments);
  const stale = needsRevalidation && visibleCohorts.some(cohort => cohort.id === selectedCohortId);

  const validateCohorts = useCallback(async () => {
    // Coalesce access validation; selection changes never cancel a valid result.
    const pending = validationRequestRef.current;
    if (pending?.generation === validationGenerationRef.current) return pending.promise;
    const generation = ++validationGenerationRef.current;
    const isCurrent = () => generation === validationGenerationRef.current && activeContextKeyRef.current === contextIdentity;
    const validate = async () => {
      if (!userId) {
        setCohorts([]);
        setSelectedCohortId(null);
        setValidationFailures(0);
        setError(null);
        api.setCohortContextReadOnly(false);
        setLoading(false);
        return;
      }
      const storageKey = selectedCohortStorageKey(userId, schoolScope);
      const legacyKey = legacySelectedCohortStorageKey(userId);
      try {
        const next = auth.demo ? demoCohorts(isStaff) : (await api.accessibleCohorts()).cohorts;
        const stored = await readWithLegacyFallback(storageKey, legacyKey, userId, schoolScope, { shouldCommitCopy: isCurrent }).catch(() => null);
        if (!isCurrent()) return;
        // Re-resolve the latest user choice against fresh access, even when the
        // choice changed while the request or storage read was pending.
        const candidate = selectionRef.current !== undefined ? selectionRef.current : stored === 'all' ? null : Number(stored);
        const valid = candidate === null ? isAdmin : next.some(cohort => cohort.id === candidate);
        const selected = valid ? candidate : defaultCohortId(next, isAdmin);
        selectionRef.current = selected;
        setCohorts(next);
        setSelectedCohortId(selected);
        setError(null);
        setValidationFailures(0);
        api.setCohortContextReadOnly(false);
        markScopedKeyWritten(storageKey);
        await AsyncStorage.setItem(storageKey, selected === null ? 'all' : String(selected)).catch(() => undefined);
      } catch (requestError) {
        if (!isCurrent()) return;
        const stored = await readWithLegacyFallback(storageKey, legacyKey, userId, schoolScope, { shouldCommitCopy: isCurrent }).catch(() => null);
        if (!isCurrent()) return;
        // Cache membership and selection are independent. Expiring the selected
        // cohort must not stop visibility checks for the remaining saved cohorts.
        const saved: AccessibleCohort[] = canUseCachedSession(requestError) ? cachedEnrollmentsRef.current
          .filter(enrollment => canReadCachedEnrollment(enrollment))
          .map(enrollment => ({ ...enrollment.cohort, curriculum_name: '', workspace_id: null, enrollment_status: enrollment.status })) : [];
        const candidate = selectionRef.current !== undefined ? selectionRef.current : Number(stored);
        const selected = saved.some(item => item.id === candidate) ? candidate : null;
        selectionRef.current = selected;
        setCohorts(saved);
        setSelectedCohortId(selected);
        setValidationFailures(attempt => attempt + 1);
        api.setCohortContextReadOnly(true);
        setError((requestError as Error).message);
      } finally {
        if (isCurrent()) setLoading(false);
      }
    };
    const promise = validate();
    validationRequestRef.current = { generation, promise };
    try { await promise; }
    finally {
      if (validationRequestRef.current?.promise === promise) validationRequestRef.current = null;
    }
  }, [api, auth.demo, contextIdentity, isAdmin, isStaff, schoolScope, userId]);

  const refresh = useCallback(async () => {
    // Refresh the session enrollment snapshot alongside accessible cohorts so
    // an enrollment reactivated or renewed on the web is not filtered out by a
    // stale deadline/status in memory.
    await Promise.all([
      typeof refreshSession === 'function' ? refreshSession().catch(() => undefined) : Promise.resolve(),
      validateCohorts(),
    ]);
  }, [refreshSession, validateCohorts]);

  useLayoutEffect(() => {
    activeContextKeyRef.current = contextIdentity;
    selectionRef.current = undefined;
    validationGenerationRef.current += 1;
    api.setCohortContextReadOnly(true);
    const frame = requestAnimationFrame(() => {
      setContextKey(contextIdentity);
      setSwitchNotice(null);
      setCohorts([]);
      setSelectedCohortId(null);
      setLoading(true);
      setValidationFailures(0);
      setError(null);
      void validateCohorts();
    });
    return () => { cancelAnimationFrame(frame); validationGenerationRef.current += 1; };
  }, [api, contextIdentity, validateCohorts]);

  useEffect(() => {
    if (!userId) return;
    return onWebHandoffClosed(() => { void refresh(); });
  }, [refresh, userId]);

  useEffect(() => {
    if (!needsRevalidation) return;
    const network = Network.addNetworkStateListener(state => {
      if (state.isConnected && state.isInternetReachable !== false) void validateCohorts();
    });
    const foreground = AppState.addEventListener('change', state => {
      if (state === 'active') {
        setDeadlineTick(tick => tick + 1);
        void validateCohorts();
      }
    });
    // Connectivity may remain stable after a transient server failure. Keep one
    // bounded-backoff retry until validation succeeds, without needing an event.
    const timer = setTimeout(() => { void validateCohorts(); }, Math.min(30_000, 1000 * 2 ** Math.min(5, Math.max(0, validationFailures - 1))));
    return () => { clearTimeout(timer); network.remove(); foreground.remove(); };
  }, [validateCohorts, needsRevalidation, validationFailures]);

  useEffect(() => {
    if (isStaff) return;
    const now = Date.now();
    const deadlines = enrollments.map(enrollment => Date.parse(enrollment.access_expires_at ?? ''))
      .filter(deadline => Number.isFinite(deadline) && deadline > now);
    if (!deadlines.length) return;
    // Validation success never extends a known learner access deadline.
    // Foreground checks cover timers suspended while the app was backgrounded.
    const foreground = AppState.addEventListener('change', state => {
      if (state === 'active') setDeadlineTick(tick => tick + 1);
    });
    // Re-arm for ALL known learner deadlines, regardless of current selection.
    const timer = setTimeout(() => setDeadlineTick(tick => tick + 1), Math.min(2_147_483_647, Math.min(...deadlines) - now));
    return () => { clearTimeout(timer); foreground.remove(); };
  }, [enrollments, isStaff, deadlineTick]);

  const selectCohort = useCallback(async (cohortId: number | null) => {
    if (!userId || (cohortId === null && !isAdmin) || (cohortId !== null && !readableCohorts(cohorts, isStaff ? null : cachedEnrollmentsRef.current).some(cohort => cohort.id === cohortId))) return;
    selectionRef.current = cohortId;
    setSelectedCohortId(cohortId);
    const storageKey = selectedCohortStorageKey(userId, schoolScope);
    markScopedKeyWritten(storageKey);
    await AsyncStorage.setItem(storageKey, cohortId === null ? 'all' : String(cohortId));
  }, [cohorts, isAdmin, isStaff, schoolScope, userId]);

  const selectCohortFromLink = useCallback(async (cohortId: number) => {
    if (loading || selectedCohortId === cohortId) return;
    const cohort = readableCohorts(cohorts, isStaff ? null : cachedEnrollmentsRef.current).find((item) => item.id === cohortId);
    if (!cohort) return;
    const notice = `Switched to ${cohort.name}`;
    const sequence = ++switchSequenceRef.current;
    setSwitchNotice(notice);
    setSwitchNoticeShownAt(null);
    if (Platform.OS === 'ios') AccessibilityInfo.announceForAccessibilityWithOptions(notice, { queue: true });
    // Count the visible time from when the switch lands, not from the tap, so a
    // slow destination (a lesson still loading) still shows the notice.
    try { await selectCohort(cohortId); }
    finally { if (switchSequenceRef.current === sequence) setSwitchNoticeShownAt(Date.now()); }
  }, [cohorts, loading, selectCohort, selectedCohortId, isStaff]);

  useEffect(() => {
    // Navigation is external state; synchronize selection and notice before Updates clears its parameter.
    if (explicitId) void selectCohortFromLink(explicitId);
  }, [explicitId, selectCohortFromLink]);
  useEffect(() => {
    if (!switchNotice || switchNoticeShownAt === null) return;
    const timer = setTimeout(() => { setSwitchNotice(null); setSwitchNoticeShownAt(null); }, SWITCH_NOTICE_MS);
    return () => clearTimeout(timer);
  }, [switchNotice, switchNoticeShownAt]);

  const value: CohortContextState = contextKey === contextIdentity
    ? { cohorts, selectedCohortId, cachedEnrollments: isStaff ? null : enrollments, stale, loading, error, refresh, selectCohort }
    : { cohorts: [], selectedCohortId: null, cachedEnrollments: null, stale: false, loading: Boolean(userId), error: null, refresh, selectCohort };
  const accessNotice = isStaff ? null : accessEndedNotice(enrollments, selectedCohortId);
  // Hidden while typing: with Android's resize mode it would otherwise ride up over the composer (iOS already keeps it behind the keyboard).
  const showNotice = contextKey === contextIdentity && Boolean(needsRevalidation || accessNotice || switchNotice) && !keyboardOpen;
  // Nonzero from the first frame the notice shows, before onLayout measures it, so the update card never flashes under it.
  const noticeClearance = showNotice ? COHORT_NOTICE_BOTTOM + noticeHeight : 0;
  return <CohortContext.Provider value={value}><CohortNoticeClearance.Provider value={noticeClearance}>{children}</CohortNoticeClearance.Provider>{showNotice && <View testID="cohort-notice" onLayout={(event) => setNoticeHeight(event.nativeEvent.layout.height)} pointerEvents="none" accessibilityRole={needsRevalidation || accessNotice ? 'alert' : undefined} style={{ position: 'absolute', bottom: COHORT_NOTICE_BOTTOM, left: 20, right: 20, padding: 14, borderRadius: 12, backgroundColor: needsRevalidation || accessNotice ? c.status.warning.bg : c.status.info.bg }}><Text accessibilityLiveRegion="polite" maxFontSizeMultiplier={fontScaleLimits.content} style={{ color: needsRevalidation || accessNotice ? c.status.warning.fg : c.status.info.fg, fontFamily: fonts.medium, fontSize: 12, lineHeight: 18 }}>{accessNotice ?? switchNotice}{needsRevalidation ? `${accessNotice || switchNotice ? ' ' : ''}Offline — changes paused. ${stale ? 'Saved cohort · read-only. ' : ''}Reconnect to refresh access and save changes.` : ''}</Text></View>}</CohortContext.Provider>;
}

export { useCohortNoticeClearance } from '@/hooks/use-cohort-notice-clearance';

export function useCohort(): CohortContextValue {
  const context = useContext(CohortContext);
  if (!context) throw new Error('useCohort must be used within CohortProvider');
  const { cachedEnrollments, ...value } = context;
  const cohorts = readableCohorts(value.cohorts, cachedEnrollments);
  const selectedCohort = cohorts.find(cohort => cohort.id === value.selectedCohortId) ?? null;
  return { ...value, cohorts, selectedCohort, selectedCohortId: selectedCohort?.id ?? null, stale: value.stale && selectedCohort !== null };
}
