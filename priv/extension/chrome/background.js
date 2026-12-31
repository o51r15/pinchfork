// Sends the YouTube cookies to the one Pinchfork this copy was downloaded from (config.json).
// Nothing goes anywhere else.

const SIGN_IN_COOKIE = 'LOGIN_INFO'
const SIGN_IN_PAGE =
  'https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F'

const readConfig = async () => (await fetch(chrome.runtime.getURL('config.json'))).json()

// A few cookies change at once, so changes wait for each other a little
const syncSoon = async () => {
  if (!(await chrome.alarms.get('soon'))) chrome.alarms.create('soon', { delayInMinutes: 0.5 })
}

const youtubeCookies = async () => {
  const cookies = await chrome.cookies.getAll({ domain: 'youtube.com' })

  return cookies.map(({ domain, path, secure, httpOnly, expirationDate, name, value }) => ({
    domain,
    path,
    secure,
    httpOnly,
    expires: expirationDate || 0,
    name,
    value
  }))
}

const send = async () => {
  const { address, key } = await readConfig()
  const cookies = await youtubeCookies()
  const signedIn = cookies.some(({ name }) => name === SIGN_IN_COOKIE)
  const version = chrome.runtime.getManifest().version

  const response = await fetch(`${address}/api/cookies`, {
    method: 'POST',
    credentials: 'omit',
    headers: { authorization: `Bearer ${key}`, 'content-type': 'application/json' },
    body: JSON.stringify({ signed_in: signedIn, version, cookies: signedIn ? cookies : [] })
  })

  if (response.status === 401) return { state: 'unlinked' }
  if (!response.ok) return { state: 'refused' }

  const { version: newest } = await response.json()
  return { state: signedIn ? 'ok' : 'signed_out', at: Date.now(), newest }
}

let running = null

const sync = () => {
  running ||= send()
    .catch(() => ({ state: 'unreachable' }))
    .then(async (result) => {
      const { status = {} } = await chrome.storage.local.get('status')
      const next = { ...status, ...result }
      await chrome.storage.local.set({ status: next })
      chrome.action.setBadgeText({ text: result.state === 'ok' ? '' : '!' })
      return next
    })
    .finally(() => (running = null))

  return running
}

const syncOrSignIn = async () => {
  const status = await sync()
  if (status.state === 'signed_out') chrome.tabs.create({ url: SIGN_IN_PAGE })
  return status
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.alarms.create('regular', { periodInMinutes: 30 })
  sync()
})

chrome.runtime.onStartup.addListener(async () => {
  if (!(await chrome.alarms.get('regular')))
    chrome.alarms.create('regular', { periodInMinutes: 30 })
  sync()
})

chrome.alarms.onAlarm.addListener(() => sync())

chrome.cookies.onChanged.addListener(({ cookie }) => {
  if (/(^|\.)youtube\.com$/.test(cookie.domain)) syncSoon()
})

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  const handle = async () => {
    // A page may only ask for it when it's Pinchfork's own; the popup has no tab
    if (sender.tab) {
      const { address } = await readConfig()
      if (new URL(sender.url).origin !== new URL(address).origin) return null
    }

    return syncOrSignIn()
  }

  if (message !== 'sync') return false
  handle().then(reply)
  return true
})
