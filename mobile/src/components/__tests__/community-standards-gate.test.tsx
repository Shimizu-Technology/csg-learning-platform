import { fireEvent, render, waitFor } from '@testing-library/react-native';
import { Linking } from 'react-native';

import { ApiError } from '@/lib/api';
import { SCHOOL_ACTION_UNAVAILABLE_CODE, SCHOOL_ACTION_UNAVAILABLE_MESSAGE } from '@/lib/school-context';
import { CommunityStandardsGate } from '../community-standards-gate';

jest.mock('lucide-react-native', () => {
  const Icon = () => null;
  return { Check: Icon, ShieldCheck: Icon };
});

const policy = {
  version: '2026-08-17',
  accepted: false,
  accepted_at: null,
  privacy_url: 'https://learn.codeschoolofguam.com/privacy',
  terms_url: 'https://learn.codeschoolofguam.com/terms',
  deletion_url: 'https://learn.codeschoolofguam.com/account-deletion',
};

describe('CommunityStandardsGate', () => {
  it('cannot be accepted until the user explicitly agrees', async () => {
    const onAccept = jest.fn().mockResolvedValue(undefined);
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={onAccept} />);
    const accept = screen.getByRole('button', { name: 'Agree and continue' });

    expect(accept.props.accessibilityState.disabled).toBe(true);
    fireEvent.press(accept);
    expect(onAccept).not.toHaveBeenCalled();

    fireEvent.press(screen.getByRole('checkbox'));
    fireEvent.press(screen.getByRole('button', { name: 'Agree and continue' }));

    await waitFor(() => expect(onAccept).toHaveBeenCalledTimes(1));
  });

  it('lets someone signed in with the wrong account sign out', () => {
    const onSignOut = jest.fn();
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={jest.fn()} onSignOut={onSignOut} accountEmail="maria@example.com" />);

    expect(screen.getByText('Signed in as maria@example.com')).toBeTruthy();
    fireEvent.press(screen.getByRole('button', { name: 'Use a different account' }));
    expect(onSignOut).toHaveBeenCalledTimes(1);
  });

  it('opens the public terms and privacy URLs', () => {
    const openUrl = jest.spyOn(Linking, 'openURL').mockResolvedValue(true);
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={jest.fn()} />);

    fireEvent.press(screen.getByText('Terms and community guidelines'));
    fireEvent.press(screen.getByText('Privacy policy'));

    expect(openUrl).toHaveBeenNthCalledWith(1, policy.terms_url);
    expect(openUrl).toHaveBeenNthCalledWith(2, policy.privacy_url);
  });

  it('shows the unavailable message without looping when non-CSG acceptance returns 403 school_action_unavailable', async () => {
    const onAccept = jest.fn().mockRejectedValue(
      new ApiError(SCHOOL_ACTION_UNAVAILABLE_MESSAGE, 403, SCHOOL_ACTION_UNAVAILABLE_CODE),
    );
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={onAccept} />);

    fireEvent.press(screen.getByRole('checkbox'));
    fireEvent.press(screen.getByRole('button', { name: 'Agree and continue' }));

    await waitFor(() => expect(screen.getByRole('alert')).toBeTruthy());
    expect(screen.getByText(SCHOOL_ACTION_UNAVAILABLE_MESSAGE)).toBeTruthy();
    expect(onAccept).toHaveBeenCalledTimes(1);
    expect(screen.getByRole('button', { name: 'Agree and continue' }).props.accessibilityState.disabled).toBe(false);
  });
});
