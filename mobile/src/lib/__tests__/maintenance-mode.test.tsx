import { render } from '@testing-library/react-native';
import { ApiError, CsgApi } from '../api';
import {
  clearMaintenanceState,
  getMaintenanceState,
  resetMaintenanceStateForTests,
  setMaintenanceState,
} from '../maintenance-mode';
import { canUseCachedSession, isSessionAccessDenied } from '../session-access';
import { MaintenanceBanner } from '@/components/maintenance-banner';
import { ThemeProvider } from '@/providers/theme-provider';

jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));

jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 0, left: 0 }),
}));

jest.mock('@/providers/session-provider', () => ({
  useSession: () => ({
    user: { id: 12, time_zone: 'America/Los_Angeles' },
    deviceZone: 'America/Los_Angeles',
  }),
}));

describe('mobile 503 maintenance mode handling', () => {
  const originalFetch = global.fetch;

  beforeEach(() => {
    resetMaintenanceStateForTests();
  });

  afterEach(() => {
    global.fetch = originalFetch;
    resetMaintenanceStateForTests();
    jest.restoreAllMocks();
  });

  it('throws ApiError with the human-readable maintenance message, activates state, and never retries', async () => {
    const fetchMock = jest.fn().mockResolvedValue({
      ok: false,
      status: 503,
      headers: { get: (name: string) => (name === 'Retry-After' ? '300' : null) },
      json: async () => ({
        error: 'maintenance',
        message: "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now.",
        retry_after: 300,
        ends_at: '2026-12-02T22:30:00Z',
      }),
    });
    global.fetch = fetchMock as unknown as typeof fetch;

    const client = new CsgApi(async () => 'token');
    let caught: unknown;
    try {
      await client.updateProfile({ handle: 'sam' });
    } catch (error) {
      caught = error;
    }

    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(caught).toBeInstanceOf(ApiError);
    const apiError = caught as ApiError;
    expect(apiError.status).toBe(503);
    expect(apiError.code).toBe('maintenance');
    expect(apiError.retryAfter).toBe(300);
    expect(apiError.message).toContain("We're doing scheduled maintenance.");
    expect(apiError.message).not.toBe('maintenance');
    expect(getMaintenanceState().active).toBe(true);

    // 503 maintenance must NOT trigger access-denied logout or cache eviction.
    expect(isSessionAccessDenied(apiError)).toBe(false);
    expect(canUseCachedSession(apiError)).toBe(true);
  });

  it('clears maintenance state when the API reports X-Maintenance-Mode: false', async () => {
    setMaintenanceState({ active: true, message: null, endsAt: null, retryAfter: 300 });
    global.fetch = jest.fn().mockResolvedValue({
      ok: true,
      status: 200,
      headers: { get: (name: string) => (name.toLowerCase() === 'x-maintenance-mode' ? 'false' : null) },
      json: async () => ({ user: { id: 12 } }),
    }) as unknown as typeof fetch;

    const client = new CsgApi(async () => 'token');
    await client.profile();
    expect(getMaintenanceState().active).toBe(false);
  });

  it('clears maintenance state when a subsequent API read succeeds without X-Maintenance-Mode', async () => {
    setMaintenanceState({ active: true, message: null, endsAt: null, retryAfter: 300 });
    global.fetch = jest.fn().mockResolvedValue({
      ok: true,
      status: 200,
      headers: { get: () => null },
      json: async () => ({ user: { id: 12 } }),
    }) as unknown as typeof fetch;

    const client = new CsgApi(async () => 'token');
    await client.profile();
    expect(getMaintenanceState().active).toBe(false);
  });

  it('renders MaintenanceBanner with the calm message when active and nothing when off', () => {
    const offRender = render(
      <ThemeProvider>
        <MaintenanceBanner />
      </ThemeProvider>,
    );
    expect(offRender.queryByTestId('maintenance-banner')).toBeNull();
    offRender.unmount();

    setMaintenanceState({
      active: true,
      message: "We're doing scheduled maintenance.",
      endsAt: '2026-12-02T22:30:00Z',
      retryAfter: 300,
    });

    const onRender = render(
      <ThemeProvider>
        <MaintenanceBanner />
      </ThemeProvider>,
    );
    const banner = onRender.getByTestId('maintenance-banner');
    expect(banner).toBeTruthy();
    expect(
      onRender.getByText(
        "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes until about 2:30 PM PST.",
      ),
    ).toBeTruthy();
    onRender.unmount();
    clearMaintenanceState();
  });
});
