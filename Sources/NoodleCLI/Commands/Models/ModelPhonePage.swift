import Foundation

/// The chat page another device opens by scanning the code in Settings. The HTTPS relay answers `GET /chat` with it.
/// The page is public and holds no secret: the key arrives in the link's `#fragment`, which browsers never send, and every
/// request it makes goes to the model server's own key check. Model text is only ever set as `textContent`.
enum ModelPhonePage {
    static let path = "/chat"

    static func wants(_ request: Data) -> Bool {
        ["GET \(path) ", "GET \(path)?"].contains { request.starts(with: Data($0.utf8)) }
    }

    static var response: Data {
        let body = Data(html.utf8)
        let head = [
            "HTTP/1.1 200 OK", "Content-Type: text/html; charset=utf-8", "Content-Length: \(body.count)", "Cache-Control: no-store",
            "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; "
                + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
            "Referrer-Policy: no-referrer", "X-Content-Type-Options: nosniff", "Connection: close"
        ]
        return Data((head.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }

    static let html = #"""
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, interactive-widget=resizes-content">
    <meta name="color-scheme" content="light dark">
    <title>Noodle</title>
    <style>
    :root { --bg: #fbfbfc; --ink: #16151c; --muted: #6b6973; --fill: #efeff2; --line: #e1e1e6; --tone: #814170; --on: #fff }
    @media (prefers-color-scheme: dark) { :root { --bg: #0c0b0d; --ink: #f4f2f5; --muted: #a09da8; --fill: #1f1d22; --line: #2d2a31; --tone: #f5c2e7; --on: #241a21 } }
    * { box-sizing: border-box; margin: 0 }
    body { height: 100dvh; display: flex; flex-direction: column; background: var(--bg); color: var(--ink); font: 17px/1.45 -apple-system, system-ui, sans-serif }
    button, select, textarea { font: inherit; color: inherit; border: 0; background: none }
    :focus-visible { outline: 2px solid var(--tone); outline-offset: 2px }
    header { display: flex; align-items: center; gap: 8px; padding: calc(8px + env(safe-area-inset-top)) 12px 8px; border-bottom: 1px solid var(--line) }
    select { flex: 1; min-width: 0; height: 44px; font-weight: 600; text-overflow: ellipsis }
    header button { height: 44px; padding: 0 8px; color: var(--tone) }
    main { flex: 1; overflow-y: auto; padding: 16px; display: flex; flex-direction: column; gap: 14px; overscroll-behavior: contain }
    .me, .it { white-space: pre-wrap; overflow-wrap: anywhere }
    .me { align-self: flex-end; max-width: 85%; padding: 9px 14px; border-radius: 18px; background: var(--fill) }
    .note { margin: auto; max-width: 30ch; text-align: center; color: var(--muted) }
    .bad { color: var(--muted) }
    form { display: flex; align-items: flex-end; gap: 8px; padding: 8px 12px calc(8px + env(safe-area-inset-bottom)) }
    textarea { flex: 1; min-height: 44px; max-height: 36dvh; padding: 10px 14px; border-radius: 22px; background: var(--fill); resize: none; field-sizing: content }
    form button { height: 44px; min-width: 64px; padding: 0 16px; border-radius: 22px; background: var(--tone); color: var(--on); font-weight: 600; transition: scale .15s }
    form button:active { scale: .95 } button:disabled { opacity: .4 }
    @media (prefers-reduced-motion: reduce) { form button { transition: none } }
    </style>
    </head>
    <body>
    <header><select id="model" aria-label="Model"></select><button id="fresh" type="button">New Chat</button></header>
    <main id="log" aria-live="polite"></main>
    <form id="form"><textarea id="text" rows="1" placeholder="Message" aria-label="Message" enterkeyhint="send"></textarea><button id="send">Send</button></form>
    <script>
    const $ = id => document.getElementById(id), log = $("log")
    if (location.hash.length > 1) {
      localStorage.setItem("key", location.hash.slice(1))
      history.replaceState(null, "", location.pathname)
    }
    let messages = [], running = null
    const rescan = "This link no longer works. Scan the code in Noodle's settings on your Mac again."
    const reach = promise => promise.catch(error => {
      throw error.name === "AbortError" ? error : new Error("Can't reach your Mac. Check that it is awake with a model running, and that this phone is on the same Wi-Fi or connected to Tailscale.")
    })
    const call = async (path, options = {}) => {
      const reply = await reach(fetch(path, { ...options, headers: { "Content-Type": "application/json", Authorization: "Bearer " + localStorage.getItem("key") } }))
      if (reply.status === 401 || reply.status === 403) throw new Error(rescan)
      if (!reply.ok) {
        const body = await reply.json().catch(() => ({}))
        throw new Error(body.error?.message || "Your Mac could not answer (" + reply.status + ").")
      }
      return reply
    }
    const add = (kind, text) => {
      log.querySelector(".note")?.remove()
      const box = document.createElement("div")
      box.className = kind; box.textContent = text
      log.append(box); log.scrollTop = log.scrollHeight
      return box
    }
    const reset = () => { running?.abort(); messages = []; log.replaceChildren(); add("note", "Runs on your Mac. Your messages go nowhere else.") }
    const load = async () => {
      try {
        const data = (await (await call("/v1/models")).json()).data.filter(m => !m.capabilities || m.capabilities.includes("chat"))
        const picked = data.find(m => m.id === localStorage.getItem("model")) || data.find(m => m.loaded) || data[0]
        $("model").replaceChildren(...data.map(m => new Option(m.id, m.id, false, m === picked)))
        if (!data.length) throw new Error("No model on your Mac yet. Download one in Noodle.")
      } catch (error) { log.replaceChildren(); add("note", error.message) }
    }
    const send = async () => {
      const text = $("text").value.trim()
      if (!text || !$("model").value) return
      $("text").value = ""
      const asked = add("me", text)
      messages.push({ role: "user", content: text })
      const box = add("it", "Thinking…"), mine = running = new AbortController(), history = messages
      $("send").textContent = "Stop"
      log.ariaBusy = "true"
      let answer = ""
      try {
        const reply = await call("/v1/chat/completions", { method: "POST", signal: mine.signal,
          body: JSON.stringify({ model: $("model").value, messages: history, stream: true }) })
        const reader = reply.body.pipeThrough(new TextDecoderStream()).getReader()
        for (let rest = "";;) {
          const { value, done } = await reach(reader.read())
          if (done) break
          const lines = (rest + value).split("\n")
          rest = lines.pop()
          for (const line of lines) {
            if (!line.startsWith("data: {")) continue
            const event = JSON.parse(line.slice(6))
            if (event.error) throw new Error(event.error.message || "The model stopped with an error.")
            const piece = event.choices?.[0]?.delta?.content
            if (!piece) continue
            const pinned = log.scrollHeight - log.scrollTop - log.clientHeight < 60
            box.textContent = answer += piece
            if (pinned) log.scrollTop = log.scrollHeight
          }
        }
        if (!answer) throw new Error("The model gave no answer. Try again.")
      } catch (error) {
        mine.abort()
        if (!answer) { box.remove(); asked.remove() }
        if (error.name !== "AbortError") add("bad", error.message)
        if (!answer && messages === history) { history.pop(); if (!$("text").value) $("text").value = text }
      }
      if (answer) history.push({ role: "assistant", content: answer })
      if (running === mine) { running = null; log.ariaBusy = "false"; $("send").textContent = "Send" }
    }
    $("form").onsubmit = event => { event.preventDefault(); running ? running.abort() : send() }
    $("text").onkeydown = event => { if (event.key === "Enter" && !event.shiftKey && !event.isComposing) { event.preventDefault(); if (!running) send() } }
    $("model").onchange = () => localStorage.setItem("model", $("model").value)
    $("fresh").onclick = reset
    reset()
    load()
    </script>
    </body>
    </html>
    """#
}
