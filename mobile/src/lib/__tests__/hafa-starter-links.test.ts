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
});
