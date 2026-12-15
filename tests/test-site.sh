#!/usr/bin/env bash
# ============================================================================
# tests/test-site.sh — A half-created site is recognised (no root, no DB)
# ============================================================================
# An interrupted `bench new-site` leaves a database that connects and has its
# tables but no users; every page then answers HTTP 500. The installer must
# not take such a site for a working one.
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
ui_info() { :; }; ui_warn() { :; }; ui_line() { :; }
source lib/site.sh
prompt_admin_password() { PROMPTED=1; }

TMP="$(mktemp -d)"; trap 'rm -rf "${TMP}"' EXIT
mkdir -p "${TMP}/bin"
# Stub mariadb: prints FAKE_COUNT, or fails when FAKE_FAIL=1. Records argv.
cat > "${TMP}/bin/mariadb" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "${FAKE_ARGS}"
[[ "${FAKE_FAIL:-0}" == "1" ]] && exit 1
echo "${FAKE_COUNT}"
EOF
chmod +x "${TMP}/bin/mariadb"
PATH="${TMP}/bin:${PATH}"
export FAKE_ARGS="${TMP}/args"

_read_site_db_config() {
  FRAPPE_DB_NAME="_abc123"; FRAPPE_DB_USER="_abc123"; FRAPPE_DB_PASSWORD="secret"
  SITE_DB_HOST=""; SITE_DB_PORT=""
}
DB_HOST=""; DB_PORT=""

echo "== site_install_complete =="
FAKE_COUNT=2 site_install_complete s.local; assert_eq "Administrator + Guest present → complete" "0" "$?"
FAKE_COUNT=0 site_install_complete s.local; assert_eq "no users (interrupted new-site) → incomplete" "1" "$?"
FAKE_COUNT=1 site_install_complete s.local; assert_eq "only one of them → incomplete" "1" "$?"
FAKE_FAIL=1 site_install_complete s.local;  assert_eq "query fails (no tabUser) → incomplete" "1" "$?"
FAKE_COUNT=2 site_install_complete s.local
assert_eq "password not on the command line" "0" "$(grep -c secret "${FAKE_ARGS}" || true)"
assert_eq "queries the site's own database" "1" "$(grep -c '`_abc123`.tabUser' "${FAKE_ARGS}" || true)"

echo "== _archive_site_folder =="
BENCH_DIR="${TMP}/bench"; mkdir -p "${BENCH_DIR}/sites/s.local/private"
echo keep > "${BENCH_DIR}/sites/s.local/private/file"
_archive_site_folder s.local
assert_eq "site folder moved away" "1" "$([[ ! -e "${BENCH_DIR}/sites/s.local" ]] && echo 1 || echo 0)"
assert_eq "its files kept under archived/sites" "keep" "$(cat "${BENCH_DIR}"/archived/sites/s.local-*/private/file)"
assert_eq "asks for the new site's Administrator password" "1" "${PROMPTED:-0}"

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
