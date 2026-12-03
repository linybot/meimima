#!/bin/bash
set -euo pipefail

# Fetch custom client configuration from the rustdesk-console API and compile
# it into the meimima client.
#
# Usage: fetch-custom-config.sh <backend-url> <build-token> <output-dir>
# Outputs:
#   <output-dir>/custom.txt       - signed custom.txt content
#   <output-dir>/public-key.txt   - base64 Ed25519 public key of the console
#   <output-dir>/logos/           - downloaded logo files
#
# meimima already ships the multi-node logic (linybot.top / rust.linybot.top,
# 20s host rolling, manual node pin), so unlike the rustdesk-generator this
# script only needs to inject the signed config and rewrite the verification
# public key.

BACKEND_URL="${1:?backend-url required}"
BUILD_TOKEN="${2:?build-token required}"
OUTPUT_DIR="${3:?output-dir required}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${GITHUB_WORKSPACE:-$(pwd)}"

# shellcheck source=console-curl.sh
. "${SCRIPT_DIR}/console-curl.sh"

mkdir -p "${OUTPUT_DIR}/logos"

CONFIG_RESPONSE=$(console_curl "${BACKEND_URL}/config")

CUSTOM_TXT=$(echo "${CONFIG_RESPONSE}" | python3 -c "import json,sys; sys.stdout.write(json.load(sys.stdin).get('customTxt',''))")
if [ -n "${CUSTOM_TXT}" ]; then
  echo -n "${CUSTOM_TXT}" > "${OUTPUT_DIR}/custom.txt"
  echo "custom.txt written (${#CUSTOM_TXT} bytes)"
else
  echo "No custom.txt content received"
  exit 1
fi

PUBLIC_KEY=$(echo "${CONFIG_RESPONSE}" | python3 -c "import json,sys; sys.stdout.write(json.load(sys.stdin).get('publicKey',''))")
if [ -n "${PUBLIC_KEY}" ]; then
  echo -n "${PUBLIC_KEY}" > "${OUTPUT_DIR}/public-key.txt"
  echo "Public key: ${PUBLIC_KEY}"
else
  echo "No public key received"
  exit 1
fi

LOGOS=$(echo "${CONFIG_RESPONSE}" | python3 -c "import json,sys; logos=json.load(sys.stdin).get('logos',[]); sys.stdout.write('\n'.join(logos))")
if [ -n "${LOGOS}" ]; then
  for LOGO in ${LOGOS}; do
    console_curl "${BACKEND_URL}/logo/${LOGO}" -o "${OUTPUT_DIR}/logos/${LOGO}"
    echo "Downloaded logo: ${LOGO}"
  done
else
  echo "No logos to download"
fi

# 1) Replace the hard-coded custom-client verification key with the console key.
#    read_custom_client() rejects any config signed by another key, and meimima
#    still carries the upstream key. Both occurrences must match.
python3 - "$REPO_ROOT" "${OUTPUT_DIR}/public-key.txt" <<'PY'
import sys, pathlib

root = pathlib.Path(sys.argv[1])
new_key = pathlib.Path(sys.argv[2]).read_text().strip()
old_key = "5Qbwsde3unUcJBtrx9ZkvUmwFNoExHzpryHuPUdqlWM="
if len(new_key) != len(old_key):
    raise SystemExit(f"public key length {len(new_key)} != {len(old_key)}")

total = 0
for rel in ("src/common.rs", "src/custom_server.rs"):
    p = root / rel
    text = p.read_text(encoding="utf-8")
    n = text.count(old_key)
    if n == 0 and new_key not in text:
        raise SystemExit(f"verification key anchor not found in {rel}")
    text = text.replace(old_key, new_key)
    p.write_text(text, encoding="utf-8")
    total += n
    print(f"{rel}: replaced {n}")
print(f"verification key replaced: {total}")
PY

# 2) Compile the signed config into the Rust binary (Android has no custom.txt,
#    and Windows release only reads it next to the exe).
python3 "${SCRIPT_DIR}/apply-embedded-config.py" "${REPO_ROOT}" "${OUTPUT_DIR}/custom.txt"

# 3) Also pass it through Flutter mainInit(), so a restored/cached native lib
#    cannot drop the config.
python3 "${SCRIPT_DIR}/apply-embedded-config-dart.py" "${REPO_ROOT}" "${OUTPUT_DIR}/custom.txt"

# 4) Android reads the config from flutter assets as a fallback copy.
ASSETS_DIR="${REPO_ROOT}/flutter/assets"
mkdir -p "${ASSETS_DIR}"
cp "${OUTPUT_DIR}/custom.txt" "${ASSETS_DIR}/databk.txt"
echo "flutter/assets/databk.txt written"

echo "custom config injection done"
