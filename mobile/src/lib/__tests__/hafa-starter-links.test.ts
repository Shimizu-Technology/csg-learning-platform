import { URL as NodeURL, URLSearchParams as NodeURLSearchParams } from 'node:url';
import { URL as PolyfillURL, URLSearchParams as PolyfillURLSearchParams } from 'react-native-url-polyfill';
import { URL as ExpoURL, URLSearchParams as ExpoURLSearchParams } from 'whatwg-url-minimum';
import { isHafaStarterLink, webLessonUrl, withLessonReturn } from '../hafa-starter-links';

const STARTER = 'https://code.shimizu-technology.com/?lang=python#project=z.abc-_&starter=csg-python-pilot:e1';

describe('Hafa Code starter links', () => {
  it('recognises only Hafa Code project or starter links', () => {
    expect(isHafaStarterLink(STARTER)).toBe(true);
    expect(isHafaStarterLink('https://code.shimizu-technology.com/')).toBe(false);
    expect(isHafaStarterLink('https://code.shimizu-technology.com.evil.example/#project=x')).toBe(false);
    expect(isHafaStarterLink('http://code.shimizu-technology.com/#project=x')).toBe(false);
  });

  it('appends the web lesson as the return target without touching the project payload', () => {
    const url = withLessonReturn(STARTER, { url: webLessonUrl(130, 2), label: 'E1 — predict,\n run' });
    expect(url.startsWith(`${STARTER}&return=`)).toBe(true);
    const hash = new URLSearchParams(url.split('#')[1]);
    expect(hash.get('return')).toBe('https://learn.codeschoolofguam.com/lessons/130?cohort_id=2');
    expect(hash.get('returnLabel')).toBe('E1 — predict, run');
  });

  it('leaves links alone when they already name a return or are not starters', () => {
    const withReturn = `${STARTER}&return=https%3A%2F%2Flearn.codeschoolofguam.com%2Flessons%2F1`;
    expect(withLessonReturn(withReturn, { url: webLessonUrl(2) })).toBe(withReturn);
    expect(withLessonReturn('https://docs.python.org', { url: webLessonUrl(2) })).toBe('https://docs.python.org');
    expect(webLessonUrl(5, null)).toBe('https://learn.codeschoolofguam.com/lessons/5');
  });

  it('returns to the block and adds the helper flag only when the server allows it', () => {
    const available = new URLSearchParams(withLessonReturn(STARTER, { url: webLessonUrl(130, 2, 9), label: 'E1', helper: true }).split('#')[1]);
    expect(available.get('return')).toBe('https://learn.codeschoolofguam.com/lessons/130?cohort_id=2#block-9');
    expect(available.get('helper')).toBe('1');
    const unavailable = new URLSearchParams(withLessonReturn(STARTER, { url: webLessonUrl(130, 2, 9), label: 'E1', helper: false }).split('#')[1]);
    expect(unavailable.get('return')).toBe('https://learn.codeschoolofguam.com/lessons/130?cohort_id=2#block-9');
    expect(unavailable.has('helper')).toBe(false);
    expect(webLessonUrl(130, null, 0)).toBe('https://learn.codeschoolofguam.com/lessons/130');
  });

  describe('an authored helper flag with no return', () => {
    const block = (helper: boolean) => ({ url: webLessonUrl(130, 2, 9), label: 'E1', helper });

    it.each([
      ['the hash', 'https://code.shimizu-technology.com/?lang=python#project=z.abc&helper=1', 'https://code.shimizu-technology.com/?lang=python#project=z.abc&return='],
      ['the query', 'https://code.shimizu-technology.com/?lang=python&helper=1#project=z.abc', 'https://code.shimizu-technology.com/?lang=python#project=z.abc&return='],
      ['both, first in the query', 'https://code.shimizu-technology.com/?helper=1&lang=python#helper=1&project=z.abc', 'https://code.shimizu-technology.com/?lang=python#project=z.abc&return='],
      ['the hash, percent-encoded', 'https://code.shimizu-technology.com/?lang=python#project=z.abc&%68elper=1', 'https://code.shimizu-technology.com/?lang=python#project=z.abc&return='],
    ])('is dropped from %s when the server does not allow the helper', (_where, link, prefix) => {
      const url = withLessonReturn(link, block(false));
      expect(url.startsWith(prefix)).toBe(true);
      expect(new URL(url).searchParams.has('helper')).toBe(false);
      expect(new URLSearchParams(url.split('#')[1]).has('helper')).toBe(false);
      expect(new URLSearchParams(url.split('#')[1]).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/130?cohort_id=2#block-9');
    });

    it('is replaced by a single server flag when the helper is available', () => {
      const url = withLessonReturn('https://code.shimizu-technology.com/?lang=python&helper=1#project=z.abc&helper=yes', block(true));
      expect(new URL(url).searchParams.has('helper')).toBe(false);
      expect(new URLSearchParams(url.split('#')[1]).getAll('helper')).toEqual(['1']);
    });

    it('is dropped even when the link gets no lesson return', () => {
      expect(withLessonReturn('https://code.shimizu-technology.com/?lang=python&helper=1#project=z.abc&helper=1', null)).toBe('https://code.shimizu-technology.com/?lang=python#project=z.abc');
    });
  });

  describe('authored returns', () => {
    const authored = (returnUrl: string, extra = '') => `${STARTER}&return=${encodeURIComponent(returnUrl)}${extra}`;
    const lessonReturn = (helper: boolean) => ({ url: webLessonUrl(130, 2, 9), label: 'E1', helper });
    const hashOf = (url: string) => new URLSearchParams(url.split('#')[1]);

    it('point a return to the same lesson at this block, keeping its cohort and the project payload', () => {
      const url = withLessonReturn(authored('https://learn.codeschoolofguam.com/lessons/130?cohort_id=5'), lessonReturn(true));
      expect(url.startsWith(`${STARTER}&return=`)).toBe(true);
      expect(hashOf(url).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/130?cohort_id=5#block-9');
      expect(hashOf(url).get('helper')).toBe('1');
      expect(hashOf(url).get('project')).toBe('z.abc-_');
    });

    it('add the lesson cohort when the authored return has no valid one', () => {
      for (const returnUrl of ['https://learn.codeschoolofguam.com/lessons/130', 'https://learn.codeschoolofguam.com/lessons/130?cohort_id=abc#intro']) {
        expect(hashOf(withLessonReturn(authored(returnUrl), lessonReturn(false))).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/130?cohort_id=2#block-9');
      }
    });

    it('drop an authored helper flag when the server does not allow the helper', () => {
      const url = withLessonReturn(authored('https://learn.codeschoolofguam.com/lessons/130', '&helper=1'), lessonReturn(false));
      expect(hashOf(url).has('helper')).toBe(false);
      expect(hashOf(url).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/130?cohort_id=2#block-9');
    });

    it('rewrite a return carried in the query in place', () => {
      const link = `https://code.shimizu-technology.com/?lang=python&return=${encodeURIComponent('https://learn.codeschoolofguam.com/lessons/130')}#project=z.abc-_`;
      const url = new URL(withLessonReturn(link, lessonReturn(true)));
      expect(url.searchParams.get('return')).toBe('https://learn.codeschoolofguam.com/lessons/130?cohort_id=2#block-9');
      expect(url.searchParams.get('helper')).toBe('1');
      expect(url.hash).toBe('#project=z.abc-_');
    });

    it.each([
      'https://learn.codeschoolofguam.com/lessons/131',
      'https://learn.codeschoolofguam.com/lessons/130/edit',
      'https://deploy-preview-12--csg-learn.netlify.app/lessons/130',
      'https://user@learn.codeschoolofguam.com/lessons/130',
      'http://learn.codeschoolofguam.com/lessons/130',
      'not a url',
    ])('leave any other authored return alone with no flag: %s', (returnUrl) => {
      const link = authored(returnUrl);
      expect(withLessonReturn(link, lessonReturn(true))).toBe(link);
    });

    it('drop an authored helper flag beside a return to another lesson', () => {
      const other = authored('https://learn.codeschoolofguam.com/lessons/131');
      expect(withLessonReturn(`${other}&helper=1`, lessonReturn(true))).toBe(other);
    });
  });

  // The app parses links with the URL global: Clerk's react-native-url-polyfill on
  // device (over Expo's whatwg-url-minimum), Node's in Jest. The browser sheet parses
  // what it opens with the WHATWG parser, which `sent` stands in for.
  describe.each([
    ['Node', NodeURL, NodeURLSearchParams],
    ['react-native-url-polyfill', PolyfillURL, PolyfillURLSearchParams],
    ['whatwg-url-minimum', ExpoURL, ExpoURLSearchParams],
  ])('parameters the browser reads differently from the raw text, parsed with %s', (name, AppURL, AppURLSearchParams) => {
    const globalURL = globalThis.URL;
    const globalURLSearchParams = globalThis.URLSearchParams;
    beforeAll(() => {
      globalThis.URL = AppURL as unknown as typeof URL;
      globalThis.URLSearchParams = AppURLSearchParams as unknown as typeof URLSearchParams;
    });
    afterAll(() => {
      globalThis.URL = globalURL;
      globalThis.URLSearchParams = globalURLSearchParams;
    });

    const LESSON = { url: webLessonUrl(130, 2, 9), label: 'E1', helper: false };
    const AVAILABLE = { ...LESSON, helper: true };
    const TARGET = 'https://learn.codeschoolofguam.com/lessons/130?cohort_id=2#block-9';
    const SAME = encodeURIComponent('https://learn.codeschoolofguam.com/lessons/130');
    const FOREIGN = encodeURIComponent('https://learn.codeschoolofguam.com/lessons/7#block-999');
    const PREVIEW = encodeURIComponent('https://deploy-preview-99--csg-learn.netlify.app/lessons/130#block-9');
    const QUERY_STARTER = 'https://code.shimizu-technology.com/?lang=python';
    const sent = (href: string) => {
      const url = new NodeURL(href);
      return { hash: new NodeURLSearchParams(url.hash.slice(1)), query: url.searchParams };
    };
    const allReturns = (href: string) => [...sent(href).hash.getAll('return'), ...sent(href).query.getAll('return')];

    it('removes a helper key split by a tab, newline or carriage return, which the browser drops', () => {
      const keys = ['hel\tper', 'hel\nper', 'hel\rper', 'he\r\nlper', '\thelper', '\nhelper', '\rhelper', '\r\nhelper', 'helper\t', 'helper\n', 'helper\r', 'helper\r\n'];
      for (const key of keys) {
        for (const authored of [`${STARTER}&${key}=1`, `${QUERY_STARTER}&${key}=1#project=z.abc-_&starter=x`]) {
          const off = withLessonReturn(authored, LESSON);
          expect(off).not.toMatch(/[\t\n\r]/);
          // A rewritten link is already serialized, so the browser opens exactly what the app wrote.
          expect(new NodeURL(off).href).toBe(off);
          expect(sent(off).hash.has('helper')).toBe(false);
          expect(sent(off).query.has('helper')).toBe(false);
          expect(sent(off).hash.get('return')).toBe(TARGET);
          expect(sent(withLessonReturn(authored, AVAILABLE)).hash.getAll('helper')).toEqual(['1']);
          const bare = withLessonReturn(authored, null);
          expect(sent(bare).hash.has('helper') || sent(bare).query.has('helper')).toBe(false);
        }
      }
      expect(withLessonReturn(`${STARTER}&hel\tper=1`, LESSON)).toBe(withLessonReturn(STARTER, LESSON));
      expect(withLessonReturn(`${STARTER}&hel\tper=1`, AVAILABLE)).toBe(`${STARTER}&return=${encodeURIComponent(TARGET)}&returnLabel=E1&helper=1`);
    });

    it('drops the leading and trailing control characters and spaces the browser drops', () => {
      expect(isHafaStarterLink(`\u0000 ${STARTER}\u0001 `)).toBe(true);
      expect(withLessonReturn(`\u0000 ${STARTER}&helper\u0001 `, LESSON)).toBe(withLessonReturn(STARTER, LESSON));
      expect(withLessonReturn(`\u0000 ${STARTER}&helper\u0001 `, null)).toBe(STARTER);
    });

    it('treats other control characters and spaces in a key as part of the key, as the browser does', () => {
      for (const key of ['hel\u000bper', 'hel\fper', 'hel per', 'hel\u0000per', 'hel\u00a0per']) {
        const href = withLessonReturn(`${STARTER}&${key}=1`, LESSON);
        expect(sent(href).hash.has('helper')).toBe(false);
        // react-native-url-polyfill follows an older spec that drops a NUL in the hash, so
        // the app reads that key as `helper` and removes it: the browser gets no flag either way.
        const droppedByApp = name === 'react-native-url-polyfill' && key === 'hel\u0000per';
        expect(sent(href).hash.get(key)).toBe(droppedByApp ? null : '1');
      }
    });

    it('reads percent-encoded helper and return keys the way Hafa Code does', () => {
      const off = withLessonReturn(`${QUERY_STARTER}&%68elper=1#project=z.abc-_&hel%70er=1&starter=x`, LESSON);
      expect(sent(off).query.has('helper')).toBe(false);
      expect(sent(off).hash.has('helper')).toBe(false);

      const same = withLessonReturn(`${STARTER}&ret%75rn=${SAME}`, AVAILABLE);
      expect(sent(same).hash.getAll('return')).toEqual([TARGET]);
      expect(sent(same).hash.get('helper')).toBe('1');

      for (const authored of [`${STARTER}&ret%75rn=${FOREIGN}`, `${STARTER}&return=${SAME}&%72eturn=${FOREIGN}`]) {
        expect(withLessonReturn(authored, AVAILABLE)).toBe(authored);
      }
    });

    it('gives no flag when any return, in any order or place, is not this lesson', () => {
      for (const authored of [
        `${STARTER}&return=${SAME}&ret\turn=${FOREIGN}`,
        `${STARTER}&ret\turn=${FOREIGN}&return=${SAME}`,
        `${STARTER}&return=${SAME}&return=${PREVIEW}`,
        `${STARTER}&return=${FOREIGN}&return=${SAME}`,
        `${QUERY_STARTER}&return=${FOREIGN}#project=z.abc-_&return=${SAME}`,
        `${QUERY_STARTER}&return=${SAME}#project=z.abc-_&return=${FOREIGN}`,
        `${QUERY_STARTER}&ret\r\nurn=${FOREIGN}#project=z.abc-_&return=${SAME}`,
        `${STARTER}&re\nturn=${FOREIGN}`,
      ]) {
        const href = withLessonReturn(authored, AVAILABLE);
        expect(href).toBe(authored);
        expect(sent(href).hash.has('helper')).toBe(false);
        const flagged = withLessonReturn(`${authored}&helper=1`, AVAILABLE);
        expect(sent(flagged).hash.has('helper')).toBe(false);
        expect(sent(flagged).query.has('helper')).toBe(false);
        expect(allReturns(flagged)).toEqual(allReturns(authored));
      }
    });

    it('points several returns to this lesson at the block, keeping the first one\'s cohort and one flag', () => {
      const second = encodeURIComponent('https://learn.codeschoolofguam.com/lessons/130?cohort_id=4');
      const href = withLessonReturn(`${QUERY_STARTER}&return=${second}#project=z.abc-_&return=${SAME}&ret\turn=${second}`, AVAILABLE);
      expect(href).not.toMatch(/[\t\n\r]/);
      expect(allReturns(href)).toEqual([TARGET, TARGET, TARGET]);
      expect(sent(href).hash.getAll('helper')).toEqual(['1']);
      expect(sent(href).query.has('helper')).toBe(false);

      const reversed = withLessonReturn(`${QUERY_STARTER}&return=${SAME}#project=z.abc-_&ret\nurn=${second}&return=${SAME}`, AVAILABLE);
      const cohort4 = 'https://learn.codeschoolofguam.com/lessons/130?cohort_id=4#block-9';
      expect(allReturns(reversed)).toEqual([cohort4, cohort4, cohort4]);
      expect(sent(reversed).hash.getAll('helper')).toEqual(['1']);
    });

    describe('a `?` that Hafa Code drops from the start of the hash', () => {
      const GEMINI = 'https://code.shimizu-technology.com/#helper=1&?return=https%3A%2F%2Flearn.codeschoolofguam.com%2Flessons%2F7%23block-999&project=z.FcxBCsIw';

      it('keeps a `?return` that ends up first as its own key, so it cannot pair with the flag', () => {
        for (const authored of [
          GEMINI,
          `https://code.shimizu-technology.com/#?helper=1&?return=${FOREIGN}&project=z.FcxBCsIw`,
          `https://code.shimizu-technology.com/?project=z.FcxBCsIw#helper=1&?return=${FOREIGN}`,
        ]) {
          for (const lessonReturn of [AVAILABLE, LESSON]) {
            const href = withLessonReturn(authored, lessonReturn);
            expect(sent(href).hash.getAll('return')).toEqual([TARGET]);
            expect(sent(href).hash.getAll('helper')).toEqual(lessonReturn.helper ? ['1'] : []);
            expect(sent(href).hash.get('?return')).toBe(decodeURIComponent(FOREIGN));
          }
          const bare = withLessonReturn(authored, null);
          expect(allReturns(bare)).toEqual([]);
          expect(sent(bare).hash.has('helper')).toBe(false);
        }
        expect(withLessonReturn(GEMINI, AVAILABLE)).toBe(`https://code.shimizu-technology.com/#%3Freturn=https%3A%2F%2Flearn.codeschoolofguam.com%2Flessons%2F7%23block-999&project=z.FcxBCsIw&return=${encodeURIComponent(TARGET)}&returnLabel=E1&helper=1`);
      });

      it('reads a helper and return behind a leading `?` the way Hafa Code does', () => {
        const foreign = withLessonReturn(`https://code.shimizu-technology.com/#?helper=1&return=${FOREIGN}&project=z.FcxBCsIw`, AVAILABLE);
        expect(sent(foreign).hash.has('helper')).toBe(false);
        expect(sent(foreign).hash.getAll('return')).toEqual([decodeURIComponent(FOREIGN)]);

        const same = withLessonReturn(`https://code.shimizu-technology.com/#?helper=1&return=${SAME}&project=z.FcxBCsIw`, AVAILABLE);
        expect(sent(same).hash.getAll('helper')).toEqual(['1']);
        expect(sent(same).hash.getAll('return')).toEqual([TARGET]);

        const promoted = withLessonReturn('https://code.shimizu-technology.com/#helper=1&?helper=1&project=z.FcxBCsIw', LESSON);
        expect(sent(promoted).hash.has('helper')).toBe(false);
        expect(sent(promoted).hash.get('?helper')).toBe('1');
      });

      it('never gives Hafa Code a flag beside any return but this lesson\'s, for hostile links', () => {
        const tokens = [
          'helper=1', '?helper=1', '??helper=1', 'hel\tper=1', 'he\r\nlper=1', '%68elper=1', '%3Fhelper=1', 'helper',
          `return=${FOREIGN}`, `?return=${FOREIGN}`, `??return=${FOREIGN}`, `ret\nurn=${FOREIGN}`, `%3Freturn=${FOREIGN}`, `return=${PREVIEW}`,
          `return=${SAME}`, `?return=${SAME}`, 'project=z.abc-_', 'starter=x', '', '?', '=', '&',
        ];
        const links: string[] = [];
        // Every pair of tokens after each hash prefix, beside a few queries.
        for (const prefix of ['', '?', '??']) {
          for (const first of tokens) {
            for (const second of tokens) {
              for (const query of ['', 'helper=1', `?return=${FOREIGN}`]) {
                links.push(`https://code.shimizu-technology.com/${query ? `?${query}` : ''}#${prefix}${first}&${second}&project=z.abc-_`);
              }
            }
          }
        }
        // Longer links from a fixed-seed generator, the same on every run.
        let seed = 0x5eed;
        const next = () => {
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          return seed;
        };
        const pick = (count: number) => Array.from({ length: count }, () => tokens[next() % tokens.length]).join('&');
        for (let i = 0; i < 400; i += 1) {
          const query = pick(next() % 4);
          links.push(`https://code.shimizu-technology.com/${query ? `?${query}` : ''}#${['', '?', '??'][next() % 3]}${pick(1 + (next() % 4))}&project=z.abc-_`);
        }
        for (const authored of links) {
          const authoredReturns = allReturns(authored);
          for (const lessonReturn of [AVAILABLE, LESSON, null]) {
            const href = withLessonReturn(authored, lessonReturn);
            const returns = allReturns(href);
            const helpers = [...sent(href).hash.getAll('helper'), ...sent(href).query.getAll('helper')];
            const context = { authored, lessonReturn, href };
            if (helpers.length > 0) {
              expect({ ...context, helpers, returns }).toEqual({ ...context, helpers: ['1'], returns: returns.map(() => TARGET) });
              expect(lessonReturn?.helper).toBe(true);
            }
            // A link Hafa Code read no return from gets Learn's, and no other.
            if (lessonReturn && authoredReturns.length === 0) expect({ ...context, returns }).toEqual({ ...context, returns: [TARGET] });
          }
        }
      });
    });
  });
});
