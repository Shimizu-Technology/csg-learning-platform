import { dehydrate, hydrate } from '@tanstack/react-query';
import { createServerStateClient, shouldPersistScopedServerQuery, shouldPersistServerQuery } from '../server-state';
import { withoutPrivateNotifications, createLearningPersister, createRetryableInitializer, learningCacheKey } from '../learning-cache';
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

describe('learning cache role transitions', () => {
  function cacheDatabase({ roleWriteFails = false } = {}) {
    const rows = new Map<string, string>();
    const db = {
      runAsync: jest.fn(async (sql: string, key: string, payload: string) => {
        if (sql.startsWith('INSERT OR REPLACE')) {
          if (roleWriteFails && key.startsWith('learning-role-')) throw new Error('SQLITE_FULL');
          rows.set(key, payload);
        }
        if (sql.startsWith('DELETE')) rows.delete(key);
      }),
      getFirstAsync: jest.fn(async (_sql: string, key: string) => {
        const payload = rows.get(key);
        return payload ? { payload } : null;
      }),
    } as unknown as Awaited<ReturnType<NonNullable<Parameters<typeof createLearningPersister>[3]>>>;
    return { rows, loadDatabase: async () => db };
  }

  const submissionKey = ['staff-grading', 'csg', 42, 100];
  const grading = { submission: { id: 100, solution: 'STAFF_GRADING_SOLUTION' } };
  const staffLesson = { lesson: { id: 101, content_blocks: [{ solution: 'STAFF_LESSON_SOLUTION' }] } };

  it('restores, updates and removes a legacy snapshot when the first role write fails', async () => {
    const userId = 42;
    activateUserStorage(userId);
    const { rows, loadDatabase } = cacheDatabase({ roleWriteFails: true });
    const key = learningCacheKey(userId, 'csg');
    rows.set(key, JSON.stringify(persistedClient));
    const persister = createLearningPersister(userId, 'csg', 'student', loadDatabase);

    await expect(persister.restoreClient()).resolves.toEqual(persistedClient);
    expect(rows.has('learning-role-v1:user:42')).toBe(false);
    const updated = { ...persistedClient, timestamp: 2 };
    await persister.persistClient(updated);
    expect(rows.get(key)).toBe(JSON.stringify(updated));
    await persister.removeClient();
    expect(rows.has(key)).toBe(false);
  });

  it('keeps every CSG role on the legacy key and preserves staff snapshot bytes', async () => {
    const userId = 42;
    activateUserStorage(userId);
    const { rows, loadDatabase } = cacheDatabase();
    for (const role of ['admin', 'instructor', 'student']) {
      expect(learningCacheKey(userId, 'csg', role)).toBe('learning-v1:user:42');
    }
    const persister = createLearningPersister(userId, 'csg', 'instructor', loadDatabase);
    const staffClient = createServerStateClient();
    staffClient.setQueryData(submissionKey, grading);
    staffClient.setQueryData(['learning', 'csg', userId, 'lesson', 101], staffLesson);
    const snapshot = {
      ...persistedClient,
      clientState: dehydrate(staffClient, { shouldDehydrateQuery: shouldPersistServerQuery }),
    };

    // An installed app already wrote the legacy row before role metadata existed.
    const bytes = JSON.stringify(snapshot);
    rows.set('learning-v1:user:42', bytes);
    await expect(persister.restoreClient()).resolves.toEqual(JSON.parse(bytes));
    expect(rows.get('learning-role-v1:user:42')).toBe('instructor');
    expect(rows.get('learning-v1:user:42')).toBe(bytes);
    await persister.persistClient(snapshot);
    expect(rows.get('learning-v1:user:42')).toBe(bytes);
    staffClient.clear();
  });

  it('purges a legacy grading response before hydrating a demoted CSG session', async () => {
    const userId = 42;
    activateUserStorage(userId);
    const { rows, loadDatabase } = cacheDatabase();
    const staffPersister = createLearningPersister(userId, 'csg', 'instructor', loadDatabase);
    await staffPersister.restoreClient();
    const staffClient = createServerStateClient();
    staffClient.setQueryData(submissionKey, grading);
    const snapshot = { ...persistedClient, clientState: dehydrate(staffClient) };
    await staffPersister.persistClient(snapshot);
    expect(rows.get('learning-v1:user:42')).toContain('STAFF_GRADING_SOLUTION');

    const studentPersister = createLearningPersister(userId, 'csg', 'student', loadDatabase);
    const studentClient = createServerStateClient();
    const restored = await studentPersister.restoreClient();
    if (restored) hydrate(studentClient, restored.clientState);
    await staffPersister.persistClient(snapshot); // A queued staff save arrives after the role changed.
    expect(studentClient.getQueryData(submissionKey)).toBeUndefined();
    expect(rows.has('learning-v1:user:42')).toBe(false);
    expect(rows.get('learning-role-v1:user:42')).toBe('student');
    staffClient.clear();
    studentClient.clear();
  });

  it('partitions non-CSG by school and role and filters staff authoring payloads', async () => {
    const userId = 42;
    activateUserStorage(userId);
    const { rows, loadDatabase } = cacheDatabase();
    const adminKey = 'learning-v1:school:actualize:role:admin:user:42';
    expect(learningCacheKey(userId, 'actualize', 'admin')).toBe(adminKey);
    expect(learningCacheKey(userId, 'actualize', 'student')).toBe('learning-v1:school:actualize:role:student:user:42');

    const client = createServerStateClient();
    client.setQueryData(['learning', 'actualize', userId, 'lesson', 101], staffLesson);
    client.setQueryData(['learning', 'actualize', userId, 'lesson', 102], {
      lesson: { content_blocks: [{ knowledge_check: { latest_attempt: { correct_option: 0, explanation: 'Learner feedback' } } }] },
    });
    expect(dehydrate(client, { shouldDehydrateQuery: shouldPersistScopedServerQuery }).queries).toHaveLength(1);

    const admin = createLearningPersister(userId, 'actualize', 'admin', loadDatabase);
    const student = createLearningPersister(userId, 'actualize', 'student', loadDatabase);
    const observer = createLearningPersister(userId, 'actualize', 'observer', loadDatabase);
    const snapshot = { ...persistedClient, clientState: dehydrate(client) };
    await admin.persistClient(snapshot);
    expect(rows.get(adminKey)).not.toContain('STAFF_LESSON_SOLUTION');
    expect(rows.get(adminKey)).toContain('Learner feedback');
    await expect(student.restoreClient()).resolves.toBeUndefined();
    await expect(observer.restoreClient()).resolves.toBeUndefined();
    rows.set(adminKey, JSON.stringify(snapshot));
    expect((await admin.restoreClient())?.clientState.queries).toHaveLength(1);
    client.clear();
  });
});
