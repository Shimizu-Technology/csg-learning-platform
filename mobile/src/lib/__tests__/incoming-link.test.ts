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

describe('Hafa Code hand-off links', () => {
  const CANARY = 'CANARY-CODE-7f3';
  const payload = `z.${Buffer.from(JSON.stringify({ v: 1, files: [{ path: 'main.py', content: `print("${CANARY}")` }] })).toString('base64url')}`;
  const expectNoHandoffData = (path: string) => {
    expect(path).not.toContain(CANARY);
    expect(path).not.toContain(payload);
    expect(path).not.toMatch(/handoff|hint/i);
  };

  it.each([
    'https://learn.codeschoolofguam.com/hint-handoff?lesson=42&block=8&cohort_id=2',
    'https://learn.codeschoolofguam.com/hint-handoff/?lesson=42&block=8&cohort_id=2',
    'https://learn.codeschoolofguam.com/HINT-HANDOFF?lesson=42&block=8&cohort_id=2',
    'csglearn://hint-handoff?lesson=42&block=8&cohort_id=2',
    'hafaclass://Hint-Handoff/?lesson=42&block=8&cohort_id=2',
    '/hint-handoff?lesson=42&block=8&cohort_id=2&hint=1&school_slug=actualize&extra=x',
  ])('opens a hand-off forced into the app at the lesson block with nothing kept: %s', link => {
    for (const fragment of [`#handoff=${payload}`, `#HANDOFF=${payload}`, '']) {
      queueIncomingLink(link + fragment);
      expect(peekIncomingTarget()).toEqual({ path: '/lesson/42?cohort_id=2&block_id=8', schoolSlug: null });
      expectNoHandoffData(takeIncomingLink()!);
    }
  });

  it('drops an invalid cohort or block and refuses an invalid lesson', () => {
    expect(incomingPath(`/hint-handoff?lesson=42&block=x&cohort_id=0#handoff=${payload}`)).toBe('/lesson/42');
    for (const query of ['lesson=abc&block=8', 'lesson=042&block=8', 'block=8', 'lesson=1&lesson=2&block=8']) {
      expect(incomingPath(`https://learn.codeschoolofguam.com/hint-handoff?${query}#handoff=${payload}`)).toBe('/link-unavailable');
    }
  });

  it.each([
    [`/lessons/42?cohort_id=2&hint=1#handoff=${payload}`, '/lesson/42?cohort_id=2'],
    [`https://learn.codeschoolofguam.com/lessons/42?hint=paste#HANDOFF=${payload}`, '/lesson/42'],
    ['/lessons/42?cohort_id=2&hint=1#block-8', '/lesson/42?cohort_id=2&block_id=8'],
    [`/lessons/42?cohort_id=2#block-8#handoff=${payload}`, '/lesson/42?cohort_id=2'],
  ])('opens a lesson link carrying hand-off data with only the block anchor: %s', (link, expected) => {
    expect(incomingPath(link)).toBe(expected);
    expectNoHandoffData(incomingPath(link));
  });

  it.each([
    `https://learn.codeschoolofguam.com/admin/cohorts/1/settings#handoff=${payload}`,
    `csglearn://admin/cohorts/1/settings#HANDOFF=${payload}`,
    `/messages/7?hint=1#handoff=${payload}`,
    `/admin/cohorts/1/settings#intro#handoff=${payload}`,
    `/admin/cohorts/1/settings?note=handoff=${payload}`,
  ])('keeps hand-off data out of every other destination, including the web fallback: %s', link => {
    const path = incomingPath(link);
    expectNoHandoffData(path);
    expectNoHandoffData(decodeURIComponent(path));
  });

  it('keeps an ordinary fallback path once the hand-off fragment is gone', () => {
    expect(incomingPath(`/admin/cohorts/1/settings#handoff=${payload}`)).toBe('/link-unavailable?path=%2Fadmin%2Fcohorts%2F1%2Fsettings');
  });
});

it.each([
  'https://learn.codeschoolofguam.com/lessons/42?school_slug=handoff=z.CANARY',
  '/lessons/42?cohort_id=2&school_slug=x%23HANDOFF%3Dz.CANARY',
])('drops a link whose school slug carries hand-off data: %s', link => {
  queueIncomingLink(link);
  expect(peekIncomingTarget()).toEqual({ path: '/link-unavailable', schoolSlug: null });
  takeIncomingLink();
});
