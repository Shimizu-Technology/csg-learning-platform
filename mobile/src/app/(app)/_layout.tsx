import { brand } from '../../lib/brand'
import { useSchoolBrand } from '@/lib/school-brand';
import { parseSelectableSchools, SCHOOL_ACTION_UNAVAILABLE_MESSAGE } from '@/lib/school-context';
import { SchoolPicker } from '@/components/school-picker';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { Button } from '@/components/ui/button';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { Redirect, Stack, useRouter, usePathname, type Href } from 'expo-router';
import { X } from 'lucide-react-native';
import { useEffect, useRef, useState } from 'react';
import { AppState, Linking, StyleSheet, View } from 'react-native';
import { themedAlert as Alert } from '@/lib/alerts';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';
import { fonts } from '@/constants/csg-theme';
import { ErrorState, LoadingState } from '@/components/screen-states';
import { CommunityStandardsGate } from '@/components/community-standards-gate';
import { ObserverAcknowledgementGate } from '@/components/observer-acknowledgement-gate';
import { ApiError } from '@/lib/api';
import { MaintenanceBannerLayout } from '@/components/maintenance-banner';
import { getMaintenanceState, useMaintenanceMode } from '@/lib/maintenance-mode';
import { requiresStaff } from '@/lib/notification-path';

// SDK 57 getRoutesCore supports initialRouteName (and the newer anchor alias).
export const unstable_settings = { initialRouteName: '(tabs)' };

function InitialSchoolPicker() {
  const { api, availableSchools, error, selectSchool, signOut } = useSession();
  const [freshSchools, setFreshSchools] = useState<typeof availableSchools>([]);
  const hasSeveralSchools = availableSchools.length > 1;
  useEffect(() => {
    if (!hasSeveralSchools) return;
    let active = true;
    void api.mySchools().then((response) => {
      if (active) setFreshSchools(parseSelectableSchools(response.schools));
    }).catch(() => undefined);
    return () => { active = false; };
  }, [api, hasSeveralSchools]);

  return (
    <SchoolPicker
      schools={freshSchools.length ? freshSchools : availableSchools}
      error={error}
      onSelect={(choice) => void selectSchool(choice.slug, { id: choice.id, name: choice.name, shortName: choice.shortName })}
      onSignOut={() => void signOut()}
    />
  );
}

export default function AppLayout() {
  const styles = useStyles();
  const { colors: c, dark } = useTheme();
  const schoolBrand = useSchoolBrand();
  const { loaded, signedIn, demo } = useCsgAuth();
  const {
    api,
    user,
    loading,
    error,
    accessDenied,
    availableSchools,
    schoolScope,
    schoolSelectionRequired,
    schoolActionUnavailable,
    refresh,
    requestSchoolSelection,
    signOut,
  } = useSession();
  const router = useRouter();
  const pathname = usePathname();
  const maintenance = useMaintenanceMode();
  const lastPresenceAtRef = useRef(0);

  useEffect(() => {
    if (maintenance.active) {
      lastPresenceAtRef.current = 0;
      return;
    }
    if (!loaded || !signedIn || demo || !user || user.role === 'observer' || typeof api.presence !== 'function') return;
    let active = AppState.currentState === 'active';
    let controller: AbortController | null = null;
    const ping = () => {
      if (!active || getMaintenanceState().active) return;
      const now = Date.now();
      if (now - lastPresenceAtRef.current < 30_000) return;
      lastPresenceAtRef.current = now;
      controller?.abort();
      controller = new AbortController();
      void api.presence(controller.signal).catch(() => undefined);
    };
    ping();
    const interval = setInterval(ping, 60_000);
    const sub = AppState.addEventListener('change', (state) => {
      active = state === 'active';
      if (active) ping();
    });
    return () => {
      active = false;
      controller?.abort();
      clearInterval(interval);
      sub.remove();
    };
  }, [api, demo, loaded, maintenance.active, signedIn, user]);
  if (!loaded) return null;
  if (!signedIn) return <Redirect href="/(auth)/sign-in" />;
  if (loading) return <View style={styles.gate}><LoadingState label={`Opening your ${brand.schoolAbbreviation} account`} /></View>;
  if (accessDenied) return <Redirect href={'/(auth)/access-denied' as Href} />;
  if (schoolSelectionRequired) return <InitialSchoolPicker />;
  if (schoolActionUnavailable) {
    return (
      <View style={styles.gate}>
        <ErrorState
          title="Not available for this school"
          message={error || SCHOOL_ACTION_UNAVAILABLE_MESSAGE}
          retry={() => void refresh()}
        />
        <Button accessibilityRole="button" onPress={requestSchoolSelection} variant="secondary" label="Switch school" />
        <Button accessibilityRole="button" onPress={() => void signOut()} style={styles.signOut} variant="quiet" label="Use a different account" textStyle={styles.signOutText} />
      </View>
    );
  }
  if (!user) {
    return (
      <View style={styles.gate}>
        <ErrorState message={error || `We could not load your ${brand.schoolAbbreviation} account.`} retry={() => void refresh()} />
        <Button accessibilityRole="button" onPress={() => void signOut()} style={styles.signOut} variant="quiet" label="Use a different account" textStyle={styles.signOutText} />
        <Button
          accessibilityRole="button"
          onPress={() => void Linking.openURL(`mailto:${brand.supportEmail}?subject=${encodeURIComponent(`${brand.productName} account help`)}`).catch(() => Alert.alert('Contact support', `Email ${brand.supportEmail} for help.`))}
          style={styles.support}
          variant="quiet"
          label={`Contact support (${brand.supportEmail})`}
          textStyle={styles.signOutText}
        />
      </View>
    );
  }
  const acknowledgement = user.observer_acknowledgement;
  if (user.role === 'observer' && !acknowledgement?.accepted) {
    return (
      <MaintenanceBannerLayout>
        <ObserverAcknowledgementGate
          key={`${user.id}:${schoolScope}:${acknowledgement?.version}`}
          acknowledgement={acknowledgement}
          accountEmail={user.email}
          schoolName={schoolBrand.schoolName}
          onSwitchSchool={availableSchools.length > 1 ? requestSchoolSelection : undefined}
          onSignOut={signOut}
          onContinue={async () => {
            if (acknowledgement) {
              try {
                await api.acceptObserverAcknowledgement(acknowledgement.version);
              } catch (failure) {
                if (failure instanceof ApiError && failure.code === 'observer_acknowledgement_version_mismatch') await refresh();
                throw failure;
              }
            }
            await refresh();
          }}
        />
      </MaintenanceBannerLayout>
    );
  }
  if (user.role === 'observer' && !pathname.startsWith('/observer/')) {
    const view = ['/', '/index', '/dashboard', '/today'].includes(pathname) ? 'school' : pathname
      .replace(/^\/(?:staff\/)?/, '')
      .replace(/^cohort\//, 'cohorts/')
      .replace(/^module\//, 'modules/')
      .replace(/^lesson\//, 'lessons/')
      .replace(/^submission\//, 'submissions/');
    return <Redirect href={`/observer/${view}` as Href} />;
  }
  if (user.role !== 'observer' && pathname.startsWith('/observer/')) return <Redirect href={'/' as Href} />;
  if (user.community_policy && !user.community_policy.accepted) {
    return (
      <CommunityStandardsGate
        policy={user.community_policy}
        accountEmail={user.email}
        onSwitchSchool={availableSchools.length > 1 ? requestSchoolSelection : undefined}
        onSignOut={signOut}
        onAccept={async () => { await api.acceptCommunityPolicy(user.community_policy!.version); await refresh(); }}
      />
    );
  }
  if (!user.is_staff && requiresStaff(pathname)) return <Redirect href={'/link-unavailable' as Href} />;
  const closeButton = () => <Pressable accessibilityRole="button" accessibilityLabel="Close" onPress={() => router.back()} style={{ width: 44, height: 44, alignItems: 'center', justifyContent: 'center' }}><X color={c.text.body} size={22} /></Pressable>;
  return (
    <MaintenanceBannerLayout>
      <Stack screenOptions={{ statusBarStyle: dark ? 'light' : 'dark', headerStyle: { backgroundColor: c.surface.page }, headerTintColor: c.text.strong, headerBackButtonDisplayMode: 'minimal', headerBackTitle: 'Back', headerShadowVisible: false, contentStyle: { backgroundColor: c.surface.page } }}>
      <Stack.Screen name="observer/[...view]" options={{ headerShown: false }} />
      <Stack.Screen name="(tabs)" options={{ headerShown: false }} />
      <Stack.Screen name="activity" options={{ headerShown: false }} />
      <Stack.Screen name="conversation/[kind]/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="thread/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="module/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="lesson/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="meetings" options={{ headerShown: false }} />
      <Stack.Screen name="resources" options={{ headerShown: false }} />
      <Stack.Screen name="recordings" options={{ headerShown: false }} />
      <Stack.Screen name="recordings/link" options={{ headerShown: false }} />
      <Stack.Screen name="recordings/upload" options={{ headerShown: false }} />
      <Stack.Screen name="cohort/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="cohort/[id]/schedule" options={{ headerShown: false }} />
      <Stack.Screen name="recording/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="staff/student/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="staff/access" options={{ title: 'Student access' }} />
      <Stack.Screen name="staff/files" options={{ headerShown: false }} />
      <Stack.Screen name="staff/submission/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="my-work" options={{ headerShown: false }} />
      <Stack.Screen name="staff/grading" options={{ headerShown: false }} />
      <Stack.Screen name="staff/curriculum/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="staff/lesson/[id]/edit" options={{ headerShown: false }} />
      <Stack.Screen name="staff/support" options={{ headerShown: false }} />
      <Stack.Screen name="staff/support/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="staff/intervention/[id]" options={{ headerShown: false }} />
      <Stack.Screen name="compose" options={{ presentation: 'formSheet', sheetAllowedDetents: [0.75, 1], sheetGrabberVisible: true, title: 'New message', headerRight: closeButton }} />
      <Stack.Screen name="search" options={{ presentation: 'formSheet', sheetAllowedDetents: [0.75, 1], sheetGrabberVisible: true, headerShown: false }} />
      <Stack.Screen name="manage-communications" options={{ title: 'Communication settings' }} />
      <Stack.Screen name="link-unavailable" options={{ headerShown: false, title: 'Link unavailable' }} />
      </Stack>
    </MaintenanceBannerLayout>
  );
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  gate: { flex: 1, justifyContent: 'center', backgroundColor: c.surface.page },
  signOut: { alignSelf: 'center', minHeight: 44, justifyContent: 'center', paddingHorizontal: 20, marginTop: -10 },
  support: { alignSelf: 'center', minHeight: 44, justifyContent: 'center', paddingHorizontal: 20, marginTop: 2 },
  signOutText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 13 },
}));
