import { fireEvent, render } from '@testing-library/react-native';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import type { PropsWithChildren } from 'react';

import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';

jest.mock('expo-router', () => ({ useLocalSearchParams: () => ({ id: '4' }), useRouter: () => ({ back: jest.fn(), replace: jest.fn(), canGoBack: () => true }), usePathname: () => '/cohort/4/schedule' }));
jest.mock('lucide-react-native', () => new Proxy({}, { get: () => () => null }));
jest.mock('expo-file-system', () => ({ Directory: jest.fn(), File: jest.fn(), Paths: {} }));
jest.mock('expo-sharing', () => ({ shareAsync: jest.fn() }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: true }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ api: {}, user: { id: 7, is_staff: true, is_admin: true, role: 'admin' }, school: null, schoolScope: null }) }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: () => ({ cohorts: [{ id: 4, name: 'Web Dev Cohort 4' }] }) }));
jest.mock('@/components/maintenance-banner', () => ({ useMaintenanceBannerHeight: () => 0 }));

// Native dependencies must be mocked before loading the screen.
// eslint-disable-next-line import/first
import CohortScheduleScreen from '../../app/(app)/cohort/[id]/schedule';

function Wrapper({ children }: PropsWithChildren) {
  return <QueryClientProvider client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}>{children}</QueryClientProvider>;
}

it('keeps every session editor field clear of the keyboard', async () => {
  const screen = render(<CohortScheduleScreen />, { wrapper: Wrapper });
  fireEvent.press(await screen.findByLabelText('Add a session'));
  const labels = ['TITLE', 'DESCRIPTION', 'MEETING LINK'];
  for (const label of labels) expectKeptAboveKeyboard(screen.getByLabelText(label));
  // The start and end fields come from a child component, through KeepInputAboveKeyboard.
  for (const field of screen.getAllByLabelText(/^(START|END) · .* (date|time)$/)) expectKeptAboveKeyboard(field);
  expect(screen.getAllByLabelText(/^(START|END) · .* (date|time)$/)).toHaveLength(4);
});
