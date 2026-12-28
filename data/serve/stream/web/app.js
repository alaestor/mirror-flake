"use strict";
const $ = id => document.getElementById(id);
const match = location.pathname.match(/^\/([^/]+)(?:\/(metrics))?$/);
const roomId = match ? match[1] : "";
const isMetrics = Boolean(match && match[2] === "metrics");
const room = roomId ? "/" + roomId : "/";
const isManager = roomId === "manage";
let base, revision, shared;
const hashParams = new URLSearchParams(location.hash.slice(1));
const prefill = hashParams.get("invite") || hashParams.get("password");
if (location.hash) history.replaceState(null, "", location.pathname);
const headers = {"X-Stream": "1"};

async function post(action, data = {}) {
  const guard = isManager && revision ? {"If-Match": revision} : {};
  const response = await fetch(room + action, {
    method: "POST", headers: {...headers, ...guard, "Content-Type": "application/json"},
    body: JSON.stringify(data),
  });
  if (!response.ok) {
    if (response.status === 412) await refresh();
    const messages = {
      412: "Room changed. Check the current settings and try again.",
      400: action === "/password" ? "Use 12–256 characters for the shared password." : "Invalid request.",
      409: action === "/slug" ? "Slug reserved or room already open." :
        action === "/revoke" ? "Invitation no longer pending." : "Check whether your room is open.",
      401: "Access denied or room unavailable.",
      429: "Limit reached. Try later.",
    };
    const error = new Error(messages[response.status] || "Service unavailable. Try again.");
    error.status = response.status;
    throw error;
  }
  return response.json();
}

function bind(id, event, fn) {
  $(id).addEventListener(event, async e => {
    e.preventDefault();
    const error = () => passwordDialog.open ? $("password-error") : $("error");
    error().textContent = "";
    const button = e.submitter || e.currentTarget;
    button.disabled = true;
    try { await fn(); } catch (err) { error().textContent = err.message; }
    finally { button.disabled = false; if (isManager) checkSlug(); }
  });
}

// 22 URL-safe characters at 6 bits each.
const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
function generatePassword() {
  const bytes = crypto.getRandomValues(new Uint8Array(22));
  return Array.from(bytes, byte => ALPHABET[byte & 63]).join("");
}

let genTimer;
$("generate").addEventListener("click", () => {
  $("password").value = generatePassword();
  $("password").setCustomValidity("");
  $("generate").textContent = "Generated";
  clearTimeout(genTimer);
  genTimer = setTimeout(() => $("generate").textContent = "Generate", 1400);
});

bind("login", "submit", async () => {
  await post("", {token: $("token").value});
  $("login").reset();
  location.replace("/manage");
});

for (const button of document.querySelectorAll("button[aria-describedby]")) {
  button.addEventListener("click", () => button.focus());
}
let savedSlug;
function checkSlug() {
  const changed = $("slug").value !== savedSlug;
  $("save-slug").disabled = !changed;
  $("open").disabled = changed;
}
$("slug").addEventListener("input", checkSlug);
bind("edit-slug", "submit", async () => {
  await post("/slug", {slug: $("slug").value});
  await refresh();
});
bind("random-slug", "click", async () => {
  if (!confirm("Replace your viewer URL and release the current slug?")) return;
  await post("/slug", {slug: ""});
  await refresh();
});
bind("rotate", "click", async () => {
  if (!confirm("Invalidate the current bearer? You'll need to update OBS.")) return;
  await post("/rotate");
  await refresh();
});
bind("open", "click", async () => {
  await post("/open");
  await refresh();
});
const passwordDialog = $("password-dialog");
passwordDialog.addEventListener("close", () => {
  $("edit-password").reset();
  $("password-error").textContent = "";
  clearTimeout(genTimer);
  $("generate").textContent = "Generate";
});
async function setPassword(password) {
  await post("/password", {password});
  passwordDialog.close();
  await refresh();
}
bind("shared-mode", "click", async () => {
  if (!shared) await setPassword(generatePassword());
});
bind("invite-mode", "click", async () => {
  if (shared && confirm("Remove the shared password? Current viewers and invitations stay valid.")) {
    await setPassword("");
  }
});
$("change-password").addEventListener("click", () => passwordDialog.showModal());
$("cancel-password").addEventListener("click", () => passwordDialog.close());
bind("edit-password", "submit", () => setPassword($("password").value));

bind("join", "submit", async () => {
  await post("/join", {password: $("code").value});
  $("join").reset();
  location.reload();
});
bind("end", "click", async () => {
  if (!confirm("Disconnect everyone and clear the shared password and invitations?")) return;
  await post("/end");
  await refresh();
});
let toastTimer;
function showToast(message) {
  const node = $("toast");
  node.textContent = message;
  node.classList.add("visible");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => node.classList.remove("visible"), 2400);
}

bind("invite", "click", async () => {
  const id = await post("/invite");
  await refresh();
  try {
    const code = await post("/invitation", {invite: id});
    await navigator.clipboard.writeText(base + "#invite=" + code);
    showToast("Invitation link copied");
  } catch {
    showToast("Invitation created — copy manually");
  }
});

bind("logout", "click", async () => {
  await post("/logout");
  location.replace("/");
});

const mask = "••••••••";
function masked(id) {
  if (id === "link") return base + ($("include-password").checked ? "#password=" + mask : "");
  if (id.startsWith("invite-")) return base + "#invite=" + mask;
  return mask;
}
async function valueFor(id) {
  if (id === "server") return $("server").textContent;
  if (id === "bearer") return post("/bearer");
  if (id === "shared-password") return post("/shared");
  if (id === "link") return $("include-password").checked
    ? base + "#password=" + encodeURIComponent(await post("/shared")) : base;
  return base + "#invite=" + await post("/invitation", {invite: id.slice(7)});
}

document.addEventListener("click", async e => {
  const button = e.target;
  const id = button.dataset.copy || button.dataset.reveal;
  if (!id) return;
  const field = $(id), current = revision;
  if (button.dataset.reveal && button.textContent === "Hide") {
    field.textContent = masked(id);
    button.textContent = "Show";
    return;
  }
  button.disabled = true;
  try {
    const value = await valueFor(id);
    if (revision !== current || !field.isConnected) return;
    if (button.dataset.reveal) {
      field.textContent = value;
      button.textContent = "Hide";
    } else {
      await navigator.clipboard.writeText(value);
      button.textContent = "Copied";
      setTimeout(() => button.textContent = "Copy", 1600);
    }
  } catch (err) {
    $("error").textContent = err.status ? err.message : "Copy unavailable. Show and copy manually.";
  } finally { button.disabled = false; }
});

$("metrics-link").addEventListener("click", e => e.stopPropagation());
$("server").textContent = location.origin + "/whip";
function updateShareLink() {
  const include = $("include-password").checked;
  $("separate-password").hidden = include;
  $("shared-password").textContent = shared && !include ? mask : "";
  $("link").textContent = shared ? masked("link") : "";
  document.querySelector('[data-reveal="link"]').hidden = !include;
  for (const button of $("shared").querySelectorAll("[data-reveal]")) button.textContent = "Show";
  $("share-hint").textContent = include
    ? "Anyone with this link can join while the room is open."
    : "Send the password separately.";
}
$("include-password").addEventListener("change", updateShareLink);

let previous = "", wasOpen = false;
function manage(state) {
  $("manage").hidden = false;
  base = location.origin + "/" + state.slug;
  if (savedSlug !== state.slug || state.open) $("slug").value = state.slug;
  savedSlug = state.slug;
  checkSlug();
  $("slug").disabled = state.open;
  for (const id of ["save-slug", "random-slug", "rotate", "open"]) $(id).hidden = state.open;
  if (state.open && !wasOpen) $("obs").open = false;
  wasOpen = state.open;
  $("end").hidden = $("admin-metrics").hidden = !state.open;
  $("invite-closed").hidden = state.open;
  $("invitation-tools").hidden = !state.open;
  if (!state.open) $("admin-metrics").open = false;
  if (revision !== state.revision) {
    revision = state.revision;
    shared = state.shared;
    $("shared").hidden = !shared;
    $("inviteOnly").hidden = shared;
    $("invite-mode").setAttribute("aria-pressed", String(!shared));
    $("shared-mode").setAttribute("aria-pressed", String(shared));
    updateShareLink();
    passwordDialog.close();
    $("bearer").textContent = mask;
    document.querySelector('[data-reveal="bearer"]').textContent = "Show";
    previous = null;
  }
  $("metrics-link").href = room + "/metrics";
  $("state").textContent = !state.open ? "Closed" : state.live ? "Live · " + state.viewers + " watching" : "Waiting ·";
  $("expiry").hidden = !state.expires;
  if (state.expires) {
    const seconds = state.idleSeconds;
    const duration = seconds % 60 ? seconds + (seconds === 1 ? " second" : " seconds")
      : seconds / 60 + (seconds === 60 ? " minute" : " minutes");
    $("expiry").textContent = "closes " + new Date(state.expires).toLocaleTimeString();
    $("expiry-hint").textContent = "The room closes automatically after " + duration + " without a stream.";
  }
  const codes = Object.keys(state.invites || {});
  if (previous === codes.join()) return;
  previous = codes.join();
  $("invites").replaceChildren();
  for (const code of codes) {
    const heading = document.createElement("div");
    heading.className = "invite-heading";
    const revoke = document.createElement("button");
    revoke.type = "button";
    revoke.id = "revoke-" + code;
    revoke.title = "Revoke invitation";
    revoke.setAttribute("aria-label", "Revoke invitation " + code);
    heading.append(code, revoke);
    const link = document.createElement("code");
    link.className = "display-value";
    link.id = "invite-" + code;
    link.textContent = masked(link.id);
    const show = document.createElement("button");
    show.type = "button";
    show.dataset.reveal = link.id;
    show.textContent = "Show";
    const copy = document.createElement("button");
    copy.type = "button";
    copy.dataset.copy = link.id;
    copy.textContent = "Copy";
    const row = document.createElement("div");
    row.className = "row";
    row.append(link, show, copy);
    $("invites").append(heading, row);
    bind(revoke.id, "click", async () => {
      await post("/revoke", {invite: code});
      await refresh();
    });
  }
}

// --- Metrics formatting & polling ---
function fmtBytes(n) {
  if (n == null) return "—";
  const units = ["B", "KiB", "MiB", "GiB", "TiB"];
  let v = n, i = 0;
  while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
  return (i === 0 ? v : v.toFixed(v >= 100 ? 0 : v >= 10 ? 1 : 2)) + " " + units[i];
}
function fmtRate(deltaBytes, dtSec) {
  if (deltaBytes == null || deltaBytes < 0 || dtSec <= 0) return "—";
  const bps = (deltaBytes * 8) / dtSec;
  if (bps >= 1e6) return (bps / 1e6).toFixed(2) + " Mbps";
  if (bps >= 1e3) return (bps / 1e3).toFixed(1) + " kbps";
  return Math.round(bps) + " bps";
}
function fmtDuration(iso, nowMs) {
  if (!iso) return "—";
  const s = Math.max(0, Math.floor((nowMs - Date.parse(iso)) / 1000));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
  if (h > 0) return h + "h " + String(m).padStart(2, "0") + "m";
  if (m > 0) return m + "m " + String(r).padStart(2, "0") + "s";
  return r + "s";
}
function fmtInt(n) { return n == null ? "—" : Number(n).toLocaleString(); }
function lossClass(pct) { return pct >= 1 ? "bad" : pct > 0 ? "warn" : "ok"; }
function pct(lost, total) { return total > 0 ? (lost / total) * 100 : 0; }

function el(tag, cls, text) {
  const node = document.createElement(tag);
  if (cls) node.className = cls;
  if (text != null) node.textContent = text;
  return node;
}

function makeKpi(label, val, sub, cls) {
  const box = el("div", "kpi");
  box.append(el("div", "kpi-label", label), el("div", "kpi-val" + (cls ? " " + cls : ""), val));
  if (sub) box.append(el("div", "kpi-sub", sub));
  return box;
}

function makeCard(title, rows) {
  const card = el("div", "metric-card");
  card.append(el("h3", "", title));
  const dl = el("dl", "kv");
  for (const [k, v, cls] of rows) {
    dl.append(el("dt", "", k), el("dd", cls || "", v));
  }
  card.append(dl);
  return card;
}

function renderMetrics(container, data, prev) {
  const nowMs = Date.parse(data.sampledAt) || Date.now();
  const dt = prev ? (nowMs - (Date.parse(prev.sampledAt) || nowMs)) / 1000 : 0;
  const inRate = prev ? fmtRate(data.inboundBytes - prev.inboundBytes, dt) : "—";
  const outRate = prev ? fmtRate(data.outboundBytes - prev.outboundBytes, dt) : "—";

  const ing = data.ingest;
  const prevIng = prev?.ingest;
  const ingTotal = ing ? ing.rtpPackets + ing.rtpPacketsLost : 0;
  const ingLossPct = pct(ing?.rtpPacketsLost || 0, ingTotal);
  let ingRecent = "";
  if (ing && prevIng && ing.connectedSince === prevIng.connectedSince && ing.rtpPackets >= prevIng.rtpPackets && ing.rtpPacketsLost >= prevIng.rtpPacketsLost) {
    const dLost = ing.rtpPacketsLost - prevIng.rtpPacketsLost;
    const dTot = (ing.rtpPackets - prevIng.rtpPackets) + dLost;
    if (dTot > 0) ingRecent = " · recent " + pct(dLost, dTot).toFixed(2) + "%";
  }

  const del = data.delivery;
  const kpis = el("div", "kpi-grid");
  kpis.append(
    makeKpi("Status", data.live ? "Live" : "Offline", data.live ? fmtDuration(data.onlineSince, nowMs) : "No publisher", data.live ? "ok" : "warn"),
    makeKpi("Viewers", fmtInt(data.viewers), del.sessions + " WebRTC"),
    makeKpi("Tracks", data.tracks.length ? data.tracks.join(" · ") : "—", data.tracks.length ? data.tracks.length + " active" : "None"),
    makeKpi("Ingest rate", inRate, fmtBytes(data.inboundBytes) + " total"),
    makeKpi(
      "Ingest loss",
      ing ? ingLossPct.toFixed(2) + "%" : "—",
      ing ? fmtInt(ing.rtpPacketsLost) + " / " + fmtInt(ingTotal) + " pkt" : "No publisher",
      ing ? lossClass(ingLossPct) : ""
    ),
    makeKpi("Egress rate", outRate, fmtBytes(data.outboundBytes) + " total"),
  );

  const tables = el("div", "metrics-tables");
  tables.append(
    makeCard("Ingest (WHIP)", ing ? [
      ["Session", ing.established ? "Established" : "Connecting", ing.established ? "ok" : "warn"],
      ["Transport", ing.transport || "—"],
      ["Connected", fmtDuration(ing.connectedSince, nowMs)],
      ["Bitrate", inRate],
      ["Received", fmtBytes(ing.inboundBytes)],
      ["RTP packets", fmtInt(ing.rtpPackets)],
      ["RTP lost", fmtInt(ing.rtpPacketsLost) + " (" + ingLossPct.toFixed(2) + "%" + ingRecent + ")", lossClass(ingLossPct)],
      ["Mean jitter", ing.jitter.toFixed(2) + " RTP ticks"],
      ["RTCP packets", fmtInt(ing.rtcpPackets)],
      ["Frames in error", fmtInt(data.framesInError), data.framesInError > 0 ? "warn" : ""],
    ] : [
      ["Session", "Offline", "warn"],
      ["Received", fmtBytes(data.inboundBytes)],
      ["Frames in error", fmtInt(data.framesInError)],
    ]),
    makeCard("Delivery (WHEP)", [
      ["Sessions", fmtInt(del.sessions)],
      ["Egress bitrate", outRate],
      ["Sent", fmtBytes(del.outboundBytes)],
      ["RTP packets", fmtInt(del.rtpPackets)],
      ["RTCP packets", fmtInt(del.rtcpPackets)],
      ["Frames discarded", fmtInt(del.framesDiscarded), del.framesDiscarded > 0 ? "warn" : ""],
    ]),
  );

  const foot = el("p", "metrics-foot", "Sampled " + new Date(nowMs).toLocaleTimeString() + (data.stale ? " · stale" : " · 2s interval"));
  container.replaceChildren(kpis, tables, foot);
}

let inlineTimer, prevInline, inlinePending = false;
async function pollInlineMetrics() {
  if (inlinePending || !$("admin-metrics").open) return;
  inlinePending = true;
  try {
    const data = await post("/metrics");
    if (!$("admin-metrics").open) return;
    renderMetrics($("metrics-inline"), data, prevInline);
    prevInline = data;
  } catch (err) {
    if (err.status === 401) return location.reload();
    $("metrics-inline").textContent = "Metrics unavailable. Retrying…";
  } finally {
    inlinePending = false;
  }
  if ($("admin-metrics").open) inlineTimer = setTimeout(pollInlineMetrics, 2000);
}
$("admin-metrics").addEventListener("toggle", () => {
  clearTimeout(inlineTimer);
  if ($("admin-metrics").open) pollInlineMetrics();
  else prevInline = null;
});

// --- Player & HUD ---
let peer, session, hudTimer;
function showHud() {
  if ($("player").hidden) return;
  $("hud-metrics").classList.add("visible");
  clearTimeout(hudTimer);
  hudTimer = setTimeout(() => $("hud-metrics").classList.remove("visible"), 2500);
}
window.addEventListener("pointermove", showHud, {passive: true});

function stop() {
  if (peer) peer.close();
  peer = null;
  $("player").srcObject = null;
  $("player").hidden = true;
  $("hud-metrics").hidden = true;
  $("hud-metrics").classList.remove("visible");
  if (session) fetch(session, {method: "DELETE", headers, keepalive: true}).catch(() => {});
  session = null;
}
window.addEventListener("pagehide", stop);

async function watch() {
  const pc = peer = new RTCPeerConnection();
  const stream = new MediaStream();
  pc.ontrack = e => stream.addTrack(e.track);
  for (const kind of ["audio", "video"]) pc.addTransceiver(kind, {direction: "recvonly"});
  await pc.setLocalDescription(await pc.createOffer());
  // Send a complete offer; no trickle ICE needed.
  if (pc.iceGatheringState !== "complete") await new Promise(resolve => {
    pc.onicecandidate = e => { if (!e.candidate) resolve(); };
    setTimeout(resolve, 3000);
  });
  const response = await fetch(room + "/whep", {
    method: "POST", headers: {...headers, "Content-Type": "application/sdp"},
    body: pc.localDescription.sdp,
  });
  if (response.status !== 201) throw new Error("Playback unavailable");
  session = response.headers.get("Location");
  await pc.setRemoteDescription({type: "answer", sdp: await response.text()});
  $("player").srcObject = stream;
  $("player").hidden = false;
  $("hud-metrics").href = room + "/metrics";
  $("hud-metrics").hidden = false;
}

let pollDelay = 3000, refreshRevision = 0;
async function refresh() {
  // A management action may refresh while a periodic request is still pending.
  const revision = ++refreshRevision;
  let state;
  try {
    state = await post("/status");
    if (revision !== refreshRevision) return;
    pollDelay = 3000;
  } catch (err) {
    if (revision !== refreshRevision) return;
    if (err.status !== 401) {
      $("expiry").hidden = true;
      $("state").textContent = "Retrying status…";
      $("state").classList.remove("live");
      pollDelay = Math.min(pollDelay * 2, 30000);
      return;
    }
    if (isManager) return location.replace("/");
    if (peer) return location.reload();
    $("state").textContent = "";
    $("waiting").hidden = true;
    $("state").classList.remove("live");
    $("join").hidden = false;
    return;
  }
  $("state").classList.toggle("live", state.live);
  if (isManager) return manage(state);
  $("waiting-metrics").href = room + "/metrics";
  $("waiting").hidden = state.live;
  if (!state.live || ["failed", "disconnected", "closed"].includes(peer?.connectionState)) stop();
  $("state").textContent = state.live ? "Live" : "Waiting for broadcast";
  if (state.live && !peer) {
    try { await watch(); }
    catch { stop(); $("state").textContent = "Reconnecting…"; }
  }
}

let prevFull;
async function refreshMetricsPage() {
  let data;
  try {
    data = await post("/metrics");
    pollDelay = 2000;
  } catch (err) {
    if (isManager && [401, 409].includes(err.status)) return location.replace(room);
    if (err.status !== 401) {
      $("state").textContent = "Retrying metrics…";
      $("state").classList.remove("live");
      pollDelay = Math.min(pollDelay * 2, 30000);
      return;
    }
    if (!$("metrics-page").hidden) return location.reload();
    $("state").textContent = "";
    $("state").classList.remove("live");
    $("join").hidden = false;
    return;
  }
  $("metrics-back").href = room;
  $("metrics-page").hidden = false;
  $("state").classList.toggle("live", data.live);
  $("state").textContent = data.live ? "Live · " + data.viewers + " watching" : "Offline";
  renderMetrics($("metrics-full"), data, prevFull);
  prevFull = data;
}

if (!roomId) $("login").hidden = false;
else {
  $("code").value = prefill || "";
  async function poll() {
    if (isMetrics) await refreshMetricsPage();
    else await refresh();
    if ($("join").hidden) setTimeout(poll, pollDelay);
  }
  poll();
}
