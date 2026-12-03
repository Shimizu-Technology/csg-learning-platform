import { readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { scanUiSource, uiSources } from '../../test-utils/ui-text-scan';

/*
 * No vendor names in the app's copy (the web check is
 * web/src/styles/vendorNames.test.ts). The scanner collects JSX text, copy
 * props, Alert and toast arguments and every prose-like string literal.
 * "Resend" is only flagged as the provider ("RESEND_", "via Resend"); in copy
 * it is the verb ("Resend invite"). Developer-only text (console, thrown
 * errors) is skipped.
 */
const VENDOR = /\b(?:Clerk|Netlify|Render|Neon|PostHog)\b|RESEND_\w*|\b(?:via|with|in|on|from|through) Resend\b/;

function vendorCopy(source: string, file: string) {
  const lines = source.split('\n');
  return scanUiSource(source, file)
    .filter((item) => VENDOR.test(item.text) && !/\bconsole\.\w+\(|\bthrow new \w*Error\(/.test(lines[item.line - 1] ?? ''))
    .map((item) => `${file}:${item.line}: ${item.text}`);
}

const mobile = resolve(__dirname, '../../..');
const sources = uiSources(mobile, 'src');

describe('vendor names in app copy', () => {
  it('finds vendor names in copy but not in code', () => {
    expect(vendorCopy("export const S = () => <Text>\n  Sign in via Clerk to continue.\n</Text>;", 'a.tsx')).toHaveLength(1);
    expect(vendorCopy("Alert.alert('Netlify is down');", 'b.ts')).toHaveLength(1);
    expect(vendorCopy("import { useAuth } from '@clerk/clerk-expo';\nexport const T = () => <Button label=\"Resend invite\" />;", 'c.tsx')).toEqual([]);
  });

  it('no screen names a vendor', () => {
    expect(sources.length).toBeGreaterThan(50);
    expect(sources.flatMap((file) => vendorCopy(readFileSync(join(mobile, file), 'utf8'), file))).toEqual([]);
  });
});
