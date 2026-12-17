#!/usr/bin/env bash
# The twelve version-1 resources were registered on 2026-12-13.
# This historical script name is retained for compatibility; read-only always.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NS="oceancircle09600"
case "${1:-}" in
  ""|--verify-only) ;;
  *) echo "Usage: $0 [--verify-only] (always read-only)" >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || { echo "Usage: $0 [--verify-only] (always read-only)" >&2; exit 2; }

command -v smartthings >/dev/null || { echo "ERROR: SmartThings CLI not found." >&2; exit 127; }
command -v python3 >/dev/null || { echo "ERROR: Python 3 not found." >&2; exit 127; }

python3 "$ROOT/scripts/compare_capabilities.py" --preflight "$ROOT"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

if ! smartthings capabilities:namespaces >"$tmp/namespaces" ||
   ! grep -Eq '(^|[^[:alnum:]_])oceancircle09600([^[:alnum:]_]|$)' "$tmp/namespaces"; then
  echo "ERROR: namespace $NS is not available to the current SmartThings CLI account." >&2
  exit 2
fi

# A namespace list omitted a verified existing ID; direct reads are the
# only contract evidence. No lookup result can cause any account mutation.
verify() {
  local kind="$1" id="$2" file="$3" command
  case "$kind" in
    definition) command=capabilities ;;
    presentation) command=capabilities:presentation ;;
    *) return 2 ;;
  esac
  echo "Checking $kind $id version 1 (read-only)"
  if ! smartthings "$command" "$id" --capability-version 1 -j >"$tmp/readback.json" 2>"$tmp/error"; then
    echo "ERROR: $kind readback failed for $id; no account changes made. Inspect CLI locally; retry readback only." >&2
    return 1
  fi
  python3 "$ROOT/scripts/compare_capabilities.py" "$kind" "$id" "$file" "$tmp/readback.json"
}

for file in "$ROOT"/capabilities/*.json; do
  base="$(basename "$file" .json)"
  verify definition "$NS.$base" "$file"
done
for file in "$ROOT"/presentations/*.json; do
  base="$(basename "$file" .json)"
  verify presentation "$NS.$base" "$file"
done

echo "All six capability definitions and presentations match the reviewed contracts."
echo "Read-only verification complete; no account resources created or modified. G4a additionally requires private package/install."
