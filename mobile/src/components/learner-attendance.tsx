import { useIsFetching, useQuery, useQueryClient } from '@tanstack/react-query';
import { StyleSheet, Text, useWindowDimensions, View } from 'react-native';
import { LearningCard } from '@/components/learning-ui';
import { Button } from '@/components/ui/button';
import { ApiError } from '@/lib/api';
import type { components } from '@/lib/api.generated';
import { formatCourseDate } from '@/lib/course-time';
import type { SchoolScope } from '@/lib/school-context';
import { useSession } from '@/providers/session-provider';
import { makeStyles } from '@/providers/theme-provider';

const statusLabels = { present: 'Present', late: 'Late', absent: 'Absent', excused: 'Excused' };

const attendanceKey = (userId: number | undefined, schoolScope: SchoolScope, cohortId: number | null) =>
  ['learner-attendance', userId, schoolScope, cohortId] as const;

export function useLearnerAttendanceRefresh(cohortId: number | null) {
  const { user, schoolScope } = useSession();
  const client = useQueryClient();
  const queryKey = attendanceKey(user?.id, schoolScope, cohortId);
  const fetching = useIsFetching({ queryKey, exact: true });
  return {
    isFetching: fetching > 0,
    refetch: () => client.refetchQueries({ queryKey, exact: true, type: 'active' }),
  };
}

export function LearnerAttendance({ cohortId, showCohort }: { cohortId: number; showCohort?: boolean }) {
  const { api, user, schoolScope } = useSession();
  const { fontScale } = useWindowDimensions();
  const largeText = fontScale >= 1.5;
  const query = useQuery({
    queryKey: attendanceKey(user?.id, schoolScope, cohortId),
    queryFn: ({ signal }) => api.myAttendance(cohortId, signal),
    retry: false,
    gcTime: 0,
  });
  const styles = useStyles();
  if (query.error instanceof ApiError && query.error.code === 'feature_disabled') return null;
  const data = query.data;
  return (
    <LearningCard>
      <Text accessibilityRole="header" style={styles.title}>{showCohort && data ? `Attendance · ${data.cohort_name}` : 'Attendance'}</Text>
      {query.isPending && <Text style={styles.body}>Loading attendance…</Text>}
      {query.isError && <Button label="Retry attendance" variant="secondary" onPress={() => void query.refetch()} />}
      {data && <AttendanceCounts summary={data.summary} />}
      {data && (data.history.length > 0 ? data.history.map((mark) => (
        <View testID="learner-attendance-row" style={[styles.row, largeText && styles.stackedRow]} key={mark.id}>
          <View style={!largeText && styles.classDetailsInRow}>
            <Text style={styles.body}>{mark.title}</Text>
            <Text style={styles.body}>{formatCourseDate(mark.class_date, { withYear: true })}</Text>
          </View>
          <Text style={styles.body}>{statusLabels[mark.status]}</Text>
        </View>
      )) : <Text style={styles.body}>No attendance has been recorded yet.</Text>)}
    </LearningCard>
  );
}

export function AttendanceCounts({ summary, staff }: { summary: components['schemas']['AttendanceSummary']; staff?: boolean }) {
  const styles = useStyles();
  return <>
    <Text style={styles.body}>{summary.attendance_sessions_taken} recorded · {summary.absences} missed · {summary.lates} late · {summary.excused} excused</Text>
    {summary.at_or_over_attendance_threshold && summary.absence_threshold !== undefined && (
      <Text style={styles.body}>{staff ? `Attendance: ${summary.absences} missed (limit ${summary.absence_threshold})` : `Attendance limit reached (${summary.absence_threshold} missed classes).`}</Text>
    )}
  </>;
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  body: { color: c.text.body, fontSize: 14, lineHeight: 20 },
  title: { color: c.text.strong, fontSize: 17, fontWeight: '700' },
  row: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', gap: 12, paddingVertical: 8 },
  stackedRow: { flexDirection: 'column', alignItems: 'stretch', gap: 4 },
  classDetailsInRow: { flex: 1 },
}));
