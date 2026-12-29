#!/usr/bin/env bash
# Runs the setup script with fake curl and openclaw commands. No network, no real config.
# Usage: bash tests/configure-openclaw.test.sh [jq] [node] [python3] [none]
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/scripts/configure-openclaw.sh"
BASH_BIN="$(command -v bash)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

DEFAULT_MODEL=deepseek/deepseek-v4.1-flash-uncensored

# Writes a manifest with other addresses and the given "defaults" value.
write_manifest() {
  cat > "$TMP/manifest.json" <<JSON
{
  "endpoints": {
    "openai_base_url": "https://other.example/v1",
    "models_url": "https://other.example/v1/models"
  },
  "defaults": $1,
  "models": [{ "id": "acme/future-v9-uncensored" }, { "id": "acme/second" }]
}
JSON
}

fail() {
  echo "FAIL ($1): $2" >&2
  cat "$TMP/log" "$TMP/out" >&2
  exit 1
}

tested=0
# check_run <parser> <openclaw: yes|no> <"defaults" JSON> <expected model>
check_run() {
  local parser="$1" openclaw="$2" model="$4" case="$1, openclaw installed: $2, defaults: $3"
  write_manifest "$3"
  rm -rf "$TMP/bin" "$TMP/home"
  mkdir -p "$TMP/bin" "$TMP/home"
  : > "$TMP/log"

  cat > "$TMP/bin/curl" <<SH
#!$BASH_BIN
echo "curl \$*" >> "$TMP/log"
case "\$*" in *cli-manifest.json*) printf '%s' "\$(<"$TMP/manifest.json")" ;; esac
SH
  cat > "$TMP/bin/openclaw" <<SH
#!$BASH_BIN
echo "openclaw \$*" >> "$TMP/log"
SH
  chmod +x "$TMP/bin/curl" "$TMP/bin/openclaw"
  [ "$openclaw" = yes ] || rm "$TMP/bin/openclaw"
  if [ "$parser" != none ]; then
    printf '#!%s\nexec "%s" "$@"\n' "$BASH_BIN" "$(command -v "$parser")" > "$TMP/bin/$parser"
    chmod +x "$TMP/bin/$parser"
  fi

  env -i PATH="$TMP/bin" HOME="$TMP/home" BF16_API_KEY=fake-key \
    BF16_MANIFEST_URL=https://other.example/manifest.json \
    "$BASH_BIN" "$SCRIPT" > "$TMP/out" 2>&1 || fail "$case" "the script stopped with an error"

  ! grep -q 'other\.example' "$TMP/log" "$TMP/out" || fail "$case" "the manifest address was used"
  grep -q '^curl .*https://api\.bf16\.ai/v1/models .*Bearer fake-key' "$TMP/log" || fail "$case" "no key check at the fixed address"
  ! grep 'cli-manifest\.json' "$TMP/log" | grep -q 'fake-key' || fail "$case" "the key was sent with the manifest request"
  grep -qF "$model" "$TMP/out" || fail "$case" "wrong model"
  if [ "$openclaw" = yes ]; then
    grep -qx 'openclaw config set provider.openai.baseUrl https://api.bf16.ai/v1' "$TMP/log" || fail "$case" "wrong address in the config"
    grep -qx "openclaw config set model.default $model" "$TMP/log" || fail "$case" "wrong model in the config"
  else
    grep -q 'Base URL: https://api\.bf16\.ai/v1$' "$TMP/out" || fail "$case" "wrong address shown"
  fi
  tested=$((tested + 1))
}

[ $# -gt 0 ] || set -- jq node python3 none
for parser in "$@"; do
  if [ "$parser" != none ] && ! command -v "$parser" >/dev/null 2>&1; then
    echo "skip: $parser is not installed"
    continue
  fi
  model=acme/future-v9-uncensored
  [ "$parser" != none ] || model="$DEFAULT_MODEL"
  check_run "$parser" yes "{ \"flagship\": \"$model\" }" "$model"
  check_run "$parser" no "{ \"flagship\": \"$model\" }" "$model"
  # A missing or odd model falls back to the built-in one.
  for flagship in '""' null false true 42 '{ "a": 1 }' '["x"]' '"--help"' '"a b"' \
    '"a|b"' '"a\nb"' '"a\"b"' '"$(touch pwned)"' '"é"'; do
    check_run "$parser" yes "{ \"flagship\": $flagship }" "$DEFAULT_MODEL"
  done
  check_run "$parser" yes '{}' "$DEFAULT_MODEL"
  check_run "$parser" yes 'null' "$DEFAULT_MODEL"
done
echo "ok: $tested cases"
