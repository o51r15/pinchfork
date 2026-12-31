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

// What changes when another account is used
const signInOf = (cookies) =>
  digest(
    cookies
      .filter(({ name }) => [SIGN_IN_COOKIE, 'SAPISID'].includes(name))
      .map(({ name, value }) => `${name}=${value}`)
      .sort()
      .join(';')
  )

const isSignedIn = (cookies) => cookies.some(({ name }) => name === SIGN_IN_COOKIE)

const post = async (path, body) => {
  const { address, key } = await readConfig()

  return fetch(`${address}${path}`, {
    method: 'POST',
    credentials: 'omit',
    signal: AbortSignal.timeout(30000),
    headers: { authorization: `Bearer ${key}`, 'content-type': 'application/json' },
    body: JSON.stringify(body)
  })
}

const ERRORS = ['unknown_account', 'confirm', 'other_account']

// What Pinchfork said, as { state, newest, account }. `account` is the one whose cookies it uses.
const read = async (response) => {
  if (response.status === 401) return { state: 'unlinked' }

  const { version: newest, account, error } = await response.json()
  if (response.ok) return { state: 'ok', newest, account }
  return { state: ERRORS.includes(error) ? error : 'refused', newest, account }
}

// `confirm` is the email of the account someone has just agreed to
const send = async (confirm) => {
  const version = chrome.runtime.getManifest().version
  const before = await youtubeCookies()

  if (!isSignedIn(before)) {
    const answer = await read(await post('/api/cookies', { signed_in: false, version }))
    return answer.state === 'ok'
      ? { ...answer, state: 'signed_out', browser: null }
      : { ...answer, browser: null }
  }

  const account = await fetchAccount().catch(() => null)
  const cookies = await youtubeCookies()

  // Someone switched accounts right now, so these may not be the account's that YouTube named
  if ((await signInOf(cookies)) !== (await signInOf(before))) {
    await chrome.storage.local.remove('seen')
    await syncSoon()
    return { state: 'changing' }
  }

  await chrome.storage.local.set({ seen: await digest(JSON.stringify(cookies)) })
  const about = { signed_in: true, version, account, ...(confirm && { confirm }) }

  // First without the cookies: another account's never leave the browser unasked
  const answer = await read(await post('/api/cookies', about))
  if (answer.state !== 'ok') return { ...answer, browser: account }

  const sent = await read(await post('/api/cookies', { ...about, cookies }))
  return { ...sent, browser: account, ...(sent.state === 'ok' && { at: Date.now() }) }
}

// Being on another account than Pinchfork's is normal, so there's no "!" for that
const QUIET = ['ok', 'other_account', 'changing']

let running = null

const start = (confirm) =>
  send(confirm)
    .catch(() => ({ state: 'unreachable' }))
    .then(async (result) => {
      const { status = {} } = await chrome.storage.local.get('status')
      const next = { ...status, ...result }
      await chrome.storage.local.set({ status: next })
      chrome.action.setBadgeText({ text: QUIET.includes(result.state) ? '' : '!' })
      return next
    })
    .finally(() => (running = null))

const sync = async (confirm) => {
  // An answer to a question can't be left to a run that started without it
  if (confirm && running) await running
  return (running ||= start(confirm))
}

// Asking YouTube for the account changes cookies too. Without this, that would go on forever.
const syncChanges = async () => {
  const { seen } = await chrome.storage.local.get('seen')
  if (seen !== (await digest(JSON.stringify(await youtubeCookies())))) await sync()
}

const syncOrSignIn = async (confirm) => {
  const status = await sync(confirm)
  if (status.state === 'signed_out') chrome.tabs.create({ url: SIGN_IN_PAGE })
  return status
}

// Tests the cookies Pinchfork has. It gets the current ones first, if they're the same account's.
const test = async () => {
  const status = await sync()
  if (!['ok', 'other_account', 'signed_out'].includes(status.state)) return { status }

  try {
    const response = await post('/api/cookies/test', {})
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

chrome.alarms.onAlarm.addListener(({ name }) => (name === 'soon' ? syncChanges() : sync()))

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

    return syncOrSignIn(message.confirm)
  }

  if (message.type === 'test' && fromPopup) {
    test().then(reply)
    return true
  }

  if (message.type !== 'sync') return false
  handle().then(reply)
  return true
})
