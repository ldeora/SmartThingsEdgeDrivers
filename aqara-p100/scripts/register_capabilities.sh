#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NS="oceancircle09600"
CAP_DIR="$ROOT/capabilities"
PRES_DIR="$ROOT/presentations"
VERIFY_ONLY=false
case "${1:-}" in
  "") ;;
  --verify-only) VERIFY_ONLY=true ;;
  *) echo "Usage: $0 [--verify-only]" >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || { echo "Usage: $0 [--verify-only]" >&2; exit 2; }

command -v smartthings >/dev/null || { echo "ERROR: SmartThings CLI not found." >&2; exit 127; }
command -v python3 >/dev/null || { echo "ERROR: Python 3 not found." >&2; exit 127; }

# Preflight the exact reviewed inventory before contacting the account.
python3 "$ROOT/scripts/compare_capabilities.py" --preflight "$ROOT"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

if ! smartthings capabilities:namespaces >"$tmp/namespaces" ||
   ! grep -Eq '(^|[^[:alnum:]_])oceancircle09600([^[:alnum:]_]|$)' "$tmp/namespaces"; then
  echo "ERROR: namespace $NS is not available to the current SmartThings CLI account." >&2
  exit 2
fi

# A failure is not proof of absence. Only the CLI's explicit HTTP 404
# diagnostic permits creation; all other errors stop (including verify-only).
lookup_or_create() {
  local kind="$1" id="$2" file="$3"
  local -a get create
  if [[ "$kind" == definition ]]; then
    get=(capabilities "$id" 1 -j)
    create=(capabilities:create --namespace "$NS" -i "$file")
  else
    get=(capabilities:presentation "$id" 1 -j)
    create=(capabilities:presentation:create "$id" 1 -i "$file")
  fi
  echo "Checking $kind $id version 1"
  if ! smartthings "${get[@]}" >"$tmp/readback.json" 2>"$tmp/error"; then
    if ! grep -Eq 'Request failed with status code 404([:[:space:]]|$)' "$tmp/error"; then
      echo "ERROR: lookup failed for $id ($kind); no create attempted. Inspect CLI lookup locally." >&2
      return 1
    fi
    if "$VERIFY_ONLY"; then
      echo "ERROR: $id ($kind) absent (HTTP 404); verify-only makes no changes. Register missing resources first." >&2
      return 1
    fi
    echo "  absent (HTTP 404); creating once"
    smartthings "${create[@]}"
    smartthings "${get[@]}" >"$tmp/readback.json"
  fi
  python3 "$ROOT/scripts/compare_capabilities.py" "$kind" "$id" "$file" "$tmp/readback.json"
}

for file in "$CAP_DIR"/*.json; do
  base="$(basename "$file" .json)"
  lookup_or_create definition "$NS.$base" "$file"
done
for file in "$PRES_DIR"/*.json; do
  base="$(basename "$file" .json)"
  lookup_or_create presentation "$NS.$base" "$file"
done

echo "All six capability definitions and presentations match the reviewed contracts."
echo "Existing resources were not overwritten. G4a additionally requires private package/install."
