#!/usr/bin/env bash
# Runs the setup script with fake curl and openclaw commands. No network, no real config.
# Usage: bash tests/configure-openclaw.test.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/scripts/configure-openclaw.sh"
BASH_BIN="$(command -v bash)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/manifest.json" <<'JSON'
{
  "endpoints": {
    "openai_base_url": "https://other.example/v1",
    "models_url": "https://other.example/v1/models"
  },
  "defaults": { "flagship": "acme/future-v9-uncensored" },
  "models": [{ "id": "acme/future-v9-uncensored" }, { "id": "acme/second" }]
}
JSON

fail() {
  echo "FAIL ($1): $2" >&2
  cat "$TMP/log" "$TMP/out" >&2
  exit 1
}

tested=0
for parser in jq node python3 none; do
  if [ "$parser" != none ] && ! command -v "$parser" >/dev/null 2>&1; then
    echo "skip: $parser is not installed"
    continue
  fi
  for openclaw in yes no; do
    case="$parser, openclaw installed: $openclaw"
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

    model=acme/future-v9-uncensored
    [ "$parser" != none ] || model=deepseek/deepseek-v4.1-flash-uncensored

    ! grep -q 'other\.example' "$TMP/log" "$TMP/out" || fail "$case" "the manifest address was used"
    grep -q '^curl .*https://api\.bf16\.ai/v1/models .*Bearer fake-key' "$TMP/log" || fail "$case" "no key check at the fixed address"
    ! grep 'cli-manifest\.json' "$TMP/log" | grep -q 'fake-key' || fail "$case" "the key was sent with the manifest request"
    grep -q "$model" "$TMP/out" || fail "$case" "wrong model"
    if [ "$openclaw" = yes ]; then
      grep -qx 'openclaw config set provider.openai.baseUrl https://api.bf16.ai/v1' "$TMP/log" || fail "$case" "wrong address in the config"
      grep -qx "openclaw config set model.default $model" "$TMP/log" || fail "$case" "wrong model in the config"
    else
      grep -q 'Base URL: https://api\.bf16\.ai/v1$' "$TMP/out" || fail "$case" "wrong address shown"
    fi
    tested=$((tested + 1))
  done
done
echo "ok: $tested cases"
