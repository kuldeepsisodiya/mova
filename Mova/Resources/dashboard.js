// Mova dashboard client.
// Privacy rules: no localStorage, sessionStorage, IndexedDB or service worker.
// Translation content lives only in memory and is dropped on lock, logout or disconnect.
"use strict";

(() => {
  const $ = (id) => document.getElementById(id);
  const state = {
    events: new Map(),   // id -> event, valid (non-expired) only
    filter: "all",
    bilingual: true,
    scale: 1,
    position: "bottom",
    theme: "auto",
    socket: null,
    retry: 0,
    retentionSeconds: null,
    status: null,
  };

  // ---------- Lock ----------

  const isLoopback = ["127.0.0.1", "localhost", "[::1]"].includes(location.hostname);
  // Never claim a secure connection the transport doesn't provide.
  $("connection-note").textContent = isLoopback
    ? "Connected on this iPhone only. Nothing leaves the device."
    : "Connected over Wi-Fi without encryption. Use only on a network you trust.";

  $("reveal").addEventListener("click", () => {
    const input = $("password");
    const show = input.type === "password";
    input.type = show ? "text" : "password";
    $("reveal").textContent = show ? "Hide" : "Show";
    $("reveal").setAttribute("aria-pressed", String(show));
    input.focus();
  });

  $("login").addEventListener("submit", async (e) => {
    e.preventDefault();
    const password = $("password").value;
    if (!password) { $("login-error").textContent = "Enter the password."; return; }
    $("unlock").disabled = true;
    $("login-error").textContent = "";
    try {
      const res = await fetch("/api/login", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ password, trusted: $("trusted").checked }),
        credentials: "same-origin",
        cache: "no-store",
      });
      $("password").value = "";
      if (res.ok) { unlock(); return; }
      const body = await res.json().catch(() => ({}));
      if (res.status === 429) {
        $("login-error").textContent = `Too many attempts. Try again in ${body.retryAfter || 30} seconds.`;
      } else if (res.status === 401) {
        const left = Number(body.remaining);
        $("login-error").textContent = left > 0 ? `Wrong password. ${left} ${left === 1 ? "try" : "tries"} left before a pause.` : "Wrong password.";
      } else {
        $("login-error").textContent = "Mova couldn't check the password. Make sure the app is open.";
      }
    } catch {
      $("login-error").textContent = "Can't reach Mova. Open the app on your iPhone and try again.";
    } finally {
      $("unlock").disabled = false;
    }
  });

  function showLock(message) {
    wipe();
    document.body.dataset.view = "lock";
    $("viewer").hidden = true;
    $("lock").hidden = false;
    $("login-error").textContent = message || "";
    $("password").focus();
  }

  function unlock() {
    document.body.dataset.view = "viewer";
    $("lock").hidden = true;
    $("viewer").hidden = false;
    $("viewer").dataset.bilingual = String(state.bilingual);
    connect();
  }

  // Drop every piece of translated content from memory and the DOM.
  function wipe() {
    state.events.clear();
    if (state.socket) { state.socket.onclose = null; state.socket.close(); state.socket = null; }
    $("history-list").replaceChildren();
    $("live-original").textContent = "";
    $("live-translation").textContent = "";
    $("stage").classList.remove("has-content");
    $("empty").hidden = false;
  }

  // ---------- Socket ----------

  function connect() {
    const scheme = location.protocol === "https:" ? "wss" : "ws";
    const socket = new WebSocket(`${scheme}://${location.host}/ws/translation`);
    state.socket = socket;
    setStatus("Connecting", "idle");
    socket.onopen = () => { state.retry = 0; };
    socket.onmessage = (msg) => {
      let data;
      try { data = JSON.parse(msg.data); } catch { return; }
      handle(data);
    };
    socket.onclose = () => {
      // Content is cleared on disconnect; the reconnect snapshot only holds valid items.
      wipe();
      setStatus("Disconnected", "idle");
      checkSession().then((ok) => {
        if (!ok) { showLock("Signed out. Enter the password again."); return; }
        const delay = Math.min(1000 * 2 ** state.retry++, 15000);
        setTimeout(() => { if (document.body.dataset.view === "viewer") connect(); }, delay);
      });
    };
  }

  async function checkSession() {
    try {
      const res = await fetch("/api/status", { credentials: "same-origin", cache: "no-store" });
      return res.ok;
    } catch { return true; } // Server unreachable; keep trying without forcing a lock.
  }

  function handle(data) {
    switch (data.type) {
      case "snapshot":
        state.events.clear();
        for (const e of data.events || []) state.events.set(e.id, e);
        if (data.status) applyStatus(data.status);
        render(true);
        break;
      case "event":
      case "update":
        state.events.set(data.event.id, data.event);
        render(data.type === "event");
        break;
      case "expired":
        for (const id of data.ids || []) state.events.delete(id);
        render(false);
        break;
      case "cleared":
        state.events.clear();
        render(false);
        break;
      case "status":
        applyStatus(data.status);
        break;
      case "logout":
        showLock("This browser was signed out from Mova.");
        break;
    }
  }

  function applyStatus(status) {
    state.status = status;
    state.retentionSeconds = status.retentionSeconds;
    $("pair").textContent = `${langName(status.sourceLanguage)} to ${langName(status.targetLanguage)}`;
    $("demo").hidden = !status.demo;
    $("retention").textContent = status.retention ? `, kept for ${status.retention.toLowerCase()}` : "";
    if (status.active && !status.paused) setStatus("Live", "live");
    else if (status.paused) setStatus("Paused", "idle");
    else setStatus("Not translating", "idle");
  }

  function setStatus(text, kind) {
    $("status-text").textContent = text;
    $("status").dataset.state = kind;
  }

  // ---------- Rendering ----------

  function visible() {
    const all = [...state.events.values()].sort((a, b) => new Date(a.timestamp) - new Date(b.timestamp));
    if (state.filter === "all") return all;
    if (state.filter === "audio") return all.filter((e) => e.source === "audio" || e.source === "microphone");
    return all.filter((e) => e.source === "screen" || e.source === "image");
  }

  function render(fresh) {
    const list = visible();
    const latest = list[list.length - 1];
    const stage = $("stage");
    if (latest) {
      $("live-original").textContent = latest.originalText;
      $("live-translation").textContent = latest.translatedText;
      $("live-translation").dataset.partial = String(!latest.isFinal);
      setDirection($("live-translation"), latest.targetLanguage);
      setDirection($("live-original"), latest.sourceLanguage);
      $("latency").textContent = `${latest.latencyMs} ms`;
      stage.classList.add("has-content");
      $("empty").hidden = true;
      if (fresh) { stage.classList.remove("fresh"); void stage.offsetWidth; stage.classList.add("fresh"); }
    } else {
      $("live-original").textContent = "";
      $("live-translation").textContent = "";
      $("latency").textContent = "";
      stage.classList.remove("has-content");
      $("empty").hidden = false;
    }

    const items = list.slice(0, -1).filter((e) => e.isFinal).reverse().slice(0, 200).map((e) => {
      const li = document.createElement("li");
      const t = document.createElement("span"); t.className = "t"; t.textContent = e.translatedText; setDirection(t, e.targetLanguage);
      const time = document.createElement("time"); time.dateTime = e.timestamp; time.textContent = clock(e.timestamp);
      const o = document.createElement("span"); o.className = "o"; o.textContent = e.originalText; setDirection(o, e.sourceLanguage);
      li.append(t, time, o);
      return li;
    });
    $("history-list").replaceChildren(...items);
  }

  const rtl = new Set(["ar", "he", "fa", "ur", "ps", "yi"]);
  function setDirection(el, lang) {
    el.lang = lang || "";
    el.dir = rtl.has((lang || "").split("-")[0]) ? "rtl" : "auto";
  }

  function clock(iso) {
    return new Date(iso).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit" });
  }

  function langName(code) {
    if (!code || code === "auto") return "Detected language";
    try { return new Intl.DisplayNames([navigator.language], { type: "language" }).of(code) || code; } catch { return code; }
  }

  // Client-side expiry as a second line of defence, in case an expiry message is missed.
  setInterval(() => {
    if (state.retentionSeconds == null) return;
    const cutoff = Date.now() - state.retentionSeconds * 1000;
    let changed = false;
    for (const [id, e] of state.events) {
      if (new Date(e.timestamp).getTime() < cutoff) { state.events.delete(id); changed = true; }
    }
    if (changed) render(false);
  }, 5000);

  // ---------- Controls ----------

  document.querySelectorAll("[data-filter]").forEach((b) => b.addEventListener("click", () => {
    state.filter = b.dataset.filter;
    document.querySelectorAll("[data-filter]").forEach((x) => x.setAttribute("aria-checked", String(x === b)));
    render(false);
  }));

  const toggleBilingual = () => {
    state.bilingual = !state.bilingual;
    $("viewer").dataset.bilingual = String(state.bilingual);
    $("toggle-bilingual").setAttribute("aria-pressed", String(state.bilingual));
  };
  const resize = (d) => {
    state.scale = Math.min(2.2, Math.max(0.6, +(state.scale + d).toFixed(2)));
    document.documentElement.style.setProperty("--scale", state.scale);
  };
  const positions = ["bottom", "center", "top"];
  const cyclePosition = () => {
    state.position = positions[(positions.indexOf(state.position) + 1) % positions.length];
    $("stage").dataset.position = state.position;
    $("position").textContent = { bottom: "Subtitles at the bottom", center: "Subtitles in the middle", top: "Subtitles at the top" }[state.position];
  };
  const themes = ["auto", "light", "dark"];
  const cycleTheme = () => {
    state.theme = themes[(themes.indexOf(state.theme) + 1) % themes.length];
    if (state.theme === "auto") delete document.documentElement.dataset.theme;
    else document.documentElement.dataset.theme = state.theme;
    $("theme").textContent = { auto: "Appearance: automatic", light: "Appearance: light", dark: "Appearance: dark" }[state.theme];
  };
  const fullscreen = async () => {
    document.body.classList.toggle("subtitles");
    try {
      if (document.body.classList.contains("subtitles")) await document.documentElement.requestFullscreen?.();
      else if (document.fullscreenElement) await document.exitFullscreen();
    } catch { /* Fullscreen API unavailable (e.g. iPhone Safari); the subtitle layout still applies. */ }
  };
  const copyLatest = async () => {
    const text = $("live-translation").textContent;
    if (!text) return;
    try { await navigator.clipboard.writeText(text); toast("Copied"); } catch { toast("Copy isn't allowed in this browser"); }
  };
  const lock = async () => {
    try { await fetch("/api/logout", { method: "POST", credentials: "same-origin", cache: "no-store" }); } catch {}
    showLock("Locked.");
  };

  $("toggle-bilingual").addEventListener("click", toggleBilingual);
  $("smaller").addEventListener("click", () => resize(-0.1));
  $("larger").addEventListener("click", () => resize(0.1));
  $("position").addEventListener("click", cyclePosition);
  $("theme").addEventListener("click", cycleTheme);
  $("fullscreen").addEventListener("click", fullscreen);
  $("copy").addEventListener("click", copyLatest);
  $("clear").addEventListener("click", () => { state.events.clear(); render(false); toast("Cleared from this view"); });
  $("lock-button").addEventListener("click", lock);
  // Close the More menu after choosing an item or clicking elsewhere.
  document.querySelectorAll(".menu button").forEach((b) => b.addEventListener("click", () => document.querySelector(".more").open = false));
  document.addEventListener("click", (e) => { const m = document.querySelector(".more"); if (m.open && !m.contains(e.target)) m.open = false; });
  document.addEventListener("fullscreenchange", () => {
    if (!document.fullscreenElement) document.body.classList.remove("subtitles");
  });

  document.addEventListener("keydown", (e) => {
    if (document.body.dataset.view !== "viewer" || e.metaKey || e.ctrlKey || e.altKey) return;
    if (e.target instanceof HTMLInputElement) return;
    const actions = { f: fullscreen, b: toggleBilingual, p: cyclePosition, t: cycleTheme, c: copyLatest, l: lock,
                      "+": () => resize(0.1), "=": () => resize(0.1), "-": () => resize(-0.1),
                      Escape: () => document.body.classList.remove("subtitles") };
    const fn = actions[e.key];
    if (fn) { e.preventDefault(); fn(); }
  });

  let toastTimer;
  function toast(text) {
    $("toast").textContent = text;
    $("toast").classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => $("toast").classList.remove("show"), 1600);
  }

  // Drop content when the page is hidden for a while (tab switched, device locked).
  let hiddenAt = 0;
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) hiddenAt = Date.now();
    else if (hiddenAt && Date.now() - hiddenAt > 10 * 60 * 1000 && document.body.dataset.view === "viewer") showLock("Locked after inactivity.");
  });
  window.addEventListener("pagehide", wipe);

  // An existing trusted session skips the lock screen.
  checkSessionStrict().then((ok) => ok ? unlock() : showLock());
  async function checkSessionStrict() {
    try { return (await fetch("/api/status", { credentials: "same-origin", cache: "no-store" })).ok; } catch { return false; }
  }
})();
