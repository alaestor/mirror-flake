def html-safe-json [] {
  to json
  | str replace --all '&' '\u0026'
  | str replace --all '<' '\u003c'
  | str replace --all '>' '\u003e'
}

def repository-root [requested: path] {
  let expanded = ($requested | path expand)
  let discovered = (^git -C $expanded rev-parse --show-toplevel | complete)
  if $discovered.exit_code == 0 {
    $discovered.stdout | str trim
  } else {
    $expanded
  }
}

def repository-revision [root: path] {
  let result = (^git -C $root rev-parse HEAD | complete)
  if $result.exit_code == 0 {
    $result.stdout | str trim
  } else {
    null
  }
}

def normalize-repository-url [url: string] {
  let trimmed = ($url | str trim)
  let sshUrl = ($trimmed | parse --regex '^(?:(?i:git\+ssh|ssh(?:\+git)?))://(?:[^/@]+@)?(?<host>\[[^\]]+\]|[^:/@]+)(?::\d+)?/+(?<path>.+)$')
  let scpUrl = ($trimmed | parse --regex '^[^:/\s@]+@(?<host>\[[^\]]+\]|[^:/\s@]+):/*(?<path>.+)$')
  let web = if ($sshUrl | is-not-empty) {
    let match = ($sshUrl | first)
    $"https://($match.host)/($match.path)"
  } else if ($scpUrl | is-not-empty) {
    let match = ($scpUrl | first)
    $"https://($match.host)/($match.path)"
  } else {
    $trimmed
  }
  $web | str trim --right --char '/' | str replace --regex '\.git$' ''
}

def repository-origin [root: path] {
  let result = (^git -C $root remote get-url origin | complete)
  if $result.exit_code == 0 {
    $result.stdout | str trim
  } else {
    null
  }
}

def print-link-warnings [root: path, revision: string] {
  let head = (repository-revision $root)
  if $head != null and $revision != $head {
    print --stderr $"warning: links use revision ($revision), but annotations were scanned from HEAD ($head)"
  }

  let dirty = (^git -C $root status --porcelain | complete)
  if $dirty.exit_code == 0 and ($dirty.stdout | str trim | is-not-empty) {
    print --stderr "warning: the working tree has uncommitted changes; remote links may not match annotations"
  }

  let unpushed = (^git -C $root rev-list --count '@{upstream}..HEAD' | complete)
  if $unpushed.exit_code == 0 and ($unpushed.stdout | str trim) != "0" {
    print --stderr $"warning: HEAD has ($unpushed.stdout | str trim) unpushed commit\(s\); remote links may not resolve yet"
  }
}

def find-closing-backticks [chars: list<string>, from: int, count: int] {
  let len = ($chars | length)
  mut pos = $from
  while $pos < $len {
    if ($chars | get $pos) == '`' {
      mut end = $pos
      while $end < $len and ($chars | get $end) == '`' {
        $end = $end + 1
      }
      if ($end - $pos) == $count {
        return $pos
      }
      $pos = $end
    } else {
      $pos = $pos + 1
    }
  }
  -1
}

def extract-tags [message: string] {
  if not ($message | str contains "#") {
    return []
  }

  let chars = ($message | split chars)
  let len = ($chars | length)
  mut tags = []
  mut i = 0

  while $i < $len {
    let ch = ($chars | get $i)
    if $ch == '`' {
      mut end = $i
      while $end < $len and ($chars | get $end) == '`' {
        $end = $end + 1
      }
      let count = $end - $i
      let close = (find-closing-backticks $chars $end $count)
      $i = if $close != -1 { $close + $count } else { $end }
    } else if $ch == '\' and ($i + 1) < $len and ($chars | get ($i + 1)) == '#' {
      $i = $i + 2
    } else if $ch == '[' {
      let rest = ($chars | slice $i.. | str join)
      let link = ($rest | parse --regex '^(?<full>\[[^\]]+\]\([^()\s]+\))')
      if ($link | is-not-empty) {
        $i = $i + ($link | first | get full | split chars | length)
      } else {
        $i = $i + 1
      }
    } else if $ch == '#' {
      let atStart = ($i == 0) or (($chars | get ($i - 1)) in [' ' "\t" '('])
      if $atStart {
        let rest = ($chars | slice $i.. | str join)
        let matched = ($rest | parse --regex '^(?<full>#(?<tag>[A-Za-z](?:[A-Za-z0-9._-]*[A-Za-z0-9])?))')
        if ($matched | is-not-empty) {
          let hit = ($matched | first)
          let end = $i + ($hit.full | split chars | length)
          let atEnd = ($end == $len) or (($chars | get $end | parse --regex '^[A-Za-z0-9_/#-]$') | is-empty)
          if $atEnd {
            $tags = ($tags | append ($hit.tag | str uppercase))
            $i = $end
            continue
          }
        }
      }
      $i = $i + 1
    } else {
      $i = $i + 1
    }
  }

  $tags | sort | uniq
}

def scan [root: path] {
  let pattern = '(?:^[ \t]*\*[ \t]+|(?:^|[ \t])(?:#+|//+|--+[ \t]+|;+|/\*+|<!--)[ \t]*)(TODO|WARN|NOTE)(?:\(([A-Za-z0-9][A-Za-z0-9._-]*)\))?(?:(?:[ \t]*:[ \t]*|[ \t]+)(.*?))?[ \t]*(?:-->)?$'
  let result = (^rg --json --line-number --no-heading --color never --iglob '!readme' --iglob '!readme.*' $pattern $root | complete)
  if $result.exit_code not-in [0 1] {
    error make {msg: ($result.stderr | str trim)}
  }

  $result.stdout
  | lines
  | where {|line| $line | is-not-empty }
  | each {|line| $line | from json }
  | where type == "match"
  | each {|event|
      let line = ($event.data.lines.text | str replace --regex '\r?\n$' '')
      let matched = ($line | parse --regex $pattern | first)
      let absolute = ($event.data.path.text | path expand)
      let relative = ($absolute | path relative-to $root)
      let directory = ($relative | path dirname)
      let scope = ($matched.capture1 | default "" | str lowercase)
      let message = ($matched.capture2 | default "" | str trim)
      {
        marker: ($matched.capture0 | str uppercase)
        scope: (if ($scope | is-empty) { "unscoped" } else { $scope })
        tags: (extract-tags $message)
        message: $message
        file: $relative
        line: $event.data.line_number
        directory: (if $directory == "." { "root" } else { $directory })
      }
    }
  | sort-by file line
}

def main [
  --template: path
  --root: path = "."
  --output: path = "STATUS.html"
  --format: string = "html"
  --group: string = "scope"
  --url: string
  --rev: string
] {
  if $format not-in ["html" "json"] {
    error make {msg: $"unsupported format '($format)'; expected html or json"}
  }
  if $group not-in ["scope" "directory"] {
    error make {msg: $"unsupported group '($group)'; expected scope or directory"}
  }

  let root = (repository-root $root)
  let annotations = (scan $root)
  let rawRepository = ($url | default (repository-origin $root))
  let repository = if $rawRepository != null { normalize-repository-url $rawRepository } else { null }
  let revision = ($rev | default (repository-revision $root))
  if $revision != null {
    print-link-warnings $root $revision
  }
  let report = {
    title: "Repository status"
    generatedAt: (date now | format date "%Y-%m-%dT%H:%M:%S%z")
    defaultGroup: $group
    repository: $repository
    revision: $revision
    annotations: $annotations
  }

  if $format == "json" {
    $report | to json --indent 2 | save --force $output
  } else {
    let data = ($report | html-safe-json)
    open --raw $template
    | str replace '__STATUS_DATA__' $data
    | save --force $output
  }
  print $"Wrote ($output) with ($annotations | length) annotations."
}
