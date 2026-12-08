import { isAllowedNotificationPath, mobileNotificationPath, webFallbackPath } from '../notification-path';

describe('isAllowedNotificationPath', () => {
  it('allows only the mobile notification destinations', () => {
    expect(isAllowedNotificationPath('/meetings')).toBe(true);
    expect(isAllowedNotificationPath('/updates')).toBe(true);
    expect(isAllowedNotificationPath('/conversation/channel/12')).toBe(true);
    expect(isAllowedNotificationPath('/conversation/dm/31')).toBe(true);
    expect(isAllowedNotificationPath('/conversation/dm/31?messageId=42')).toBe(true);
    expect(isAllowedNotificationPath('/lesson/42')).toBe(true);
    expect(isAllowedNotificationPath('/module/7')).toBe(true);
    expect(isAllowedNotificationPath('/resources')).toBe(true);
    expect(isAllowedNotificationPath('/recordings')).toBe(true);
    expect(isAllowedNotificationPath('/recording/uploaded-25')).toBe(true);
    expect(isAllowedNotificationPath('/staff/submission/31')).toBe(true);
    expect(isAllowedNotificationPath('/staff/submission/31?cohort_id=4&student_id=18')).toBe(true);
    expect(isAllowedNotificationPath('/staff/student/18')).toBe(true);
    expect(isAllowedNotificationPath('/staff/grading')).toBe(true);
    expect(isAllowedNotificationPath('/staff/support')).toBe(true);
    expect(isAllowedNotificationPath('/staff/support/41')).toBe(true);
    expect(isAllowedNotificationPath('/staff/intervention/61')).toBe(true);
  });

  it('rejects unknown, malformed, and non-string paths', () => {
    expect(isAllowedNotificationPath('/profile/unknown')).toBe(false);
    expect(isAllowedNotificationPath('/conversation/channel/not-an-id')).toBe(false);
    expect(isAllowedNotificationPath('/conversation/dm/31?messageId=0')).toBe(false);
    expect(isAllowedNotificationPath('/conversation/dm/31?messageId=42&next=/profile')).toBe(false);
    expect(isAllowedNotificationPath('/lesson/not-an-id')).toBe(false);
    expect(isAllowedNotificationPath('https://example.com')).toBe(false);
    expect(isAllowedNotificationPath('/staff/submission/31?cohort_id=4&student_id=javascript:alert(1)')).toBe(false);
    expect(isAllowedNotificationPath('/staff/submission/31?cohort_id=4&student_id=18&next=https://example.com')).toBe(false);
    expect(isAllowedNotificationPath(null)).toBe(false);
  });

  it('maps backend web destinations onto safe native routes', () => {
    expect(mobileNotificationPath('/messages/12')).toBe('/conversation/channel/12');
    expect(mobileNotificationPath('/messages/dm/31')).toBe('/conversation/dm/31');
    expect(mobileNotificationPath('/messages/dm/31', 42)).toBe('/conversation/dm/31?message_id=42');
    expect(mobileNotificationPath('/conversation/channel/12', '42')).toBe('/conversation/channel/12?message_id=42');
    expect(mobileNotificationPath('/messages/dm/31', '../42')).toBe('/conversation/dm/31');
    expect(mobileNotificationPath('/announcements/8')).toBe('/updates?announcement_id=8');
    expect(mobileNotificationPath('/admin/submissions/31')).toBe('/staff/submission/31');
    expect(mobileNotificationPath('/admin/submissions/31?cohort_id=4&student_id=18')).toBe('/staff/submission/31?cohort_id=4&student_id=18');
    expect(mobileNotificationPath('/admin/submissions/31?cohort_id=4&student_id=bad')).toBe('/staff/submission/31?cohort_id=4');
    expect(mobileNotificationPath('/admin/help-requests/41')).toBe('/staff/support/41');
    expect(mobileNotificationPath('/admin/interventions/61')).toBe('/staff/intervention/61');
    expect(mobileNotificationPath('/lessons/42')).toBe('/lesson/42');
    expect(mobileNotificationPath('/modules/7')).toBe('/module/7');
    expect(mobileNotificationPath('/dashboard')).toBe('/');
    expect(mobileNotificationPath('/admin/grading')).toBe('/staff/grading');
    expect(mobileNotificationPath('/admin/support')).toBe('/staff/support');
    expect(mobileNotificationPath('https://example.com')).toBe('/link-unavailable');
  });
});

it.each([
  ['/lessons/42?cohort_id=2#block-8', '/lesson/42?cohort_id=2&block_id=8'],
  ['/lessons/42', '/lesson/42'],
  ['/cohorts/12', '/cohort/12'],
  ['/recordings?cohort_id=2&recording=9', '/recording/9?cohort_id=2'],
  ['/recordings?cohort_id=2&recording=legacy-2-1', '/recording/legacy-2-1?cohort_id=2'],
  ['/admin/meetings?cohort_id=2&booking_id=3&week=4', '/meetings?cohort_id=2&booking_id=3&week=4'],
  ['/announcements/80', '/updates?announcement_id=80'],
])('maps %s to the exact safe destination', (source, expected) => {
  expect(mobileNotificationPath(source)).toBe(expected);
  expect(isAllowedNotificationPath(expected)).toBe(true);
});
it.each(['/lesson/4?cohort_id=1&cohort_id=2', '/lesson/4?cohort_id=bad', '/lesson/4?block_id=0', '/updates?announcement_id=1&next=https://evil.test', '/cohort/no', '/meetings?booking_id=3#https://evil.test', '/recording/legacy-2-1?cohort_id=javascript:alert(1)'])('rejects malformed context %s', (path) => expect(isAllowedNotificationPath(path)).toBe(false));

it('discards individual unknown or invalid legacy context entries', () => {
  expect(mobileNotificationPath('/lesson/42?cohort_id=2&future=x&block_id=8')).toBe('/lesson/42?cohort_id=2&block_id=8');
  expect(mobileNotificationPath('/admin/submissions/31?cohort_id=4&student_id=bad&future=x')).toBe('/staff/submission/31?cohort_id=4');
});

it.each([
  ['/updates?cohort_id=bad&announcement_id=8', '/updates?announcement_id=8'],
  ['/updates?cohort_id=1&cohort_id=2&announcement_id=8', '/updates?announcement_id=8'],
  ['/recording/uploaded-25?cohort_id=bad', '/recording/uploaded-25'],
  ['/recording/recording-25?cohort_id=1&cohort_id=2', '/recording/recording-25'],
])('drops invalid or duplicate legacy context: %s', (source, expected) => {
  expect(mobileNotificationPath(source)).toBe(expected);
  expect(isAllowedNotificationPath(source)).toBe(false);
  expect(isAllowedNotificationPath(expected)).toBe(true);
});

it.each([
  ['/messages', '/messages'], ['/materials', '/learn'], ['/staff/curriculum', '/learn'],
  ['/thread/12', '/thread/12'], ['/cohort/4/schedule', '/cohort/4/schedule'],
  ['/admin/cohorts/4', '/cohort/4'],
  ['/staff/submission/31?cohort_id=4&student_id=18&extra=1', '/staff/submission/31?cohort_id=4&student_id=18'],
])('recovers backlog route %s', (input, expected) => expect(mobileNotificationPath(input)).toBe(expected));
it('keeps unsupported pages explicit and preserves the web destination', () => {
  expect(mobileNotificationPath('/admin/cohorts/4/bulk')).toBe('/link-unavailable?path=%2Fadmin%2Fcohorts%2F4%2Fbulk');
});

it('hands a worrying-message alert to the web, where the owner opens the conversation at any school', () => {
  expect(mobileNotificationPath('/hint-helper/alerts/12')).toBe('/link-unavailable?path=%2Fhint-helper%2Falerts%2F12');
});

it('opens the native Profile from the learner archive notification', () => {
  expect(mobileNotificationPath(null, undefined, '/profile#download-my-work')).toBe('/profile');
  expect(isAllowedNotificationPath('/profile')).toBe(true);
});

describe('webFallbackPath', () => {
  it.each(['/admin/cohorts/1/settings#handoff=z.CANARY', '/admin/cohorts/1/settings#HANDOFF=z.CANARY', '/hint-handoff?lesson=1&block=2#handoff=z.CANARY'])('never carries a hand-off marker: %s', (path) => {
    expect(webFallbackPath(path)).toBe('/link-unavailable');
    expect(isAllowedNotificationPath(`/link-unavailable?path=${encodeURIComponent(path)}`)).toBe(false);
  });

  it('keeps other web paths for Open on the web', () => {
    expect(webFallbackPath('/admin/cohorts/1/settings')).toBe('/link-unavailable?path=%2Fadmin%2Fcohorts%2F1%2Fsettings');
  });
});
