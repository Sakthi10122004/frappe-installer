#!/usr/bin/env bash
# ============================================================================
# tests/test-newsite.sh — Creating another site (no root, no database)
# ============================================================================
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

PASS=0; FAIL=0
assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "${expected}" == "${actual}" ]]; then
    echo "  ok   - ${desc}"; PASS=$((PASS+1))
  else
    echo "  FAIL - ${desc} (expected '${expected}', got '${actual}')"; FAIL=$((FAIL+1))
  fi
}

source lib/constants.sh
ui_info() { :; }; ui_warn() { :; }; ui_line() { :; }; ui_ok() { :; }
ui_short_path() { echo "$1"; }
user_cancel() { echo "CANCELLED"; exit 0; }
fail_fatal() { echo "FATAL: $1"; }
source lib/site.sh
source lib/isolation.sh
source lib/newsite.sh

TMP="$(mktemp -d)"; trap 'rm -rf "${TMP}"' EXIT
mkdir -p "${TMP}/b1/sites/taken.local" "${TMP}/b2/sites/other.local"
BENCH_DIR="${TMP}/b1"; DISCOVERED_BENCHES=("${TMP}/b1" "${TMP}/b2")

echo "== the site name =="
answers() { printf '%s\n' "$@" > "${TMP}/answers"; echo 0 > "${TMP}/n"; }
ui_ask() { local n; n="$(cat "${TMP}/n")"; echo $((n + 1)) > "${TMP}/n"; sed -n "$((n + 1))p" "${TMP}/answers"; }
NON_INTERACTIVE=0
answers "nodot" "Taken.local" "Shop.Local"
assert_eq "invalid and already-there names asked again; lowercased" "shop.local" "$(SITE_NAME=""; _newsite_ask_name; echo "${SITE_NAME}")"
ui_confirm() { return 0; }
answers "other.local"
assert_eq "a name another bench uses: allowed after a warning" "other.local" "$(SITE_NAME=""; _newsite_ask_name; echo "${SITE_NAME}")"
NON_INTERACTIVE=1
assert_eq "scripts: --new-site NAME used as given" "given.local" "$(SITE_NAME="given.local"; _newsite_ask_name; echo "${SITE_NAME}")"
assert_eq "scripts: no name → stops" "FATAL: --non-interactive needs the name: --new-site NAME" "$(SITE_NAME=""; _newsite_ask_name 2>&1 | head -n1)"
(SITE_NAME="taken.local"; _newsite_ask_name) >/dev/null 2>&1
assert_eq "scripts: an existing site name stops (never overwritten)" "2" "$?"

echo "== own database: plain bench new-site finds it =="
mkdir -p "${TMP}/b3/sites"
echo '{"webserver_port": 8001, "db_host": "localhost"}' > "${TMP}/b3/sites/common_site_config.json"
(cd "${TMP}/b3" && DB_MODE=instance DB_INSTANCE_PORT=3307 _env_write_db_default)
assert_eq "db_host/db_port set, other keys kept" '127.0.0.1 3307 8001' \
  "$(python3 -c 'import json; c=json.load(open("'"${TMP}"'/b3/sites/common_site_config.json")); print(c["db_host"], c["db_port"], c["webserver_port"])')"
assert_eq "port stored as a number" "int" \
  "$(python3 -c 'import json; print(type(json.load(open("'"${TMP}"'/b3/sites/common_site_config.json"))["db_port"]).__name__)')"
echo '{"webserver_port": 8000}' > "${TMP}/b3/sites/common_site_config.json"
(cd "${TMP}/b3" && DB_MODE=shared DB_INSTANCE_PORT="" _env_write_db_default)
assert_eq "system MariaDB: nothing written" '{"webserver_port": 8000}' "$(cat "${TMP}/b3/sites/common_site_config.json")"

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
