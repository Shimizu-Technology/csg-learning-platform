import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react-native';
import { Dimensions, Linking } from 'react-native';

import { lightColors } from '@/constants/csg-theme';
import { ApiError } from '@/lib/api';
import { applySchoolBrand, resetSchoolBrand } from '@/lib/school-brand';
import { SCHOOL_ACTION_UNAVAILABLE_CODE, SCHOOL_ACTION_UNAVAILABLE_MESSAGE } from '@/lib/school-context';
import { CommunityStandardsGate } from '../community-standards-gate';

jest.mock('lucide-react-native', () => {
  const Icon = () => null;
  return { Check: Icon, Mail: Icon, ShieldCheck: Icon };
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
  afterEach(() => {
    cleanup();
    jest.restoreAllMocks();
    resetSchoolBrand();
  });

  it('cannot be accepted until the user explicitly agrees', async () => {
    const onAccept = jest.fn().mockResolvedValue(undefined);
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={onAccept} />);
    const accept = screen.getByRole('button', { name: 'Agree and continue' });

    expect(accept.props.accessibilityState.disabled).toBe(true);
    expect(accept).toHaveStyle({ backgroundColor: lightColors.surface.raised });
    fireEvent.press(accept);
    expect(onAccept).not.toHaveBeenCalled();

    fireEvent.press(screen.getByRole('checkbox'));
    expect(accept).toHaveStyle({ backgroundColor: lightColors.action.primary });
    fireEvent.press(accept);
    expect(accept.props.accessibilityState).toMatchObject({ disabled: true, busy: true });
    expect(accept).toHaveStyle({ backgroundColor: lightColors.action.primary });

    expect(onAccept).toHaveBeenCalledTimes(1);
    await waitFor(() => expect(accept.props.accessibilityState).toMatchObject({ disabled: false, busy: false }));
  });

  it.each([
    { fontScale: 1, direction: 'row', alignment: 'center' },
    { fontScale: 1.5, direction: 'column', alignment: 'stretch' },
  ] as const)('lays out the secondary actions at font scale $fontScale', ({ fontScale, direction, alignment }) => {
    const dimensions = Dimensions.get('window');
    jest.spyOn(Dimensions, 'get').mockReturnValue({ ...dimensions, fontScale });
    const onSwitchSchool = jest.fn();
    const screen = render(
      <CommunityStandardsGate policy={policy} onAccept={jest.fn()} onSwitchSchool={onSwitchSchool} onSignOut={jest.fn()} />,
    );

    const actions = screen.getByTestId('community-gate-secondary-actions');
    const switchSchool = screen.getByRole('button', { name: 'Switch school' });
    expect(actions).toHaveStyle({ flexDirection: direction, alignItems: alignment });
    expect(actions).toContainElement(switchSchool);
    expect(actions).toContainElement(screen.getByRole('button', { name: 'Use a different account' }));
    fireEvent.press(switchSchool);
    expect(onSwitchSchool).toHaveBeenCalledTimes(1);
  });

  it('lets someone signed in with the wrong account sign out', async () => {
    const onSignOut = jest.fn();
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={jest.fn()} onSignOut={onSignOut} accountEmail="maria@example.com" />);

    expect(screen.getByText('Signed in as maria@example.com')).toBeTruthy();
    await act(async () => fireEvent.press(screen.getByRole('button', { name: 'Use a different account' })));
    expect(onSignOut).toHaveBeenCalledTimes(1);
  });

  it('opens the public terms and privacy URLs', () => {
    const openUrl = jest.spyOn(Linking, 'openURL').mockResolvedValue(true);
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={jest.fn()} />);

    for (const label of ['Terms and community guidelines', 'Privacy policy']) {
      expect(screen.getByText(label)).toHaveStyle({ textDecorationLine: 'underline' });
      fireEvent.press(screen.getByRole('link', { name: label }));
    }

    expect(openUrl).toHaveBeenNthCalledWith(1, policy.terms_url);
    expect(openUrl).toHaveBeenNthCalledWith(2, policy.privacy_url);
  });

  it('explains the one-time agreement and offers the deployment support address', () => {
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={jest.fn()} />);

    expect(screen.getByText(/You only need to agree once\./)).toBeTruthy();
    expect(screen.getByText('Email support')).toBeTruthy();
    expect(screen.getByRole('link', { name: 'Email support' })).toBeTruthy();
  });

  it('emails the active school support address', () => {
    const supportEmail = 'support@harbor.example.test';
    applySchoolBrand({
      source: 'school', school_id: 1, slug: 'harbor', name: 'Harbor Demo School', product_name: 'Harbor Learn',
      short_name: 'Harbor', abbreviation: 'Harbor', support_email: supportEmail,
      time_zone: 'America/Chicago', time_zone_label: 'CT',
      accent_color: null, action_color: null, logo_url: null, platform_name: '', platform_byline: '',
    });
    const openUrl = jest.spyOn(Linking, 'openURL').mockResolvedValue(true);
    const screen = render(<CommunityStandardsGate policy={policy} onAccept={jest.fn()} />);

    fireEvent.press(screen.getByRole('link', { name: 'Email support' }));
    expect(screen.getByText(supportEmail)).toHaveProp('selectable', true);
    expect(openUrl).toHaveBeenCalledWith(`mailto:${supportEmail}`);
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
