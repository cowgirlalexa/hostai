#!/usr/bin/env bash
# Non-root, no-package-change smoke tests.
set -Eeuo pipefail
HERE="$(cd -- "$(dirname -- "$0")/.." && pwd)"
for path in "$HERE/install.sh" "$HERE"/lib/*.sh "$HERE"/bin/*; do
  bash -n "$path"
  printf 'syntax OK: %s\n' "$path"
done
bash "$HERE/install.sh" --help | grep -F 'HostAI v2.0.0-dev'
if grep -Eq 'apt(-get)? (purge|remove)|/please-remove-proxmox-ve' "$HERE"/lib/*.sh; then
  echo 'Review destructive package-manager operation in source!' >&2; exit 1
fi
echo 'HostAI v2 syntax and help smoke tests passed.'
