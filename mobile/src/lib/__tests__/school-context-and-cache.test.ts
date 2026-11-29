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
  legacyConversationDraftKey,
  legacyFailedMessagesKey,
  legacyThreadDraftKey,
  loadConversationDraft,
  loadConversationDrafts,
  loadFailedMessages,
  loadThreadDraft,
  saveConversationDraft,
  saveThreadDraft,
} from '../conversation-storage';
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
  resetActiveSchoolScope,
  SCHOOL_ACTION_UNAVAILABLE_CODE,
  SCHOOL_ACTION_UNAVAILABLE_MESSAGE,
  SCHOOL_SELECTION_REQUIRED_CODE,
  SCHOOL_SELECTOR_HEADER,
  setActiveSchoolScope,
} from '../school-context';
// eslint-disable-next-line import/first
import { clearAllUserRecentSearches, legacyRecentSearchesKey, loadRecentSearches, recentSearchesKey, saveRecentSearches } from '../search-history';
// eslint-disable-next-line import/first
import { createServerStateClient, shouldPersistServerQuery } from '../server-state';
// eslint-disable-next-line import/first
import {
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
          for (const key of Array.from(rows.keys())) {
            if (key.startsWith(prefix) && key.endsWith(suffix)) rows.delete(key);
          }
        } else if (sql.startsWith('DELETE')) {
          rows.delete(String(args[0]));
        }
      }),
    };
  }

  it('migrates an existing CSG persisted cache row into the implicit CSG partition while keeping non-CSG schools isolated', async () => {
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

    // A non-CSG school must NEVER read or migrate the legacy CSG cache row.
    const actualizePersister = createLearningPersister(42, 'actualize', async () => db as never);
    await expect(actualizePersister.restoreClient()).resolves.toBeUndefined();
    expect(db.rows.has(legacyLearningCacheKey(42))).toBe(true);

    // Implicit CSG restores and migrates the legacy row to the new CSG partition.
    const csgPersister = createLearningPersister(42, IMPLICIT_CSG_SCHOOL_SLUG, async () => db as never);
    const restored = await csgPersister.restoreClient();
    expect(restored).toBeDefined();
    expect(db.rows.has(legacyLearningCacheKey(42))).toBe(false);
    expect(db.rows.has(learningCacheKey(42, 'csg'))).toBe(true);

    // Hydrating into a fresh QueryClient makes the migrated CSG queries immediately readable by the new keys.
    const hydrated = createServerStateClient();
    hydrate(hydrated, restored!.clientState);
    expect(hydrated.getQueryData(learningKeys.dashboard(42, 4, 'csg'))).toEqual(legacyDashboard);
    expect(hydrated.getQueryData(learningKeys.lesson(42, 101, 4, 'csg'))).toEqual(legacyLesson);
    expect(hydrated.getQueryData(learningKeys.dashboard(42, 4, 'actualize'))).toBeUndefined();
    const notifications = hydrated.getQueryData<{ pages: { notifications: { id: number }[] }[] }>(updatesKeys.notifications(42, 'csg'));
    expect(notifications?.pages[0].notifications.map((n) => n.id)).toEqual([2]);

    // Clearing all caches for user 42 on sign-out removes every school partition.
    await actualizePersister.persistClient({ ...legacyPersisted, clientState: { mutations: [], queries: [] } });
    expect(db.rows.has(learningCacheKey(42, 'actualize'))).toBe(true);
    const cleanup = beginUserStorageCleanup(42);
    await clearLearningCache(42, cleanup, async () => db as never);
    expect(db.rows.size).toBe(0);

    legacyClient.clear();
    hydrated.clear();
  });

  it('upgrades legacy userless staff query keys during migration', () => {
    expect(migrateLegacyQueryKey(['staff-cohort-files', 9], 42, 'csg')).toEqual(['staff-cohort-files', 'csg', 42, 9]);
    expect(migrateLegacyQueryKey(['learning', 'csg', 42, 'profile'], 42, 'csg')).toEqual(['learning', 'csg', 42, 'profile']);
  });
});

describe('AsyncStorage drafts and offline storage partitioning + CSG migration', () => {
  it('migrates existing CSG drafts transparently and isolates them from other schools', async () => {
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

    // Switching to Actualize must NEVER see any legacy CSG drafts.
    setActiveSchoolScope('actualize');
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

    // Returning to implicit CSG migrates and restores every legacy CSG draft intact.
    setActiveSchoolScope('csg');
    expect((await loadGradingDraft(7, 91))?.feedback).toBe('Solid work in CSG.');
    expect((await loadSubmissionDraft(7, 42, 4))?.text).toBe('CSG offline answer');
    expect(await loadConversationDraft(7, 'channel', 3)).toBe('CSG channel draft');
    expect(await loadThreadDraft(7, 88)).toBe('CSG thread draft');
    expect((await loadFailedMessages(7, 'channel', 3))[0]?.client_message_id).toBe('csg-msg-1');
    expect((await loadLessonEditorDraft(7, 101))?.title).toBe('CSG Lesson Draft');
    expect(await loadRecentSearches(7)).toEqual(['ruby loops']);

    // Legacy keys have been migrated to school-scoped CSG keys.
    expect(await AsyncStorage.getItem(legacyGradingDraftKey(7, 91))).toBeNull();
    expect(await AsyncStorage.getItem(gradingDraftKey(7, 91, 'csg'))).not.toBeNull();
    expect(await AsyncStorage.getItem(submissionDraftKey(7, 42, 4, 'csg'))).not.toBeNull();
    expect(await AsyncStorage.getItem(conversationDraftKey(7, 'channel', 3, 'csg'))).not.toBeNull();
    expect(await AsyncStorage.getItem(lessonEditorDraftKey(7, 101, 'csg'))).not.toBeNull();
    expect(await AsyncStorage.getItem(recentSearchesKey(7, 'csg'))).not.toBeNull();

    // Actualize drafts remain untouched in their own partition.
    expect((await loadGradingDraft(7, 91, 'actualize'))?.feedback).toBe('Actualize review');
    expect((await loadSubmissionDraft(7, 42, 4, 'actualize'))?.text).toBe('Actualize answer');
    expect(await loadConversationDraft(7, 'channel', 3, 'actualize')).toBe('Actualize channel draft');
    expect((await loadLessonEditorDraft(7, 101, 'actualize'))?.title).toBe('Actualize Lesson Draft');
    expect(await loadRecentSearches(7, 'actualize')).toEqual(['rails routes']);

    // Full user cleanup on sign-out removes drafts across ALL schools.
    const cleanup = beginUserStorageCleanup(7);
    await clearUserSubmissionDrafts(7, cleanup);
    await clearUserConversationStorage(7, cleanup);
    await clearUserLessonEditorDrafts(7, cleanup);
    await clearAllUserRecentSearches(7);
    const remainingKeys = await AsyncStorage.getAllKeys();
    expect(remainingKeys).toEqual([]);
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
