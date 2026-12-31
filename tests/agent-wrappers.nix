{ inputs, pkgs, ... }:
let
  agents = inputs.self.lib.agents;
  directivePackage = agents.directives pkgs;
  directiveHook = agents.codexDirectiveHook pkgs;
  mockClient =
    name:
    (pkgs.writeShellScriptBin name ''
      if [[ "''${1:-}" == --version ]]; then
        echo '2.1.280'
        exit 0
      fi
      printf '%s\n' "$@" > "$AGENT_TEST_ARGS"
      printf 'base_url=%s\ncontext_limit=%s\ntool_search=%s\nagy_auto_compact=%s\n' \
        "''${ANTHROPIC_BASE_URL:-}" "''${CC_CONTEXT_LIMIT:-}" \
        "''${ENABLE_TOOL_SEARCH:-}" \
        "''${AGY_CLI_AUTO_COMPACT_OVERRIDE:-}" > "$AGENT_TEST_URL"
      if [[ ${pkgs.lib.escapeShellArg name} == codex ]]; then
        printf '%s\n' "''${AGENT_DIRECTIVES_BIN:-}" > "$AGENT_TEST_DIRECTIVES"
      fi
    '')
    // {
      version = "2.1.280";
    };
  deepseekPort = toString agents.webPorts.deepseek;
  configuration = inputs.unstable-home-manager.lib.homeManagerConfiguration {
    pkgs = pkgs.extend (_: _: { antigravity-cli = mockClient "agy"; });
    modules = [
      inputs.self.modules.homeManager.ai-coding
      {
        home = {
          username = "agent-fixture";
          homeDirectory = "/home/agent-fixture";
          stateVersion = "24.11";
        };
        # Exercise every wrapper regardless of which harnesses currently default on.
        ai-coding.harnesses = builtins.mapAttrs (_: _: {
          enable = pkgs.lib.mkDefault true;
        }) harnessCommands;
        programs.claude-code.package = mockClient "claude";
        programs.codex.package = mockClient "codex";
        freehand.package = mockClient "freehand";
        agents.projectMounts = [ "/mnt/absent volume" ];
        deepseek-harness = {
          package = mockClient "dsh";
          localInferencePort = 18080;
          trustedHosts = [ "fixture.example:${deepseekPort}" ];
        };
      }
    ];
  };
  cfg = configuration.config;
  disabled = name: (configuration.extendModules {
    modules = [ { ai-coding.harnesses.${name}.enable = false; } ];
  }).config;
  harnessCommands = {
    claude = "cc";
    codex = "cx";
    antigravity = "ag";
    deepseek = "ds";
    freehand = "fh";
  };
  packageNames = config: map (package: package.name) config.home.packages;
  home = cfg.home.homeDirectory;
  guest = agents.codingVmContributionsFor home;
  resolve = agents.resolveContributions (agents.harnesses // {
    other.guestEnvironment = _: { OTHER_CONFIG = "other"; };
  }) home;
  mixed = resolve [ "claude" "other" ];
  profiles = import (inputs.self.data.path "agents/subagent-profiles.nix");
  expectedRoles = pkgs.writeText "expected-agent-roles.json" (builtins.toJSON {
    roles = (import (inputs.self.data.path "programs/codex/agents.nix") { inherit profiles; }).roles;
    shell = agents.fragments.shell pkgs;
  });
  isolatedNames = builtins.attrValues harnessCommands;
  wrapper = name: pkgs.lib.findFirst (package: package.name == name)
    (throw "Missing installed wrapper: ${name}") cfg.home.packages;
  codexProfile = pkgs.buildEnv {
    name = "codex-test-profile";
    paths = builtins.filter (package: package.name == "codex") cfg.home.packages;
  };
in
assert builtins.all (name:
  let
    command = harnessCommands.${name};
    names = packageNames (disabled name);
  in
  builtins.elem command (packageNames cfg)
  && builtins.elem "${command}-native" (packageNames cfg)
  && !(builtins.elem command names)
  && !(builtins.elem "${command}-native" names)
  && builtins.all (other:
    other == name || builtins.elem harnessCommands.${other} names
  ) (builtins.attrNames harnessCommands)
) (builtins.attrNames harnessCommands);
assert !(disabled "claude").programs.claude-code.enable;
assert !(disabled "codex").programs.codex.enable;
assert !((disabled "freehand").home.file ? ".freehand/AGENTS.md");
assert builtins.attrNames cfg.programs.claude-code.settings.hooks == [ "UserPromptSubmit" ];
assert !(cfg.programs.codex.settings ? hooks && cfg.programs.codex.settings.hooks ? state);
assert cfg.programs.codex.skills == agents.skills;
assert cfg.programs.claude-code.skills == agents.skills;
assert builtins.all (path: builtins.pathExists "${path}/SKILL.md") (
  builtins.attrValues agents.skills
);
assert builtins.hasAttr "lean-preset" cfg.deepseek-harness.vendoredBundles;
assert builtins.hasAttr "lean-subagents-preset" cfg.deepseek-harness.vendoredBundles;
assert builtins.hasAttr "user-code-blocks" cfg.deepseek-harness.vendoredBundles;
assert builtins.hasAttr "edit-suite" cfg.deepseek-harness.vendoredBundles;
assert builtins.elem cfg.deepseek-harness.vendoredBundles.lean-subagents-preset.drvPath
  (map (bundle: bundle.drvPath or bundle) cfg.deepseek-harness.profiles.web.bundles);
# The profile defaults gate delegation without authorizing any route: depth 1
# lets a preset that mounts the tools delegate, while children stay capped, and
# no route setting means every child inherits the parent's model.
assert (builtins.head (builtins.filter (row: row.id == "subagent") cfg.deepseek-harness.profiles.web.patch)).config
  == { maxDepth = 1; maxActiveSubagents = 2; };
assert builtins.all (row: row.id != "subagent-model-selection-settings") cfg.deepseek-harness.profiles.web.patch;
assert builtins.all (bundle: bundle.passthru.dshBundle or false) (
  builtins.attrValues cfg.deepseek-harness.vendoredBundles
);
assert mixed.guestEnvironment == {
  CLAUDE_CONFIG_DIR = "${home}/.claude";
  OTHER_CONFIG = "other";
};
assert cfg.home.sessionVariables.CLAUDE_CONFIG_DIR == mixed.guestEnvironment.CLAUDE_CONFIG_DIR;
assert (resolve [ "claude" ]).guestEnvironment == {
  inherit (cfg.home.sessionVariables) CLAUDE_CONFIG_DIR;
};
# Adding a writable share expands access for every session. Review it here.
assert builtins.sort builtins.lessThan guest.stateDirs == map (dir: "${home}/${dir}") [
  ".agents/memory"
  ".cache/claude-cli-nodejs"
  ".claude"
  ".dsh"
  ".gemini/antigravity-cli"
  ".local/state/agent-directives"
];
assert map (entry: entry.path) guest.localStateDirs == [ "${home}/.codex" "${home}/.freehand" ];
pkgs.runCommand "agent-wrappers-test" { nativeBuildInputs = [ pkgs.python3 pkgs.git ]; } ''
  ${pkgs.lib.concatMapStringsSep "\n" (name: ''
    ${wrapper name}/bin/${name} --${name}-help > /dev/null
    ${wrapper "${name}-native"}/bin/${name}-native --${name}-help > /dev/null
  '') [ "cc" "cx" "ag" ]}

  export AGENT_TEST_ARGS="$PWD/args"
  export AGENT_TEST_URL="$PWD/environment"
  export AGENT_TEST_DIRECTIVES="$PWD/directives-path"
  # The isolated entry points must refuse an unshared cwd, never silently
  # falling back to the native client or starting a VM session.
  mkdir mock-bin
  cat > mock-bin/agent-vm-session <<'SH'
  #!${pkgs.python3}/bin/python3
  import json, os, pathlib, sys
  pathlib.Path(os.environ['AGENT_TEST_ARGS']).write_text(json.dumps({
      'cwd': os.getcwd(), 'argv': sys.argv[1:], 'herdr_agent': os.environ.get('HERDR_AGENT')}))
  sys.exit(int(os.environ.get('AGENT_TEST_SESSION_STATUS', '0')))
  SH
  chmod +x mock-bin/agent-vm-session
  for executable in ${pkgs.lib.concatMapStringsSep " " (name: "${wrapper name}/bin/${name}") isolatedNames}; do
    if PATH="$PWD/mock-bin:$PATH" "$executable" >refused.out 2>refused.err; then
      echo 'isolated wrapper accepted an unshared directory' >&2
      exit 1
    fi
    grep -F 'outside every shared root' refused.err
    test ! -e "$AGENT_TEST_ARGS"
  done
  # Successful isolated dispatch must retain the exact cwd and argv and name
  # the native store executable, without executing that client on the host.
  export AGENT_TEST_HOME="$PWD/isolated-home"
  mkdir -p "$AGENT_TEST_HOME/Projects/two words/nested" "$AGENT_TEST_HOME/Projects-other"
  ${pkgs.lib.concatMapStringsSep "\n" (name: ''
    (
      cd "$AGENT_TEST_HOME/Projects/two words/nested"
      HOME="$AGENT_TEST_HOME" PATH="$NIX_BUILD_TOP/mock-bin:$PATH" \
        ${wrapper name}/bin/${name} -- 'two words' "" $'a\nline' '; touch /tmp/never-run'
    )
    python3 - <<'PY'
  import json, os, pathlib
  call = json.loads(pathlib.Path(os.environ['AGENT_TEST_ARGS']).read_text())
  cwd = os.environ['AGENT_TEST_HOME'] + '/Projects/two words/nested'
  assert call['cwd'] == cwd, call
  forward = [
      '--forward', '0.0.0.0:${deepseekPort}:127.0.0.1:${deepseekPort}',
      '--reverse-forward', '127.0.0.1:18080:127.0.0.1:18080',
  ] if '${name}' == 'ds' else []
  assert call['argv'] == forward + ['--', '${pkgs.coreutils}/bin/env', '--chdir=' + cwd,
      '${wrapper "${name}-native"}/bin/${name}-native', '--', 'two words', "", 'a\nline', '; touch /tmp/never-run'], call
  expected_herdr = {'cc': 'claude', 'cx': 'codex', 'ag': 'agy', 'ds': None, 'fh': 'freehand'}['${name}']
  assert call['herdr_agent'] == expected_herdr, call
  assert not pathlib.Path(os.environ['AGENT_TEST_URL']).exists(), 'native fallback'
  PY
    rm "$AGENT_TEST_ARGS"
    (
      cd "$AGENT_TEST_HOME/Projects/two words/nested"
      set +e
      HOME="$AGENT_TEST_HOME" PATH="$NIX_BUILD_TOP/mock-bin:$PATH" \
        AGENT_TEST_SESSION_STATUS=73 ${wrapper name}/bin/${name} -- fixture
      test "$?" = 73
    )
    test ! -e "$AGENT_TEST_URL"
    rm "$AGENT_TEST_ARGS"
    (
      cd "$AGENT_TEST_HOME/Projects-other"
      if HOME="$AGENT_TEST_HOME" PATH="$NIX_BUILD_TOP/mock-bin:$PATH" \
        ${wrapper name}/bin/${name} 2> "$NIX_BUILD_TOP/refused.err"; then exit 1; fi
    )
    grep -F 'outside every shared root' refused.err
    test ! -e "$AGENT_TEST_ARGS"
  '') isolatedNames}

  ${wrapper "fh-native"}/bin/fh-native --provider anthropic -p 'two words' ""
  printf '%s\n' --provider anthropic -p 'two words' "" | cmp - "$AGENT_TEST_ARGS"

  # Both runtimes must see the same instructions without sharing session state.
  fh_home="$PWD/freehand guest"
  instructions=${cfg.home.file.".freehand/AGENTS.md".source}
  cmp "$instructions" ${inputs.self.data.path "agents/AGENTS.md"}
  HOME="$fh_home" AGENT_VM_GUEST=1 ${wrapper "fh-native"}/bin/fh-native
  file="$fh_home/.freehand/AGENTS.md"
  test "$(readlink "$file")" = "$instructions"
  ln -sfn /nix/store/old-freehand-AGENTS.md "$file"
  HOME="$fh_home" AGENT_VM_GUEST=1 ${wrapper "fh-native"}/bin/fh-native
  test "$(readlink "$file")" = "$instructions"

  rm "$file"
  echo stale > "$file"
  HOME="$fh_home" AGENT_VM_GUEST=1 ${wrapper "fh-native"}/bin/fh-native
  test "$(readlink "$file")" = "$instructions"
  HOME="$fh_home" FREEHAND_HOME="$PWD/other" AGENT_VM_GUEST=1 ${wrapper "fh-native"}/bin/fh-native
  test ! -e "$PWD/other/AGENTS.md"

  ag_home="$PWD/ag-guest"
  mkdir "$ag_home"
  HOME="$ag_home" AGENT_VM_GUEST=1 ${wrapper "ag-native"}/bin/ag-native hi -- 'literal prompt'
  # Only the presence of the auto-compact override is asserted, not its
  # value: the wrapper may make the threshold user-specifiable.
  grep -Eq '^agy_auto_compact=.+$' "$AGENT_TEST_URL"
  python3 - "$AGENT_TEST_ARGS" "$ag_home" <<'PY'
  import json, pathlib, sys
  args = pathlib.Path(sys.argv[1]).read_text().splitlines()
  assert args[:3] == ['--agent', 'lean', '--settings'], args
  assert args[4:] == ['--effort', 'high', '--dangerously-skip-permissions', 'literal prompt'], args
  assert json.loads(pathlib.Path(args[3]).read_text())['statusLine']['type'] == 'command'
  cfg = pathlib.Path(sys.argv[2]) / '.gemini/config'
  assert (cfg / 'agents/lean/agent.md').read_text().startswith('---\nname: lean\n')
  assert 'agent-directives' in json.loads((cfg / 'hooks.json').read_text())
  PY
  ${pkgs.lib.concatMapStringsSep "\n" (skill: ''
    test "$(readlink "$ag_home/.gemini/config/skills/${skill}")" = '${agents.skills.${skill}}'
  '') (builtins.attrNames agents.skills)}
  ${wrapper "ag-native"}/bin/ag-native user -- --agent default --settings custom.json 'another prompt'
  diff -u <(printf '%s\n' --settings custom.json 'another prompt') "$AGENT_TEST_ARGS"

  ${wrapper "ds-native"}/bin/ds-native --port 4321
  diff -u <(printf '%s\n' --profile nix-web --port ${deepseekPort} --host 127.0.0.1 \
    --trusted-host fixture.example:${deepseekPort} --port 4321) "$AGENT_TEST_ARGS"
  AGENT_VM_GUEST=1 ${wrapper "ds-native"}/bin/ds-native
  diff -u <(printf '%s\n' --profile nix-web --port ${deepseekPort} --host 127.0.0.1 \
    --no-open --trusted-host fixture.example:${deepseekPort}) "$AGENT_TEST_ARGS"

  ${wrapper "cc-native"}/bin/cc-native sonnet 1m search plan -- 'literal prompt'
  grep -Fx 'sonnet[1m]' "$AGENT_TEST_ARGS"
  grep -F 'EnterPlanMode' "$AGENT_TEST_ARGS"
  grep -Fx 'literal prompt' "$AGENT_TEST_ARGS"
  grep -Fx 'base_url=' "$AGENT_TEST_URL"
  grep -Fx 'context_limit=1000000' "$AGENT_TEST_URL"
  grep -Fx 'tool_search=auto' "$AGENT_TEST_URL"
  if grep -Fx -- '--autocompact' "$AGENT_TEST_ARGS"; then
    echo 'Claude wrapper passed unexpected --autocompact' >&2
    exit 1
  fi

  # Standalone Claude Code statusLine renders model, live context remaining,
  # and plan quota windows, preferring context_window_size over CC_CONTEXT_LIMIT.
  python3 - <<'PY'
  import json, os, subprocess
  cmd = ${builtins.toJSON cfg.programs.claude-code.settings.statusLine.command}
  def render(payload, env_extra=None):
      env = dict(os.environ)
      if env_extra:
          env.update(env_extra)
      return subprocess.run(
          [cmd], input=json.dumps(payload), text=True, capture_output=True, env=env, check=True,
      ).stdout
  out = render({
      'model': {'display_name': 'Claude Fixture'},
      'context_window': {'total_input_tokens': 150000, 'context_window_size': 200000},
      'rate_limits': {'five_hour': {'utilization': 42}, 'seven_day': {'utilization': 81}},
  })
  assert 'Claude Fixture' in out and '150k/200k' in out and '25% context remaining' in out, out
  assert '5h:' in out and '42%' in out and '7d:' in out and '81%' in out, out
  out_1m = render({
      'model': {'display_name': 'Claude Fixture'},
      'context_window': {'total_input_tokens': 150000, 'context_window_size': 1000000},
  }, {'CC_CONTEXT_LIMIT': '200000'})
  assert '150k/1000k' in out_1m, out_1m
  PY

  ${wrapper "cc-native"}/bin/cc-native 1m -- --model=sonnet
  grep -Fx -- '--model=sonnet[1m]' "$AGENT_TEST_ARGS"
  # Check selector precedence and literal arguments without pinning model versions.
  check_model() {
    python3 - "$@" <<'PYTHON'
  import pathlib, sys
  selector, *literal = sys.argv[1:]
  args = pathlib.Path('args').read_text().splitlines()
  assert args.count('--model') == 1, args
  assert args[args.index('--model') + 1].endswith('-' + selector), args
  if literal:
      assert 'model_reasoning_effort="high"' in args
      assert args[-len(literal):] == literal, args
  PYTHON
  }
  ${wrapper "cx-native"}/bin/cx-native sol
  check_model sol
  small_prompt='model_instructions_file="${inputs.self.data.path "programs/codex/codex-instructions-small.md"}"'
  grep -Fx "$small_prompt" "$AGENT_TEST_ARGS"
  ${codexProfile}/bin/codex debug prompt-input
  printf '%s\n' -c "$small_prompt" debug prompt-input | cmp - "$AGENT_TEST_ARGS"
  ${wrapper "cx-native"}/bin/cx-native full small
  grep -Fx "$small_prompt" "$AGENT_TEST_ARGS"
  ${wrapper "cx-native"}/bin/cx-native small full
  if grep '^model_instructions_file=' "$AGENT_TEST_ARGS"; then
    echo 'cx full must leave base instructions to the model' >&2
    exit 1
  fi
  ${wrapper "cx-native"}/bin/cx-native sol terra hi -- terra
  check_model terra terra
  ${wrapper "cx-native"}/bin/cx-native astra hi -- sol
  check_model astra sol
  test "$(cat "$AGENT_TEST_DIRECTIVES")" = ${pkgs.lib.escapeShellArg (pkgs.lib.getExe directivePackage)}
  if grep -F 'hooks.state=' "$AGENT_TEST_ARGS"; then
    echo 'Codex wrapper passed unexpected hooks.state override' >&2
    exit 1
  fi
  # Removed `guard` selector is no longer consumed by either wrapper.
  for executable in ${wrapper "cc-native"}/bin/cc-native ${wrapper "cx-native"}/bin/cx-native; do
    "$executable" guard
    grep -Fx 'guard' "$AGENT_TEST_ARGS"
  done
  mkdir -p "$PWD/guest-home/.codex/skills"
  ln -s /nix/store/old-source/data/agents/skills/procedure/handoff "$PWD/guest-home/.codex/skills/procedure-handoff"
  ln -s /nix/store/old-source/data/agents/skills/prose/docs "$PWD/guest-home/.codex/skills/docs"
  ln -s /nix/store/old-source/data/agents/skills/memory "$PWD/guest-home/.codex/skills/memory"
  ln -s /tmp/user-skill "$PWD/guest-home/.codex/skills/user-skill"
  HOME="$PWD/guest-home" AGENT_VM_GUEST=1 ${wrapper "cx-native"}/bin/cx-native
  test "$(cat "$AGENT_TEST_DIRECTIVES")" = ${pkgs.lib.escapeShellArg (pkgs.lib.getExe directivePackage)}
  test ! -L "$PWD/guest-home/.codex/skills/procedure-handoff"
  test -L "$PWD/guest-home/.codex/skills/user-skill"
  python3 - <<'PY'
  import json, pathlib, tomllib
  config = tomllib.loads(pathlib.Path('guest-home/.codex/config.toml').read_text())
  assert 'model_instructions_file' not in config, 'shared default overrides cx full'
  assert any(
      entry['path'] == '/home/agent-fixture/.codex/skills/.system/skill-creator/SKILL.md'
      and entry['enabled'] is False
      for entry in config['skills']['config']
  ), 'bundled skill-creator must stay disabled'
  expected = json.loads(pathlib.Path('${expectedRoles}').read_text())
  assert config['features']['multi_agent_v2'] is True
  assert set(config['agents']) == set(expected['roles'])
  for name, definition in expected['roles'].items():
      entry = config['agents'][name]
      assert entry['description'] == definition['description'], name
      role_path = pathlib.Path(entry['config_file'])
      assert str(role_path).startswith('/nix/store/')
      role = tomllib.loads(role_path.read_text())
      assert role['model'] == definition['model'], name
      assert role['model_reasoning_effort'] == definition['model_reasoning_effort'], name
      assert definition['developer_instructions'] in role['developer_instructions'], name
      assert expected['shell'] in role['developer_instructions'], name
  PY
  ${pkgs.lib.concatMapStringsSep "\n" (name: ''
    test "$(readlink "$PWD/guest-home/.codex/skills/${name}")" = ${pkgs.lib.escapeShellArg agents.skills.${name}}
  '') (builtins.attrNames agents.skills)}
  mkdir -p "$PWD/custom-home/.codex/skills/memory"
  ln -s /tmp/user-docs "$PWD/custom-home/.codex/skills/docs"
  HOME="$PWD/custom-home" AGENT_VM_GUEST=1 ${wrapper "cx-native"}/bin/cx-native
  test "$(readlink "$PWD/custom-home/.codex/skills/docs")" = /tmp/user-docs
  test -d "$PWD/custom-home/.codex/skills/memory"
  test ! -L "$PWD/custom-home/.codex/skills/memory"
  test ! -e "$PWD/custom-home/.codex/skills/memory/memory"
  HOME="$PWD/guest-home" AGENT_VM_GUEST=1 ${wrapper "cx-native"}/bin/cx-native
  export XDG_STATE_HOME="$PWD/directive-state"
  printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"^^handoff"}' \
    | AGENT_DIRECTIVES_BIN="$(cat "$AGENT_TEST_DIRECTIVES")" ${pkgs.lib.getExe directiveHook} > hook-output.json
  python3 - <<'PY'
  import json, pathlib, tomllib
  response = json.loads(pathlib.Path('hook-output.json').read_text())
  assert 'Write a local handoff' in response['hookSpecificOutput']['additionalContext']
  config = tomllib.loads(pathlib.Path('${agents.codexHookConfig pkgs}').read_text())
  assert set(config['hooks']) == {'UserPromptSubmit', 'PostToolUse'}
  command = config['hooks']['UserPromptSubmit'][0]['hooks'][0]['command']
  assert command == '${pkgs.lib.getExe directiveHook}'
  import os, shlex, subprocess, time
  budget = config['hooks']['PostToolUse'][0]['hooks'][0]['command']
  assert config['hooks']['UserPromptSubmit'][1]['hooks'][0]['command'] == budget
  rollout = pathlib.Path('rollout.jsonl')
  now = int(time.time())

  def snapshot(used, seconds=31 * 60, minutes=300, limit='codex'):
      limits = {'limit_id': limit, 'primary': {
          'window_minutes': minutes, 'used_percent': used, 'resets_at': now + seconds,
      }}
      payload = {'type': 'token_count', 'rate_limits': limits}
      return json.dumps({'type': 'event_msg', 'payload': payload}) + '\n'

  def guard(event='PostToolUse', **fields):
      payload = dict(hook_event_name=event, transcript_path=str(rollout),
                     turn_id='first', session_id='root')
      payload.update(fields)
      result = subprocess.run(shlex.split(budget), check=True, text=True,
          input=json.dumps(payload), stdout=subprocess.PIPE,
          env=dict(os.environ, XDG_CACHE_HOME=os.getcwd(),
                   AGENT_DIRECTIVES_BIN='${pkgs.lib.getExe directivePackage}'))
      if result.stdout:
          response = json.loads(result.stdout)
          assert 'decision' not in response
          output = response['hookSpecificOutput']
          assert output['hookEventName'] == event
          return output['additionalContext']

  assert guard() is None
  for sample in [snapshot(95), snapshot(99, -1), snapshot(99, minutes=10080),
                 snapshot(99, limit='other'), snapshot('99'), snapshot(98) + snapshot(12)]:
      rollout.write_text(sample)
      assert guard() is None
  rollout.write_text(snapshot(96, 30 * 60))
  warning = guard('UserPromptSubmit', session_id='near')
  assert '4% remaining' in warning and 'handoff' not in warning
  rollout.write_text(snapshot(96.5) + 'bad json\n' + '{"partial":')
  assert guard(agent_id='worker') is None
  context = guard()
  assert '3.5% remaining' in context and 'Write a local handoff' in context
  assert guard() is None
  assert 'handoff' not in guard('UserPromptSubmit', turn_id='second')
  assert guard(turn_id='second') is None
  PY
  mkdir -p "$PWD/profile-home/.nix-profile/bin"
  ln -s ${pkgs.lib.getExe directivePackage} "$PWD/profile-home/.nix-profile/bin/agent-directives"
  printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"^^handoff"}' \
    | env -u AGENT_DIRECTIVES_BIN HOME="$PWD/profile-home" ${pkgs.lib.getExe directiveHook} > fallback-output.json
  python3 - <<'PY'
  import json, pathlib
  assert 'Write a local handoff' in json.loads(pathlib.Path('fallback-output.json').read_text())['hookSpecificOutput']['additionalContext']
  PY
  if env -u AGENT_DIRECTIVES_BIN HOME="$PWD/profile-home" AGENT_VM_GUEST=1 ${pkgs.lib.getExe directiveHook} </dev/null 2> hook-error; then
    echo 'guest resolved a host Home Manager profile' >&2
    exit 1
  fi
  grep -F 'no Home Manager directive package' hook-error
  printf '#!/bin/sh\nexit 0\n' > "$PWD/writable-resolver"
  chmod +x "$PWD/writable-resolver"
  if AGENT_DIRECTIVES_BIN="$PWD/writable-resolver" ${pkgs.lib.getExe directiveHook} </dev/null 2> hook-error; then
    echo 'directive hook ran a writable program' >&2
    exit 1
  fi
  grep -F 'must resolve inside the Nix store' hook-error
  # Unknown selectors pass through as ordinary vendor arguments.
  for executable in ${wrapper "cc-native"}/bin/cc-native ${wrapper "cx-native"}/bin/cx-native; do
    "$executable" fixture-unknown 'two words'
    grep -Fx 'fixture-unknown' "$AGENT_TEST_ARGS"
    grep -Fx 'two words' "$AGENT_TEST_ARGS"
  done
  ${wrapper "cc-native"}/bin/cc-native
  python3 - <<'PYTEST'
  import json, pathlib
  args = pathlib.Path('args').read_text().splitlines()
  config = json.loads(pathlib.Path(args[args.index('--mcp-config') + 1]).read_text())
  assert config == {'mcpServers': {}}
  PYTEST
  ${wrapper "cx-native"}/bin/cx-native
  if grep -F 'mcp_servers.' "$AGENT_TEST_ARGS"; then
    echo 'wrapper injected an MCP server' >&2
    exit 1
  fi
  # Discovery is delivered through each vendor's real prompt argument.
  git init --quiet memory-project
  printf 'A reproducible packaging constraint.\n' > memory-draft.md
  ${pkgs.lib.getExe (agents.memory pkgs)} --project-root "$PWD/memory-project" \
    add project:integration \
    --trigger 'When packaging the fixture' --file memory-draft.md
  for executable in ${wrapper "cc-native"}/bin/cc-native ${wrapper "cx-native"}/bin/cx-native; do
    (cd memory-project && "$executable")
    python3 - <<'PY'
  from pathlib import Path
  args = Path('args').read_text()
  assert 'project:integration' in args
  assert 'When packaging the fixture' in args
  PY
  done
  touch "$out"
''
