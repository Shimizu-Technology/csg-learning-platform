const SCHOOL_SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/
export const SCHOOL_SELECTOR_HEADER = 'X-School-Slug'

export function readSchoolSelection(subject: string): string | null {
  try {
    const slug = localStorage.getItem(`csg-learn:school-selection:${subject}`)
    return slug && slug.length <= 63 && SCHOOL_SLUG.test(slug) ? slug : null
  } catch {
    return null
  }
}

export function rememberSchoolSelection(subject: string, slug: string | null) {
  try {
    const key = `csg-learn:school-selection:${subject}`
    if (slug) localStorage.setItem(key, slug)
    else localStorage.removeItem(key)
  } catch {
    // The current tab can still switch schools when storage is unavailable.
  }
}
