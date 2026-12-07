import { describe, expect, it } from 'vitest'
import { isHafaStarterLink, lessonReturnUrl, withLessonReturn } from './hafaStarterLinks'

const PAYLOAD = 'z.FcxBCsIwEIXhq4S3UhAP0AvozgMYF0ETMpjOhOl0UUrBQ3jCnqTJ8vH9vBVGViIGPJQiWzASdvvv7xLpZE5nxgVf4k9L6mJZ-k5U4oThuaIGy01yLEWudWn2FrZ21HMltpPHvaNLKqO7zWH0OHvG9toO'
const STARTER = `https://code.shimizu-technology.com/?lang=python#project=${PAYLOAD}&starter=csg-python-pilot%3Aorientation`
const LESSON = { url: 'https://learn.codeschoolofguam.com/lessons/419?cohort_id=5#block-901', label: 'Orientation — your first run' }

function hashParams(href: string) {
  return new URLSearchParams(new URL(href).hash.slice(1))
}

describe('isHafaStarterLink', () => {
  it('recognizes Hafa Code project and starter links', () => {
    expect(isHafaStarterLink(STARTER)).toBe(true)
    expect(isHafaStarterLink(`https://code.shimizu-technology.com/#project=${PAYLOAD}`)).toBe(true)
    expect(isHafaStarterLink('https://code.shimizu-technology.com/?lang=python&starter=csg-python-pilot:project')).toBe(true)
  })

  it('ignores other links, look-alike hosts and unsafe schemes', () => {
    for (const href of [
      undefined,
      '',
      'https://code.shimizu-technology.com/',
      'https://code.shimizu-technology.com/?lang=python',
      `http://code.shimizu-technology.com/#project=${PAYLOAD}`,
      `https://code.shimizu-technology.com.evil.example/#project=${PAYLOAD}`,
      `https://code.shimizu-technology.com@evil.example/#project=${PAYLOAD}`,
      `https://user:pass@code.shimizu-technology.com/#project=${PAYLOAD}`,
      `https://code.shimizu-technology.com:8443/#project=${PAYLOAD}`,
      `javascript:alert(1)//https://code.shimizu-technology.com/#project=${PAYLOAD}`,
      `/relative#project=${PAYLOAD}`,
      'https://example.com/#project=abc&starter=x',
    ]) {
      expect(isHafaStarterLink(href), String(href)).toBe(false)
    }
  })
})

describe('withLessonReturn', () => {
  it('appends the lesson URL and title to the hash without changing the starter', () => {
    const href = withLessonReturn(STARTER, LESSON)
    expect(href.startsWith(`${STARTER}&return=`)).toBe(true)
    const params = hashParams(href)
    expect(params.get('project')).toBe(PAYLOAD)
    expect(params.get('starter')).toBe('csg-python-pilot:orientation')
    expect(params.get('return')).toBe(LESSON.url)
    expect(params.get('returnLabel')).toBe('Orientation — your first run')
    expect(new URL(href).search).toBe('?lang=python')
  })

  it('creates a hash when the starter is in the query string', () => {
    const href = withLessonReturn('https://code.shimizu-technology.com/?lang=python&starter=csg-python-pilot:project', LESSON)
    expect(href).toMatch(/^https:\/\/code\.shimizu-technology\.com\/\?lang=python&starter=csg-python-pilot:project#return=/)
    expect(hashParams(href).get('return')).toBe(LESSON.url)
  })

  it('ignores surrounding whitespace in an authored href', () => {
    const href = withLessonReturn(`  ${STARTER}\n`, LESSON)
    expect(href.startsWith(`${STARTER}&return=`)).toBe(true)
    expect(hashParams(href).get('returnLabel')).toBe(LESSON.label)
  })

  it('leaves links that already name a return untouched', () => {
    const inHash = `${STARTER}&return=https%3A%2F%2Flearn.codeschoolofguam.com%2Flessons%2F7`
    const inQuery = `https://code.shimizu-technology.com/?lang=python&return=https%3A%2F%2Flearn.codeschoolofguam.com%2Flessons%2F7#project=${PAYLOAD}`
    expect(withLessonReturn(inHash, LESSON)).toBe(inHash)
    expect(withLessonReturn(inQuery, LESSON)).toBe(inQuery)
  })

  it('leaves non-starter links untouched', () => {
    for (const href of ['https://code.shimizu-technology.com/', 'https://example.com/#project=abc', 'mailto:help@example.com', 'javascript:alert(1)']) {
      expect(withLessonReturn(href, LESSON)).toBe(href)
    }
  })

  it('does not add an unsafe or missing return', () => {
    expect(withLessonReturn(STARTER, null)).toBe(STARTER)
    expect(withLessonReturn(STARTER, { url: 'javascript:alert(1)', label: 'x' })).toBe(STARTER)
    expect(withLessonReturn(STARTER, { url: '/lessons/1', label: 'x' })).toBe(STARTER)
  })

  it('cleans the label and omits an empty one', () => {
    expect(hashParams(withLessonReturn(STARTER, { url: LESSON.url, label: '  Lesson\n2 \u0007 values  ' })).get('returnLabel')).toBe('Lesson 2 values')
    expect(hashParams(withLessonReturn(STARTER, { url: LESSON.url, label: ' ' })).has('returnLabel')).toBe(false)
    expect(hashParams(withLessonReturn(STARTER, { url: LESSON.url, label: 'x'.repeat(200) })).get('returnLabel')).toHaveLength(80)
  })
})

describe('withLessonReturn: the hint helper flag', () => {
  const AVAILABLE = { ...LESSON, hintHelper: true }

  it('adds helper=1 next to the block return only when the helper is available', () => {
    const href = withLessonReturn(STARTER, AVAILABLE)
    expect(href.startsWith(`${STARTER}&return=`)).toBe(true)
    expect(hashParams(href).get('return')).toBe(LESSON.url)
    expect(hashParams(href).get('helper')).toBe('1')
    expect(hashParams(withLessonReturn(STARTER, LESSON)).has('helper')).toBe(false)
    expect(hashParams(withLessonReturn(STARTER, { ...LESSON, hintHelper: false })).has('helper')).toBe(false)
  })

  it('needs a /lessons/<id>#block-<id> return for the flag', () => {
    for (const url of ['https://learn.codeschoolofguam.com/lessons/419?cohort_id=5', 'https://learn.codeschoolofguam.com/admin/lessons/419/edit#block-901']) {
      const href = withLessonReturn(STARTER, { url, hintHelper: true })
      expect(hashParams(href).get('return')).toBe(url)
      expect(hashParams(href).has('helper'), url).toBe(false)
    }
  })

  it('removes a helper flag the author wrote, whether or not the helper is available', () => {
    const authored = `https://code.shimizu-technology.com/?lang=python&helper=1#helper=1&project=${PAYLOAD}&starter=x`
    const off = withLessonReturn(authored, LESSON)
    expect(off).toBe(`https://code.shimizu-technology.com/?lang=python#project=${PAYLOAD}&starter=x&return=${encodeURIComponent(LESSON.url)}&returnLabel=${new URLSearchParams({ l: LESSON.label }).toString().slice(2)}`)
    const on = withLessonReturn(authored, AVAILABLE)
    expect(new URL(on).search).toBe('?lang=python')
    expect(hashParams(on).getAll('helper')).toEqual(['1'])
    expect(hashParams(on).get('project')).toBe(PAYLOAD)
  })
})

describe('withLessonReturn: starter links with their own return', () => {
  const AVAILABLE = { ...LESSON, hintHelper: true }
  const withReturn = (returnUrl: string, where: 'hash' | 'query' = 'hash') => where === 'hash'
    ? `${STARTER}&return=${encodeURIComponent(returnUrl)}&returnLabel=Orientation`
    : `https://code.shimizu-technology.com/?lang=python&return=${encodeURIComponent(returnUrl)}#project=${PAYLOAD}&starter=x`

  it('points a return to this lesson at the block and adds the flag, keeping its label and the starter', () => {
    const href = withLessonReturn(withReturn('https://learn.codeschoolofguam.com/lessons/419'), AVAILABLE)
    expect(href.startsWith(`https://code.shimizu-technology.com/?lang=python#project=${PAYLOAD}&starter=csg-python-pilot%3Aorientation&returnLabel=Orientation&return=`)).toBe(true)
    const params = hashParams(href)
    expect(params.getAll('return')).toEqual(['https://learn.codeschoolofguam.com/lessons/419?cohort_id=5#block-901'])
    expect(params.get('returnLabel')).toBe('Orientation')
    expect(params.get('helper')).toBe('1')
  })

  it('keeps the return\'s own cohort for a learner in two cohorts', () => {
    const href = withLessonReturn(withReturn('https://learn.codeschoolofguam.com/lessons/419?cohort_id=3#intro'), AVAILABLE)
    expect(hashParams(href).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/419?cohort_id=3#block-901')
    expect(hashParams(href).get('helper')).toBe('1')
  })

  it('replaces a malformed cohort with the page\'s, or drops it when the page has none', () => {
    expect(hashParams(withLessonReturn(withReturn('https://learn.codeschoolofguam.com/lessons/419?cohort_id=0'), LESSON)).get('return'))
      .toBe('https://learn.codeschoolofguam.com/lessons/419?cohort_id=5#block-901')
    expect(hashParams(withLessonReturn(withReturn('https://learn.codeschoolofguam.com/lessons/419?cohort_id=x'), { url: 'https://learn.codeschoolofguam.com/lessons/419#block-901' })).get('return'))
      .toBe('https://learn.codeschoolofguam.com/lessons/419#block-901')
  })

  it('adds the block anchor without the flag when the helper is not available', () => {
    const params = hashParams(withLessonReturn(withReturn('https://learn.codeschoolofguam.com/lessons/419'), LESSON))
    expect(params.get('return')).toBe('https://learn.codeschoolofguam.com/lessons/419?cohort_id=5#block-901')
    expect(params.has('helper')).toBe(false)
  })

  it('moves a query-string return into the hash', () => {
    const href = withLessonReturn(withReturn('https://learn.codeschoolofguam.com/lessons/419', 'query'), AVAILABLE)
    expect(new URL(href).search).toBe('?lang=python')
    expect(hashParams(href).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/419?cohort_id=5#block-901')
    expect(hashParams(href).get('helper')).toBe('1')
  })

  it('accepts the page\'s own origin, such as a deploy preview', () => {
    const preview = 'https://deploy-preview-12--csg-learn.netlify.app'
    const href = withLessonReturn(withReturn(`${preview}/lessons/419`), { url: `${preview}/lessons/419?cohort_id=5#block-901`, hintHelper: true })
    expect(hashParams(href).get('return')).toBe(`${preview}/lessons/419?cohort_id=5#block-901`)
    expect(hashParams(href).get('helper')).toBe('1')
  })

  it('leaves other returns as written, with no flag', () => {
    for (const returnUrl of [
      'https://learn.codeschoolofguam.com/lessons/7',
      'https://learn.codeschoolofguam.com/lessons/419/',
      'https://learn.codeschoolofguam.com/lessons/4190',
      'https://learn.codeschoolofguam.com/modules/419',
      'https://learn.codeschoolofguam.com.evil.example/lessons/419',
      'https://user:pass@learn.codeschoolofguam.com/lessons/419',
      'http://learn.codeschoolofguam.com/lessons/419',
      'https://deploy-preview-12--csg-learn.netlify.app/lessons/419',
      'javascript:alert(1)',
      '/lessons/419',
      '',
    ]) {
      const authored = withReturn(returnUrl)
      expect(withLessonReturn(authored, AVAILABLE), returnUrl).toBe(authored)
    }
    const flagged = `${withReturn('https://learn.codeschoolofguam.com/lessons/7')}&helper=1`
    expect(withLessonReturn(flagged, AVAILABLE)).toBe(withReturn('https://learn.codeschoolofguam.com/lessons/7'))
  })
})

describe('withLessonReturn: parameters the browser reads differently from the raw text', () => {
  const AVAILABLE = { ...LESSON, hintHelper: true }
  const SAME = encodeURIComponent('https://learn.codeschoolofguam.com/lessons/419')
  const FOREIGN = encodeURIComponent('https://learn.codeschoolofguam.com/lessons/7#block-999')
  const PREVIEW = encodeURIComponent('https://deploy-preview-99--csg-learn.netlify.app/lessons/419#block-901')
  // What the browser sends Hafa Code: it parses the href the way new URL() does.
  const sent = (href: string) => ({ hash: hashParams(href), query: new URL(href).searchParams })

  it('removes a helper key split by a tab, newline or carriage return, which the browser drops', () => {
    for (const key of ['hel\tper', 'hel\nper', 'hel\rper', 'he\r\nlper', '\thelper', 'helper\n']) {
      for (const authored of [`${STARTER}&${key}=1`, `https://code.shimizu-technology.com/?lang=python&${key}=1#project=${PAYLOAD}&starter=x`]) {
        const off = withLessonReturn(authored, LESSON)
        expect(off, JSON.stringify(authored)).not.toMatch(/[\t\n\r]/)
        expect(sent(off).hash.has('helper'), JSON.stringify(authored)).toBe(false)
        expect(sent(off).query.has('helper'), JSON.stringify(authored)).toBe(false)
        expect(sent(off).hash.get('return')).toBe(LESSON.url)
        expect(sent(withLessonReturn(authored, AVAILABLE)).hash.getAll('helper'), JSON.stringify(authored)).toEqual(['1'])
      }
    }
    expect(withLessonReturn(`${STARTER}&hel\tper=1`, LESSON)).toBe(withLessonReturn(STARTER, LESSON))
  })

  it('drops the leading and trailing control characters and spaces the browser drops', () => {
    const off = withLessonReturn(`\u0000 ${STARTER}&helper\u0001 `, LESSON)
    expect(off).toBe(withLessonReturn(STARTER, LESSON))
  })

  it('treats other control characters and spaces in a key as part of the key, as the browser does', () => {
    for (const key of ['hel\u000bper', 'hel\fper', 'hel per', 'hel\u0000per', 'hel per']) {
      const href = withLessonReturn(`${STARTER}&${key}=1`, LESSON)
      expect(sent(href).hash.has('helper'), JSON.stringify(key)).toBe(false)
      expect(sent(href).hash.get(key), JSON.stringify(key)).toBe('1')
    }
  })

  it('reads percent-encoded helper and return keys the way Hafa Code does', () => {
    const off = withLessonReturn(`https://code.shimizu-technology.com/?lang=python&%68elper=1#project=${PAYLOAD}&hel%70er=1&starter=x`, LESSON)
    expect(sent(off).query.has('helper')).toBe(false)
    expect(sent(off).hash.has('helper')).toBe(false)

    const same = withLessonReturn(`${STARTER}&ret%75rn=${SAME}`, AVAILABLE)
    expect(sent(same).hash.getAll('return')).toEqual([LESSON.url])
    expect(sent(same).hash.get('helper')).toBe('1')

    for (const authored of [`${STARTER}&ret%75rn=${FOREIGN}`, `${STARTER}&return=${SAME}&%72eturn=${FOREIGN}`]) {
      expect(withLessonReturn(authored, AVAILABLE), authored).toBe(authored)
    }
  })

  it('gives no flag when any return, in any order or place, is not this lesson', () => {
    for (const authored of [
      `${STARTER}&return=${SAME}&ret\turn=${FOREIGN}`,
      `${STARTER}&ret\turn=${FOREIGN}&return=${SAME}`,
      `${STARTER}&return=${SAME}&return=${PREVIEW}`,
      `${STARTER}&return=${FOREIGN}&return=${SAME}`,
      `https://code.shimizu-technology.com/?lang=python&return=${FOREIGN}#project=${PAYLOAD}&return=${SAME}`,
      `https://code.shimizu-technology.com/?lang=python&return=${SAME}#project=${PAYLOAD}&return=${FOREIGN}`,
      `${STARTER}&re\nturn=${FOREIGN}`,
    ]) {
      const href = withLessonReturn(authored, AVAILABLE)
      expect(href, JSON.stringify(authored)).toBe(authored)
      expect(sent(href).hash.has('helper'), JSON.stringify(authored)).toBe(false)
      const flagged = withLessonReturn(`${authored}&helper=1`, AVAILABLE)
      expect(sent(flagged).hash.has('helper'), JSON.stringify(authored)).toBe(false)
      expect(sent(flagged).hash.getAll('return')).toEqual(sent(authored).hash.getAll('return'))
    }
  })

  it('folds several returns to this lesson into one, keeping the first one\'s cohort', () => {
    const second = encodeURIComponent('https://learn.codeschoolofguam.com/lessons/419?cohort_id=4')
    const href = withLessonReturn(`https://code.shimizu-technology.com/?lang=python&return=${second}#project=${PAYLOAD}&return=${SAME}&ret\turn=${second}`, AVAILABLE)
    expect(sent(href).query.has('return')).toBe(false)
    expect(sent(href).hash.getAll('return')).toEqual([LESSON.url])
    expect(sent(href).hash.getAll('helper')).toEqual(['1'])
  })
})

describe('lessonReturnUrl', () => {
  it('keeps origin, path, cohort_id and the block anchor only', () => {
    expect(lessonReturnUrl({ origin: 'https://learn.codeschoolofguam.com', pathname: '/lessons/419', search: '?cohort_id=5&token=secret' }, 'block-901'))
      .toBe('https://learn.codeschoolofguam.com/lessons/419?cohort_id=5#block-901')
    expect(lessonReturnUrl({ origin: 'https://learn.codeschoolofguam.com', pathname: '/lessons/419', search: '?token=secret' }))
      .toBe('https://learn.codeschoolofguam.com/lessons/419')
  })

  it('drops a malformed cohort id or anchor', () => {
    expect(lessonReturnUrl({ origin: 'http://localhost:5451', pathname: '/lessons/1', search: '?cohort_id=5%26x%3D1' }, 'block 1"><script>'))
      .toBe('http://localhost:5451/lessons/1')
  })
})
