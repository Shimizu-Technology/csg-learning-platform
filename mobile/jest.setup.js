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
