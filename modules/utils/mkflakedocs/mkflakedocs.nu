def main [--include-root] {
    # Extract documentation strings from /** ... */ comment blocks
    def extract-docs [file: path] {
        let content = (open $file)
        # Start at a line's first nonblank token, not an AppArmor path glob.
        let raw_docs = ($content | parse --regex '(?ms)^[ \t]*/\*\*(\s.*?)\*/' | get capture0)

        # Trim each line
        $raw_docs | each {|doc|
            $doc | split row "\n" | each {|line| $line | str trim} | str join "\n" | str trim
        }
    }

    # Let Git apply ignore rules, including local and global excludes.
    let discovery = (^git ls-files --cached --others --exclude-standard -z -- '*.nix' | complete)
    if $discovery.exit_code != 0 {
        error make {msg: $"Cannot discover Nix files: ($discovery.stderr | str trim)"}
    }
    let files = ($discovery.stdout | split row (char nul) | where {|f|
        ($f | is-not-empty) and (($f | path type) == "file")
    } | sort | uniq)
    mut dirs = ($files | path dirname | uniq)

    # Omit PWD unless `--include-root` was passed
    if not $include_root {
        $dirs = ($dirs | where {|d| ($d | path expand) != ($env.PWD | path expand) })
    }

    # Process each directory - only document .nix files at that depth
    # Returns list of relative paths to created README files
    $dirs | each {|dir|
        let readme_path = [$dir "README.md"] | path join
        if ($readme_path | path exists) and (open --raw $readme_path | str starts-with "<!-- mkflakedocs: skip -->") {
            return null
        }

        # Reuse the filtered list so ignored siblings cannot slip back in.
        let nix_files = ($files | where {|f| ($f | path dirname) == $dir })

        # Extract docs for each file and add filename header
        let sections = (
            $nix_files
            | each {|f|
                let docs = (extract-docs $f)
                if ($docs | is-empty) {
                    null
                } else {
                    let header = $"## ($f | path parse | get stem)"
                    let content = $docs | str join "\n\n"
                    $"($header)\n\n($content)"
                }
            }
            | compact
        )

        # Join all sections
        let full_doc = $sections | str join "\n\n"

        # Write README.md only if there's content
        if ($full_doc | is-not-empty) {
            $full_doc + "\n" | save -f $readme_path
            # Return relative path
            $readme_path | path expand | path relative-to $env.PWD
        } else {
            null
        }
    } | compact
}
