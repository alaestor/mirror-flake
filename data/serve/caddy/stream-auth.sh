set -eu
# Never source the input or forward arbitrary variables to the shared proxy.
input="$CREDENTIALS_DIRECTORY/stream"
output="$RUNTIME_DIRECTORY/viewer.env"
: > "$output"
export LC_ALL=C
pattern='^STREAM_HASH=([$]2[aby][$]1[0-4][$][./A-Za-z0-9]{53})$'

# Read through EOF, rejecting embedded NULs and all but one final newline.
if ! IFS= read -r -d '' contents < "$input" &&
    [[ ${contents%$'\n'} =~ $pattern ]]; then
    printf 'STREAM_BCRYPT=%s\nSTREAM_GATE=stream-login\n' "${BASH_REMATCH[1]}" > "$output"
else
    echo "Invalid stream bcrypt credential; viewer access disabled" >&2
fi
