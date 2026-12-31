{ inputs, pkgs, system }:
let
  runtime = inputs.deepseek-harness.packages.${system}.dsh.runtime;
  bundles = inputs.self.data.path "programs/deepseek-harness/bundles";
in
pkgs.runCommand "dsh-directives" {
  nativeBuildInputs = [ pkgs.nodejs ];
  AGENT_DIRECTIVES_BIN = pkgs.lib.getExe (inputs.self.lib.agents.directives pkgs);
} ''
  export XDG_STATE_HOME="$PWD/state"
  ln -s ${runtime}/node_modules node_modules
  cp -r ${bundles}/before-submit ${bundles}/directives ${bundles}/notifications .
  mkdir project
  timeout 20s node --input-type=module <<'JS'
  import assert from 'node:assert/strict'
  import { readFileSync } from 'node:fs'
  import { createServer } from "node:http"
  import { once } from "node:events"
  import { apply as installNotifications } from "./notifications/index.js"
  import { Context } from '@deepseek-ai/cordis'
  import { createUserMessage } from '@deepseek-ai/dsh-llm'
  import { apply as installHook } from './before-submit/index.js'
  import { apply as installDirectives } from './directives/index.js'

  const ctx = new Context()
  const project = process.cwd() + '/project'
  ctx.provide('workingDirectory', { host: () => undefined, ensure: async () => project })
  let route
  ctx.provide("webServer", { register(value) { route = value; return () => {} } })
  installNotifications(ctx)
  assert.equal(route.auth, "required")
  const peer = new AbortController()
  const server = createServer((req, res) => route.handler(req, res, {
    principal: { kind: req.headers.authorization }, signal: peer.signal,
  }))
  server.listen(0, "127.0.0.1")
  await once(server, "listening")
  const url = "http://127.0.0.1:" + server.address().port + route.path + "?sessionId=project"
  assert.equal((await fetch(url)).status, 403)
  ctx.sessionNotifications.publish("other", { title: "Other", text: "private" })
  ctx.sessionNotifications.publish("project", { title: "Example", text: "before connect" })
  const response = await fetch(url, { headers: { authorization: "owner" } })
  const reader = response.body.pipeThrough(new TextDecoderStream()).getReader()
  let buffer = ""
  async function readNotice() {
    for (;;) {
      const end = buffer.indexOf("\n\n")
      if (end < 0) {
        const chunk = await reader.read()
        assert.ok(!chunk.done)
        buffer += chunk.value
        continue
      }
      const frame = buffer.slice(0, end)
      buffer = buffer.slice(end + 2)
      if (frame.startsWith("data: ")) return JSON.parse(frame.slice(6))
    }
  }
  assert.equal((await readNotice()).text, "before connect")
  installHook(ctx)
  installDirectives(ctx)
  const owner = { kind: 'user', rpcId: 'request' }
  const submit = (text, source = owner, kind = 'enter') => {
    const message = createUserMessage({ source, content: [{ type: 'text', text }] })
    const step = { agent: { session: { id: "project" } }, signal: new AbortController().signal, messages: [message] }
    return ctx.waterfall('agent/pre-step', step, () => ({ kind, messages: [message] }))
  }
  for (const result of [
    await submit('plain'),
    await submit('\\^^unknown'),
    await submit('^^unknown', { kind: 'retry' }),
    await submit('^^unknown', { ...owner, principal: { kind: 'guest' } }),
    await submit('^^unknown', { kind: 'user' }),
  ]) {
    assert.equal(result.kind, 'enter')
    assert.equal(result.messages.length, 1)
  }
  assert.equal((await submit('^^what', owner, 'reject')).kind, 'reject')
  const result = await submit('please ^^what')
  assert.equal(result.messages[0].content[0].text, 'please ^^what')
  assert.equal(result.messages[1].source.kind, 'dsh-agent-directives')
  assert.match(result.messages[1].content[0].text, /BEGIN EXPLICIT DIRECTIVE OUTPUT/)
  const success = await readNotice()
  assert.equal(success.level, "success")
  assert.equal(success.transient, true)
  assert.doesNotMatch(success.text, /BEGIN EXPLICIT DIRECTIVE OUTPUT/)
  const events = readFileSync('state/agent-directives/events.jsonl', 'utf8').trim().split('\n').map(JSON.parse)
  assert.equal(events.length, 2)
  assert.ok(events.every(event => event.source === 'dsh' && event.cwd === project))
  assert.equal((await submit('^^{ what unexpected }')).kind, 'reject')
  assert.equal((await submit('^^unknown')).kind, 'reject')
  assert.equal((await submit('^^list')).kind, 'reject')
  assert.equal((await readNotice()).level, "error")
  assert.match((await readNotice()).text, /Unknown directive/)
  const list = await readNotice()
  assert.equal(list.level, "info")
  assert.match(list.text, /- what/)
  peer.abort()
  assert.equal((await reader.read()).done, true)
  server.close()
  await ctx.fiber.dispose()
  JS
  touch "$out"
''
