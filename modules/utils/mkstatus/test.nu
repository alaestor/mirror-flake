use std/assert

def main [script: path, template: path] {
  let fixture = (mktemp --directory)
  mkdir ($fixture | path join "modules" "nested")
  let todo = ("TO" + "DO")
  let warn = ("WA" + "RN")
  let note = ("NO" + "TE")
  ($"# ($todo)" + "(secrets): see [credential guidance](docs/credentials.md)\nvalue = true; # " + $warn + "(security): accepted risk\n# " + $note + "(architecture): intentional design\n# " + $note + "(empty)\n# ordinary comment\n") | save ($fixture | path join "modules" "sample.nix")
  $"// ($todo): nested task\nlet text = \"($todo): not a comment\";\nlet x = 1; ($note) = 2;\nlet y = a * ($note) + 1;\n/*\n * ($todo)\(block\): block continuation\n */\n" | save ($fixture | path join "modules" "nested" "sample.js")
  $"-- ($note)\(sql\): SQL comment\n" | save ($fixture | path join "modules" "nested" "sample.sql")
  [
    'See https://todo.example.org for the issue tracker.'
    'See https://TODO:8080/status for details.'
    '# NOTEWORTHY is not an annotation.'
    '# WARNING is not an annotation.'
    '# note that ordinary prose is not an annotation.'
    '# Note: title case prose is not an annotation.'
    "Use `memory resolve <id> <review-id> --note '...'`."
    "Use `tool --NOTE 'uppercase flag'`."
    'See [details](#NOTE) and **NOTE**: emphasis.'
    $"# ($note)\(documentation\): annotation in ordinary Markdown"
    $"<!-- ($note)\(html\): HTML comment -->"
  ] | str join (char newline) | save ($fixture | path join "prose.md")
  for name in ["README" "README.md" "readme.md" "ReadMe.rst" "modules/nested/README.md"] {
    $"# ($todo): copied annotation must be ignored\n" | save ($fixture | path join $name)
  }
  ^git -C $fixture init --quiet
  ^git -C $fixture config user.email "test@example.com"
  ^git -C $fixture config user.name "mkstatus test"
  ^git -C $fixture add .
  ^git -C $fixture -c commit.gpgsign=false commit --quiet -m "fixture"
  ^git -C $fixture remote add origin "git@codeberg.org:example/fixture.git"
  let output = ($fixture | path join "status.json")

  ^nu $script --template $template --root $fixture --format json --output $output
  let report = (open $output)
  let revision = (^git -C $fixture rev-parse HEAD | str trim)
  assert equal ($report.annotations | length) 9
  assert equal $report.repository "https://codeberg.org/example/fixture"
  assert equal $report.revision $revision
  assert ($report.generatedAt | str starts-with "20")
  assert equal ($report.annotations | get marker | sort) ["NOTE" "NOTE" "NOTE" "NOTE" "NOTE" "TODO" "TODO" "TODO" "WARN"]
  assert equal ($report.annotations | get scope | sort) ["architecture" "block" "documentation" "empty" "html" "secrets" "security" "sql" "unscoped"]
  assert equal ($report.annotations | where scope == "documentation" | first | get file) "prose.md"
  assert equal ($report.annotations | where scope == "html" | first | get message) "HTML comment"
  assert equal ($report.annotations | where scope == "sql" | first | get message) "SQL comment"
  assert equal ($report.annotations | where scope == "block" | first | get message) "block continuation"
  assert equal ($report.annotations | where scope == "empty" | first | get message) ""
  assert equal ($report.annotations | where scope == "unscoped" | first | get directory) "modules/nested"
  assert equal ($report.annotations | where scope == "secrets" | first | get message) "see [credential guidance](docs/credentials.md)"

  # Exercise HTML generation, not the template's variable names. Comment
  # text must survive JSON decoding without closing its enclosing script,
  # and inline code / links must render safely into the report DOM.
  let hostile = '</script><script>alert("fixture")</script> & <tag>'
  [
    $"# ($todo)\(web\): ($hostile)"
    $"# ($note)\(code\): consider `systemd-boot.enable = true;` and `efi.canTouchEfiVariables = true;`"
    $"# ($note)\(code\): wrap ``code with `tick` inside`` and `` ` ``"
    $"# ($note)\(code\): ignore `[not a link]\(https://example.com\)` inside code"
    $"# ($note)\(code\): render [`age-plugin-yubikey`]\(https://example.com/yubikey\)"
    $"# ($note)\(code\): keep it`s and `` literal"
    $"# ($note)\(code\): escape `<img src=x onerror=alert\(1\)>` and [bad]\(javascript:alert\(1\)\)"
  ] | str join (char newline) | save ($fixture | path join "modules" "hostile.nix")
  let htmlOutput = ($fixture | path join "status.html")
  ^nu $script --template $template --root $fixture --group directory --output $htmlOutput
  let html = (open --raw $htmlOutput)
  assert not ($html | str contains '__STATUS_DATA__')
  assert not ($html | str contains $hostile)
  let embedded = ($html | parse --regex '(?s)<script id="status-data" type="application/json">(?<data>.*?)</script>' | first | get data | from json)
  assert equal $embedded.defaultGroup "directory"
  assert equal $embedded.repository $report.repository
  assert equal ($embedded.annotations | where scope == "web" | first | get message) $hostile

  let scriptBody = ($html | parse --regex '(?s)<script>\s*(?<body>.*?)\s*</script>' | first | get body)
  let statusJson = ($html | parse --regex '(?s)<script id="status-data" type="application/json">(?<data>.*?)</script>' | first | get data)
  let harness = ($fixture | path join "render-check.js")
  let jsParts = [
    'const elements = {};'
    'const makeEl = (id, defaults = {}) => (elements[id] = { id, value: "", textContent: "", innerHTML: "", title: "", hidden: false, disabled: false, listeners: {}, classList: { toggle() {} }, add() {}, focus() {}, select() {}, removeAttribute(name) { delete this[name]; }, addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }, ...defaults });'
    ('makeEl("status-data", { textContent: ' + ($statusJson | to json) + ' });')
    'makeEl("links", { value: "remote" });'
    'globalThis.Option = function(text, value) { this.text = text; this.value = value; };'
    'globalThis.URL = function(input) { const m = String(input).match(/^([a-z][a-z0-9+.-]*:)\/\/([^/\s]+)(.*)$/i); if (!m) throw new Error("bad url"); this.protocol = m[1].toLowerCase(); this.href = input; };'
    'globalThis.document = { getElementById: id => elements[id] || makeEl(id) };'
    $scriptBody
    'const initialHref = elements["repository-link"].href;'
    'elements.repository.value = "ssh://forgejo@git.0x04.cc:38502/alaestor/flake.git";'
    'elements.repository.listeners.input.forEach(fn => fn());'
    'const editedHref = elements["repository-link"].href;'
    'elements.repository.value = "ssh://forgejo@git.0x04.cc:notaport/alaestor/flake.git";'
    'elements.repository.listeners.input.forEach(fn => fn());'
    'const invalidHref = elements["repository-link"].href ?? null;'
    'print(JSON.stringify({ report: elements.report.innerHTML, initialHref, editedHref, invalidHref }));'
  ]
  $jsParts | str join (char newline) | save $harness
  let rendered = (^qjs --std $harness | from json)
  assert equal $rendered.initialHref "https://codeberg.org/example/fixture"
  assert equal $rendered.editedHref "https://git.0x04.cc/alaestor/flake"
  assert equal $rendered.invalidHref null
  assert ($rendered.report | str contains 'consider <code>systemd-boot.enable = true;</code> and <code>efi.canTouchEfiVariables = true;</code>')
  assert ($rendered.report | str contains 'wrap <code>code with `tick` inside</code> and <code>`</code>')
  assert ($rendered.report | str contains 'ignore <code>[not a link](https://example.com)</code> inside code')
  assert ($rendered.report | str contains 'render <a href="https://example.com/yubikey"><code>age-plugin-yubikey</code></a>')
  assert ($rendered.report | str contains 'keep it`s and `` literal')
  assert ($rendered.report | str contains 'escape <code>&lt;img src=x onerror=alert(1)&gt;</code> and [bad](javascript:alert(1))')
  assert not ($rendered.report | str contains '<img src=x')
  assert not ($rendered.report | str contains 'href="javascript:')

  let overridden = (^nu $script --template $template --root $fixture --format json --output $output --url "https://example.com/override" --rev "override" | complete)
  assert equal $overridden.exit_code 0
  assert ($overridden.stderr | str contains "links use revision override")
  let overriddenReport = (open $output)
  assert equal $overriddenReport.repository "https://example.com/override"
  assert equal $overriddenReport.revision "override"

  let urlCases = [
    {raw: "ssh://forgejo@git.0x04.cc:38502/alaestor/flake.git", expected: "https://git.0x04.cc/alaestor/flake"}
    {raw: "ssh://codeberg.org:2222/example/fixture.git/", expected: "https://codeberg.org/example/fixture"}
    {raw: "git+ssh://forgejo@git.0x04.cc:38502/alaestor/flake.git", expected: "https://git.0x04.cc/alaestor/flake"}
    {raw: "forgejo@git.0x04.cc:alaestor/flake.git", expected: "https://git.0x04.cc/alaestor/flake"}
    {raw: "ssh://forgejo@[2001:db8::1]:38502/alaestor/flake.git", expected: "https://[2001:db8::1]/alaestor/flake"}
    {raw: "https://example.com:8443/override.git/", expected: "https://example.com:8443/override"}
    {raw: "ssh://forgejo@git.0x04.cc:notaport/alaestor/flake.git", expected: "ssh://forgejo@git.0x04.cc:notaport/alaestor/flake"}
  ]
  for case in $urlCases {
    ^git -C $fixture remote set-url origin $case.raw
    ^nu $script --template $template --root $fixture --format json --output $output
    let normalized = (open $output)
    assert equal $normalized.repository $case.expected
  }

  ^nu $script --template $template --root $fixture --format json --output $output --url "ssh://forgejo@git.0x04.cc:38502/alaestor/flake.git"
  assert equal (open $output | get repository) "https://git.0x04.cc/alaestor/flake"

  let invalid = (^nu $script --template $template --root $fixture --format yaml --output $output | complete)
  assert ($invalid.exit_code != 0)
}
