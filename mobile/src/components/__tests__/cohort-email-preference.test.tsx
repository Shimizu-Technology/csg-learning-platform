import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { act, fireEvent, render, waitFor } from '@testing-library/react-native';
import { CohortEmailPreference } from '../cohort-email-preference';
import type { CsgApi } from '@/lib/api';
import { shouldPersistScopedServerQuery } from '@/lib/server-state';

let mockFocus: (() => void | (() => void)) | undefined;
jest.mock('expo-router', () => {
  const React = jest.requireActual('react') as typeof import('react');
  return {
    useFocusEffect: (callback: () => void | (() => void)) => {
      mockFocus = callback;
      React.useEffect(callback, [callback]);
    },
  };
});

it('writes the displayed school and reads the authoritative setting when You regains focus', async () => {
  const inherited = { optional_cohort_email_enabled: null, effective_enabled: true, inherited_from_account: true, school_name: 'West School' };
  const off = { ...inherited, optional_cohort_email_enabled: false, effective_enabled: false, inherited_from_account: false };
  const on = { ...off, optional_cohort_email_enabled: true, effective_enabled: true };
  const read = jest.fn().mockResolvedValueOnce(inherited).mockResolvedValueOnce(on);
  const write = jest.fn().mockResolvedValue(off);
  const api = { cohortEmailPreference: read, updateCohortEmailPreference: write } as unknown as CsgApi;
  const client = new QueryClient();
  const label = 'Optional cohort emails from West School';
  const screen = render(<QueryClientProvider client={client}>
    <CohortEmailPreference api={api} userId={7} schoolSlug="west" />
  </QueryClientProvider>);

  expect((await screen.findByLabelText(label)).props.value).toBe(true);
  expect(client.getQueryCache().getAll().filter(shouldPersistScopedServerQuery)).toEqual([]);
  expect(screen.getByText(/follows your account’s course reminder/)).toBeTruthy();
  fireEvent(screen.getByLabelText(label), 'valueChange', false);
  await waitFor(() => expect(screen.getByLabelText(label).props.value).toBe(false));
  expect(write).toHaveBeenCalledWith('west', false);

  let blur: void | (() => void);
  act(() => { blur = mockFocus?.(); });
  await waitFor(() => expect(screen.getByLabelText(label).props.value).toBe(true));
  expect(read.mock.calls.map(([school]) => school)).toEqual(['west', 'west']);
  act(() => { if (typeof blur === 'function') blur(); });
  screen.unmount();
  client.clear();
});
