import assert from "node:assert/strict";
import {createHash} from "node:crypto";
import {writeFile} from "node:fs/promises";
import {spawn, execFileSync} from "node:child_process";
import {readFile} from "node:fs/promises";
import {setTimeout as sleep} from "node:timers/promises";

const vm = process.env.TEST_VM === "1";
const origin = vm ? "https://stream.shota.zip/stream/" : "http://127.0.0.1:18089/stream/";
const journal = () => execFileSync("journalctl", ["--no-pager", "-u", "stream", "-u", "caddy"], {encoding:"utf8"});
const headers = {"X-Stream": "1"};
async function until(check) {
  for (let i = 0; i < 100; i++) {
    const value = await check();
    if (value) return value;
    await sleep(200);
  }
  throw Error("timed out: " + check);
}
await until(() => fetch(origin).then(r=>r.ok).catch(() => false));
const token = process.env.TEST_TOKEN;
const login = await fetch(origin, {method: "POST", headers, body: JSON.stringify({token})});
assert.equal(login.status, 200);
headers.Cookie = login.headers.get("set-cookie").split(";")[0];
async function manage(op, data = {}) {
  if (op !== "status") headers["If-Match"] = (await manage("status")).revision;
  const response = await fetch(origin+"manage/"+op, {headers,method:"POST",body:JSON.stringify(data)});
  assert.equal(response.status,200,op);
  return response.json();
}
const id = "test-room";
const url = origin + id;
const whip = origin + "whip";
const {open} = await manage("status");
const publisher = await manage("bearer");
assert.equal(open, false);
const publishHeaders = {Authorization: "Bearer " + publisher};
assert.equal((await fetch(whip,{method:"OPTIONS",headers:publishHeaders})).status,401);
await manage("slug", {slug:id});
await manage("open");
const invite = await manage("invite");
const code = await manage("invitation", {invite});
assert.equal((await fetch("http://127.0.0.1:19997/v3/paths/list")).status,401);
assert.equal((await fetch(whip,{method:"OPTIONS"})).status,401);
assert.ok((await fetch(whip,{method:"OPTIONS",headers:publishHeaders})).ok);

// Browser acts as both a WHIP publisher and a viewer; only Node has management access.
const chrome = spawn(process.env.CHROME, ["--headless", ...(vm ? ["--ignore-certificate-errors"] : []),"--breakpad-dump-location="+process.cwd()+"/crashes","--no-sandbox","--disable-dev-shm-usage",
  "--allow-loopback-in-peer-connection","--disable-features=WebRtcHideLocalIpsWithMdns","--disable-gpu","--user-data-dir="+process.cwd()+"/profile","--remote-debugging-port=0",
  "--disable-background-timer-throttling",url+"#invite="+code], {stdio:"ignore"});
try {
  const port = await until(() => readFile("profile/DevToolsActivePort","utf8").then(s=>s.split("\n")[0]).catch(()=>false));
  const page = await until(async () => (await (await fetch("http://127.0.0.1:"+port+"/json")).json()).find(p=>p.type==="page"));
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise(resolve=>ws.onopen=resolve);
  let seq=0;
  function evaluate(expression) {
    return new Promise((resolve,reject)=>{
      const id=++seq;
      ws.onmessage=e=>{
        const msg=JSON.parse(e.data);
        if(msg.id!==id)return;
        if(msg.error||msg.result.exceptionDetails)reject(Error(JSON.stringify(msg)));
        else resolve(msg.result.result.value);
      };
      ws.send(JSON.stringify({id,method:"Runtime.evaluate",params:{expression,awaitPromise:true,returnByValue:true}}));
    });
  }
  await until(()=>evaluate("document.querySelector('#join')?.hidden === false"));
  assert.equal(await evaluate("location.hash"),"");
  assert.equal(await evaluate("document.querySelector('#code').value"),code);
  assert.ok((await manage("status")).invites[invite]);
  await evaluate("document.querySelector('#join button').click()");
  await until(async()=>!(await manage("status")).invites[invite]);
  await until(()=>evaluate("document.querySelector('#state')?.textContent === 'Waiting for broadcast'"));
  // A spent invitation cannot be replayed. A transient error must leave
  // the viewer waiting and retry with the original session cookie.
  await evaluate(`{
    const original = window.fetch;
    window.fetch = (url, options) => {
      if (!url.endsWith("/status")) return original(url, options);
      window.fetch = original;
      return Promise.resolve(new Response(null, {status: 503}));
    };
    true;
  }`);
  await until(()=>evaluate("document.querySelector('#state').textContent === 'Retrying status…'"));
  assert.ok(await evaluate("document.querySelector('#join').hidden && !document.querySelector('#waiting').hidden"));
  await until(()=>evaluate("document.querySelector('#state').textContent === 'Waiting for broadcast'"));
  async function publish(token) {
    const pc=window.sender=new RTCPeerConnection();
    const canvas=document.createElement("canvas");
    const ctx=canvas.getContext("2d");
    setInterval(()=>{ctx.fillStyle="hsl("+Date.now()%360+" 50% 60%)";ctx.fillRect(0,0,300,150)},80);
    pc.addTrack(canvas.captureStream(12).getVideoTracks()[0]);
    await pc.setLocalDescription(await pc.createOffer());
    await new Promise(resolve=>{pc.onicecandidate=e=>{if(!e.candidate)resolve()};setTimeout(resolve,1500)});
    const res=await fetch("/stream/whip",{method:"POST",headers:{"Content-Type":"application/sdp",Authorization:"Bearer "+token},body:pc.localDescription.sdp});
    if(res.status!==201)throw Error(res.status+" "+await res.text());
    await pc.setRemoteDescription({type:"answer",sdp:await res.text()});
    return res.headers.get("location");
  }
  const location=await evaluate("("+publish+")("+JSON.stringify(publisher)+")");
  assert.ok(location.startsWith("/stream/whip/"),location);
  await until(async()=>(await manage("status")).live);
  await until(()=>evaluate("document.querySelector('video').videoWidth > 0"));
  await until(async () => (await manage("status")).viewers === 1);
  const logs = vm ? journal() : await readFile("relay.log", "utf8");
  assert.match(logs, /"host":"test","action":"open"/);
  for (const secret of [token, publisher, code, headers.Cookie.split("=")[1], location, "candidate:", "reading from path"]) {
    assert.ok(!logs.includes(secret), "unexpected sensitive relay or gateway output");
  }
  const fullBleed = await evaluate(`(() => {
    const r = document.querySelector("#player").getBoundingClientRect();
    const hdr = getComputedStyle(document.querySelector("header")).display;
    return {top: r.top, left: r.left, w: r.width, h: r.height, iw: window.innerWidth, ih: window.innerHeight, hdr};
  })()`);
  assert.equal(fullBleed.top, 0);
  assert.equal(fullBleed.left, 0);
  assert.equal(fullBleed.w, fullBleed.iw);
  assert.equal(fullBleed.h, fullBleed.ih);
  assert.equal(fullBleed.hdr, "none");
  const metrics = await until(async () => {
    const m = await manage("metrics");
    return m.live && m.ingest && m.ingest.rtpPackets > 0 && m.delivery.sessions === 1 && m.delivery.rtpPackets > 0 ? m : false;
  });
  assert.ok(metrics.tracks.length > 0, "expected active tracks in metrics");
  assert.equal(typeof metrics.ingest.rtpPacketsLost, "number");
  assert.ok(metrics.delivery.outboundBytes > 0);
  assert.ok(metrics.ingest.transport.endsWith("/udp") || metrics.ingest.transport.endsWith("/tcp"));
  const panel = await evaluate(`(async () => {
    const node = document.createElement("div");
    renderMetrics(node, await post("/metrics"), null);
    return node.textContent;
  })()`);
  assert.match(panel, /RTP ticks/);
  assert.doesNotMatch(panel, /Delivery loss|Reported lost/);
  // Keep the test publisher alive across revocation, rather than letting
  // the viewer UI reload the page and close both connections itself.
  await evaluate("refresh = async () => {}");
  const viewerStatus = () => evaluate(`fetch(location.pathname+"/status", {headers:{"X-Stream":"1"},method:"POST",body:"{}"}).then(r=>r.status)`);
  assert.equal(await viewerStatus(),200);
  assert.ok(await evaluate("peer.connectionState === 'connected'"));
  if (vm) {
    // The real unit must restart after a child failure, with empty state.
    const mainPID = () => execFileSync("systemctl", ["show","-p","MainPID","--value","stream"], {encoding:"utf8"}).trim();
    const pid = mainPID();
    execFileSync("pkill", ["-KILL","-P",pid,"-x","mediamtx"]);
    await until(async () => mainPID() !== pid && (await fetch(origin)).ok);
    assert.equal((await fetch(origin+"manage/status",{headers,method:"POST",body:"{}"})).status,401);
  } else {
    await manage("end");
  }
  assert.equal(await viewerStatus(),401);
  await until(()=>evaluate("['disconnected','failed','closed'].includes(peer.connectionState)"));
  await until(()=>evaluate("['disconnected','failed','closed'].includes(sender.connectionState)"));
  if (vm) {
    const signIn = key => fetch(origin,{method:"POST",headers:{"X-Stream":"1"},body:JSON.stringify({token:key})});
    const old = await signIn(token);
    assert.equal(old.status,200);
    headers.Cookie = old.headers.get("set-cookie").split(";")[0];
    assert.equal((await manage("status")).open,false);
    const replacement = token+"2";
    const digest = createHash("sha512").update(replacement).digest("hex");
    await writeFile("/run/test-keys",JSON.stringify({keys:{replacement:digest}}));
    execFileSync("systemctl", ["restart","stream"]);
    await until(async () => (await fetch(origin)).ok);
    assert.equal((await fetch(origin+"manage/status",{headers,method:"POST",body:"{}"})).status,401);
    assert.equal((await signIn(token)).status,401);
    assert.equal((await signIn(replacement)).status,200);
    await evaluate("location.assign('https://shota.zip/')");
    await until(()=>evaluate("location.hostname === 'shota.zip' && document.body?.innerText === 'other application'"));
    assert.equal(await evaluate(`fetch('https://stream.shota.zip/stream/manage/status', {
      credentials:"include",method:"POST",headers:{"X-Stream":"1"},body:"{}"
    }).then(()=>false,()=>true)`),true);
    const log = journal();
    assert.match(log, /"host":"replacement","action":"login"/);
    for (const value of [digest,token,code,publisher,location,headers.Cookie.split("=")[1]]) {
      assert.ok(!log.includes(value),"credential in journal");
    }
  } else {
  await evaluate("window.location.assign('/stream/')");
  await until(()=>evaluate("document.querySelector('#login')?.hidden === false"));
  await evaluate(`{
    $("token").value = ${JSON.stringify(token)};
    $("login").requestSubmit();
  }`);
  await until(()=>evaluate("document.querySelector('#manage')?.hidden === false"));
  assert.equal(await evaluate('$("server").textContent'), whip);
  const show = id => evaluate(`document.querySelector('[data-reveal="${id}"]').click()`);
  assert.equal(await evaluate('$("bearer").textContent'), "••••••••");
  await show("bearer");
  await until(()=>evaluate('$("bearer").textContent === ' + JSON.stringify(publisher)));
  assert.equal(await evaluate('$("slug").value'), id);
  assert.ok(await evaluate('$("open").checkVisibility() && !$("slug").disabled && $("admin-metrics").hidden && $("obs").open'));
  assert.ok(await evaluate('$("slug-info").focus(); getComputedStyle($("slug-hint")).visibility === "visible"'));
  assert.ok(await evaluate('$("bearer-info").focus(); getComputedStyle($("bearer-hint")).visibility === "visible"'));
  await evaluate('window.confirm = () => true; $("rotate").click()');
  await until(()=>evaluate('$("bearer").textContent === "••••••••"'));
  await evaluate('$("slug").value = "movie-night"; $("slug").dispatchEvent(new Event("input")); $("edit-slug").requestSubmit()');
  await until(()=>evaluate('savedSlug === "movie-night"'));
  await until(()=>evaluate('!$("open").disabled'));
  assert.ok(await evaluate('$("shared").hidden && !$("inviteOnly").hidden'));
  await evaluate('$("shared-mode").click()');
  await until(()=>evaluate('!$("shared").hidden'));
  assert.match(await evaluate('$("link").textContent'), /••••/);
  await show("link");
  await until(()=>evaluate('!$("link").textContent.includes("•")'));
  const password = new URL(await evaluate('$("link").textContent')).hash.slice("#password=".length);
  assert.match(password, /^[A-Za-z0-9_-]{22}$/);
  assert.ok(password.length <= publisher.length);
  const link = await evaluate('$("link").textContent');
  assert.equal(link, origin + "movie-night#password=" + password);
  const copyTop = `document.querySelector('[data-copy="link"]').getBoundingClientRect().top`;
  const beforeToggle = await evaluate(copyTop);
  await evaluate('$("include-password").click()');
  assert.equal(await evaluate(copyTop), beforeToggle);
  assert.equal(await evaluate('$("link").textContent'), link.split("#")[0]);
  assert.equal(await evaluate('$("separate-password").hidden'), false);
  await show("shared-password");
  await until(()=>evaluate('!$("shared-password").textContent.includes("•")'));
  assert.equal(await evaluate('$("shared-password").textContent'), password);
  await evaluate('$("change-password").click()');
  assert.ok(await evaluate('$("password-dialog").matches(":modal") && document.activeElement === $("password")'));
  await evaluate('$("generate").click()');
  assert.match(await evaluate('$("password").value'), /^[A-Za-z0-9_-]{22}$/);
  await evaluate('$("cancel-password").click()');
  await until(()=>evaluate('!$("password-dialog").open && !$("password").value'));
  assert.equal(await evaluate('$("shared-password").textContent'), password);
  await evaluate('$("change-password").click()');
  assert.deepEqual(await evaluate(`[0, 11, 12, 256, 257].map(n => {
    const input = $("password");
    input.value = "😀".repeat(n);
    return input.checkValidity();
  })`), [false, false, true, true, false]);
  const custom = "new password +&#%=?/😀";
  await evaluate(`$("password").value = ${JSON.stringify(custom)}; $("edit-password").requestSubmit()`);
  await until(()=>evaluate('!$("password-dialog").open && $("shared-password").textContent === "••••••••"'));
  await evaluate('$("include-password").click()');
  await show("link");
  await until(()=>evaluate('!$("link").textContent.includes("•")'));
  const fragment = new URL(await evaluate('$("link").textContent')).hash.slice(1);
  assert.equal(new URLSearchParams(fragment).get("password"), custom);
  await evaluate('window.confirm = () => false; $("invite-mode").click()');
  assert.ok(await evaluate('!$("shared").hidden && $("shared-mode").ariaPressed === "true"'));
  await evaluate('window.confirm = () => true; $("invite-mode").click()');
  await until(()=>evaluate('$("shared").hidden && !$("inviteOnly").hidden'));
  assert.equal(await evaluate('$("link").textContent'), "");
  const openSize = await evaluate('[$("open").offsetWidth, $("open").offsetHeight]');
  await evaluate('$("open").click()');
  await until(()=>evaluate('!$("admin-metrics").hidden && $("slug").disabled && !$("open").checkVisibility() && $("end").checkVisibility() && $("rotate").hidden'));
  assert.ok(await evaluate('$("expiry").focus(); getComputedStyle($("expiry-hint")).visibility === "visible"'));
  assert.match(await evaluate('$("expiry-hint").textContent'), /10 minutes without a stream/);
  assert.deepEqual(await evaluate('[$("end").offsetWidth, $("end").offsetHeight]'), openSize);
  assert.ok(await evaluate('!$("obs").open && $("invite").checkVisibility()'));
  await evaluate('$("obs").open = true; $("invite").click()');
  await until(()=>evaluate('$("invites").querySelector("code.display-value")?.textContent.startsWith(' + JSON.stringify(origin+"movie-night#invite=") + ')'));
  assert.ok(await evaluate('$("obs").open'));
  await evaluate('$("shared-mode").click()');
  await until(()=>evaluate('!$("shared").hidden && !$("invite").checkVisibility()'));
  assert.ok(await evaluate('$("invites").querySelector(".invite-heading button").checkVisibility()'));
  await evaluate('$("invites").querySelector(".invite-heading button").click()');
  await until(()=>evaluate('!$("invites").childElementCount'));
  await evaluate('window.location.assign($("metrics-link").href)');
  await until(()=>evaluate("document.querySelector('#metrics-full .kpi') !== null"));
  }
  ws.close();
} finally { chrome.kill(); }
