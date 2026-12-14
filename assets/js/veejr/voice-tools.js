import { mountVoicemail, isVoicemail } from "./voicemail.js"

const path = "/me/answering-machine/greetings"
const purpose = "answering_machine_greeting"
const limit = 262144 - 16
const validAudio = (type, size, duration) => /^audio\/(webm|mp4|ogg|wav)$/.test(type) &&
  Number.isInteger(size) && size > 0 && size <= limit &&
  Number.isInteger(duration) && duration > 0 && duration <= 20000

export function openGreeting(box, packet, owner, recipient, key, secret) {
  try {
    const { version, audio_b64, grant } = packet
    if (!secret || !/^[\w-]{22}$/.test(version) || audio_b64.length > 349528 || grant.ciphertext.length > 5464) return null
    const d = box.openFrom(grant.ciphertext, grant.nonce, key, secret)
    if (d?.v !== 1 || d.purpose !== purpose || d.version !== version || d.owner !== owner ||
        d.recipient !== recipient || !validAudio(d.mime, d.size, d.duration_ms)) return null
    const bytes = box.decryptBlob(box.fromB64(audio_b64), d.key, d.nonce)
    if (bytes?.length === d.size) return { file: new Blob([bytes], { type: d.mime }), durationMs: d.duration_ms }
  } catch { /* Treat any malformed grant as unavailable. */ }
  return null
}

export async function fetchGreeting(opts, id, friend, signal) {
  const packet = await opts.request("GET", "/calls/" + encodeURIComponent(id) + "/answering-machine/greeting", undefined, signal)
  const owner = friend.handle.includes("@", 1) ? friend.handle : friend.handle + "@" + opts.host
  return openGreeting(opts.box, packet, owner, opts.me, friend.public_key, opts.secret())?.file ?? null
}

export async function publish(opts, info, { file, durationMs }) {
  if (!validAudio(file.type, file.size, durationMs)) throw new Error("Try a shorter greeting.")
  const { box, request } = opts
  const { owner, revision, owner_key, friends } = info
  const version = box.toB64(crypto.getRandomValues(new Uint8Array(16))).replaceAll("+", "-").replaceAll("/", "_").slice(0, 22)
  const { data, key, nonce } = box.encryptBlob(new Uint8Array(await file.arrayBuffer()))
  const grantFor = (recipient, pk) => box.sealFor(pk, {
    v: 1, purpose, version, owner, recipient, mime: file.type, size: file.size, duration_ms: durationMs, key, nonce,
  }, opts.secret())
  const stage = { version, revision, owner_key, audio_b64: box.toB64(data), grant: grantFor(owner, owner_key) }
  if (owner !== opts.me || !openGreeting(box, stage, owner, owner, owner_key, opts.secret())) throw new Error("Unlock your current keys and try again.")
  await request("POST", path, stage)
  for (let i = 0; i < friends.length; i += 25) {
    const grants = friends.slice(i, i + 25).map(({ id, public_key, handle }) =>
      ({ id, public_key, ...grantFor(handle, public_key) }))
    await request("PUT", path + "/" + version + "/grants", { grants })
  }
  if (!opts.secret()) throw new Error("Unlock your keys first.")
  await request("POST", path + "/" + version + "/activate", { revision })
}

function node(tag, label, cls) {
  const el = document.createElement(tag)
  el.textContent = label
  if (cls) el.className = cls
  return el
}

function action(label, run, status) {
  const b = node("button", label)
  b.type = "button"
  b.addEventListener("click", async () => {
    b.disabled = true
    try { await run() }
    catch (e) { status.textContent = e.message || "Try again." }
    finally { b.disabled = false }
  })
  return b
}

export function mountGreetings(root, opts) {
  let disposed = false, editor, url
  const status = node("p", "", "vm-status")
  status.setAttribute("role", "status")
  const stop = () => {
    editor?.()
    editor = null
    root.querySelector("audio")?.pause()
    if (url) URL.revokeObjectURL(url)
    url = null
    root.replaceChildren()
  }
  async function load() {
    if (disposed) return
    stop()
    const actions = node("div", "", "vm-actions")
    root.append(node("h3", "Your greeting"), status, actions)
    status.textContent = "Checking your greeting…"
    try {
      const info = await opts.request("GET", path + "/current")
      if (disposed || !opts.secret()) return
      const { owner, owner_key, current, changed_key, revision } = info
      const take = current && openGreeting(opts.box, current, opts.me, owner, owner_key, opts.secret())
      if (take && info.refresh) {
        status.textContent = "Updating access for your friends…"
        await publish(opts, info, take)
        return load()
      }
      const audio = node("audio", "")
      audio.controls = true
      audio.setAttribute("aria-label", "Preview greeting")
      if (take) url = URL.createObjectURL(take.file)
      audio.src = url || opts.greeting
      root.insertBefore(audio, actions)
      status.textContent = take ? "Personal greeting · Shared with " + info.friends.length + " friends" :
        current || changed_key ? "Personal greeting unavailable. Record a replacement or reset it." : "Standard greeting"
      actions.append(action("Personalize greeting", () => {
        stop()
        editor = mountVoicemail(root, { greeting: opts.greeting, limit, editor: {
          close: load, save: async recording => {
            await publish(opts, info, recording)
            await load()
          },
        } })
      }, status))
      if (current || changed_key) actions.append(action("Use standard greeting", async () => {
        if (!confirm("Remove your personal greeting? Friends may have kept a copy.")) return
        await opts.request("DELETE", path + "/current", { revision })
        await load()
      }, status))
    } catch {
      status.textContent = "Couldn’t update your greeting. Friends without access hear the standard greeting."
      actions.append(action("Retry", load, status))
    }
  }
  void load()
  return () => { disposed = true; stop() }
}

// Scan a page at a time after unlock. Keep the decrypted index in this view only.
// The played marker is an opaque account-specific digest and never leaves the device.
export function mountMailbox(root, opts) {
  let sent = false, disposed = false, cursor, busy, generation = 0, player, url, expiry
  let rows = new Map(), depth = 1, calling = false, pendingRefresh = false
  const playedHere = new Set()
  const counter = node("p", "", "vm-unheard")
  counter.setAttribute("role", "status")
  const search = node("input", "")
  search.type = "search"
  search.placeholder = "Find a contact"
  search.setAttribute("aria-label", "Find a contact")
  const date = node("input", "")
  date.type = "date"
  date.setAttribute("aria-label", "Filter by date")
  search.addEventListener("input", render)
  date.addEventListener("input", render)
  const status = node("p", "", "vm-status")
  status.setAttribute("role", "status")
  const list = node("div", "")
  const tabs = node("div", "", "vm-actions")
  const incoming = action("Incoming", () => select(false), status)
  const outgoing = action("Sent", () => select(true), status)
  const more = action("Load older messages", () => scan(false), status)
  tabs.append(incoming, outgoing, action("Refresh", () => scan(true), status))
  const filters = node("div", "", "vm-actions")
  filters.append(search, date)
  root.replaceChildren(node("h3", "Voicemail"), counter, tabs, filters, status, list, more)
  function played(r) {
    if (playedHere.has(r.id)) return true
    try { return localStorage.getItem(r.marker) === "1" } catch { return false }
  }
  function updateCount() {
    let count = 0
    for (const r of rows.values()) {
      if (r.mine) continue
      const heard = played(r)
      if (!heard) count++
      if (r.label) r.label.textContent = heard ? "Played" : "Unheard on this device"
    }
    const partial = cursor ? (count ? count + "+ · More history available" : "None found so far · More history available") : count
    counter.textContent = "Unheard on this device · " + partial
  }
  async function callback(friend) {
    if (calling || disposed || !opts.secret()) return
    calling = true
    stop()
    try { await opts.call(friend) }
    finally { calling = false }
  }
  function stop() {
    generation++
    player?.pause()
    player?.remove()
    if (url) URL.revokeObjectURL(url)
    player = url = null
  }
  function select(mine) {
    sent = mine
    render()
  }
  async function marker(id) {
    const key = await crypto.subtle.importKey("raw", opts.secret(), { name: "HMAC", hash: "SHA-256" }, false, ["sign"])
    const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode("vm-played:" + opts.me + ":" + id))
    return "vm:" + opts.box.toB64(new Uint8Array(mac))
  }
  function parse(e) {
    if (e.kind !== "message" || e.max_displays != null || (e.expires_at && !(Date.parse(e.expires_at) > Date.now()))) return
    const p = opts.box.openFrom(e.ciphertext, e.nonce, e.peer_key, opts.secret())
    if (!isVoicemail(p)) return
    if (!e.sent_by_me && ![opts.me, opts.me.split("@").slice(0, 2).join("@")].includes(p.to[0])) return
    const handle = e.sent_by_me ? p.to[0] : e.sender.handle
    if (typeof handle !== "string" || opts.archived?.(handle, e.created_at)) return
    return { handle, id: e.public_id, at: e.created_at, mine: e.sent_by_me, expires: Date.parse(e.expires_at), att: p.attachments[0] }
  }
  function render() {
    stop()
    clearTimeout(expiry)
    list.replaceChildren()
    incoming.setAttribute("aria-pressed", String(!sent))
    outgoing.setAttribute("aria-pressed", String(sent))
    more.hidden = !cursor
    if (!opts.secret()) {
      rows.clear()
      counter.textContent = ""
      more.hidden = true
      status.textContent = "Unlock your keys to listen."
      return
    }
    const query = search.value.trim().toLowerCase()
    let count = 0, next = Infinity
    for (const r of rows.values()) {
      if (r.expires <= Date.now()) { rows.delete(r.id); continue }
      if (r.expires) next = Math.min(next, r.expires)
      r.label = null
      if (r.mine !== sent) continue
      const friend = opts.contacts.find(c => c.handle === r.handle)
      if (query && !(r.handle + " " + (friend?.display_name || "")).toLowerCase().includes(query)) continue
      if (date.value) {
        const d = new Date(r.at)
        const localDay = new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
        if (date.value !== localDay) continue
      }
      count++
      const card = node("article", "", "vm-entry")
      const secs = Math.ceil(r.att.duration_ms / 1000)
      const time = Math.floor(secs / 60) + ":" + String(secs % 60).padStart(2, "0")
      const heard = node("small", "")
      if (!r.mine) r.label = heard
      const buttons = node("div", "", "vm-actions")
      buttons.append(action("Play", async () => {
        stop()
        const token = generation
        // A message may have expired, been removed or archived since indexing.
        // Recheck the authorized page before retrieving its encrypted audio.
        const page = await opts.request("GET", r.path)
        const envelope = page.envelopes.find(e => e.public_id === r.id)
        const current = envelope && parse(envelope)
        if (token !== generation || disposed || !opts.secret()) return
        if (!current || current.att.id !== r.att.id || current.handle !== r.handle) {
          rows.delete(r.id)
          render()
          status.textContent = "This message is no longer available here. Refresh to check your history."
          return
        }
        const blob = await opts.openBlob(current.att)
        if (token !== generation || disposed || !opts.secret() || r.expires <= Date.now()) return
        const audio = node("audio", "")
        audio.controls = true
        audio.setAttribute("aria-label", "Voicemail " + r.handle)
        audio.dataset.message = r.id
        player = audio
        url = URL.createObjectURL(blob)
        audio.src = url
        card.append(audio)
        audio.addEventListener("timeupdate", () => {
          if (r.mine || !audio.currentTime || audio.paused || audio.seeking || token !== generation || heard.textContent === "Played") return
          if (disposed || !opts.secret() || r.expires <= Date.now()) return
          playedHere.add(r.id)
          try { localStorage.setItem(r.marker, "1") } catch { /* Session-only playback. */ }
          updateCount()
        })
        try { await audio.play() }
        catch { if (token === generation) status.textContent = "Playback unavailable here. Try another browser." }
      }, status))
      if (friend) buttons.append(action("Reply", () => opts.chat(friend, true), status),
        action("Call back", () => callback(friend), status), action("Open conversation", () => opts.chat(friend, false), status))
      card.append(node("strong", friend?.display_name || r.handle),
        node("p", new Date(r.at).toLocaleString() + " · " + time), heard, buttons)
      list.append(card)
    }
    if (Number.isFinite(next)) expiry = setTimeout(render, Math.min(2147483647, next - Date.now() + 1))
    if (!busy) updateCount()
    status.textContent = busy ? "Checking encrypted messages…" : cursor ? count + " found so far · More history available" :
      count ? count + (count === 1 ? " voice message" : " voice messages") : query || date.value ? "No matching voicemail." : "No voicemail here yet."
  }
  async function scan(reset, background = false) {
    if (disposed) return
    if (busy) { pendingRefresh ||= reset; return }
    busy = true
    if (!background) status.textContent = "Checking encrypted messages…"
    try {
      // Replace the visible window atomically. A cursor can move after a new
      // arrival, so refresh all pages the user has already opened.
      const fresh = reset ? new Map() : new Map(rows)
      let after = reset ? null : cursor
      let pages = reset ? 0 : depth
      const target = reset ? depth : depth + 1
      await opts.sync?.()
      do {
        if (disposed || !opts.secret()) return
        const path = "/envelopes?kind=message" + (after ? "&cursor=" + encodeURIComponent(after) : "")
        const page = await opts.request("GET", path)
        if (disposed || !opts.secret()) return
        const batch = await Promise.all(page.envelopes.map(async e => {
          let row
          try { row = parse(e) } catch { return }
          if (!row) return
          if (!row.mine) row.marker = rows.get(row.id)?.marker || await marker(row.id)
          return { ...row, path }
        }))
        for (const row of batch) if (row) fresh.set(row.id, row)
        after = page.next_cursor
        pages++
      } while (after && pages < target)
      if (disposed || !opts.secret()) return
      if (background && player && !player.paused && fresh.has(player.dataset.message)) return
      rows = fresh
      cursor = after
      depth = pages
      busy = false
      render()
    } catch {
      if (!disposed) {
        counter.textContent = ""
        status.textContent = "History unavailable. Refresh to try again."
      }
    } finally {
      busy = false
      if (!disposed && !opts.secret()) render()
      if (pendingRefresh) { pendingRefresh = false; refresh() }
    }
  }
  const refresh = () => {
    if (!document.hidden && !disposed) void scan(true, true)
  }
  const storage = event => {
    if (!opts.secret()) render()
    else if (event.key?.startsWith("vm:")) updateCount()
  }
  const timer = setInterval(refresh, 45000)
  window.addEventListener("focus", refresh)
  window.addEventListener("online", refresh)
  window.addEventListener("storage", storage)
  document.addEventListener("visibilitychange", refresh)
  void scan(true)
  return () => {
    disposed = true
    window.removeEventListener("focus", refresh)
    window.removeEventListener("online", refresh)
    window.removeEventListener("storage", storage)
    document.removeEventListener("visibilitychange", refresh)
    clearInterval(timer)
    clearTimeout(expiry)
    stop()
    rows.clear()
    playedHere.clear()
    root.replaceChildren()
  }
}
