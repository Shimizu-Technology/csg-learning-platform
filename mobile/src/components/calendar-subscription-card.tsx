import * as Clipboard from 'expo-clipboard';
import { useFocusEffect } from 'expo-router';
import { Calendar, Check, Copy, RefreshCw, Trash2 } from 'lucide-react-native';
import { useCallback, useEffect, useRef, useState } from 'react';
import { ActivityIndicator, AppState, StyleSheet, Text, View } from 'react-native';

import { Button } from '@/components/ui/button';
import { fonts, radius, space, typography } from '@/constants/csg-theme';
import { themedAlert as Alert } from '@/lib/alerts';
import { ApiError } from '@/lib/api';
import type { components } from '@/lib/api.generated';
import { haptic } from '@/lib/haptics';
import { useSchoolBrand } from '@/lib/school-brand';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';
import { makeStyles, useTheme } from '@/providers/theme-provider';

type CalendarSubscriptionStatus = components['schemas']['CalendarSubscriptionStatus'];

const CALENDAR_LINK_HELP =
  'Your calendar app controls how often events refresh and may keep events it already downloaded until you remove them. Treat this link like a password; replace it if you shared it by mistake.';

const DIALOG_PROVIDER_NOTE =
  'Your calendar provider may keep events it already downloaded until you remove them.';

export function CalendarSubscriptionCard() {
  const auth = useCsgAuth();
  const { user, school, schoolScope } = useSession();

  const enabled = Boolean(
    !auth.demo &&
    user &&
    user.role === 'student' &&
    school?.calendarSubscriptions === true,
  );
  const scopeKey = enabled ? `${user!.id}:${school?.slug ?? schoolScope}` : null;

  if (!enabled || !scopeKey) return null;
  return <ScopedCalendarSubscriptionCard key={scopeKey} />;
}

function ScopedCalendarSubscriptionCard() {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const { api, school } = useSession();
  const schoolBrand = useSchoolBrand();
  const schoolName = school?.name || schoolBrand.schoolName;

  const [status, setStatus] = useState<CalendarSubscriptionStatus | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [mutating, setMutating] = useState<'issue' | 'rotate' | 'revoke' | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);
  const [feedback, setFeedback] = useState<string | null>(null);
  // Ephemeral memory-only bearer URL; cleared on blur, app inactive/background, scope change, sign-out, revoke, conflict, or unmount.
  const [revealedUrl, setRevealedUrl] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const [appActive, setAppActive] = useState(
    () => AppState.currentState === 'active' || AppState.currentState == null,
  );

  const scopeVersionRef = useRef(0);
  const revealIdRef = useRef(0);
  const focusedRef = useRef(true);
  const appActiveRef = useRef(appActive);
  const abortRef = useRef<AbortController | null>(null);
  const mutationPendingRef = useRef(false);
  const confirmOpenRef = useRef(false);
  const copiedTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  const clearCopiedTimer = useCallback(() => {
    if (copiedTimerRef.current !== null) {
      clearTimeout(copiedTimerRef.current);
      copiedTimerRef.current = null;
    }
  }, []);

  const clearEphemeralUrl = useCallback(() => {
    revealIdRef.current += 1;
    clearCopiedTimer();
    setRevealedUrl(null);
    setCopied(false);
  }, [clearCopiedTimer]);

  const setNextRevealedUrl = useCallback((url: string) => {
    revealIdRef.current += 1;
    clearCopiedTimer();
    setCopied(false);
    setRevealedUrl(url);
  }, [clearCopiedTimer]);

  const loadStatus = useCallback(async (expectedVersion: number, notice?: string) => {
    abortRef.current?.abort();
    const controller = new AbortController();
    abortRef.current = controller;
    setLoading(true);
    setLoadError(null);
    try {
      const next = await api.calendarSubscription(controller.signal);
      if (
        controller.signal.aborted ||
        !focusedRef.current ||
        scopeVersionRef.current !== expectedVersion
      ) {
        return;
      }
      setStatus(next);
      if (!next.available || !next.active) {
        clearEphemeralUrl();
      }
      if (notice) setActionError(notice);
    } catch (error) {
      if (
        controller.signal.aborted ||
        (error instanceof Error && error.name === 'AbortError') ||
        !focusedRef.current ||
        scopeVersionRef.current !== expectedVersion
      ) {
        return;
      }
      setStatus(null);
      setLoadError(error instanceof Error && error.message ? error.message : 'Could not load calendar subscription status.');
    } finally {
      if (focusedRef.current && scopeVersionRef.current === expectedVersion) {
        setLoading(false);
      }
    }
  }, [api, clearEphemeralUrl]);

  useFocusEffect(useCallback(() => {
    focusedRef.current = true;
    scopeVersionRef.current += 1;
    const version = scopeVersionRef.current;

    void loadStatus(version);

    return () => {
      focusedRef.current = false;
      scopeVersionRef.current += 1;
      abortRef.current?.abort();
      mutationPendingRef.current = false;
      confirmOpenRef.current = false;
      setMutating(null);
      setActionError(null);
      setFeedback(null);
      clearEphemeralUrl();
    };
  }, [clearEphemeralUrl, loadStatus]));

  useEffect(() => {
    const subscription = AppState.addEventListener('change', (nextState) => {
      const nextActive = nextState === 'active';
      const wasActive = appActiveRef.current;
      appActiveRef.current = nextActive;
      setAppActive(nextActive);

      if (!nextActive) {
        scopeVersionRef.current += 1;
        abortRef.current?.abort();
        mutationPendingRef.current = false;
        confirmOpenRef.current = false;
        setMutating(null);
        setFeedback(null);
        clearEphemeralUrl();
      } else if (!wasActive && focusedRef.current) {
        scopeVersionRef.current += 1;
        void loadStatus(scopeVersionRef.current);
      }
    });

    return () => {
      subscription.remove();
    };
  }, [clearEphemeralUrl, loadStatus]);

  const isCurrentVersion = (expectedVersion: number) =>
    focusedRef.current && appActiveRef.current && scopeVersionRef.current === expectedVersion;

  const runMutation = async (
    kind: 'issue' | 'rotate' | 'revoke',
    generation: string,
    expectedVersion: number,
  ) => {
    abortRef.current?.abort();
    const controller = new AbortController();
    abortRef.current = controller;
    setMutating(kind);
    setActionError(null);
    setFeedback(null);
    clearCopiedTimer();
    setCopied(false);

    try {
      if (kind === 'revoke') {
        const next = await api.revokeCalendarSubscription(generation, controller.signal);
        if (controller.signal.aborted || !isCurrentVersion(expectedVersion)) return;
        clearEphemeralUrl();
        setStatus(next);
        setFeedback('Calendar link revoked. Your calendar app will stop receiving updates.');
        haptic('success');
      } else {
        const issued = kind === 'issue'
          ? await api.issueCalendarSubscription(generation, controller.signal)
          : await api.rotateCalendarSubscription(generation, controller.signal);
        if (controller.signal.aborted || !isCurrentVersion(expectedVersion)) return;
        setStatus({ available: issued.available, active: issued.active, generation: issued.generation });
        setNextRevealedUrl(issued.url);
        setFeedback(
          kind === 'rotate'
            ? 'New calendar link ready. Your previous link no longer works.'
            : 'Private calendar link ready. Copy it now—it is shown only once.',
        );
        haptic('success');
      }
    } catch (error) {
      if (
        controller.signal.aborted ||
        (error instanceof Error && error.name === 'AbortError') ||
        !isCurrentVersion(expectedVersion)
      ) {
        return;
      }

      if (error instanceof ApiError && error.status === 409) {
        clearEphemeralUrl();
        await loadStatus(
          expectedVersion,
          'Your calendar link changed in another session. Status has been refreshed—review it and try again.',
        );
        return;
      }

      if (error instanceof ApiError && error.status === 404) {
        clearEphemeralUrl();
        setStatus({ available: false, active: false, generation: null });
        return;
      }

      setActionError(error instanceof Error && error.message ? error.message : 'Could not update your calendar link. Try again.');
    } finally {
      if (isCurrentVersion(expectedVersion)) {
        mutationPendingRef.current = false;
        setMutating(null);
      }
    }
  };

  const handleSubscribe = () => {
    if (mutationPendingRef.current || confirmOpenRef.current || !status?.available || status.active || !status.generation) return;
    mutationPendingRef.current = true;
    void runMutation('issue', status.generation, scopeVersionRef.current);
  };

  const handleRotate = () => {
    if (mutationPendingRef.current || confirmOpenRef.current || !status?.available || !status.active || !status.generation) return;
    const expectedVersion = scopeVersionRef.current;
    const generation = status.generation;
    confirmOpenRef.current = true;

    Alert.alert(
      'Replace calendar link?',
      `Your current private calendar link for ${schoolName} will stop working right away. The new link is shown only once. ${DIALOG_PROVIDER_NOTE}`,
      [
        {
          text: 'Cancel',
          style: 'cancel',
          onPress: () => { confirmOpenRef.current = false; },
        },
        {
          text: 'Replace link',
          onPress: () => {
            confirmOpenRef.current = false;
            if (mutationPendingRef.current || !isCurrentVersion(expectedVersion)) return;
            mutationPendingRef.current = true;
            void runMutation('rotate', generation, expectedVersion);
          },
        },
      ],
      { cancelable: true, onDismiss: () => { confirmOpenRef.current = false; } },
    );
  };

  const handleRevoke = () => {
    if (mutationPendingRef.current || confirmOpenRef.current || !status?.available || !status.active || !status.generation) return;
    const expectedVersion = scopeVersionRef.current;
    const generation = status.generation;
    confirmOpenRef.current = true;

    Alert.alert(
      'Revoke calendar link?',
      `Your private calendar link for ${schoolName} will stop updating immediately. ${DIALOG_PROVIDER_NOTE}`,
      [
        {
          text: 'Cancel',
          style: 'cancel',
          onPress: () => { confirmOpenRef.current = false; },
        },
        {
          text: 'Revoke link',
          style: 'destructive',
          onPress: () => {
            confirmOpenRef.current = false;
            if (mutationPendingRef.current || !isCurrentVersion(expectedVersion)) return;
            haptic('destructive');
            mutationPendingRef.current = true;
            void runMutation('revoke', generation, expectedVersion);
          },
        },
      ],
      { cancelable: true, onDismiss: () => { confirmOpenRef.current = false; } },
    );
  };

  const handleCopy = async () => {
    if (!revealedUrl) return;
    const targetUrl = revealedUrl;
    const expectedVersion = scopeVersionRef.current;
    const expectedRevealId = revealIdRef.current;
    const isStillCurrentReveal = () =>
      isCurrentVersion(expectedVersion) && revealIdRef.current === expectedRevealId;

    setActionError(null);
    clearCopiedTimer();
    try {
      await Clipboard.setStringAsync(targetUrl);
      if (!isStillCurrentReveal()) return;
      haptic('success');
      setCopied(true);
      setFeedback('Calendar link copied.');
      copiedTimerRef.current = setTimeout(() => {
        if (!isStillCurrentReveal()) return;
        setCopied(false);
        copiedTimerRef.current = null;
      }, 3000);
    } catch {
      if (!isStillCurrentReveal()) return;
      setCopied(false);
      setActionError('Could not copy the link automatically. Press and hold the link above to copy it.');
    }
  };

  return (
    <View style={styles.card} testID="calendar-subscription-card">
      <View style={styles.headerRow}>
        <View style={styles.iconSlot}>
          <Calendar color={c.text.body} size={19} />
        </View>
        <View style={styles.headerText}>
          <View style={styles.titleRow}>
            <Text accessibilityRole="header" style={styles.title}>Private calendar</Text>
            {status?.available && (
              <View style={[styles.badge, status.active ? styles.badgeActive : styles.badgeNeutral]}>
                <Text style={[styles.badgeText, status.active ? styles.badgeTextActive : styles.badgeTextNeutral]}>
                  {status.active ? 'Active' : 'Not connected'}
                </Text>
              </View>
            )}
          </View>
          <Text style={styles.scopeCopy}>
            For {schoolName}. Subscribe in an external calendar app to see your due dates and schedule.
          </Text>
        </View>
      </View>

      {loading && !status ? (
        <View style={styles.loadingRow} accessibilityLiveRegion="polite">
          <ActivityIndicator color={c.text.body} size="small" style={styles.loadingSpinner} />
          <Text style={[styles.bodyCopy, styles.loadingText]}>Checking calendar status…</Text>
        </View>
      ) : loadError ? (
        <View style={styles.bodyStack}>
          <Text accessibilityRole="alert" style={styles.errorCopy}>{loadError}</Text>
          <Button
            variant="secondary"
            label="Try again"
            disabled={loading}
            onPress={() => void loadStatus(scopeVersionRef.current)}
          />
        </View>
      ) : !status?.available ? (
        <Text style={styles.bodyCopy}>
          Private calendar subscriptions aren’t available for {schoolName} right now.
        </Text>
      ) : !status.active ? (
        <View style={styles.bodyStack}>
          <Text style={styles.bodyCopy}>
            Create a private calendar link for your {schoolName} schedule. Keep this link private—anyone with it can view your due dates.
          </Text>
          <Button
            variant="primary"
            loading={mutating === 'issue'}
            disabled={mutating !== null}
            onPress={handleSubscribe}
            accessibilityLabel="Subscribe to private calendar"
            testID="calendar-subscribe-button"
          >
            <Calendar color={c.text.onAction} size={18} />
            <Text style={styles.buttonText}>{mutating === 'issue' ? 'Creating link…' : 'Subscribe'}</Text>
          </Button>
          <Text style={styles.footnote}>{CALENDAR_LINK_HELP}</Text>
        </View>
      ) : (
        <View style={styles.bodyStack}>
          {revealedUrl && appActive ? (
            <View style={styles.revealedBox}>
              <Text style={styles.revealedWarning}>
                Shown only once. Copy your private link now—leaving this screen hides it.
              </Text>
              <View style={styles.urlBox}>
                <Text selectable style={styles.urlText} testID="calendar-subscription-url">
                  {revealedUrl}
                </Text>
              </View>
              <Button
                variant="primary"
                disabled={mutating !== null}
                onPress={() => void handleCopy()}
                accessibilityLabel={copied ? 'Calendar link copied' : 'Copy calendar link'}
                testID="calendar-copy-button"
              >
                {copied ? <Check color={c.text.onAction} size={18} /> : <Copy color={c.text.onAction} size={18} />}
                <Text style={styles.buttonText}>{copied ? 'Copied' : 'Copy link'}</Text>
              </Button>
              <Text style={styles.instructions}>
                In Apple Calendar, choose Add Subscription Calendar and paste this link. Keep it private.
              </Text>
            </View>
          ) : (
            <Text style={styles.bodyCopy}>
              Your private calendar link for {schoolName} is active. For security, the link isn’t shown again. If you need a new copy, replace it to stop the old link and create a new one.
            </Text>
          )}

          <View style={styles.actionStack}>
            <Button
              variant="secondary"
              loading={mutating === 'rotate'}
              disabled={mutating !== null}
              onPress={handleRotate}
              accessibilityLabel="Replace calendar link"
              testID="calendar-rotate-button"
            >
              <RefreshCw color={c.text.strong} size={17} />
              <Text style={styles.secondaryButtonText}>
                {mutating === 'rotate' ? 'Replacing link…' : 'Replace link'}
              </Text>
            </Button>
            <Button
              variant="danger"
              loading={mutating === 'revoke'}
              disabled={mutating !== null}
              onPress={handleRevoke}
              accessibilityLabel="Revoke calendar link"
              testID="calendar-revoke-button"
            >
              <Trash2 color={c.status.danger.fg} size={17} />
              <Text style={styles.dangerButtonText}>
                {mutating === 'revoke' ? 'Revoking link…' : 'Revoke link'}
              </Text>
            </Button>
          </View>

          <Text style={styles.footnote}>{CALENDAR_LINK_HELP}</Text>
        </View>
      )}

      {feedback ? (
        <Text accessibilityLiveRegion="polite" style={styles.feedbackCopy}>
          {feedback}
        </Text>
      ) : null}
      {actionError ? (
        <Text accessibilityRole="alert" style={styles.errorCopy}>
          {actionError}
        </Text>
      ) : null}
    </View>
  );
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  card: {
    backgroundColor: c.surface.raised,
    borderColor: c.border.subtle,
    borderWidth: 1,
    borderRadius: radius.card,
    padding: space.lg,
    gap: space.md,
  },
  headerRow: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: space.md,
  },
  iconSlot: {
    width: 40,
    height: 40,
    borderRadius: radius.control,
    backgroundColor: c.surface.sunken,
    alignItems: 'center',
    justifyContent: 'center',
    flexShrink: 0,
  },
  headerText: {
    flex: 1,
    minWidth: 0,
    gap: space.xs,
  },
  titleRow: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    alignItems: 'center',
    gap: space.sm,
  },
  title: {
    ...typography.body,
    fontFamily: fonts.bold,
    color: c.text.strong,
    flexShrink: 1,
  },
  scopeCopy: {
    ...typography.support,
    fontFamily: fonts.regular,
    color: c.text.body,
  },
  badge: {
    borderRadius: radius.chip,
    borderWidth: 1,
    paddingHorizontal: 10,
    paddingVertical: 3,
    maxWidth: '100%',
  },
  badgeActive: {
    backgroundColor: c.status.success.bg,
    borderColor: c.status.success.border,
  },
  badgeNeutral: {
    backgroundColor: c.surface.sunken,
    borderColor: c.border.subtle,
  },
  badgeText: {
    ...typography.label,
    fontFamily: fonts.semibold,
    flexShrink: 1,
  },
  badgeTextActive: {
    color: c.status.success.fg,
  },
  badgeTextNeutral: {
    color: c.text.body,
  },
  loadingRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: space.sm,
    minHeight: 44,
  },
  loadingSpinner: {
    flexShrink: 0,
  },
  loadingText: {
    flex: 1,
    flexShrink: 1,
    minWidth: 0,
  },
  bodyStack: {
    gap: space.md,
  },
  bodyCopy: {
    ...typography.support,
    fontFamily: fonts.regular,
    color: c.text.body,
  },
  revealedBox: {
    backgroundColor: c.status.warning.bg,
    borderColor: c.status.warning.border,
    borderWidth: 1,
    borderRadius: radius.control,
    padding: space.md,
    gap: space.sm,
  },
  revealedWarning: {
    ...typography.support,
    fontFamily: fonts.semibold,
    color: c.status.warning.fg,
  },
  urlBox: {
    backgroundColor: c.surface.raised,
    borderColor: c.border.strong,
    borderWidth: 1,
    borderRadius: radius.control,
    padding: space.md,
  },
  urlText: {
    ...typography.code,
    color: c.text.strong,
  },
  instructions: {
    ...typography.support,
    fontFamily: fonts.regular,
    color: c.text.body,
  },
  actionStack: {
    gap: space.sm,
  },
  buttonText: {
    ...typography.body,
    fontFamily: fonts.bold,
    color: c.text.onAction,
    flexShrink: 1,
  },
  secondaryButtonText: {
    ...typography.body,
    fontFamily: fonts.bold,
    color: c.text.strong,
    flexShrink: 1,
  },
  dangerButtonText: {
    ...typography.body,
    fontFamily: fonts.bold,
    color: c.status.danger.fg,
    flexShrink: 1,
  },
  footnote: {
    ...typography.label,
    fontFamily: fonts.regular,
    color: c.text.muted,
    lineHeight: 18,
  },
  feedbackCopy: {
    ...typography.support,
    fontFamily: fonts.medium,
    color: c.text.strong,
  },
  errorCopy: {
    ...typography.support,
    fontFamily: fonts.medium,
    color: c.status.danger.fg,
  },
}));
