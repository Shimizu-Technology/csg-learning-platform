import { render } from '@testing-library/react-native';
import { Text } from 'react-native';

const mockSession = {
  user: { id: 41, role: 'student' }, school: { slug: 'actualize' },
  schoolActivationOn: true, schoolSelectionRequired: false, loading: false,
};
const mockIdentify = jest.fn();
const mockReset = jest.fn();
const mockOptOut = jest.fn();
const mockCapture = jest.fn();
const mockFetch = jest.fn().mockResolvedValue({ status: 200 });
const mockInit = jest.fn();

jest.mock('../session-provider', () => ({ useSession: () => mockSession }));
jest.mock('posthog-react-native', () => ({
  __esModule: true,
  PostHogPersistedProperty: { Queue: 'queue' },
  default: class {
    constructor(...args: unknown[]) { mockInit(...args); }
    fetch(...args: unknown[]) { return mockFetch(...args); }
    identify = mockIdentify;
    capture = mockCapture;
    reset = mockReset;
    optOut = mockOptOut;
    optIn = jest.fn();
    setPersistedProperty = jest.fn();
  },
}));

it('creates the native client only for CSG and stops direct and automatic events when switching away', async () => {
  const previous = process.env.EXPO_PUBLIC_POSTHOG_KEY;
  const dev = __DEV__;
  try {
    process.env.EXPO_PUBLIC_POSTHOG_KEY = 'phc_test';
    Object.assign(globalThis, { __DEV__: false });
    const analytics = jest.requireActual<typeof import('@/lib/analytics')>('@/lib/analytics');
    const { AnalyticsProvider } = jest.requireActual<typeof import('../analytics-provider')>('../analytics-provider');
    const app = () => <AnalyticsProvider><Text>School</Text></AnalyticsProvider>;
    const screen = await render(app());
    expect(mockInit).not.toHaveBeenCalled();
    mockSession.school.slug = 'csg';
    await screen.rerender(app());
    const retained = analytics.analyticsClient!;
    const request = () => retained.fetch('https://example.test/', { method: 'GET', headers: {} });
    expect(mockInit.mock.calls[0][1].enableSessionReplay).toBe(false);
    expect(mockIdentify).toHaveBeenCalledWith('41', { role: 'student' });
    const capture = () => analytics.captureProductEvent('code_block_scrolled', { surface: 'lesson', overflow_bucket: 'short' });
    expect(capture()).toBe(true);
    mockSession.school.slug = 'actualize';
    await screen.rerender(app());
    expect(analytics.analyticsClient).toBeNull();
    expect(mockReset).toHaveBeenCalled();
    expect(mockOptOut).toHaveBeenCalled();
    expect(capture()).toBe(false);
    expect(mockIdentify).toHaveBeenCalledTimes(1);
    expect((await request()).status).toBe(204);
    expect(mockFetch).not.toHaveBeenCalled();
    expect(mockInit.mock.calls[0][1].before_send({ event: '$exception' })).toBeNull();
    mockSession.school.slug = 'csg';
    await screen.rerender(app());
    expect(capture()).toBe(true);
    expect((await request()).status).toBe(200);
    expect(mockFetch).toHaveBeenCalledTimes(1);
    expect(mockInit).toHaveBeenCalledTimes(1);
    expect(mockCapture).toHaveBeenCalledTimes(2);
    await screen.unmount();
  } finally {
    Object.assign(globalThis, { __DEV__: dev });
    if (previous === undefined) delete process.env.EXPO_PUBLIC_POSTHOG_KEY;
    else process.env.EXPO_PUBLIC_POSTHOG_KEY = previous;
  }
});
