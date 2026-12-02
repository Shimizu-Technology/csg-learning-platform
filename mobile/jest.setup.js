jest.mock('react-native-worklets', () => require('react-native-worklets/src/mock'));
jest.mock('react-native-reanimated', () => ({
  ...require('react-native-reanimated/mock'),
  useReducedMotion: () => false,
}));

// Shared CI/dev machines can be heavily loaded; give async UI assertions room
// before failing instead of relying on the 1s default.
require('@testing-library/react-native').configure({ asyncUtilTimeout: 5000 });


// Installed builds use SecureStore for the school grant during Clerk sign-in.
jest.mock('expo-secure-store', () => ({
  getItemAsync: jest.fn().mockResolvedValue(null),
  setItemAsync: jest.fn().mockResolvedValue(undefined),
  deleteItemAsync: jest.fn().mockResolvedValue(undefined),
}));

// Use a fixed device zone for signed-in screens while honoring explicit formatter zones.
Intl.DateTimeFormat = new Proxy(Intl.DateTimeFormat, {
  construct(target, args, newTarget) {
    return Reflect.construct(target, args.length ? args : [undefined, { timeZone: 'Pacific/Guam' }], newTarget);
  },
});

// Track and tear down TanStack Query timers (e.g. Query/Mutation scheduleGc) so
// post-unmount or post-destroy GC timeouts (5 min default, 7 days in ServerStateProvider)
// never leak open handles after a test suite completes.
const { timeoutManager } = require('@tanstack/react-query');

const activeQueryTimeouts = new Set();
const activeQueryIntervals = new Set();

timeoutManager.setTimeoutProvider({
  setTimeout(callback, delay) {
    let id;
    id = setTimeout(() => {
      activeQueryTimeouts.delete(id);
      callback();
    }, delay);
    if (id && typeof id === 'object' && typeof id.unref === 'function') {
      id.unref();
    }
    activeQueryTimeouts.add(id);
    return id;
  },
  clearTimeout(id) {
    if (id !== undefined) {
      activeQueryTimeouts.delete(id);
      clearTimeout(id);
    }
  },
  setInterval(callback, delay) {
    const id = setInterval(callback, delay);
    if (id && typeof id === 'object' && typeof id.unref === 'function') {
      id.unref();
    }
    activeQueryIntervals.add(id);
    return id;
  },
  clearInterval(id) {
    if (id !== undefined) {
      activeQueryIntervals.delete(id);
      clearInterval(id);
    }
  },
});

function clearTrackedQueryTimers() {
  for (const id of activeQueryTimeouts) {
    clearTimeout(id);
  }
  activeQueryTimeouts.clear();
  for (const id of activeQueryIntervals) {
    clearInterval(id);
  }
  activeQueryIntervals.clear();
}

// Registered after @testing-library/react-native's afterEach(cleanupAsync) above,
// so component unmount and any Query.destroy() -> Query.fetch() finally scheduleGc
// microtasks have settled before timers are cleared.
afterEach(async () => {
  await Promise.resolve();
  clearTrackedQueryTimers();
});

afterAll(async () => {
  await Promise.resolve();
  clearTrackedQueryTimers();
});
