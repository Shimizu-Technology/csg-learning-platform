import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { runInNewContext } from 'node:vm'

const worker = await readFile(new URL('../brand-public/sw.js', import.meta.url), 'utf8')
const listeners = new Map()
const context = {
  URL,
  self: { location: { origin: 'https://learn.codeschoolofguam.com' }, addEventListener: (name, listener) => listeners.set(name, listener) },
}
const targetPath = runInNewContext(`${worker}\nnotificationTargetPath`, context)

assert.equal(targetPath({ path: '/messages/12', message_id: 45 }), '/messages/12?message_id=45')
assert.equal(targetPath({ path: '/messages/dm/12', message_id: 45 }), '/messages/dm/12?message_id=45')
assert.equal(targetPath({ path: '/updates', message_id: 45 }), '/updates')
assert.equal(targetPath({ path: '/messages/12', message_id: 'bad' }), '/messages/12')
assert.equal(targetPath({ path: 'https://example.com', message_id: 45 }), '/')

assert.equal(targetPath({ path: '/lessons/42', destination_path: '/lessons/42?cohort_id=2#block-8' }), '/lessons/42?cohort_id=2#block-8')
assert.equal(targetPath({ path: '/recordings', destination_path: '/recordings?cohort_id=2&recording=9' }), '/recordings?cohort_id=2&recording=9')

let shown
context.self.registration = { showNotification: async (_title, options) => { shown = options } }
let pending
listeners.get('push')({
  data: { json: () => ({ title: 'New message', path: '/messages/dm/12', message_id: 45 }) },
  waitUntil: (promise) => { pending = promise },
})
await pending
assert.equal(shown.data.path, '/messages/dm/12?message_id=45')
assert.equal(shown.tag, 'csg-learning-update')

let navigatedTo
let focused = false
let opened = false
context.self.clients = {
  matchAll: async () => [{
    url: 'https://learn.codeschoolofguam.com/messages/dm/12',
    navigate: async (url) => { navigatedTo = url; return { focus: async () => { focused = true } } },
  }],
  openWindow: async () => { opened = true },
}
listeners.get('notificationclick')({
  notification: { data: shown.data, close: () => {} },
  waitUntil: (promise) => { pending = promise },
})
await pending
assert.equal(navigatedTo, 'https://learn.codeschoolofguam.com/messages/dm/12?message_id=45')
assert.equal(focused, true)
assert.equal(opened, false)

context.self.clients.matchAll = async () => [{
  url: 'https://learn.codeschoolofguam.com/messages/dm/12',
  navigate: async () => { throw new Error('Tab closed') },
}]
listeners.get('notificationclick')({
  notification: { data: shown.data, close: () => {} },
  waitUntil: (promise) => { pending = promise },
})
await pending
assert.equal(opened, true)

const rendered = worker.replaceAll('%%neutralHosts%%', 'class.shimizu-technology.com,preview.example.com')
  .replaceAll('%%productName%%', 'CSG Learn')
  .replaceAll('%%platformName%%', 'Hafa Class')
for (const [host, name, icon, offline] of [
  ['learn.codeschoolofguam.com', 'CSG Learn', '/icon-192x192.png', '/offline.html'],
  ['class.shimizu-technology.com', 'Hafa Class', '/hafa-class/icon-192x192.png', '/hafa-class/offline.html'],
  ['preview.example.com', 'Hafa Class', '/hafa-class/icon-192x192.png', '/hafa-class/offline.html'],
]) {
  context.self.location.origin = `https://${host}`
  const shell = runInNewContext(`${rendered}\nAPP_SHELL_ASSETS`, { ...context })
  assert.ok(shell.includes(offline))
  context.self.registration.showNotification = async (title, options) => { shown = { title, icon: options.icon } }
  listeners.get('push')({ waitUntil: (promise) => { pending = promise } })
  await pending
  assert.deepEqual(shown, { title: name, icon })
}

context.self.location.origin = 'https://learn.codeschoolofguam.com'
context.self.registration.showNotification = async (title, options) => { shown = { title, ...options } }
listeners.get('push')({
  data: { json: () => ({ title: '[Actualize] New lesson', destination_path: '/lessons/42?cohort_id=2#block-8', school_slug: 'actualize', icon: '/logos/actualize.svg', tag: 'lesson-42' }) },
  waitUntil: (promise) => { pending = promise },
})
await pending
assert.equal(shown.icon, '/logos/actualize.svg')
assert.equal(shown.tag, 'actualize:lesson-42')
assert.equal(shown.data.school_slug, 'actualize')
context.self.clients.matchAll = async () => []
context.self.clients.openWindow = async (url) => { opened = url }
listeners.get('notificationclick')({
  notification: { data: shown.data, close: () => {} },
  waitUntil: (promise) => { pending = promise },
})
await pending
assert.equal(opened, 'https://learn.codeschoolofguam.com/lessons/42?cohort_id=2&school_slug=actualize#block-8')

// The owner's worrying-message alert carries no school, so its link opens the
// owner's alert route as sent, at any school.
const lessonShown = shown
listeners.get('push')({
  data: { json: () => ({ title: 'CSG Learn', body: 'A hint helper conversation needs your attention.', path: '/hint-helper/alerts/12', destination_path: '/hint-helper/alerts/12', tag: 'study-helper-flag-12' }) },
  waitUntil: (promise) => { pending = promise },
})
await pending
assert.equal(shown.data.school_slug, undefined)
listeners.get('notificationclick')({
  notification: { data: shown.data, close: () => {} },
  waitUntil: (promise) => { pending = promise },
})
await pending
assert.equal(opened, 'https://learn.codeschoolofguam.com/hint-helper/alerts/12')
shown = lessonShown

const click = async () => {
  listeners.get('notificationclick')({
    notification: { data: shown.data, close: () => {} },
    waitUntil: (promise) => { pending = promise },
  })
  await pending
}

const scopedUrl = 'https://learn.codeschoolofguam.com/lessons/42?cohort_id=2&school_slug=actualize#block-8'
opened = false
focused = false
context.self.clients.matchAll = async () => [
  { url: 'https://another.example/lessons/42', navigate: async () => assert.fail('foreign tab') },
  { url: 'https://learn.codeschoolofguam.com/dashboard', navigate: async (url) => {
    navigatedTo = url
    return { focus: async () => { focused = true } }
  } },
]
await click()
assert.equal(navigatedTo, scopedUrl)
assert.equal(focused, true)
assert.equal(opened, false)

focused = false
context.self.clients.matchAll = async () => [
  { url: 'https://learn.codeschoolofguam.com/lessons/42', navigate: async () => assert.fail('exact tab should win') },
  { url: scopedUrl, focus: async () => { focused = true } },
]
await click()
assert.equal(focused, true)
assert.equal(opened, false)

for (const schoolSlug of [undefined, 'csg']) {
  listeners.get('push')({
    data: { json: () => ({ title: 'New lesson', tag: 'lesson-42', school_slug: schoolSlug }) },
    waitUntil: (promise) => { pending = promise },
  })
  await pending
  assert.equal(shown.tag, 'lesson-42')
}

console.log('Service worker notification and host branding checks passed.')

// A Get a hint hand-off page names a lesson and block: its navigation is never cached.
{
  const cached = []
  const fetchContext = {
    URL,
    self: { location: { origin: 'https://learn.codeschoolofguam.com' }, addEventListener: (name, listener) => fetchListeners.set(name, listener) },
    caches: { open: async () => ({ put: async (request) => { cached.push(request.url) } }) },
    fetch: async () => ({ ok: true, clone() { return this } }),
    console,
  }
  const fetchListeners = new Map()
  runInNewContext(worker, fetchContext)
  const navigate = async (url) => {
    const waits = []
    let responded
    fetchListeners.get('fetch')({
      request: { method: 'GET', mode: 'navigate', url },
      respondWith: (promise) => { responded = promise },
      waitUntil: (promise) => { waits.push(promise) },
    })
    await responded
    await Promise.all(waits)
  }
  for (const path of ['/hint-handoff?lesson=42&block=8', '/HINT-HANDOFF/?lesson=42&block=8']) await navigate(`https://learn.codeschoolofguam.com${path}`)
  assert.deepEqual(cached, [])
  await navigate('https://learn.codeschoolofguam.com/lessons/42?cohort_id=2')
  assert.deepEqual(cached, ['https://learn.codeschoolofguam.com/lessons/42?cohort_id=2'])
}
