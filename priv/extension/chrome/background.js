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

// The Google account and channel this browser uses on YouTube, or null when YouTube doesn't say
const fetchAccount = async () => {
  const response = await fetch('https://www.youtube.com/getAccountSwitcherEndpoint', {
    credentials: 'include',
    signal: AbortSignal.timeout(10000)
  })
  // It starts with )]}' so that it can't be run as a script
  const answer = JSON.parse((await response.text()).replace(/^[^{]*/, ''))
  const menu = answer.data.actions[0].getMultiPageMenuAction.menu.multiPageMenuRenderer

  for (const { accountSectionListRenderer: section } of menu.sections) {
    const channel = section?.contents
      .flatMap((list) => list.accountItemSectionRenderer?.contents || [])
      .find(({ accountItem }) => accountItem?.isSelected)?.accountItem

    if (channel) {
      return {
        email: section.header?.googleAccountHeaderRenderer?.email?.simpleText || null,
        channel: (channel.channelHandle || channel.accountName)?.simpleText || null
      }
    }
  }

  return null
}

const digest = async (text) => {
  const bytes = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))
  return Array.from(new Uint8Array(bytes), (byte) => byte.toString(16).padStart(2, '0')).join('')
}

// Asking YouTube can change cookies, and changed cookies are sent again. So then it isn't asked
// again for the same sign-in, or it would never stop.
const accountFor = async (cookies, askAgain) => {
  const signIn = await digest(
    cookies
      .filter(({ name }) => [SIGN_IN_COOKIE, 'SAPISID'].includes(name))
      .map(({ name, value }) => `${name}=${value}`)
      .sort()
      .join(';')
  )
  const { known } = await chrome.storage.local.get('known')
  const same = known?.signIn === signIn
  if (same && !askAgain) return known.account

  const account = (await fetchAccount().catch(() => null)) || (same ? known.account : null)
  await chrome.storage.local.set({ known: { signIn, account } })
  return account
}

const send = async (askAgain) => {
  const { address, key } = await readConfig()
  const cookies = await youtubeCookies()
  const signedIn = cookies.some(({ name }) => name === SIGN_IN_COOKIE)
  const version = chrome.runtime.getManifest().version
  const account = signedIn ? await accountFor(cookies, askAgain) : null

  const response = await fetch(`${address}/api/cookies`, {
    method: 'POST',
    credentials: 'omit',
    signal: AbortSignal.timeout(20000),
    headers: { authorization: `Bearer ${key}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      signed_in: signedIn,
      version,
      account,
      cookies: signedIn ? cookies : []
    })
  })

  if (response.status === 401) return { state: 'unlinked' }
  if (!response.ok) return { state: 'refused' }

  const { version: newest } = await response.json()
  // Signed out: Pinchfork keeps the last cookies, so they're still from the last account
  return {
    state: signedIn ? 'ok' : 'signed_out',
    at: Date.now(),
    newest,
    ...(signedIn && { account })
  }
}

let running = null

const sync = (askAgain = true) => {
  running ||= send(askAgain)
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

// Sends the current cookies first, then has Pinchfork ask YouTube whether they work
const test = async () => {
  const status = await sync()
  if (status.state !== 'ok') return { status }

  try {
    const { address, key } = await readConfig()
    const response = await fetch(`${address}/api/cookies/test`, {
      method: 'POST',
      credentials: 'omit',
      headers: { authorization: `Bearer ${key}` },
      signal: AbortSignal.timeout(30000)
    })
    return { status, result: response.ok ? await response.json() : null }
  } catch {
    return { status, result: null }
  }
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

chrome.alarms.onAlarm.addListener(({ name }) => sync(name !== 'soon'))

chrome.cookies.onChanged.addListener(({ cookie }) => {
  if (/(^|\.)youtube\.com$/.test(cookie.domain)) syncSoon()
})

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  const fromPopup = sender.url?.startsWith(chrome.runtime.getURL(''))

  const handle = async () => {
    // A web page may only ask for it when it's Pinchfork's own
    if (!fromPopup) {
      const { address } = await readConfig()
      if (new URL(sender.url).origin !== new URL(address).origin) return null
    }

    return syncOrSignIn()
  }

  if (message === 'test' && fromPopup) {
    test().then(reply)
    return true
  }

  if (message !== 'sync') return false
  handle().then(reply)
  return true
})
