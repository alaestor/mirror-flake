#!/usr/bin/env bash
set -euo pipefail

ssh-keygen -q -t ed25519 -N '' -f /tmp/forgejo-ssh-key
jq -n --arg key "$(cat /tmp/forgejo-ssh-key.pub)" \
  '{title:"fixture-key",key:$key}' > /tmp/forgejo-key.json
curl --fail --silent --show-error --user fixture:fixture-password \
  --header 'Content-Type: application/json' \
  --data @/tmp/forgejo-key.json \
  http://127.0.0.1:3000/api/v1/user/keys | jq -e '.title == "fixture-key"' >/dev/null
test -s /srv/forgejo-data/state/.ssh/authorized_keys

export GIT_SSH_COMMAND='ssh -i /tmp/forgejo-ssh-key -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null'
remote=ssh://forgejo@127.0.0.1/fixture/workflow.git
git ls-remote "$remote" refs/heads/main | grep -q refs/heads/main
git clone "$remote" /tmp/forgejo-ssh-roundtrip
cd /tmp/forgejo-ssh-roundtrip
git config user.name Fixture
git config user.email fixture@example.test
repo=/srv/forgejo-data/state/repositories/fixture/workflow.git
sed -i '2i cat /proc/self/attr/current > /srv/forgejo-data/state/ssh-hook-label' \
  "$repo/hooks/pre-receive"
printf 'ssh push\n' >> README.md
git add README.md
git commit -m 'Exercise Forgejo SSH push'
git push "$remote" HEAD:main
test "$(git -c safe.directory=/srv/forgejo-data/state/repositories/fixture/workflow.git \
  -C /srv/forgejo-data/state/repositories/fixture/workflow.git rev-parse refs/heads/main)" = "$(git rev-parse HEAD)"
label=$(cat /srv/forgejo-data/state/ssh-hook-label)
test "$label" = 'serve-forgejo-ssh (enforce)' || {
  printf 'unexpected SSH hook label: %s\n' "$label" >&2
  exit 1
}
