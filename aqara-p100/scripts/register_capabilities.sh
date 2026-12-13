#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NS="oceancircle09600"
CAP_DIR="$ROOT/capabilities"
PRES_DIR="$ROOT/presentations"

command -v smartthings >/dev/null || { echo "ERROR: SmartThings CLI not found." >&2; exit 127; }
shopt -s nullglob

if ! smartthings capabilities:namespaces | grep -Fq "$NS"; then
  echo "ERROR: namespace $NS is not available to the current SmartThings CLI account." >&2
  echo "Check 'smartthings capabilities:namespaces' and stop; do not create under a default namespace." >&2
  exit 2
fi

for file in "$CAP_DIR"/*.json; do
  base="$(basename "$file" .json)"
  expected="$NS.$base"
  echo "Checking capability $expected"
  if smartthings capabilities "$expected" >/dev/null 2>&1; then
    echo "  already exists; definition left unchanged (inspect schema and consumers manually)"
  else
    smartthings capabilities:create --namespace "$NS" -i "$file"
    smartthings capabilities "$expected" >/dev/null
    echo "  created and verified $expected"
  fi
done

for file in "$PRES_DIR"/*.json; do
  id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$file")"
  [[ "$id" == "$NS."* ]] || { echo "ERROR: unexpected presentation ID $id" >&2; exit 1; }
  echo "Checking presentation $id version 1"
  if smartthings capabilities:presentation "$id" 1 >/dev/null 2>&1; then
    echo "  already exists; presentation left unchanged (inspect before any update)"
  else
    smartthings capabilities:presentation:create "$id" 1 -i "$file"
    smartthings capabilities:presentation "$id" 1 >/dev/null
    echo "  created and verified presentation $id"
  fi
done

echo "Capability registration complete. Existing resources were not overwritten."
echo "Package aqara-p100/ only after reviewing all registered schemas and presentations."
