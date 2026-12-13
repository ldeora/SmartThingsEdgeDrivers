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

# Definition absence comes only from a successful namespace-scoped inventory.
# A direct GET for an unregistered capability can return HTTP 403 in CLI 1.10.2.
# Never interpret a failed GET (including 403/404) as definition absence.
lookup_definition() {
  local id="$1" file="$2" state
  local -a get=(capabilities "$id" --capability-version 1 -j)
  echo "Checking definition $id version 1"
  if ! smartthings capabilities --namespace "$NS" -j >"$tmp/inventory.json" 2>"$tmp/error"; then
    echo "ERROR: namespace inventory failed; no create attempted. Inspect CLI locally." >&2
    return 1
  fi
  state="$(python3 "$ROOT/scripts/compare_capabilities.py" --inventory "$id" "$tmp/inventory.json")"
  case "$state" in
    absent)
      if "$VERIFY_ONLY"; then
        echo "ERROR: $id (definition) absent from namespace inventory; verify-only makes no changes." >&2
        return 1
      fi
      echo "  absent from namespace inventory; creating once"
      smartthings capabilities:create --namespace "$NS" -i "$file" -j
      ;;
    present) ;;
    *) echo "ERROR: unexpected inventory result; no create attempted." >&2; return 1 ;;
  esac
  if ! smartthings "${get[@]}" >"$tmp/readback.json" 2>"$tmp/error"; then
    echo "ERROR: definition readback failed for $id; stopping without further creates. Inspect CLI lookup locally." >&2
    return 1
  fi
  python3 "$ROOT/scripts/compare_capabilities.py" definition "$id" "$file" "$tmp/readback.json"
}

# A presentation is not listed by the definition inventory. Require explicit
# HTTP 404 from its own GET; do not treat 403 as missing.
lookup_presentation() {
  local id="$1" file="$2"
  local -a get=(capabilities:presentation "$id" --capability-version 1 -j)
  echo "Checking presentation $id version 1"
  if ! smartthings "${get[@]}" >"$tmp/readback.json" 2>"$tmp/error"; then
    if ! grep -Eq '^[[:space:]]*(Request to API failed with status 404|Request failed with status code 404)([[:space:]:]|$)' "$tmp/error"; then
      echo "ERROR: presentation lookup failed for $id; no create attempted. Inspect CLI lookup locally." >&2
      return 1
    fi
    if "$VERIFY_ONLY"; then
      echo "ERROR: $id (presentation) absent (HTTP 404); verify-only makes no changes." >&2
      return 1
    fi
    echo "  absent (HTTP 404); creating once"
    smartthings capabilities:presentation:create "$id" --capability-version 1 -i "$file" -j
    if ! smartthings "${get[@]}" >"$tmp/readback.json" 2>"$tmp/error"; then
      echo "ERROR: presentation readback failed for $id; stopping without further creates. Inspect CLI lookup locally." >&2
      return 1
    fi
  fi
  python3 "$ROOT/scripts/compare_capabilities.py" presentation "$id" "$file" "$tmp/readback.json"
}

for file in "$CAP_DIR"/*.json; do
  base="$(basename "$file" .json)"
  lookup_definition "$NS.$base" "$file"
done
for file in "$PRES_DIR"/*.json; do
  base="$(basename "$file" .json)"
  lookup_presentation "$NS.$base" "$file"
done

echo "All six capability definitions and presentations match the reviewed contracts."
echo "Existing resources were not overwritten. G4a additionally requires private package/install."
