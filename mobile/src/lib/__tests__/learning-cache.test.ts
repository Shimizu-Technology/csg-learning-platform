import { dehydrate, hydrate } from '@tanstack/react-query';
import { learningKeys } from '../learning';
import { createServerStateClient, shouldPersistServerQuery } from '../server-state';
import { withoutPrivateNotifications, withoutStaffAuthoringPayloads, createLearningPersister, createRetryableInitializer, learningCacheKey } from '../learning-cache';
import { activateUserStorage, beginUserStorageCleanup } from '../user-storage-lifecycle';

const persistedClient = {
  buster: '',
  timestamp: 1,
  clientState: { mutations: [], queries: [] },
};

describe('learning cache', () => {
  it('scopes persisted learning data by version, school, and Rails user', () => {
    expect(learningCacheKey(42)).toBe('learning-v1:user:42');
    expect(learningCacheKey(42, 'csg')).toBe('learning-v1:user:42');
    expect(learningCacheKey(42, 'actualize')).toBe('learning-v1:school:actualize:user:42');
    expect(learningCacheKey(42)).not.toBe(learningCacheKey(43));
    expect(learningCacheKey(42, 'csg')).not.toBe(learningCacheKey(42, 'actualize'));
  });

  it('retries database initialization after a transient open failure', async () => {
    const database = { ready: true };
    const open = jest.fn()
      .mockRejectedValueOnce(new Error('disk temporarily unavailable'))
      .mockResolvedValue(database);
    const initialize = createRetryableInitializer(open);

    await expect(initialize()).rejects.toThrow('disk temporarily unavailable');
    await expect(initialize()).resolves.toBe(database);
    await expect(initialize()).resolves.toBe(database);
    expect(open).toHaveBeenCalledTimes(2);
  });

  it('abandons cache operations from a superseded storage generation', async () => {
    const userId = 92;
    activateUserStorage(userId);
    let releaseDatabase = () => {};
    const databaseGate = new Promise<void>((resolve) => { releaseDatabase = resolve; });
    const staleDatabase = { runAsync: jest.fn(), getFirstAsync: jest.fn() };
    const stalePersister = createLearningPersister(userId, async () => {
      await databaseGate;
      return staleDatabase;
    });

    const stalePersist = stalePersister.persistClient(persistedClient);
    const staleRestore = stalePersister.restoreClient();
    beginUserStorageCleanup(userId);
    activateUserStorage(userId);

    const currentDatabase = { runAsync: jest.fn().mockResolvedValue(undefined), getFirstAsync: jest.fn() };
    const currentPersister = createLearningPersister(userId, async () => currentDatabase);
    await currentPersister.persistClient({ ...persistedClient, timestamp: 2 });
    releaseDatabase();

    await stalePersist;
    await expect(staleRestore).resolves.toBeUndefined();
    expect(staleDatabase.runAsync).not.toHaveBeenCalled();
    expect(staleDatabase.getFirstAsync).not.toHaveBeenCalled();
    expect(currentDatabase.runAsync).toHaveBeenCalledTimes(1);
  });
});

test('file review notifications never reach the offline cache', () => {
  const notice = (id: number, type: string) => ({ id, notification_type: type, title: 'x' });
  const client = { timestamp: 1, buster: 'b', clientState: { mutations: [], queries: [
    { queryKey: ['updates', 3, 'notifications', 'pages'], queryHash: 'n', state: { data: { pages: [{ notifications: [notice(1, 'cohort_file'), notice(2, 'message')], unread_count: 2 }], pageParams: [1] } } },
    { queryKey: ['learning', 3, 'resources'], queryHash: 'r', state: { data: { notifications: [notice(3, 'cohort_file')] } } },
  ] } } as unknown as Parameters<typeof withoutPrivateNotifications>[0];
  const kept = withoutPrivateNotifications(client).clientState.queries;
  expect((kept[0].state.data as { pages: { notifications: { id: number }[] }[] }).pages[0].notifications.map((item) => item.id)).toEqual([2]);
  expect(kept[1]).toBe(client.clientState.queries[1]);
});

describe('staff answer-key and demotion cache isolation on native', () => {
  it('keeps legacy key for every CSG role, partitions non-CSG by school and role, and strips staff solutions/keys on persist, upgrade restore, and demotion 503 fallback', async () => {
    const userId = 42;
    activateUserStorage(userId);
    const rows = new Map<string, string>();
    const db = {
      runAsync: jest.fn(async (sql: string, ...args: unknown[]) => {
        if (sql.startsWith('INSERT OR REPLACE')) {
          rows.set(String(args[0]), String(args[1]));
        } else if (sql.startsWith('DELETE')) {
          rows.delete(String(args[0]));
        }
      }),
      getFirstAsync: jest.fn(async (_sql: string, ...args: unknown[]) => {
        const payload = rows.get(String(args[0]));
        return payload ? { payload } : null;
      }),
    } as unknown as Awaited<ReturnType<NonNullable<Parameters<typeof createLearningPersister>[3]>>>;

    // Every CSG role retains the exact legacy SQLite key; non-CSG schools partition by school + role.
    expect(learningCacheKey(userId, 'csg', 'admin')).toBe('learning-v1:user:42');
    expect(learningCacheKey(userId, 'csg', 'instructor')).toBe('learning-v1:user:42');
    expect(learningCacheKey(userId, 'csg', 'student')).toBe('learning-v1:user:42');
    expect(learningCacheKey(userId, 'actualize', 'admin')).toBe('learning-v1:school:actualize:role:admin:user:42');
    expect(learningCacheKey(userId, 'actualize', 'student')).toBe('learning-v1:school:actualize:role:student:user:42');
    expect(learningCacheKey(userId, 'actualize', 'admin')).not.toBe(learningCacheKey(userId, 'actualize', 'student'));

    const staffLesson = {
      lesson: {
        id: 101,
        title: 'Loops',
        content_blocks: [
          { id: 1, block_type: 'exercise', solution: 'NATIVE_SECRET_SOLUTION' },
          {
            id: 2,
            block_type: 'checkpoint',
            knowledge_check: {
              id: 5,
              prompt: 'Pick one',
              options: ['A', 'B'],
              correct_option: 0,
              explanation: 'NATIVE_SECRET_EXPLANATION',
              learning_objective_id: 9,
            },
          },
        ],
      },
    };

    const lessonKey = learningKeys.lesson(userId, 101, 4, 'csg');
    const staffClient = createServerStateClient();
    staffClient.setQueryData(lessonKey, staffLesson);

    // TanStack dehydration excludes staff-only lesson payloads
    const dehydrated = dehydrate(staffClient, { shouldDehydrateQuery: shouldPersistServerQuery });
    expect(dehydrated.queries).toEqual([]);

    // Even if passed directly to the SQLite persister as admin, staff answers never reach SQLite
    const adminPersister = createLearningPersister(userId, 'csg', 'admin', async () => db);
    await adminPersister.persistClient({
      buster: 'csg-learning-v1',
      timestamp: Date.now(),
      clientState: dehydrate(staffClient),
    });
    const adminStored = rows.get(learningCacheKey(userId, 'csg', 'admin')) || '';
    expect(adminStored).not.toContain('NATIVE_SECRET_SOLUTION');
    expect(adminStored).not.toContain('NATIVE_SECRET_EXPLANATION');

    // Upgrade test: pre-upgrade CSG admin has a populated legacy row learning-v1:user:42
    // containing both a safe legacy query and a staff lesson with answers.
    const legacyAdminClient = createServerStateClient();
    legacyAdminClient.setQueryData(['learning', userId, 'resources'], { resources: [{ id: 7, title: 'Syllabus' }] });
    legacyAdminClient.setQueryData(['learning', userId, 'lesson', 101, 4], staffLesson);
    rows.set(
      'learning-v1:user:42',
      JSON.stringify({
        buster: 'csg-learning-v1',
        timestamp: Date.now(),
        clientState: dehydrate(legacyAdminClient),
      }),
    );

    // CSG admin restores from the exact legacy row: safe snapshot survives and migrates, staff lesson is stripped
    const upgradedAdminSnapshot = await adminPersister.restoreClient();
    expect(upgradedAdminSnapshot).toBeDefined();
    expect(upgradedAdminSnapshot?.clientState.queries.map((q) => q.queryKey)).toEqual([['learning', 'csg', userId, 'resources']]);
    expect(JSON.stringify(upgradedAdminSnapshot)).toContain('Syllabus');
    expect(JSON.stringify(upgradedAdminSnapshot)).not.toContain('NATIVE_SECRET_SOLUTION');
    expect(JSON.stringify(upgradedAdminSnapshot)).not.toContain('NATIVE_SECRET_EXPLANATION');

    // User is demoted to student in CSG: fresh QueryClient + student persister restores zero staff answers
    const studentPersister = createLearningPersister(userId, 'csg', 'student', async () => db);
    const restoredSnapshot = await studentPersister.restoreClient();
    expect(JSON.stringify(restoredSnapshot)).not.toContain('NATIVE_SECRET_SOLUTION');
    expect(JSON.stringify(restoredSnapshot)).not.toContain('NATIVE_SECRET_EXPLANATION');

    const studentClient = createServerStateClient();
    if (restoredSnapshot) hydrate(studentClient, restoredSnapshot.clientState);

    // Refetch fails with 503 -> no cached staff lesson exists to fall back to
    await expect(
      studentClient.fetchQuery({
        queryKey: lessonKey,
        queryFn: async () => { throw new Error('503 Service Unavailable'); },
        retry: false,
        staleTime: 0,
      }),
    ).rejects.toThrow('503 Service Unavailable');
    expect(studentClient.getQueryData(lessonKey)).toBeUndefined();

    // Learner lesson payload WITH post-attempt feedback (no top-level staff keys) persists & restores cleanly
    const learnerLesson = {
      lesson: {
        id: 102,
        title: 'Functions',
        content_blocks: [
          {
            id: 10,
            block_type: 'checkpoint',
            knowledge_check: {
              id: 7,
              prompt: 'Pick one',
              options: ['A', 'B'],
              attempt_count: 1,
              latest_attempt: { id: 9, selected_option: 1, correct: false, correct_option: 0, explanation: 'Learner feedback' },
            },
          },
        ],
      },
    };
    const learnerLessonKey = learningKeys.lesson(userId, 102, 4, 'csg');
    studentClient.setQueryData(learnerLessonKey, learnerLesson);
    const learnerDehydrated = dehydrate(studentClient, { shouldDehydrateQuery: shouldPersistServerQuery });
    expect(learnerDehydrated.queries.map((q) => q.queryKey)).toEqual([
      ['learning', 'csg', userId, 'resources'],
      learnerLessonKey,
    ]);
    const sanitized = withoutStaffAuthoringPayloads({
      buster: 'csg-learning-v1',
      timestamp: Date.now(),
      clientState: learnerDehydrated,
    });
    expect(sanitized.clientState.queries).toHaveLength(2);

    legacyAdminClient.clear();
    staffClient.clear();
    studentClient.clear();
  });
});
