#!/usr/bin/env bash
# ============================================================================
# tests/test-privileged.sh — The admin helper and priv() (no root needed)
# ============================================================================
# Creating sites and installing apps need root for three narrow things only.
# The helper must refuse anything else, and priv() must never wait for a
# password nobody can type.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec </dev/null

PASS=0; FAIL=0
assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "${expected}" == "${actual}" ]]; then
    echo "  ok   - ${desc}"; PASS=$((PASS+1))
  else
    echo "  FAIL - ${desc} (expected '${expected}', got '${actual}')"; FAIL=$((FAIL+1))
  fi
}
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP}"' EXIT
H=lib/helper/frappe-installer-helper

echo "== the helper: hosts-add =="
printf '127.0.0.1 localhost\n::1 ip6-localhost' > "${TMP}/hosts"     # no final newline
export FIM_HELPER_HOSTS="${TMP}/hosts"
bash "${H}" hosts-add shop.local >/dev/null
assert_eq "added on its own line" "127.0.0.1 shop.local" "$(tail -n1 "${TMP}/hosts")"
assert_eq "earlier lines intact" "::1 ip6-localhost" "$(sed -n 2p "${TMP}/hosts")"
bash "${H}" hosts-add shop.local >/dev/null
assert_eq "never added twice" "1" "$(grep -c 'shop.local' "${TMP}/hosts")"
echo "# 127.0.0.1 old.local" >> "${TMP}/hosts"
bash "${H}" hosts-add old.local >/dev/null
assert_eq "a commented-out entry doesn't count" "127.0.0.1 old.local" "$(tail -n1 "${TMP}/hosts")"
for bad in "nodot" "-x.local" "a b.local" 'x.local;id' "x.localhost" "localhost" "UPPER.local" "x..local" ""; do
  bash "${H}" hosts-add "${bad}" >/dev/null 2>&1
  assert_eq "refused: '${bad}'" "2" "$?"
done
bash "${H}" hosts-add a.local extra >/dev/null 2>&1; assert_eq "extra arguments refused" "2" "$?"

echo "== the helper: other commands =="
bash "${H}" db-start '../x' >/dev/null 2>&1;         assert_eq "db-start: odd id refused" "2" "$?"
bash "${H}" db-start no_such_env_xyz >/dev/null 2>&1; assert_eq "db-start: only the installer's instances" "2" "$?"
bash "${H}" rm -rf / >/dev/null 2>&1;                 assert_eq "unknown command refused" "2" "$?"
bash "${H}" >/dev/null 2>&1;                          assert_eq "no command refused" "2" "$?"
assert_eq "version" "1" "$(bash "${H}" version)"
unset FIM_HELPER_HOSTS

echo "== priv(): the safest available way, never a hidden prompt =="
source lib/constants.sh
SCRIPT_DIR="$(pwd)"
source lib/privileged.sh
mkdir -p "${TMP}/bin"
# Fake sudo: SUDO_MODE=helper (only the installed helper passwordless),
# all (any command passwordless), none (would need a password). Records calls.
cat > "${TMP}/bin/sudo" <<'S'
#!/usr/bin/env bash
echo "sudo $*" >> "${SUDO_LOG}"
n=0; [[ "$1" == "-n" ]] && { n=1; shift; }
case "${SUDO_MODE}" in
  all) exec "$@" ;;
  helper) [[ "$1" == "${FAKE_HELPER}" ]] && exec bash "$@"; exit 1 ;;
  none) [[ "${n}" -eq 1 ]] && exit 1; echo "PROMPTED" >> "${SUDO_LOG}"; exit 1 ;;
esac
S
chmod +x "${TMP}/bin/sudo"
export PATH="${TMP}/bin:${PATH}" SUDO_LOG="${TMP}/sudo.log"
cp "${H}" "${TMP}/helper"; chmod +x "${TMP}/helper"
export FAKE_HELPER="${TMP}/helper"; PRIV_HELPER="${FAKE_HELPER}"
printf '127.0.0.1 localhost\n' > "${TMP}/hosts"

: > "${SUDO_LOG}"; export SUDO_MODE=helper; NON_INTERACTIVE=1
priv version >/dev/null; assert_eq "installed helper used when it's passwordless" "0" "$?"
assert_eq "…through sudo -n, for exactly the helper" "sudo -n ${FAKE_HELPER} version" "$(tail -n1 "${SUDO_LOG}")"

: > "${SUDO_LOG}"; export SUDO_MODE=all
PRIV_HELPER="/nonexistent/helper"
priv version >/dev/null; assert_eq "no helper, but sudo works without a prompt: used" "0" "$?"

: > "${SUDO_LOG}"; export SUDO_MODE=none
priv version >/dev/null 2>&1; assert_eq "no way without a password: 77, nothing changed" "77" "$?"
assert_eq "…and never prompted (scripts, the web page)" "0" "$(grep -c PROMPTED "${SUDO_LOG}")"

assert_eq "manual hint for hosts" "echo '127.0.0.1 a.local' | sudo tee -a /etc/hosts" "$(priv_manual_hint hosts-add a.local)"
assert_eq "--non-interactive makes every sudo non-prompting" "1" "$(grep -c 'if \[\[ "${NON_INTERACTIVE}" -eq 1 \]\]; then SUDO=(sudo -n); fi' install-frappe.sh)"

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
