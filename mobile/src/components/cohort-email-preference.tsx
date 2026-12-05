import { useCallback } from 'react';
import { ActivityIndicator, AppState, StyleSheet, Switch, Text, View } from 'react-native';
import { useFocusEffect } from 'expo-router';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Button } from '@/components/ui/button';
import { fonts, radius, switchColors } from '@/constants/csg-theme';
import { ApiError, type CsgApi } from '@/lib/api';
import { makeStyles, useTheme } from '@/providers/theme-provider';

export const cohortEmailPreferenceKey = (userId: number, schoolSlug: string) =>
  ['cohort-email-preference', userId, schoolSlug] as const;

export function CohortEmailPreference({ api, userId, schoolSlug }: { api: CsgApi; userId: number; schoolSlug: string }) {
  const styles = useStyles();
  const { colors } = useTheme();
  const queryClient = useQueryClient();
  const key = cohortEmailPreferenceKey(userId, schoolSlug);
  const { data, error, isFetching, refetch } = useQuery({
    queryKey: key,
    queryFn: ({ signal }) => api.cohortEmailPreference(schoolSlug, signal),
    meta: { persist: false },
    retry: false,
  });
  const { mutate, isPending, error: saveError } = useMutation({
    mutationFn: (enabled: boolean) => api.updateCohortEmailPreference(schoolSlug, enabled),
    onSuccess: async (preference) => {
      await queryClient.cancelQueries({ queryKey: key, exact: true });
      queryClient.setQueryData(key, preference);
    },
  });

  useFocusEffect(useCallback(() => {
    void refetch({ cancelRefetch: false });
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active') void refetch();
    });
    return () => subscription.remove();
  }, [refetch]));

  if (error instanceof ApiError && error.code === 'cohort_email_unavailable') return null;

  return (
    <View style={styles.row}>
      <View style={styles.copy}>
        <Text style={styles.title}>Optional cohort emails</Text>
        {data && <Text style={styles.description}>
          Get optional updates from {data.school_name}. You may still receive essential class information.
          {data.inherited_from_account ? ' Currently follows your account’s course reminder setting.' : ''}
        </Text>}
        {error && <Text style={styles.description} accessibilityLiveRegion="polite">Could not load this setting.</Text>}
        {saveError && <Text style={styles.description} accessibilityLiveRegion="polite">Could not save this setting. Try again.</Text>}
      </View>
      {isFetching || isPending ? <ActivityIndicator accessibilityLabel="Updating optional cohort email setting" color={colors.text.body} /> :
        error ? <Button label="Retry" variant="secondary" onPress={() => void refetch()} /> :
        data ? <Switch
          accessibilityLabel={`Optional cohort emails from ${data.school_name}`}
          value={data.effective_enabled} onValueChange={(enabled) => mutate(enabled)}
          {...switchColors(colors, data.effective_enabled)}
        /> : null}
    </View>
  );
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  row: { flexDirection: 'row', alignItems: 'center', gap: 12, padding: 16, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, borderRadius: radius.card, backgroundColor: c.surface.raised },
  copy: { flex: 1 },
  title: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 15 },
  description: { color: c.text.muted, fontSize: 13, marginTop: 4 },
}));
