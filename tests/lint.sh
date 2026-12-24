#!/usr/bin/env bash
# Static checks and unit tests of the whole repository, run from digest-pinned images so local and
# CI results match.
set -euo pipefail

cd "$(dirname "$0")/.."
shellcheck=docker.io/koalaman/shellcheck:v0.11.0@sha256:61862eba1fcf09a484ebcc6feea46f1782532571a34ed51fedf90dd25f925a8d
hadolint=docker.io/hadolint/hadolint:v2.14.0@sha256:27086352fd5e1907ea2b934eb1023f217c5ae087992eb59fde121dce9c9ff21e
actionlint=docker.io/rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667
zizmor=ghcr.io/zizmorcore/zizmor:1.30.1@sha256:a2eb396d886c053073405c7a980f2139ba2248ec172243cfa3841e57196e8101

run() { docker run --rm --network none -v "$PWD:/repo:ro" -w /repo "$@"; }

for part in relay server; do
  docker compose --env-file /dev/null -f "$part/tests/compose.yml" config --quiet
  # DL3018: Alpine keeps only the newest package version, so a pinned one breaks the build.
  docker run --rm --network none -i "$hadolint" hadolint --ignore DL3018 - < "$part/Dockerfile"
  python3 "$part/tests/guard.py"
done
run "$shellcheck" scripts/*.sh tests/*.sh relay/tests/*.sh server/tests/*.sh
run --entrypoint /usr/local/bin/actionlint "$actionlint" -no-color
run "$zizmor" --offline --min-severity low .github/workflows
tests/promote-images.sh
echo 'lint passed'
