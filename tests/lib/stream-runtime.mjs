import assert from "node:assert/strict";
import {spawn} from "node:child_process";
import {readFile} from "node:fs/promises";
import {setTimeout as sleep} from "node:timers/promises";

const origin = "http://127.0.0.1:18089/stream/";
const headers = {"X-Stream": "1"};
async function until(check) {
  for (let i = 0; i < 100; i++) {
    const value = await check();
    if (value) return value;
    await sleep(200);
  }
  throw Error("timed out: " + check);
}
await until(() => fetch(origin).catch(() => false));
const token = process.env.TEST_TOKEN;
const create = await fetch(origin, {method: "POST", headers, body: JSON.stringify({token})});
assert.equal(create.status, 200);
const {id} = await create.json();
const url = origin + id;
headers.Cookie = create.headers.get("set-cookie").split(";")[0];
async function manage(op) {
  const response = await fetch(url+"/"+op, {headers,method:"POST",body:"{}"});
  assert.equal(response.status,200);
  return response.json();
}
const {publisher} = await manage("status");
const code = await manage("invite");
assert.equal((await fetch("http://127.0.0.1:19997/v3/paths/list")).status,401);
assert.equal((await fetch("http://127.0.0.1:18889/"+id+"/whip",{method:"OPTIONS"})).status,401);

// Browser acts as both a WHIP publisher and a viewer; only Node has management access.
const chrome = spawn(process.env.CHROME, ["--headless","--breakpad-dump-location="+process.cwd()+"/crashes","--no-sandbox","--disable-dev-shm-usage",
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
  assert.deepEqual(await evaluate(`[0, 11, 12, 256, 257].map(n => {
    const input = document.querySelector("#password");
    input.value = "😀".repeat(n);
    return input.checkValidity();
  })`), [true, false, true, true, false]);
  assert.equal(await evaluate("location.hash"),"");
  assert.equal(await evaluate("document.querySelector('#code').value"),code);
  assert.ok((await manage("status")).invites[code]);
  await evaluate("document.querySelector('#join button').click()");
  await until(async()=>!(await manage("status")).invites[code]);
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
    const res=await fetch(location.pathname+"/whip",{method:"POST",headers:{"Content-Type":"application/sdp",Authorization:"Bearer "+token},body:pc.localDescription.sdp});
    if(res.status!==201)throw Error(res.status+" "+await res.text());
    await pc.setRemoteDescription({type:"answer",sdp:await res.text()});
    return res.headers.get("location");
  }
  const location=await evaluate("("+publish+")("+JSON.stringify(publisher)+")");
  assert.ok(location.startsWith("/stream/"+id+"/whip/"),location);
  await until(async()=>(await manage("status")).live);
  await until(()=>evaluate("document.querySelector('video').videoWidth > 0"));
  await until(async () => (await manage("status")).viewers === 1);
  // Keep the test publisher alive across revocation, rather than letting
  // the viewer UI reload the page and close both connections itself.
  await evaluate("refresh = async () => {}");
  await manage("end");
  assert.equal((await fetch(url+"/status",{headers,method:"POST",body:"{}"})).status,401);
  await until(()=>evaluate("['disconnected','failed','closed'].includes(sender.connectionState)"));
  ws.close();
} finally { chrome.kill(); }
