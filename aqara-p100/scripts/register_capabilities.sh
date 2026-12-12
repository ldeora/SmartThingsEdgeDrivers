#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NS="oceancircle09600"
ORG_ID="${SMARTTHINGS_ORGANIZATION_ID:-}"

if [[ -z "$ORG_ID" ]]; then
  echo "ERROR: SMARTTHINGS_ORGANIZATION_ID is required." >&2
  echo "Run 'smartthings organizations' and use the ID owning namespace $NS." >&2
  exit 2
fi
command -v smartthings >/dev/null || { echo "ERROR: SmartThings CLI not found." >&2; exit 127; }

CAP_DIR="$ROOT/capabilities"
PRES_DIR="$ROOT/presentations"
shopt -s nullglob

for file in "$CAP_DIR"/*.json; do
  base="$(basename "$file" .json)"
  expected="$NS.$base"
  echo "Checking capability $expected"
  if smartthings capabilities "$expected" -O "$ORG_ID" >/dev/null 2>&1; then
    echo "  already exists; definition left unchanged"
  else
    smartthings capabilities:create -i "$file" -O "$ORG_ID"
  fi
done

for file in "$PRES_DIR"/*.json; do
  id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$file")"
  [[ "$id" == "$NS."* ]] || { echo "ERROR: unexpected presentation ID $id" >&2; exit 1; }
  echo "Updating presentation $id"
  if ! smartthings capabilities:presentation:update "$id" -i "$file" -O "$ORG_ID"; then
    echo "  no existing presentation; creating $id"
    smartthings capabilities:presentation:create "$id" 1 -i "$file" -O "$ORG_ID"
  fi
done

echo "Capability registration complete. Package aqara-p100/ only after reviewing the registered schemas."
