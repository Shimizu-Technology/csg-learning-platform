import * as SecureStore from 'expo-secure-store';
import { redirectSystemPath } from '../../app/+native-intent';
import { incomingPath, peekIncomingTarget, queueIncomingLink, takeIncomingLink, subscribeIncomingLink } from '../incoming-link';
import { requiresStaff, routeForViewer } from '../notification-path';
import { clearSchoolInvitation, holdSchoolInvitation, loadSchoolInvitation } from '../school-invitation';
it.each(['https://learn.codeschoolofguam.com/lessons/42?cohort_id=2#block-8', 'csglearn://lessons/42?cohort_id=2#block-8', 'csgconnect:///lessons/42?cohort_id=2#block-8', 'hafaclass://lessons/42?cohort_id=2#block-8'])('maps trusted incoming URL %s', path => {
  expect(incomingPath(path)).toBe('/lesson/42?cohort_id=2&block_id=8');
});
it.each(['https://evil.test/lessons/42', 'javascript:alert(1)', 'https://learn.codeschoolofguam.com.evil.test/messages'])('rejects untrusted URLs %s', path => expect(incomingPath(path)).toBe('/link-unavailable'));
it('holds cold links until consumed and consumes them once', () => {
  const listener = jest.fn(); const off = subscribeIncomingLink(listener);
  queueIncomingLink('/materials'); expect(listener).toHaveBeenCalledTimes(1);
  expect(takeIncomingLink()).toBe('/learn'); expect(takeIncomingLink()).toBeNull(); off();
});
it('retains the requested school separately when a Hafa Class link is held', () => {
  queueIncomingLink('hafaclass://lessons/42?cohort_id=2&school_slug=actualize#block-8');
  expect(peekIncomingTarget()).toEqual({ path: '/lesson/42?cohort_id=2&block_id=8', schoolSlug: 'actualize' });
  expect(takeIncomingLink()).toBe('/lesson/42?cohort_id=2&block_id=8');
  expect(peekIncomingTarget()).toBeNull();
});
it('identifies both direct and web fallback staff destinations', () => {
  expect(requiresStaff('/staff/student/3?cohort_id=4')).toBe(true);
  expect(requiresStaff('/link-unavailable?path=%2Fadmin%2Fcohorts%2F4%2Fbulk')).toBe(true);
  expect(requiresStaff('/lesson/3')).toBe(false);
});

it('sends learners to the link fallback for every staff-only native route', () => {
  const learner = { is_staff: false };
  for (const link of ['csglearn://cohort/1/schedule', 'csglearn://admin/cohorts/1/schedule', 'csglearn://staff/student/3?cohort_id=1']) {
    expect(routeForViewer(incomingPath(link), learner)).toBe('/link-unavailable');
  }
  for (const path of ['/recordings/link', '/recordings/upload', '/manage-communications', '/staff/grading', '/staff/support']) expect(requiresStaff(path)).toBe(true);
  expect(routeForViewer('/cohort/1/schedule', { is_staff: true })).toBe('/cohort/1/schedule');
  for (const path of ['/cohort/1', '/recordings', '/recording/4?cohort_id=1', '/lesson/3?cohort_id=1', '/staffroom']) expect(routeForViewer(path, learner)).toBe(path);
});

it('ignores the development launcher URL instead of showing the link fallback', () => {
  takeIncomingLink();
  expect(redirectSystemPath({ path: 'exp+csg-connect://expo-development-client/?url=http%3A%2F%2F127.0.0.1%3A8095', initial: true })).toBe('/');
  expect(takeIncomingLink()).toBeNull();
});

it.each(['csgconnect', 'csglearn', 'hafaclass'])('preserves held content through a %s OAuth callback', (scheme) => {
  queueIncomingLink('/lessons/42');
  expect(redirectSystemPath({ path: `${scheme}://oauth-callback?code=test`, initial: false })).toBe('/');
  expect(takeIncomingLink()).toBe('/lesson/42');
});

it('uses the configured brand app origin and rejects the old host after a rebrand', () => {
  const previous = process.env.EXPO_PUBLIC_APP_URL;
  try {
    process.env.EXPO_PUBLIC_APP_URL = 'https://learn.example.org';
    jest.isolateModules(() => {
      const { incomingPath: brandedPath } = jest.requireActual<typeof import('../incoming-link')>('../incoming-link');
      expect(brandedPath('https://learn.example.org/lessons/42')).toBe('/lesson/42');
      expect(brandedPath('https://learn.codeschoolofguam.com/lessons/42')).toBe('/link-unavailable');
    });
  } finally { if (previous === undefined) delete process.env.EXPO_PUBLIC_APP_URL; else process.env.EXPO_PUBLIC_APP_URL = previous; }
});
it('preserves a held lesson through the dev-client OAuth callback', () => {
  queueIncomingLink('/lessons/42');
  expect(redirectSystemPath({ path: 'exp+csg-connect://oauth-callback?code=test', initial: false })).toBe('/');
  expect(takeIncomingLink()).toBe('/lesson/42');
});

it.each([
  'https://learn.codeschoolofguam.com/school-invitation',
  'csglearn://school-invitation',
  'csgconnect:///sign-in',
  'hafaclass://school-invitation',
])('holds the school grant from %s through OAuth and clears it after redemption', async path => {
  expect(redirectSystemPath({ path: path + '?school=actualize&invite=abc%2B%2F%3D--signature', initial: true })).toBe('/');
  expect(redirectSystemPath({ path: 'csgconnect://oauth-callback?code=test', initial: false })).toBe('/');
  const invite = (await loadSchoolInvitation())!;
  expect(invite).toEqual({ slug: 'actualize', token: 'abc+/=--signature' });
  expect(takeIncomingLink()).toBeNull();
  clearSchoolInvitation(invite);
  expect(await loadSchoolInvitation()).toBeNull();
});


it('ignores an invitation from a foreign origin', async () => {
  expect(holdSchoolInvitation('https://other.example/school-invitation?school=actualize&invite=fake')).toBe(false);
  expect(await loadSchoolInvitation()).toBeNull();
});


it('restores a securely stored grant in a new app process and removes it after success', async () => {
  jest.mocked(SecureStore.getItemAsync).mockResolvedValueOnce('school=actualize&invite=synthetic%2B');
  await jest.isolateModulesAsync(async () => {
    const invites = jest.requireActual<typeof import('../school-invitation')>('../school-invitation');
    const restored = (await invites.loadSchoolInvitation())!;
    expect(restored).toEqual({ slug: 'actualize', token: 'synthetic+' });
    invites.clearSchoolInvitation(restored);
    expect(await invites.loadSchoolInvitation()).toBeNull();
    expect(SecureStore.deleteItemAsync).toHaveBeenCalledWith('csg-school-invitation');
  });
});
