// Identical browser-only recorder on the two homes. Call media is never an input.
// The host supplies the fixed recipient, authorization, encrypted queue and navigation.
export function mountVoicemail(root, options) {
  const greeting = new Audio(options.greeting)
  const editor = options.editor
  const maxMs = editor ? 20000 : 120000
  let personalUrl
  function resetGreeting() {
    greeting.pause()
    if (personalUrl) {
      URL.revokeObjectURL(personalUrl)
      personalUrl = null
      greeting.src = options.greeting
    }
  }
  let recorder, stream, file, preview, timer, context, queuedId
  let disposed = false, inFlight = false, generation = 0
  const node = (tag, text, cls) => {
    const n = document.createElement(tag)
    n.textContent = text
    if (cls) n.className = cls
    return n
  }
  const status = node("p", "", "vm-status")
  status.setAttribute("role", "status")
  const controls = node("div", "", "vm-actions")
  const content = node("div", "", "vm-content")
  root.replaceChildren(content, status, controls)

  function view(text, ...actions) {
    content.replaceChildren(node("p", text))
    status.textContent = ""
    controls.replaceChildren(...actions)
    controls.querySelector("button")?.focus({ preventScroll: true })
  }
  function button(label, fn, primary = false) {
    const b = node("button", label, primary ? "vm-main" : "")
    b.type = "button"
    b.addEventListener("click", async () => {
      if (inFlight || disposed) return
      inFlight = b
      b.disabled = true
      try { await fn() }
      catch (err) { if (!disposed) status.textContent = err.message || "Try again." }
      finally {
        if (inFlight === b) inFlight = false
        b.disabled = false
      }
    })
    return b
  }
  function release() {
    clearInterval(timer)
    stream?.getTracks().forEach(t => t.stop())
    stream = null
    greeting.pause()
    if (context) context.close().catch(() => { })
    context = null
  }
  function forget() {
    content.querySelector("audio")?.pause()
    if (preview) URL.revokeObjectURL(preview)
    preview = file = null
  }
  function stop() {
    if (recorder?.state === "recording") recorder.stop()
    release()
  }
  function discard() {
    generation++
    stop()
    forget()
    offer()
  }
  function offer() {
    resetGreeting()
    if (editor) {
      view("Up to 20 seconds. Accepted friends can hear and keep your greeting.",
        button("Record greeting", start, true), button("Cancel", editor.close))
      return
    }
    view("Leave a private voice message? Only you and your contact can listen.",
      button("Leave a voice message", async () => {
        status.textContent = "Checking availability…"
        await options.authorize()
        if (disposed) return
        if (options.personal) {
          const abort = new AbortController()
          const timeout = setTimeout(() => abort.abort(), 2000)
          const fallback = new Promise(resolve => abort.signal.addEventListener("abort", () => resolve(null)))
          try {
            const clip = await Promise.race([options.personal(abort.signal), fallback])
            if (disposed) return
            if (clip && !abort.signal.aborted) {
              personalUrl = URL.createObjectURL(clip)
              greeting.src = personalUrl
            }
          } catch { /* Standard greeting stays available. */ }
          finally { clearTimeout(timeout) }
        }
        if (!disposed) welcome()
      }, true), button("Write a message", options.write), button("Close", options.close))
  }
  async function play() {
    greeting.currentTime = 0
    try { await greeting.play() }
    catch {
      if (disposed || recorder || stream) return
      if (personalUrl) { resetGreeting(); return play() }
      status.textContent = "Audio greeting unavailable. You can still record."
    }
  }
  function welcome() {
    view("Please leave a message after the tone. You can listen before sending.",
      button("Start recording", start, true), button("Replay greeting", () => { void play() }), button("Back", discard))
    void play()
  }
  const clock = s => Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0")
  async function start() {
    if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) throw new Error("Recording isn’t supported here. Go back to write instead.")
    const current = ++generation
    greeting.pause()
    content.querySelector("audio")?.pause()
    const cancel = node("button", "Cancel")
    cancel.type = "button"
    cancel.addEventListener("click", () => {
      if (current !== generation || disposed || recorder?.state === "recording") return
      generation++
      inFlight = false
      release()
      if (file) review()
      else if (editor) offer()
      else welcome()
    })
    view("Waiting for microphone…", cancel)
    try {
      if (window.AudioContext) {
        context = new AudioContext()
        void context.resume().catch(() => { })
      }
      const input = await navigator.mediaDevices.getUserMedia({ audio: true, video: false })
      if (disposed || current !== generation || document.hidden) {
        input.getTracks().forEach(t => t.stop())
        throw new Error("Recording cancelled.")
      }
      stream = input
      const type = ["audio/ogg;codecs=opus", "audio/webm;codecs=opus", "audio/mp4", "audio/webm"].find(t => MediaRecorder.isTypeSupported(t))
      const r = new MediaRecorder(input, { ...(type ? { mimeType: type } : {}), audioBitsPerSecond: 64000 })
      const parts = []
      let size = 0, duration = 0, failed = false
      if (context?.state === "running") {
        const osc = context.createOscillator(), gain = context.createGain()
        osc.frequency.value = 830
        gain.gain.value = 0.1
        osc.connect(gain).connect(context.destination)
        osc.start()
        osc.stop(context.currentTime + 0.22)
        await new Promise(resolve => setTimeout(resolve, 350))
      }
      if (disposed || current !== generation || document.hidden) throw new Error("Recording cancelled.")
      recorder = r
      const started = performance.now()
      const elapsed = () => Math.min(maxMs, Math.round(performance.now() - started))
      const finish = () => {
        if (r.state !== "recording") return
        duration = elapsed()
        stop()
      }
      const track = input.getAudioTracks()[0]
      track.onended = finish
      r.ondataavailable = ({ data }) => {
        size += data.size
        parts.push(data)
        if (size >= options.limit) finish()
      }
      r.onerror = () => { failed = true; finish() }
      r.onstop = () => {
        if (disposed || current !== generation) return
        release()
        recorder = null
        if (!size || !duration || failed || size > options.limit) {
          if (file) review()
          else offer()
          status.textContent = size > options.limit ? "Recording is too large. Try a shorter message." : "No usable audio captured. Please try again."
          return
        }
        forget()
        const mime = (r.mimeType || type || "audio/webm").split(";")[0]
        const ext = mime === "audio/mp4" ? "m4a" : mime.split("/")[1]
        file = { file: new File(parts, "voice-message." + ext, { type: mime }), durationMs: duration }
        preview = URL.createObjectURL(file.file)
        review()
      }
      r.start(500)
      view("Recording · " + (track.label || "Microphone"), button("Stop", finish, true), button("Discard", discard))
      status.textContent = "Recording started"
      const counter = node("strong", "0:00 / " + clock(maxMs / 1000), "vm-time")
      content.append(counter)
      timer = setInterval(() => {
        const count = elapsed()
        counter.textContent = clock(Math.floor(count / 1000)) + " / " + clock(maxMs / 1000)
        if (count >= maxMs - 10000 && count < maxMs - 9700) status.textContent = "Ten seconds remaining"
        if (count >= maxMs) finish()
      }, 250)
      recorder.finish = finish
    } catch (e) {
      if (disposed || current !== generation) return
      release()
      if (file) review()
      else if (editor) offer()
      else welcome()
      throw new Error(e.name === "NotAllowedError" ? "Microphone access denied. Go back to write instead." : e.message)
    }
  }
  function review() {
    view("Review your recording · " + clock(Math.ceil(file.durationMs / 1000)),
      button(editor ? "Use greeting" : "Send", async () => {
        status.textContent = "Encrypting…"
        if (editor) {
          await editor.save(file)
          forget()
          return
        }
        queuedId = await options.send(file)
        forget()
        if (!disposed) view("Queued on this device. Keep Veejr open and unlocked to send.",
          button("Open messages", options.write, true), button("Close", options.close))
      }, true),
      button("Record again", () => { if (confirm("Replace this take after a new recording?")) return start() }),
      button("Discard", discard))
    const audio = node("audio", "")
    audio.controls = true
    audio.src = preview
    content.append(audio)
  }
  const hide = () => { if (document.hidden) recorder?.finish?.() }
  const warn = event => {
    if (file || recorder?.state === "recording") { event.preventDefault(); event.returnValue = "" }
  }
  const sent = event => {
    if (!queuedId || event.detail !== queuedId || disposed) return
    queuedId = null
    view("Voice message sent.", button("Open messages", options.write, true), button("Close", options.close))
  }
  window.addEventListener("veejr:outbox-sent", sent)
  window.addEventListener("beforeunload", warn)
  document.addEventListener("visibilitychange", hide)
  offer()
  return () => {
    disposed = true
    generation++
    stop()
    forget()
    resetGreeting()
    document.removeEventListener("visibilitychange", hide)
    window.removeEventListener("veejr:outbox-sent", sent)
    window.removeEventListener("beforeunload", warn)
  }
}

export function isVoicemail(payload) {
  const a = payload?.attachments?.[0]
  return payload?.v === 1 && payload.kind === "message" && payload.voicemail?.v === 1 &&
    typeof payload.voicemail.call_id === "string" && /^[A-Za-z0-9_-]{22}$/.test(payload.voicemail.call_id) &&
    Array.isArray(payload.to) && payload.to.length === 1 && Array.isArray(payload.attachments) &&
    payload.attachments.length === 1 && /^audio\/(webm|mp4|ogg|wav)(;|$)/i.test(a?.mime) &&
    typeof a?.key === "string" && typeof a.nonce === "string" &&
    typeof a.id === "string" && /^[A-Za-z0-9_-]{16,100}$/.test(a.id) &&
    typeof a.origin === "string" && /^https?:\/\/[^/]+\/?$/.test(a.origin) &&
    Number.isSafeInteger(a.size) && a.size > 0 && a.size <= 5 * 1024 * 1024 &&
    Number.isInteger(a.duration_ms) && a.duration_ms > 0 && a.duration_ms <= 120000
}
