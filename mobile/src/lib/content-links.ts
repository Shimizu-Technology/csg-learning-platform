import { Linking } from 'react-native';
import { router, type Href } from 'expo-router';
import { brand } from './brand';
import { nativeContentHref } from './native-content-href';
export { nativeContentHref } from './native-content-href';
import { openExternalPage } from './external-links';

export function navigateContentHref(href: string) {
  if (['/', '/learn', '/messages', '/updates', '/profile'].includes(href.split('?')[0])) router.dismissTo(href as Href);
  else router.push(href as Href);
}

/** `keepHelper`: `value` is a starter link Learn flagged (starterTarget); see openExternalPage. */
export async function openContentLink(value: string, options?: { keepHelper?: boolean }) {
  if (/^mailto:[^\s@]+@[^\s@]+$/i.test(value)) { await Linking.openURL(value); return; }
  const href = nativeContentHref(value);
  if (href) { navigateContentHref(href); return; }
  // Relative paths without native destinations still open within the school origin.
  if (value.startsWith('/') && !value.startsWith('//') && !/[\s\\]/.test(value)) {
    await openExternalPage(`${brand.appUrl}${value}`);
    return;
  }
  await openExternalPage(value, options);
}
