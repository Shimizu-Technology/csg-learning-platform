import { showsTimeZoneSettings } from '@/lib/school-time';
import { TimeZoneSettings } from '@/components/time-zone-settings';
import { useEffect, useRef, useState, type ReactNode } from 'react';
import { Linking, ScrollView, StyleSheet, Text, View } from 'react-native';
import { useIsFocused, useLocalSearchParams, useRouter, type Href } from 'expo-router';
import { Directory, File, Paths } from 'expo-file-system';
import * as Sharing from 'expo-sharing';
import { SafeAreaView } from 'react-native-safe-area-context';
import { OtaUpdateNotice } from '@/components/ota-update-notice';
import { ApiError } from '@/lib/api';
import { ENROLLMENT_STATUS_LABELS, gradeLabel, humanize } from '@/lib/display-labels';
import { useSchoolBrand } from '@/lib/school-brand';
import { useSession } from '@/providers/session-provider';
import { makeStyles } from '@/providers/theme-provider';
import { Button } from '@/components/ui/button';
import { LoadingState } from '@/components/screen-states';
import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { KeepInputAboveKeyboard, useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';

type Lesson = { id: number; title: string };
type Cohort = {
  id: number;
  name: string;
  curriculum_name: string;
  active_count: number;
  grade_progress_csv_available?: boolean;
  modules: { id: number; name: string; lessons: Lesson[] }[];
};
type Item = { id: number; title: string; kind: string; external_url?: string };
type Submission = { id: number; user_name: string; content_block_title: string; grade?: string; feedback?: string; text?: string };

const nativePath = (path: string) => `/observer/${path}` as Href;

export default function ObserverScreen() {
  const router = useRouter();
  const params = useLocalSearchParams<{ view: string[]; cohort_id?: string }>();
  const { user, schoolScope, requestSchoolSelection, availableSchools, signOut, schoolActivationOn, deviceZone, updateTimeZone } = useSession();
  const brand = useSchoolBrand();
  const styles = useStyles();
  const focused = useIsFocused();
  const view = Array.isArray(params.view) ? params.view : [params.view];
  const path = view.filter(Boolean).join('/');
  const cohortId = path.match(/^cohorts\/(\d+)(?:\/|$)/)?.[1] ?? params.cohort_id?.match(/^\d+$/)?.[0];
  const back = cohortId ? `cohorts/${cohortId}` : 'school';
  const scrollRef = useRef<ScrollView>(null);
  const keyboardSpace = useKeepInputAboveKeyboard(scrollRef);

  if (user?.role !== 'observer') return null;
  const showProfile = Boolean(updateTimeZone && showsTimeZoneSettings(schoolActivationOn === true, user.time_zone, deviceZone));
  return (
    <SafeAreaView style={styles.screen}>
      <ScrollView ref={scrollRef} automaticallyAdjustKeyboardInsets keyboardShouldPersistTaps="handled" {...keyboardSpace.scrollProps} contentContainerStyle={styles.content}>
      <View style={styles.header}>
        <Text maxFontSizeMultiplier={fontScaleLimits.title} style={styles.heading}>{brand.schoolName}</Text>
        <Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.body}>View only</Text>
        {availableSchools.length > 1 && <Button label="Switch school" variant="secondary" onPress={requestSchoolSelection} />}
        {showProfile && <Button label="Profile" variant="quiet" onPress={() => router.push(nativePath('profile'))} />}
        <Button label="Sign out" variant="quiet" onPress={() => void signOut()} />
      </View>
      {path === 'profile' && showProfile && <Page title="Profile" back="school" backLabel="Back to school"><KeepInputAboveKeyboard value={keyboardSpace.inputProps}><TimeZoneSettings /></KeepInputAboveKeyboard></Page>}
      {(path !== 'profile' || !showProfile) && <ObserverPage key={`${schoolScope}:${path}:${cohortId ?? ''}`} path={path} cohortId={cohortId} back={back} />}
      </ScrollView>
      {/* Docked under the ScrollView, which ends above it; this screen has no composer. */}
      <OtaUpdateNotice active={focused} />
    </SafeAreaView>
  );
}

function ViewOnly({ back }: { back: string }) {
  return <Page title="View only" back={back}><Body>This page isn&apos;t available with observer access.</Body></Page>;
}

function isViewOnly(error: unknown) {
  return error instanceof ApiError && (error.status === 404 || error.code === 'observer_read_only');
}

function Read<T>({ endpoint, back, children }: { endpoint: string; back: string; children: (data: T) => ReactNode }) {
  const { api, refresh } = useSession();
  const [result, setResult] = useState<{ data: T } | { error: unknown }>();
  useEffect(() => {
    const controller = new AbortController();
    api.request<T>(`/api/v1${endpoint}`, { signal: controller.signal })
      .then((data) => { if (!controller.signal.aborted) setResult({ data }); })
      .catch((error: unknown) => { if (!controller.signal.aborted) setResult({ error }); });
    return () => controller.abort();
  }, [api, endpoint]);
  if (!result) return <LoadingState label="Loading…" />;
  if ('error' in result && result.error instanceof ApiError && result.error.code === 'observer_acknowledgement_required') {
    return <><Body>{result.error.message}</Body><Button variant="secondary" label="Refresh access" onPress={() => void refresh()} /></>;
  }
  if ('error' in result) return isViewOnly(result.error)
    ? <ViewOnly back={back} />
    : <Body>This information could not be loaded.</Body>;
  return children(result.data);
}

function ObserverPage({ path, cohortId, back }: { path: string; cohortId?: string; back: string }) {
  const { api } = useSession();
  const [page, setPage] = useState(1);
  const cohort = `/cohorts/${cohortId}`;
  const query = cohortId ? `?cohort_id=${cohortId}` : '';

  if (path === 'school' || path === 'cohorts') {
    return <Page title="School overview">
      <Read<{ cohort_count: number; learner_count: number }> endpoint="/dashboard" back="cohorts">
        {(summary) => <Body>{summary.cohort_count} cohorts · {summary.learner_count} learners</Body>}
      </Read>
      <Read<{ cohorts: Cohort[] }> endpoint="/cohorts" back="school">
        {({ cohorts }) => cohorts.length ? cohorts.map((item) => <View key={item.id}>
          <Open path={`cohorts/${item.id}`} label={item.name} />
          <Body>{item.curriculum_name} · {item.active_count} active learners</Body>
        </View>) : <Body>No cohorts yet.</Body>}
      </Read>
    </Page>;
  }
  if (cohortId && path === `cohorts/${cohortId}`) {
    return <Read<{ cohort: Cohort }> endpoint={cohort} back="school">{({ cohort: item }) =>
      <Page title={item.name} back="school" backLabel="School overview">
        {['Roster', 'Grading', 'Files', 'Recordings', 'Meetings'].map((name) =>
          <Open key={name} path={`${path}/${name.toLowerCase()}`} label={name} />)}
        <Heading>Curriculum outline</Heading>
        {item.modules.map((module) => <View key={module.id}>
          <Open path={`modules/${module.id}${query}`} label={module.name} />
          <Open path={`${path}/modules/${module.id}/grading`} label={`View ${module.name} grades`} />
          {module.lessons.map((lesson) => <Open key={lesson.id} path={`lessons/${lesson.id}${query}`} label={lesson.title} />)}
        </View>)}
      </Page>
    }</Read>;
  }

  const moduleId = path.match(/^modules\/(\d+)$/)?.[1];
  const gridModule = path.match(/^cohorts\/\d+\/modules\/(\d+)\/grading$/)?.[1];
  if (moduleId) return <Read<{ module: { name: string; lessons: Lesson[] } }> endpoint={`/modules/${moduleId}${query}`} back={back}>
    {({ module }) => <Page title={module.name} back={back}>
      {module.lessons.length ? module.lessons.map((item) => <Open key={item.id} path={`lessons/${item.id}${query}`} label={item.title} />)
        : <Body>No published lessons.</Body>}
    </Page>}
  </Read>;
  if (gridModule) return <Read<{ module_name: string; students: { user_id: number; full_name: string; graded: number; submitted: number }[]; submissions: Submission[] }>
    endpoint={`${cohort}/modules/${gridModule}/submissions`} back={back}>
    {(grid) => <Page title={`${grid.module_name} grading`} back={back}>
      {grid.students.map((item) => <Open key={item.user_id} path={`cohorts/${cohortId}/roster/${item.user_id}`}
        label={`${item.full_name} · ${item.submitted} submitted · ${item.graded} graded`} />)}
      <Heading>Submissions</Heading>
      {grid.submissions.length ? grid.submissions.map((item) => <Open key={item.id} path={`submissions/${item.id}${query}`}
        label={`${item.content_block_title} · ${gradeLabel(item.grade) || 'Awaiting grade'}`} />) : <Body>No submissions.</Body>}
    </Page>}
  </Read>;
  const lesson = path.match(/^lessons\/(\d+)$/)?.[1];
  const submission = path.match(/^submissions\/(\d+)$/)?.[1];
  const learner = path.match(/^cohorts\/\d+\/roster\/(\d+)$/)?.[1];
  const file = path.match(/^cohorts\/\d+\/files\/(\d+)$/)?.[1];
  if (lesson) {
    return <Read<{ lesson: { title: string; content_blocks: { id: number; title?: string; body?: string; video_url?: string; has_s3_video?: boolean; knowledge_check?: { prompt: string; options: string[] } }[] } }> endpoint={`/lessons/${lesson}${query}`} back={back}>
      {({ lesson: item }) => <Page title={item.title} back={back}>{item.content_blocks.map((block) => <View key={block.id}>
        {block.title && <Heading>{block.title}</Heading>}{block.body && <Body>{block.body}</Body>}
        {block.knowledge_check && <>
          <Body>{block.knowledge_check.prompt}</Body>
          {block.knowledge_check.options.map((option, index) => <Body key={index}>{option}</Body>)}
        </>}
        {(block.has_s3_video || block.video_url) && <OpenExternal label="Watch video" back={back} load={async () => block.has_s3_video
          ? (await api.request<{ stream_url: string }>(`/api/v1/content_blocks/${block.id}/video_stream${query}`)).stream_url
          : block.video_url} />}
      </View>)}</Page>}
    </Read>;
  }
  if (submission) {
    return <Read<{ submission: Submission & { rubric?: { criteria: { id: number; title: string; rating?: string; feedback?: string }[] } } }>
      endpoint={`/submissions/${submission}`} back={back}>
      {({ submission: item }) => <Page title={item.content_block_title} back={back}>
        <Body>{item.user_name} · {gradeLabel(item.grade) || 'Awaiting grade'}</Body>
        {item.text && <Body>{item.text}</Body>}
        {item.feedback && <><Heading>Feedback</Heading><Body>{item.feedback}</Body></>}
        {item.rubric?.criteria.map((criterion) => <View key={criterion.id}>
          <Heading>{criterion.title}</Heading><Body>{criterion.rating} {criterion.feedback}</Body>
        </View>)}
      </Page>}
    </Read>;
  }
  if (learner) {
    return <Read<{ overall: { percentage: number }; modules: { id: number; name: string; progress_percentage: number; lessons: (Lesson & { completed: boolean })[] }[] }>
      endpoint={`/progress/student/${learner}${query}`} back={back}>
      {(progress) => <Page title="Learner progress" back={back}>
        <Body>{progress.overall.percentage}% complete</Body>
        {progress.modules.map((module) => <View key={module.id}>
          <Heading>{module.name} · {module.progress_percentage}%</Heading>
          {module.lessons.map((item) => <Open key={item.id} path={`lessons/${item.id}${query}`}
            label={item.completed ? `${item.title} · Complete` : item.title} />)}
        </View>)}
      </Page>}
    </Read>;
  }
  if (file && cohortId) return <Read<{ file: Item; doc_content: string }> endpoint={`${cohort}/files/${file}/doc`} back={back}>
    {(doc) => <Page title={doc.file.title} back={back}><Body>{doc.doc_content}</Body></Page>}
  </Read>;
  if (cohortId && path === `cohorts/${cohortId}/roster`) {
    return <Read<{ enrollments: { id: number; status: string; user: { id: number; full_name: string } }[] }> endpoint={`${cohort}/enrollments`} back={back}>
      {({ enrollments }) => <Page title="Roster" back={back}>{enrollments.length ? enrollments.map((entry) =>
        <Open key={entry.id} label={`${entry.user.full_name} · ${humanize(entry.status, ENROLLMENT_STATUS_LABELS)}`} path={`${path}/${entry.user.id}`} />) : <Body>No learners enrolled.</Body>}
      </Page>}
    </Read>;
  }
  if (path === 'grading' || (cohortId && path === `cohorts/${cohortId}/grading`)) {
    const endpoint = `/grading_queue?filter=all${cohortId ? `&cohort_id=${cohortId}` : ''}&page=${page}`;
    return <Page title="Grading" back={back}>
      {cohortId && <Read<{ cohort: Cohort }> endpoint={cohort} back="school">{({ cohort: item }) =>
        item.grade_progress_csv_available ? <Action label="Download grades CSV" back={back} run={async () => {
          if (!await Sharing.isAvailableAsync()) throw new Error('Sharing unavailable');
          const csv = await api.gradeProgressCsv(item.id);
          for (const entry of Paths.cache.list()) {
            if (entry instanceof Directory && entry.name.startsWith('observer-export-')) entry.delete();
          }
          const directory = new Directory(Paths.cache, `observer-export-${Date.now()}-${Math.random().toString(36).slice(2)}`);
          directory.create();
          const file = new File(directory, `cohort-${item.id}-grades.csv`);
          file.write(csv);
          await Sharing.shareAsync(file.uri, { mimeType: 'text/csv', UTI: 'public.comma-separated-values-text' });
        }} /> : null
      }</Read>}
      <Read<{ submissions: Submission[]; meta?: { has_prev_page: boolean; has_next_page: boolean } }> key={endpoint} endpoint={endpoint} back={back}>
        {({ submissions, meta }) => <>
          {submissions.length ? submissions.map((item) =>
            <Open key={item.id} path={`submissions/${item.id}${query}`} label={`${item.content_block_title} · ${item.user_name} · ${gradeLabel(item.grade) || 'Awaiting grade'}`} />)
            : <Body>No submissions.</Body>}
          {meta?.has_prev_page && <Button label="Previous page" onPress={() => setPage(page - 1)} variant="secondary" />}
          {meta?.has_next_page && <Button label="Next page" onPress={() => setPage(page + 1)} variant="secondary" />}
        </>}
      </Read>
    </Page>;
  }
  if (cohortId && path === `cohorts/${cohortId}/files`) {
    return <Read<{ class_files: Item[] }> endpoint={`${cohort}/files`} back={back}>
      {({ class_files: files }) => <Page title="Class files" back={back}>{files.length ? files.map((item) => item.kind === 'doc'
        ? <Open key={item.id} path={`${path}/${item.id}`} label={item.title} />
        : <OpenExternal key={item.id} back={back} label={item.kind === 'link' ? item.title : `Download ${item.title}`}
          load={async () => item.kind === 'link' ? item.external_url : (await api.downloadCohortFile(Number(cohortId), item.id)).url} />)
        : <Body>No class files.</Body>}
      </Page>}
    </Read>;
  }
  if (cohortId && path === `cohorts/${cohortId}/recordings`) {
    return <Read<{ recordings: { id: number; title: string; source: string; url?: string }[] }> endpoint={`${cohort}/recordings`} back={back}>
      {({ recordings }) => <Page title="Recordings" back={back}>{recordings.length ? recordings.map((item) =>
        <OpenExternal key={item.id} back={back} label={item.title} load={async () => item.source === 'uploaded'
          ? (await api.request<{ stream_url: string }>(`/api/v1${cohort}/recordings/${item.id}/stream_url`)).stream_url
          : item.url} />) : <Body>No published recordings.</Body>}
      </Page>}
    </Read>;
  }
  if (cohortId && [`cohorts/${cohortId}/meetings`, `cohorts/${cohortId}/schedule`].includes(path)) {
    return <Page title="Meetings" back={back}>
      <Heading>Live class schedule</Heading>
      <Read<{ upcoming: { office_hour_id: number; title: string; starts_at: string; timezone: string }[] }> endpoint={`${cohort}/office_hours`} back={back}>
        {({ upcoming }) => upcoming.length ? upcoming.map((item) => <Body key={`${item.office_hour_id}:${item.starts_at}`}>
          {item.title} · {new Date(item.starts_at).toLocaleString(undefined, { timeZone: item.timezone })}
        </Body>) : <Body>No upcoming classes.</Body>}
      </Read>
      <Heading>1:1 booking history</Heading>
      <Read<{ cohorts: { bookings: { id: number; student_name: string; starts_at: string; status: string }[] }[] }> endpoint={`/staff/private_meetings${query}`} back={back}>
        {({ cohorts }) => {
          const bookings = cohorts.flatMap((item) => item.bookings);
          return bookings.length ? bookings.map((item) => <Body key={item.id}>
            {item.student_name} · {new Date(item.starts_at).toLocaleString()} · {humanize(item.status)}
          </Body>) : <Body>No bookings.</Body>;
        }}
      </Read>
    </Page>;
  }
  return <ViewOnly back={back} />;
}

function Page({ title, back, backLabel = 'Back to cohort overview', children }: {
  title: string; back?: string; backLabel?: string; children: ReactNode;
}) {
  const styles = useStyles();
  return <View style={styles.page}>
    {back && <Open path={back} label={backLabel} />}
    <Text accessibilityRole="header" maxFontSizeMultiplier={fontScaleLimits.title} style={styles.title}>{title}</Text>
    {children}
  </View>;
}

function Open({ label, path }: { label: string; path: string }) {
  const router = useRouter();
  return <Button label={label} variant="secondary" onPress={() => router.push(nativePath(path))} />;
}

function OpenExternal({ label, load, back }: { label: string; load: () => Promise<string | undefined>; back: string }) {
  return <Action label={label} back={back} run={async () => {
    const url = await load();
    if (!url || !/^https?:\/\//i.test(url)) throw new Error('Invalid link');
    await Linking.openURL(url);
  }} />;
}

function Action({ label, run, back }: { label: string; run: () => Promise<void>; back: string }) {
  const [status, setStatus] = useState<'idle' | 'loading' | 'hidden' | 'failed'>('idle');
  if (status === 'hidden') return <ViewOnly back={back} />;
  return <>
    <Button label={label} variant="secondary" disabled={status === 'loading'} onPress={async () => {
      setStatus('loading');
      try {
        await run();
        setStatus('idle');
      } catch (error) {
        setStatus(isViewOnly(error) ? 'hidden' : 'failed');
      }
    }} />
    {status === 'failed' && <Body>Could not open this download.</Body>}
  </>;
}

function Body({ children }: { children: ReactNode }) {
  const styles = useStyles();
  return <Text style={styles.body}>{children}</Text>;
}

function Heading({ children }: { children: ReactNode }) {
  const styles = useStyles();
  return <Text accessibilityRole="header" style={styles.heading}>{children}</Text>;
}

const useStyles = makeStyles(({ colors }) => StyleSheet.create({
  screen: { flex: 1, backgroundColor: colors.surface.page },
  content: { padding: 20, gap: 20, paddingVertical: 20 },
  header: { gap: 8 },
  page: { gap: 12 },
  title: { color: colors.text.strong, fontFamily: fonts.bold, fontSize: 28 },
  heading: { color: colors.text.strong, fontFamily: fonts.bold, fontSize: 18 },
  body: { color: colors.text.body, fontFamily: fonts.medium, fontSize: 15 },
}));
