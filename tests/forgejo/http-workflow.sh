#!/usr/bin/env bash
set -euo pipefail

curl --fail --silent --show-error --user fixture:fixture-password \
  --header 'Content-Type: application/json' \
  --data '{"name":"workflow","private":true}' \
  http://127.0.0.1:3000/api/v1/user/repos | jq -e '.name == "workflow"' >/dev/null

repo=/srv/forgejo-data/state/repositories/fixture/workflow.git
test -x "$repo/hooks/pre-receive"
test -x "$repo/hooks/update"

remote=http://fixture:fixture-password@127.0.0.1:3000/fixture/workflow.git
git clone "$remote" /tmp/forgejo-workflow
cd /tmp/forgejo-workflow
git config user.name Fixture
git config user.email fixture@example.test
git lfs install --local
git lfs track '*.bin'
printf 'fixture lfs payload\n' > object.bin
printf 'fixture commit\n' > README.md
git add .gitattributes object.bin README.md
git commit -m 'Exercise Forgejo HTTP Git and LFS'
git push origin HEAD:main
test "$(git -c safe.directory="$repo" -C "$repo" rev-parse refs/heads/main)" = "$(git rev-parse HEAD)"

git clone "$remote" /tmp/forgejo-roundtrip
git -C /tmp/forgejo-roundtrip lfs install --local
git -C /tmp/forgejo-roundtrip lfs pull
test "$(cat /tmp/forgejo-roundtrip/object.bin)" = 'fixture lfs payload'
