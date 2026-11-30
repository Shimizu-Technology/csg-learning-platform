jest.mock('react-native-worklets', () => require('react-native-worklets/src/mock'));
jest.mock('react-native-reanimated', () => ({
  ...require('react-native-reanimated/mock'),
  useReducedMotion: () => false,
}));

// Shared CI/dev machines can be heavily loaded; give async UI assertions room
// before failing instead of relying on the 1s default.
require('@testing-library/react-native').configure({ asyncUtilTimeout: 5000 });

// Use a fixed device zone for signed-in screens while honoring explicit formatter zones.
Intl.DateTimeFormat = new Proxy(Intl.DateTimeFormat, {
  construct(target, args, newTarget) {
    return Reflect.construct(target, args.length ? args : [undefined, { timeZone: 'Pacific/Guam' }], newTarget);
  },
});
