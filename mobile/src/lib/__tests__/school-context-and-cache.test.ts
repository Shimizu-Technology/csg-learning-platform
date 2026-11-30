import AsyncStorage from '@react-native-async-storage/async-storage';
import { dehydrate, hydrate } from '@tanstack/react-query';
import type { PersistedClient } from '@tanstack/react-query-persist-client';

const mockExpoFetch = jest.fn();
jest.mock('expo/fetch', () => ({ fetch: (...args: unknown[]) => mockExpoFetch(args[0], args[1]) }));
jest.mock('expo-file-system', () => ({
  File: class MockFile {
    uri: string;
    constructor(uri: string) { this.uri = uri; }
  },
}));
const mockLegacyFs = {
  makeDirectoryAsync: jest.fn().mockResolvedValue(undefined),
  createDownloadResumable: jest.fn(),
  readDirectoryAsync: jest.fn().mockResolvedValue([]),
  readAsStringAsync: jest.fn().mockResolvedValue(''),
  writeAsStringAsync: jest.fn().mockResolvedValue(undefined),
  moveAsync: jest.fn().mockResolvedValue(undefined),
  deleteAsync: jest.fn().mockResolvedValue(undefined),
};
jest.mock('expo-file-system/legacy', () => ({
  cacheDirectory: 'file:///cache/',
  makeDirectoryAsync: (...args: unknown[]) => mockLegacyFs.makeDirectoryAsync(...args),
  createDownloadResumable: (...args: unknown[]) => mockLegacyFs.createDownloadResumable(...args),
  readDirectoryAsync: (...args: unknown[]) => mockLegacyFs.readDirectoryAsync(...args),
  readAsStringAsync: (...args: unknown[]) => mockLegacyFs.readAsStringAsync(...args),
  writeAsStringAsync: (...args: unknown[]) => mockLegacyFs.writeAsStringAsync(...args),
  moveAsync: (...args: unknown[]) => mockLegacyFs.moveAsync(...args),
  deleteAsync: (...args: unknown[]) => mockLegacyFs.deleteAsync(...args),
}));
jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));

// eslint-disable-next-line import/first
import { ApiError, CsgApi } from '../api';
// eslint-disable-next-line import/first
import {
  clearUserConversationStorage,
  conversationDraftKey,
  failedMessagesKey,
  legacyConversationDraftKey,
  legacyFailedMessagesKey,
  legacyThreadDraftKey,
  loadConversationDraft,
  loadConversationDrafts,
  loadFailedMessages,
  loadThreadDraft,
  saveConversationDraft,
  saveThreadDraft,
  threadDraftKey,
} from '../conversation-storage';
// eslint-disable-next-line import/first
import { contentVideoCleanupKey, legacyContentVideoCleanupKey } from '../content-video-cleanup';
// eslint-disable-next-line import/first
import {
  clearUserLessonEditorDrafts,
  legacyLessonEditorDraftKey,
  lessonEditorDraftKey,
  loadLessonEditorDraft,
  saveLessonEditorDraft,
} from '../curriculum-draft-storage';
// eslint-disable-next-line import/first
import { gradingQueueKey } from '../grading-queue';
// eslint-disable-next-line import/first
import { isLearnerOverviewQuery, isStaffAttentionQuery, learningKeys } from '../learning';
// eslint-disable-next-line import/first
import {
  clearLearningCache,
  createLearningPersister,
  learningCacheKey,
  legacyLearningCacheKey,
  migrateLegacyQueryKey,
} from '../learning-cache';
// eslint-disable-next-line import/first
import { emptyRetrievalCheck } from '../lesson-editor';
// eslint-disable-next-line import/first
import { messagingKeys } from '../messaging-cache';
// eslint-disable-next-line import/first
import {
  headerSlugForActiveSchool,
  IMPLICIT_CSG_SCHOOL_SLUG,
  legacyFallbackSettledStorageKey,
  legacyStorageKey,
  resetActiveSchoolScope,
  SCHOOL_ACTION_UNAVAILABLE_CODE,
  SCHOOL_ACTION_UNAVAILABLE_MESSAGE,
  SCHOOL_SELECTION_REQUIRED_CODE,
  SCHOOL_SELECTOR_HEADER,
  scopedStorageKey,
  setActiveSchoolScope,
} from '../school-context';
// eslint-disable-next-line import/first
import { clearAllUserRecentSearches, legacyRecentSearchesKey, loadRecentSearches, recentSearchesKey, saveRecentSearches } from '../search-history';
// eslint-disable-next-line import/first
import { createServerStateClient, shouldPersistServerQuery } from '../server-state';
// eslint-disable-next-line import/first
import { sessionCacheKey } from '../session-access';
// eslint-disable-next-line import/first
import {
  clearGradingDraft,
  clearUserSubmissionDrafts,
  gradingDraftKey,
  legacyGradingDraftKey,
  legacySubmissionDraftKey,
  loadGradingDraft,
  loadSubmissionDraft,
  saveGradingDraft,
  saveSubmissionDraft,
  submissionDraftKey,
} from '../submission-storage';
// eslint-disable-next-line import/first
import { updatesKeys } from '../updates-cache';
// eslint-disable-next-line import/first
import { activateUserStorage, beginUserStorageCleanup } from '../user-storage-lifecycle';
// eslint-disable-next-line import/first
import type { Message } from '../types';

beforeEach(async () => {
  resetActiveSchoolScope();
  activateUserStorage(7);
  activateUserStorage(42);
  await AsyncStorage.clear();
  await clearAllUserRecentSearches(7);
  jest.restoreAllMocks();
  mockExpoFetch.mockReset();
  Object.values(mockLegacyFs).forEach((fn) => fn.mockClear());
  mockLegacyFs.createDownloadResumable.mockReset();
  mockLegacyFs.readDirectoryAsync.mockResolvedValue([]);
});

describe('TanStack Query key partitioning by school and user', () => {
  it('partitions every learning, messaging, updates, and grading-queue key by school as well as user', () => {
    const csgPairs = [
      [learningKeys.dashboards(7, 'csg'), learningKeys.dashboards(7, 'actualize')],
      [learningKeys.dashboard(7, 4, 'csg'), learningKeys.dashboard(7, 4, 'actualize')],
      [learningKeys.courseOutline(7, 4, 'csg'), learningKeys.courseOutline(7, 4, 'actualize')],
      [learningKeys.weeklyPlan(7, 4, 'csg'), learningKeys.weeklyPlan(7, 4, 'actualize')],
      [learningKeys.privateMeetings(7, 'csg'), learningKeys.privateMeetings(7, 'actualize')],
      [learningKeys.lesson(7, 101, 4, 'csg'), learningKeys.lesson(7, 101, 4, 'actualize')],
      [learningKeys.movedModule(7, 12, 4, 'csg'), learningKeys.movedModule(7, 12, 4, 'actualize')],
      [learningKeys.curricula(7, 'csg'), learningKeys.curricula(7, 'actualize')],
      [learningKeys.curriculum(7, 3, 'csg'), learningKeys.curriculum(7, 3, 'actualize')],
      [learningKeys.learningObjectives(7, 3, 'csg'), learningKeys.learningObjectives(7, 3, 'actualize')],
      [learningKeys.rubrics(7, 3, 'csg'), learningKeys.rubrics(7, 3, 'actualize')],
      [learningKeys.resources(7, 'csg'), learningKeys.resources(7, 'actualize')],
      [learningKeys.cohortFiles(7, 4, 'csg'), learningKeys.cohortFiles(7, 4, 'actualize')],
      [learningKeys.recordings(7, 4, 'csg'), learningKeys.recordings(7, 4, 'actualize')],
      [learningKeys.profile(7, 'csg'), learningKeys.profile(7, 'actualize')],
      [learningKeys.studentDetail(7, 18, 4, 'csg'), learningKeys.studentDetail(7, 18, 4, 'actualize')],
      [learningKeys.submission(7, 9, 'csg'), learningKeys.submission(7, 9, 'actualize')],
      [learningKeys.submissionContext(7, 9, 4, 'csg'), learningKeys.submissionContext(7, 9, 4, 'actualize')],
      [learningKeys.submissions(7, 18, 4, 'csg'), learningKeys.submissions(7, 18, 4, 'actualize')],
      [learningKeys.feedbackSnippets(7, 'csg'), learningKeys.feedbackSnippets(7, 'actualize')],
      [learningKeys.helpRequests(7, 4, 'lesson', 'csg'), learningKeys.helpRequests(7, 4, 'lesson', 'actualize')],
      [learningKeys.helpRequest(7, 12, 'csg'), learningKeys.helpRequest(7, 12, 'actualize')],
      [learningKeys.supportQueue(7, 4, 'csg'), learningKeys.supportQueue(7, 4, 'actualize')],
      [learningKeys.intervention(7, 61, 'csg'), learningKeys.intervention(7, 61, 'actualize')],
      [messagingKeys.inbox(7, 'csg'), messagingKeys.inbox(7, 'actualize')],
      [messagingKeys.conversation(7, 'channel', 5, 'csg'), messagingKeys.conversation(7, 'channel', 5, 'actualize')],
      [messagingKeys.thread(7, 88, 'csg'), messagingKeys.thread(7, 88, 'actualize')],
      [updatesKeys.root(7, 'csg'), updatesKeys.root(7, 'actualize')],
      [updatesKeys.announcementLists(7, 'csg'), updatesKeys.announcementLists(7, 'actualize')],
      [updatesKeys.announcements(7, false, 4, 'csg'), updatesKeys.announcements(7, false, 4, 'actualize')],
      [updatesKeys.notifications(7, 'csg'), updatesKeys.notifications(7, 'actualize')],
      [gradingQueueKey(7, '1', 'csg'), gradingQueueKey(7, '1', 'actualize')],
    ];

    for (const [csgKey, actualizeKey] of csgPairs) {
      expect(csgKey[1]).toBe('csg');
      expect(actualizeKey[1]).toBe('actualize');
      expect(csgKey[2]).toBe(7);
      expect(actualizeKey[2]).toBe(7);
      expect(csgKey).not.toEqual(actualizeKey);
    }
  });

  it('tracks active school scope by default and isolates overview/attention predicates across schools', () => {
    setActiveSchoolScope('actualize');
    expect(learningKeys.dashboard(7, 4)).toEqual(['learning', 'actualize', 7, 'dashboard', 4]);
    expect(isLearnerOverviewQuery(learningKeys.dashboard(7, 4, 'actualize'), 7)).toBe(true);
    expect(isLearnerOverviewQuery(learningKeys.dashboard(7, 4, 'csg'), 7)).toBe(false);
    expect(isStaffAttentionQuery(['cohort-home', 'actualize', 7, 4], 7)).toBe(true);
    expect(isStaffAttentionQuery(['cohort-home', 'csg', 7, 4], 7)).toBe(false);
  });
});

describe('SQLite learning cache partitioning and CSG migration', () => {
  function createMemoryDb() {
    const rows = new Map<string, string>();
    return {
      rows,
      getFirstAsync: jest.fn(async <T>(sql: string, key: string): Promise<T | null> => {
        if (!sql.includes('SELECT payload')) return null;
        const payload = rows.get(key);
        return payload !== undefined ? ({ payload } as T) : null;
      }),
      runAsync: jest.fn(async (sql: string, ...args: unknown[]) => {
        if (sql.startsWith('INSERT OR REPLACE')) {
          rows.set(String(args[0]), String(args[1]));
        } else if (sql.includes('LIKE ?')) {
          const legacyKey = String(args[0]);
          const pattern = String(args[1]);
          const [prefix, suffix] = pattern.split('%');
          rows.delete(legacyKey);
          if (args.length === 3) rows.delete(String(args[2]));
          for (const key of Array.from(rows.keys())) {
            if (key.startsWith(prefix) && key.endsWith(suffix)) rows.delete(key);
          }
        } else if (sql.startsWith('DELETE')) {
          rows.delete(String(args[0]));
        }
      }),
    };
  }

  it('uses the exact legacy SQLite row key for CSG, reshapes legacy query keys in memory, and survives an old-bundle round trip without loss', async () => {
    const db = createMemoryDb();
    const legacyClient = createServerStateClient();
    const legacyDashboard = { dashboard: { enrolled: true, cohort: { id: 4, name: 'CSG Cohort 4' } } };
    const legacyLesson = { lesson: { id: 101, title: 'Variables' } };
    legacyClient.setQueryData(['learning', 42, 'dashboard', 4], legacyDashboard);
    legacyClient.setQueryData(['learning', 42, 'lesson', 101, 4], legacyLesson);
    legacyClient.setQueryData(['updates', 42, 'notifications', 'pages'], {
      pages: [{ notifications: [{ id: 1, notification_type: 'cohort_file' }, { id: 2, notification_type: 'message' }], unread_count: 2 }],
      pageParams: [1],
    });
    const legacyPersisted: PersistedClient = {
      buster: 'csg-learning-v1',
      timestamp: Date.now(),
      clientState: dehydrate(legacyClient, { shouldDehydrateQuery: shouldPersistServerQuery }),
    };
    db.rows.set(legacyLearningCacheKey(42), JSON.stringify(legacyPersisted));

    // A non-CSG school uses its own SQLite row and never reads CSG's legacy row.
    const actualizePersister = createLearningPersister(42, 'actualize', async () => db as never);
    await expect(actualizePersister.restoreClient()).resolves.toBeUndefined();
    expect(db.rows.has(legacyLearningCacheKey(42))).toBe(true);

    // Implicit CSG uses the exact legacy SQLite row key (no separate row, no delete).
    expect(learningCacheKey(42, IMPLICIT_CSG_SCHOOL_SLUG)).toBe('learning-v1:user:42');
    const csgPersister = createLearningPersister(42, IMPLICIT_CSG_SCHOOL_SLUG, async () => db as never);
    const restored = await csgPersister.restoreClient();
    expect(restored).toBeDefined();
    expect(db.rows.has('learning-v1:user:42')).toBe(true);

    // Hydrating into a fresh QueryClient makes the reshaped CSG queries immediately readable by the new keys.
    const hydrated = createServerStateClient();
    hydrate(hydrated, restored!.clientState);
    expect(hydrated.getQueryData(learningKeys.dashboard(42, 4, 'csg'))).toEqual(legacyDashboard);
    expect(hydrated.getQueryData(learningKeys.lesson(42, 101, 4, 'csg'))).toEqual(legacyLesson);
    expect(hydrated.getQueryData(learningKeys.dashboard(42, 4, 'actualize'))).toBeUndefined();
    const notifications = hydrated.getQueryData<{ pages: { notifications: { id: number }[] }[] }>(updatesKeys.notifications(42, 'csg'));
    expect(notifications?.pages[0].notifications.map((n) => n.id)).toEqual([2]);

    // Persist Wave 3's reshaped CSG queries back to learning-v1:user:42, then simulate an old-bundle rollback.
    const wave3Persisted: PersistedClient = {
      buster: 'csg-learning-v1',
      timestamp: Date.now(),
      clientState: dehydrate(hydrated, { shouldDehydrateQuery: shouldPersistServerQuery }),
    };
    await csgPersister.persistClient(wave3Persisted);
    expect(db.rows.has('learning-v1:user:42')).toBe(true);

    // Old-bundle reader parses learning-v1:user:42 cleanly, ignores unknown school-scoped keys,
    // writes an old-bundle dashboard back to learning-v1:user:42, and upgrading again reads it intact.
    const oldBundleRaw = db.rows.get('learning-v1:user:42')!;
    const oldBundleParsed = JSON.parse(oldBundleRaw) as PersistedClient;
    const oldBundleClient = createServerStateClient();
    expect(() => hydrate(oldBundleClient, oldBundleParsed.clientState)).not.toThrow();
    const refreshedOnOldBundle = { dashboard: { enrolled: true, cohort: { id: 4, name: 'Updated on build 60' } } };
    oldBundleClient.setQueryData(['learning', 42, 'dashboard', 4], refreshedOnOldBundle);
    db.rows.set('learning-v1:user:42', JSON.stringify({
      buster: 'csg-learning-v1',
      timestamp: Date.now(),
      clientState: dehydrate(oldBundleClient, { shouldDehydrateQuery: shouldPersistServerQuery }),
    }));

    const upgradedAgain = await csgPersister.restoreClient();
    const hydratedAgain = createServerStateClient();
    hydrate(hydratedAgain, upgradedAgain!.clientState);
    expect(hydratedAgain.getQueryData(learningKeys.dashboard(42, 4, 'csg'))).toEqual(refreshedOnOldBundle);

    // Clearing all caches for user 42 on sign-out removes every school partition.
    await actualizePersister.persistClient({ ...legacyPersisted, clientState: { mutations: [], queries: [] } });
    expect(db.rows.has(learningCacheKey(42, 'actualize'))).toBe(true);
    db.rows.set('learning-role-v1:user:42', 'student');
    db.rows.set('learning-role-v1:user:43', 'instructor');
    const cleanup = beginUserStorageCleanup(42);
    await clearLearningCache(42, cleanup, async () => db as never);
    expect([...db.rows]).toEqual([['learning-role-v1:user:43', 'instructor']]);

    legacyClient.clear();
    hydrated.clear();
    oldBundleClient.clear();
    hydratedAgain.clear();
  });

  it('upgrades legacy userless staff query keys during migration', () => {
    expect(migrateLegacyQueryKey(['staff-cohort-files', 9], 42, 'csg')).toEqual(['staff-cohort-files', 'csg', 42, 9]);
    expect(migrateLegacyQueryKey(['learning', 'csg', 42, 'profile'], 42, 'csg')).toEqual(['learning', 'csg', 42, 'profile']);
  });
});

describe('AsyncStorage drafts and offline storage partitioning + rollback safety + single-school fallback', () => {
  it('keeps every CSG key equal to today’s exact legacy key name while scoping non-CSG schools', () => {
    expect(learningCacheKey(7, 'csg')).toBe('learning-v1:user:7');
    expect(sessionCacheKey('sub_1', 'csg')).toBe('csg.session.user.sub_1');
    expect(submissionDraftKey(7, 42, 4, 'csg')).toBe('csg.submission-draft.7.4.42');
    expect(gradingDraftKey(7, 91, 'csg')).toBe('csg.grading-draft.7.91');
    expect(conversationDraftKey(7, 'channel', 3, 'csg')).toBe('csg.message-draft.7.channel.3');
    expect(threadDraftKey(7, 88, 'csg')).toBe('csg.thread-draft.7.88');
    expect(failedMessagesKey(7, 'channel', 3, 'csg')).toBe('csg.failed-messages.7.channel.3');
    expect(lessonEditorDraftKey(7, 101, 'csg')).toBe('csg.lesson-editor-draft.7.101');
    expect(contentVideoCleanupKey(7, 'csg')).toBe('csg.content-video-cleanup.7');
    expect(recentSearchesKey(7, 'csg')).toBe('csg-mobile-search-recent:7');
    expect(scopedStorageKey('cohort.active', '7', 'csg')).toBe('csg.cohort.active.7');
    expect(scopedStorageKey('workspaces', '7', 'csg')).toBe('csg.workspaces.7');
    expect(scopedStorageKey('workspace.active', '7', 'csg')).toBe('csg.workspace.active.7');

    // Non-CSG keys stay strictly separated from CSG legacy keys.
    expect(learningCacheKey(7, 'actualize')).toBe('learning-v1:school:actualize:user:7');
    expect(sessionCacheKey('sub_1', 'actualize')).toBe('csg.session.user.sub_1.school.actualize');
    expect(gradingDraftKey(7, 91, 'actualize')).toBe('csg.school.actualize.grading-draft.7.91');
    expect(recentSearchesKey(7, 'actualize')).toBe('csg-mobile-search-recent:actualize:7');
    expect(scopedStorageKey('cohort.active', '7', 'actualize')).toBe('csg.school.actualize.cohort.active.7');
    expect(legacyStorageKey('cohort.active', '7')).toBe('csg.cohort.active.7');
  });

  it('survives a Wave 3 -> old bundle -> Wave 3 round trip for CSG drafts without losing or hiding newer edits', async () => {
    setActiveSchoolScope('csg');
    await saveGradingDraft(7, 91, {
      grade: 'A',
      feedback: 'Written on Wave 3',
      criterion_results: {},
      base_submission_updated_at: '2026-11-01T00:00:00Z',
    });

    // Old bundle reads the exact legacy key directly and finds Wave 3's draft.
    const oldBundleRaw = await AsyncStorage.getItem('csg.grading-draft.7.91');
    expect(oldBundleRaw).not.toBeNull();
    expect(JSON.parse(oldBundleRaw!).feedback).toBe('Written on Wave 3');

    // Old bundle updates the draft in place on the legacy key.
    await AsyncStorage.setItem('csg.grading-draft.7.91', JSON.stringify({
      ...JSON.parse(oldBundleRaw!),
      feedback: 'Newer edit written after rollback to build 60',
    }));

    // Upgrading back to Wave 3 reads the newer edit directly — nothing hidden or deleted.
    const reloaded = await loadGradingDraft(7, 91, 'csg');
    expect(reloaded?.feedback).toBe('Newer edit written after rollback to build 60');
    expect(await AsyncStorage.getItem('csg.grading-draft.7.91')).not.toBeNull();
  });

  it('isolates multi-school drafts across CSG and non-CSG schools when switching schools explicitly', async () => {
    const legacyGrading = {
      grade: 'B',
      feedback: 'Solid work in CSG.',
      criterion_results: {},
      base_submission_updated_at: '2026-11-01T00:00:00Z',
      saved_at: '2026-11-01T01:00:00Z',
    };
    const legacySubmission = {
      version: 2,
      text: 'CSG offline answer',
      repo_url: '',
      live_url: '',
      pr_url: '',
      branch: '',
      commit_sha: '',
      notes: '',
      base_submission_id: null,
      base_submission_updated_at: null,
      saved_at: '2026-11-01T01:00:00Z',
    };
    const lessonEditorFields = {
      title: 'CSG Lesson Draft',
      required: true,
      video_url: '',
      s3_video_key: null,
      s3_video_content_type: null,
      s3_video_size: null,
      filename: 'index.js',
      instructions: 'Build it.',
      solution: 'Done.',
      submission_type: 'text_submission' as const,
      runner: { enabled: false, language: 'javascript' as const },
      objective_alignments: [],
      rubric_id: null,
      retrieval_check: emptyRetrievalCheck(),
    };
    const legacyLessonDraft = {
      ...lessonEditorFields,
      base_updated_at: 'v1',
      saved_at: '2026-11-01T01:00:00Z',
    };
    const legacyFailed: Message[] = [{
      id: -1,
      author: { id: 7, full_name: 'Student', email: 'student@example.com', role: 'student', avatar_url: null },
      body: 'Retry me',
      client_status: 'failed',
      client_message_id: 'csg-msg-1',
    } as Message];

    await AsyncStorage.multiSet([
      [legacyGradingDraftKey(7, 91), JSON.stringify(legacyGrading)],
      [legacySubmissionDraftKey(7, 42, 4), JSON.stringify(legacySubmission)],
      [legacyConversationDraftKey(7, 'channel', 3), 'CSG channel draft'],
      [legacyThreadDraftKey(7, 88), 'CSG thread draft'],
      [legacyFailedMessagesKey(7, 'channel', 3), JSON.stringify(legacyFailed)],
      [legacyLessonEditorDraftKey(7, 101), JSON.stringify(legacyLessonDraft)],
      [legacyRecentSearchesKey(7), JSON.stringify(['ruby loops'])],
    ]);

    // Multi-school user explicitly switching to Actualize must NEVER see CSG's legacy drafts.
    setActiveSchoolScope({ slug: 'actualize', explicit: true });
    expect(await loadGradingDraft(7, 91)).toBeNull();
    expect(await loadSubmissionDraft(7, 42, 4)).toBeNull();
    expect(await loadConversationDraft(7, 'channel', 3)).toBe('');
    expect(await loadConversationDrafts(7, [{ kind: 'channel', id: 3 }])).toEqual(new Map());
    expect(await loadThreadDraft(7, 88)).toBe('');
    expect(await loadFailedMessages(7, 'channel', 3)).toEqual([]);
    expect(await loadLessonEditorDraft(7, 101)).toBeNull();
    expect(await loadRecentSearches(7)).toEqual([]);

    // Save Actualize drafts under the exact same IDs (submission 91, block 42, channel 3, etc.).
    await saveGradingDraft(7, 91, { grade: 'A', feedback: 'Actualize review', criterion_results: {}, base_submission_updated_at: null });
    await saveSubmissionDraft(7, 42, 'Actualize answer', null, null, 4);
    await saveConversationDraft(7, 'channel', 3, 'Actualize channel draft');
    await saveThreadDraft(7, 88, 'Actualize thread draft');
    await saveLessonEditorDraft(7, 101, { ...lessonEditorFields, title: 'Actualize Lesson Draft' }, 'v2');
    await saveRecentSearches(7, ['rails routes']);

    // Returning to implicit CSG reads every legacy CSG draft directly in place.
    setActiveSchoolScope('csg');
    expect((await loadGradingDraft(7, 91))?.feedback).toBe('Solid work in CSG.');
    expect((await loadSubmissionDraft(7, 42, 4))?.text).toBe('CSG offline answer');
    expect(await loadConversationDraft(7, 'channel', 3)).toBe('CSG channel draft');
    expect(await loadThreadDraft(7, 88)).toBe('CSG thread draft');
    expect((await loadFailedMessages(7, 'channel', 3))[0]?.client_message_id).toBe('csg-msg-1');
    expect((await loadLessonEditorDraft(7, 101))?.title).toBe('CSG Lesson Draft');
    expect(await loadRecentSearches(7)).toEqual(['ruby loops']);

    // CSG keys remain stored under their exact legacy names (never deleted or renamed).
    expect(await AsyncStorage.getItem(legacyGradingDraftKey(7, 91))).not.toBeNull();
    expect(gradingDraftKey(7, 91, 'csg')).toBe(legacyGradingDraftKey(7, 91));
    expect(submissionDraftKey(7, 42, 4, 'csg')).toBe(legacySubmissionDraftKey(7, 42, 4));
    expect(conversationDraftKey(7, 'channel', 3, 'csg')).toBe(legacyConversationDraftKey(7, 'channel', 3));
    expect(lessonEditorDraftKey(7, 101, 'csg')).toBe(legacyLessonEditorDraftKey(7, 101));
    expect(recentSearchesKey(7, 'csg')).toBe(legacyRecentSearchesKey(7));

    // Actualize drafts remain untouched in their own partition.
    expect((await loadGradingDraft(7, 91, 'actualize'))?.feedback).toBe('Actualize review');
    expect((await loadSubmissionDraft(7, 42, 4, 'actualize'))?.text).toBe('Actualize answer');
    expect(await loadConversationDraft(7, 'channel', 3, 'actualize')).toBe('Actualize channel draft');
    expect((await loadLessonEditorDraft(7, 101, 'actualize'))?.title).toBe('Actualize Lesson Draft');
    expect(await loadRecentSearches(7, 'actualize')).toEqual(['rails routes']);

    // Full user cleanup removes drafts across ALL schools (both CSG legacy and non-CSG scoped).
    const cleanup = beginUserStorageCleanup(7);
    await clearUserSubmissionDrafts(7, cleanup);
    await clearUserConversationStorage(7, cleanup);
    await clearUserLessonEditorDrafts(7, cleanup);
    await clearAllUserRecentSearches(7);
    const remainingKeys = await AsyncStorage.getAllKeys();
    expect(remainingKeys).toEqual([]);
  });

  it('copies pre-existing legacy drafts (without deleting) on first read for single-membership non-CSG users and never resurrects cleared drafts', async () => {
    const legacyGrading = {
      grade: 'B',
      feedback: 'Pre-activation draft',
      criterion_results: {},
      base_submission_updated_at: '2026-11-01T00:00:00Z',
      saved_at: '2026-11-01T01:00:00Z',
    };
    await AsyncStorage.setItem(legacyGradingDraftKey(7, 91), JSON.stringify(legacyGrading));

    // Single-membership non-CSG user auto-resolved by the server (explicit: false).
    setActiveSchoolScope({ slug: 'actualize', explicit: false });

    // First read falls back to legacy key, copies into scoped key, and NEVER deletes the legacy key.
    const first = await loadGradingDraft(7, 91, 'actualize');
    expect(first?.feedback).toBe('Pre-activation draft');
    expect(await AsyncStorage.getItem(gradingDraftKey(7, 91, 'actualize'))).not.toBeNull();
    expect(await AsyncStorage.getItem(legacyGradingDraftKey(7, 91))).not.toBeNull();

    // Clearing the draft in Actualize removes the scoped key, keeps legacy intact, and does NOT resurrect it on reload.
    await clearGradingDraft(7, 91, 'actualize');
    expect(await AsyncStorage.getItem(gradingDraftKey(7, 91, 'actualize'))).toBeNull();
    expect(await AsyncStorage.getItem(legacyGradingDraftKey(7, 91))).not.toBeNull();

    // Even after simulating an app restart (clearing in-memory settled cache), the cleared draft stays cleared.
    resetActiveSchoolScope();
    setActiveSchoolScope({ slug: 'actualize', explicit: false });
    expect(await loadGradingDraft(7, 91, 'actualize')).toBeNull();

    // Settled-fallback markers are partitioned per user as well as school.
    expect(legacyFallbackSettledStorageKey('actualize', 7)).toBe('csg.school.actualize.legacy-fallback-settled.7');
    expect(legacyFallbackSettledStorageKey('actualize', 42)).toBe('csg.school.actualize.legacy-fallback-settled.42');
    expect(await AsyncStorage.getItem(legacyFallbackSettledStorageKey('actualize', 7))).toContain(gradingDraftKey(7, 91, 'actualize'));
    expect(await AsyncStorage.getItem(legacyFallbackSettledStorageKey('actualize', 42))).toBeNull();
  });

  it('never overwrites a value saved concurrently during a non-CSG legacy fallback copy', async () => {
    const legacyGrading = {
      grade: 'C',
      feedback: 'Stale legacy draft',
      criterion_results: {},
      base_submission_updated_at: null,
      saved_at: '2026-11-01T00:00:00Z',
    };
    const legacyKey = legacyGradingDraftKey(7, 55);
    const scopedKey = gradingDraftKey(7, 55, 'actualize');
    await AsyncStorage.setItem(legacyKey, JSON.stringify(legacyGrading));
    setActiveSchoolScope({ slug: 'actualize', explicit: false });

    const getItemMock = AsyncStorage.getItem as jest.Mock;
    const originalImpl = getItemMock.getMockImplementation()!;
    let releaseLegacyRead!: () => void;
    let intercepted = false;
    const legacyReadStarted = new Promise<void>((resolve) => {
      getItemMock.mockImplementation(async (key: string) => {
        const result = await originalImpl(key);
        if (key === legacyKey && !intercepted) {
          intercepted = true;
          resolve();
          await new Promise<void>((done) => { releaseLegacyRead = done; });
        }
        return result;
      });
    });

    try {
      const loadPromise = loadGradingDraft(7, 55, 'actualize');
      await legacyReadStarted;

      // A newer save lands while the fallback read is awaiting the legacy key.
      await saveGradingDraft(7, 55, {
        grade: 'A',
        feedback: 'Newer concurrent draft',
        criterion_results: {},
        base_submission_updated_at: null,
      }, 'actualize');

      releaseLegacyRead();
      const loaded = await loadPromise;
      expect(loaded?.feedback).toBe('Newer concurrent draft');
      const persisted = JSON.parse((await originalImpl(scopedKey))!);
      expect(persisted.feedback).toBe('Newer concurrent draft');
    } finally {
      getItemMock.mockImplementation(originalImpl);
    }
  });
});

describe('X-School-Slug header injection and school error handling in CsgApi', () => {
  it('omits X-School-Slug for CSG-only / implicit CSG users and sends it when a school is selected', async () => {
    expect(headerSlugForActiveSchool(null)).toBeNull();
    expect(headerSlugForActiveSchool({ id: 1, slug: 'csg', explicit: false })).toBeNull();
    expect(headerSlugForActiveSchool({ id: 1, slug: 'csg', explicit: true })).toBe('csg');
    expect(headerSlugForActiveSchool({ id: 2, slug: 'actualize', explicit: false })).toBe('actualize');

    const fetchMock = jest.spyOn(global, 'fetch').mockImplementation(async () => new Response(JSON.stringify({ channels: [] }), { status: 200 }));
    mockExpoFetch.mockResolvedValue(new Response(JSON.stringify({ raw_text: 'hi', suggested_text: 'Hi.', duration_seconds: 1, warnings: [] }), { status: 200 }));
    mockLegacyFs.createDownloadResumable.mockImplementation((_url: string, uri: string) => ({
      downloadAsync: async () => ({ uri, status: 200, headers: { 'content-disposition': 'attachment; filename="files.zip"' } }),
      cancelAsync: jest.fn(),
    }));

    const api = new CsgApi(async () => 'jwt-token');

    // No header for CSG-only users today.
    await api.channels();
    expect((fetchMock.mock.calls[0][1]?.headers as Record<string, string>)[SCHOOL_SELECTOR_HEADER]).toBeUndefined();

    // Header attached on standard requests, voice transcription, and ZIP downloads once a school is selected.
    api.setSchoolSlug('actualize');
    await api.channels();
    expect((fetchMock.mock.calls[1][1]?.headers as Record<string, string>)[SCHOOL_SELECTOR_HEADER]).toBe('actualize');

    await api.transcribeVoice('file:///voice.m4a', 'message');
    expect(mockExpoFetch.mock.calls[0][1].headers[SCHOOL_SELECTOR_HEADER]).toBe('actualize');

    await api.exportCohortFilesZip(4, { scope: 'my_files' });
    expect(mockLegacyFs.createDownloadResumable.mock.calls[0][2].headers[SCHOOL_SELECTOR_HEADER]).toBe('actualize');

    // Clearing school slug removes the header again.
    api.setSchoolSlug(null);
    await api.channels();
    expect((fetchMock.mock.calls[2][1]?.headers as Record<string, string>)[SCHOOL_SELECTOR_HEADER]).toBeUndefined();
  });

  it('preserves schools on school_selection_required and clarifies school_action_unavailable', async () => {
    jest.spyOn(global, 'fetch')
      .mockResolvedValueOnce(new Response(JSON.stringify({
        error: 'Select a school to continue',
        code: SCHOOL_SELECTION_REQUIRED_CODE,
        schools: [
          { id: 1, slug: 'csg', name: 'Code School of Guam' },
          { id: 2, slug: 'actualize', name: 'Actualize', accent_color: '#0f766e' },
        ],
      }), { status: 403 }))
      .mockResolvedValueOnce(new Response(JSON.stringify({
        error: 'School access is unavailable for this action',
        code: SCHOOL_ACTION_UNAVAILABLE_CODE,
      }), { status: 403 }));

    const api = new CsgApi(async () => 'jwt-token');

    await expect(api.session()).rejects.toMatchObject({
      status: 403,
      code: SCHOOL_SELECTION_REQUIRED_CODE,
      schools: [
        expect.objectContaining({ id: 1, slug: 'csg', name: 'Code School of Guam' }),
        expect.objectContaining({ id: 2, slug: 'actualize', name: 'Actualize', accent_color: '#0f766e' }),
      ],
    });

    await expect(api.channels()).rejects.toEqual(expect.objectContaining({
      status: 403,
      code: SCHOOL_ACTION_UNAVAILABLE_CODE,
      message: SCHOOL_ACTION_UNAVAILABLE_MESSAGE,
    }));
    expect(new ApiError('test', 403, SCHOOL_ACTION_UNAVAILABLE_CODE)).toBeInstanceOf(ApiError);
  });
});
