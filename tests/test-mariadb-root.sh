#!/usr/bin/env bash
# ============================================================================
# tests/test-mariadb-root.sh — The MariaDB root password is known to the user
# ============================================================================
# `bench new-site NAME` logs in as root and asks for root's password. On
# Debian/Ubuntu root has none (socket login only), so the installer adds one
# — next to the socket login, never replacing it — and saves it for the user.
# A password root already has is never changed. No database or root needed:
# the "root through the socket" command is a stub.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec </dev/null   # never wait on a terminal: every answer comes from a stub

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
ui_info() { :; }; ui_warn() { :; }; ui_line() { :; }; ui_ok() { :; }; ui_skip() { SKIPPED=1; }
log_only() { :; }
source lib/mariadb.sh

TMP="$(mktemp -d)"; trap 'rm -rf "${TMP}"' EXIT
LOG_FILE="${TMP}/log"; : > "${LOG_FILE}"
NON_INTERACTIVE=1

# fake_root: answers the grant-table query with ${PRIV_JSON}; records SQL sent on stdin.
fake_root() {
  if [[ "$*" == *"SELECT Priv"* ]]; then
    [[ "${PRIV_FAIL:-0}" == "1" ]] && return 1
    printf '%s\n' "${PRIV_JSON}"
    return 0
  fi
  cat >> "${TMP}/sql"
}

echo "== does root already have a password? =="
PRIV_JSON='{"access":1,"plugin":"mysql_native_password","authentication_string":"invalid","auth_or":[{},{"plugin":"unix_socket"}]}'
assert_eq "Debian/Ubuntu default (socket only, 'invalid' marker)" "none" "$(_mariadb_root_password_state fake_root)"
PRIV_JSON='{"plugin":"unix_socket","authentication_string":""}'
assert_eq "plain unix_socket"                                     "none" "$(_mariadb_root_password_state fake_root)"
PRIV_JSON='{"plugin":"mysql_native_password","authentication_string":"*2470C0C06DEE42FD1618BB99005ADCA2EC9D1E19"}'
assert_eq "password only"                                         "set"  "$(_mariadb_root_password_state fake_root)"
PRIV_JSON='{"auth_or":[{"plugin":"unix_socket"},{"plugin":"mysql_native_password","authentication_string":"*2470C0C06DEE42FD1618BB99005ADCA2EC9D1E19"}]}'
assert_eq "socket OR password (what the installer sets)"          "set"  "$(_mariadb_root_password_state fake_root)"
PRIV_FAIL=1
assert_eq "grant tables not readable"                             "unknown" "$(_mariadb_root_password_state fake_root)"
PRIV_FAIL=0

echo "== no password yet: one is added next to the socket login =="
PRIV_JSON='{"plugin":"mysql_native_password","authentication_string":"invalid","auth_or":[{},{"plugin":"unix_socket"}]}'
gen_secret() { echo "Gen3rated'pa\\ss"; }
_mariadb_cnf_works() { [[ -f "$1" ]]; }
rm -f "${TMP}/sql"
mariadb_root_password_ensure "test server" "${TMP}/root.cnf" "" "" fake_root
assert_eq "password known to the installer" "Gen3rated'pa\\ss" "${MARIADB_ROOT_PASSWORD}"
assert_eq "socket login kept, password added" "1" "$(grep -c "IDENTIFIED VIA unix_socket OR mysql_native_password USING PASSWORD(" "${TMP}/sql")"
assert_eq "quote and backslash escaped in SQL" "1" "$(grep -cF "PASSWORD('Gen3rated\\'pa\\\\ss')" "${TMP}/sql")"
assert_eq "saved for the user, private (600)" "600" "$(stat -c %a "${TMP}/root.cnf")"
assert_eq "saved as root"                      "root" "$(mariadb_cnf_get "${TMP}/root.cnf" user)"
assert_eq "saved password reads back exactly"  "Gen3rated'pa\\ss" "$(mariadb_cnf_get "${TMP}/root.cnf" password)"
assert_eq "never on a command line (SQL went through stdin)" "0" "$(grep -c "Gen3rated" "${LOG_FILE}")"

echo "== private database: host and port saved too =="
rm -f "${TMP}/sql"
mariadb_root_password_ensure "env1's own database" "${TMP}/env1-root.cnf" 127.0.0.1 3307 fake_root
assert_eq "host saved" "127.0.0.1" "$(mariadb_cnf_get "${TMP}/env1-root.cnf" host)"
assert_eq "port saved" "3307"      "$(mariadb_cnf_get "${TMP}/env1-root.cnf" port)"

echo "== already saved: nothing changes =="
rm -f "${TMP}/sql"; SKIPPED=0
mariadb_root_password_ensure "test server" "${TMP}/root.cnf" "" "" fake_root
assert_eq "no SQL sent" "no" "$([[ -s "${TMP}/sql" ]] && echo yes || echo no)"
assert_eq "reported as already done" "1" "${SKIPPED}"
assert_eq "password loaded from the file" "Gen3rated'pa\\ss" "${MARIADB_ROOT_PASSWORD}"

echo "== root already has a password: never changed =="
PRIV_JSON='{"plugin":"mysql_native_password","authentication_string":"*2470C0C06DEE42FD1618BB99005ADCA2EC9D1E19"}'
rm -f "${TMP}/sql" "${TMP}/other.cnf"
mariadb_root_password_ensure "other server" "${TMP}/other.cnf" "" "" fake_root
assert_eq "no ALTER USER (scripts)" "no" "$([[ -s "${TMP}/sql" ]] && echo yes || echo no)"
assert_eq "nothing claimed as known" "" "${MARIADB_ROOT_PASSWORD}"
NON_INTERACTIVE=0
ui_ask_password() { echo "right-one"; }
_mariadb_cnf_works() { [[ -f "$1" ]] && grep -q 'right-one' "$1"; }
mariadb_root_password_ensure "other server" "${TMP}/other.cnf" "" "" fake_root
assert_eq "interactive: asked for it, verified, saved" "right-one" "${MARIADB_ROOT_PASSWORD}"
assert_eq "still no ALTER USER" "no" "$([[ -s "${TMP}/sql" ]] && echo yes || echo no)"
NON_INTERACTIVE=1

echo "== choosing a password =="
NON_INTERACTIVE=0
ui_blank() { :; }
ui_select() { cat "${TMP}/pick"; }
ui_ask_new_password() { cat "${TMP}/typed"; }
echo 1 > "${TMP}/pick"
assert_eq "generate (recommended)" "generated Gen3rated'pa\\ss" "$(_mariadb_choose_root_password x 2>/dev/null)"
echo 2 > "${TMP}/pick"; echo "my-own-Passw0rd" > "${TMP}/typed"
assert_eq "choose my own" "chosen my-own-Passw0rd" "$(_mariadb_choose_root_password x 2>/dev/null)"
echo 3 > "${TMP}/pick"
assert_eq "skip → nothing" "" "$(_mariadb_choose_root_password x 2>/dev/null)"
NON_INTERACTIVE=1
assert_eq "scripts: generated" "generated Gen3rated'pa\\ss" "$(_mariadb_choose_root_password x 2>/dev/null)"

echo "== skipping leaves root untouched =="
PRIV_JSON='{"plugin":"unix_socket","authentication_string":""}'
NON_INTERACTIVE=0; echo 3 > "${TMP}/pick"; rm -f "${TMP}/sql" "${TMP}/skip.cnf"
_mariadb_cnf_works() { [[ -f "$1" ]]; }
mariadb_root_password_ensure "skip server" "${TMP}/skip.cnf" "" "" fake_root
assert_eq "no ALTER USER" "no" "$([[ -s "${TMP}/sql" ]] && echo yes || echo no)"
assert_eq "nothing saved" "no" "$([[ -f "${TMP}/skip.cnf" ]] && echo yes || echo no)"
NON_INTERACTIVE=1

echo "== live password input (no terminal: plain, explained) =="
source lib/ui.sh
UI_COLOR_DEPTH=none; NON_INTERACTIVE=0
ui_ask_password() { local n; n="$(cat "${TMP}/n")"; echo $((n + 1)) > "${TMP}/n"; sed -n "$((n + 1))p" "${TMP}/answers"; }
printf '%s\n' abc long-enough-1 typo-here long-enough-1 long-enough-1 > "${TMP}/answers"; echo 0 > "${TMP}/n"
assert_eq "too short, then a mismatch: asked again, never auto-generated" "long-enough-1" "$(ui_ask_new_password "New" 8 0 2>/dev/null)"
printf '\n' > "${TMP}/answers"; echo 0 > "${TMP}/n"
assert_eq "blank allowed when it means 'generate'" "" "$(ui_ask_new_password "New" 8 1 2>/dev/null)"
assert_eq "strength: weak"   "weak"   "$(ui_password_strength abcdefgh)"
assert_eq "strength: fair"   "fair"   "$(ui_password_strength Abcdefgh1)"
assert_eq "strength: strong" "strong" "$(ui_password_strength 'Abcdefgh1234!xyz')"
NON_INTERACTIVE=1

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
