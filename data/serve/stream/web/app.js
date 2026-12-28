"use strict";
const $ = id => document.getElementById(id);
const room = location.pathname;
const base = location.origin + room;
const invite = new URLSearchParams(location.hash.slice(1)).get("invite");
if (location.hash) history.replaceState(null, "", room);
const headers = {"X-Stream": "1"};
async function post(action, data = {}) {
  const response = await fetch(room + action, {
    method: "POST", headers: {...headers, "Content-Type": "application/json"},
    body: JSON.stringify(data),
  });
  if (!response.ok) {
    const messages = {
      400: action === "" ? "Use 12–256 characters for the shared password." : "Invalid request.",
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
    $("error").textContent = "";
    const button = e.submitter || e.currentTarget;
    button.disabled = true;
    try { await fn(); } catch (err) { $("error").textContent = err.message; }
    finally { button.disabled = false; }
  });
}
bind("create", "submit", async () => {
  const {id} = await post("", {token: $("token").value, password: $("password").value});
  $("create").reset();
  location.replace("/stream/" + id);
});
bind("join", "submit", async () => {
  await post("/join", {password: $("code").value});
  $("join").reset();
  location.reload();
});
bind("end", "click", async () => {
  if (!confirm("Disconnect everyone and close this room?")) return;
  await post("/end");
  location.replace("/stream/");
});
bind("invite", "click", async () => {
  await post("/invite");
  await refresh();
});
document.addEventListener("click", async e => {
  if (e.target.readOnly) e.target.select();
  const button = e.target;
  if (!button.dataset.copy) return;
  const input = $(button.dataset.copy);
  try {
    await navigator.clipboard.writeText(input.value);
    button.textContent = "Copied";
    setTimeout(() => button.textContent = "Copy", 1600);
  } catch {
    input.select();
    $("error").textContent = "Clipboard unavailable. Copy the selected text manually.";
  }
});

let previous = "";
function manage(state) {
  $("manage").hidden = false;
  $("shared").hidden = !state.hasPassword;
  $("inviteOnly").hidden = state.hasPassword;
  $("link").value = state.hasPassword ? base : "";
  $("server").value = base + "/whip";
  $("bearer").value = state.publisher;
  $("state").textContent = state.live ? "Live · " + state.viewers + " watching" :
    "Offline · closes " + new Date(state.expires).toLocaleTimeString();
  const codes = Object.keys(state.invites);
  if (previous === codes.join()) return;
  previous = codes.join();
  $("invites").replaceChildren();
  for (const code of codes) {
    const label = document.createElement("label");
    label.textContent = code;
    const input = document.createElement("input");
    input.readOnly = true;
    input.value = base + "#invite=" + code;
    label.htmlFor = input.id = "invite-" + code;
    const copy = document.createElement("button");
    copy.dataset.copy = input.id;
    copy.textContent = "Copy";
    const row = document.createElement("div");
    row.className = "row";
    row.append(input, copy);
    $("invites").append(label, row);
  }
}

let peer, session;
function stop() {
  if (peer) peer.close();
  peer = null;
  $("player").srcObject = null;
  $("player").hidden = true;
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
}

let pollDelay = 3000;
async function refresh() {
  let state;
  try {
    state = await post("/status");
    pollDelay = 3000;
  } catch (err) {
    if (err.status !== 401) {
      $("state").textContent = "Retrying status…";
      $("state").classList.remove("live");
      pollDelay = Math.min(pollDelay * 2, 30000);
      return;
    }
    if (!$("manage").hidden || peer) return location.reload();
    $("state").textContent = "";
    $("waiting").hidden = true;
    $("state").classList.remove("live");
    $("join").hidden = false;
    return;
  }
  $("state").classList.toggle("live", state.live);
  if (state.publisher) return manage(state);
  $("waiting").hidden = state.live;
  if (!state.live || ["failed", "disconnected", "closed"].includes(peer?.connectionState)) stop();
  $("state").textContent = state.live ? "Live" : "Waiting for broadcast";
  if (state.live && !peer) {
    try { await watch(); }
    catch { stop(); $("state").textContent = "Reconnecting…"; }
  }
}

if (room === "/stream/") $("create").hidden = false;
else {
  $("code").value = invite || "";
  async function poll() {
    await refresh();
    if ($("join").hidden) setTimeout(poll, pollDelay);
  }
  poll();
}
