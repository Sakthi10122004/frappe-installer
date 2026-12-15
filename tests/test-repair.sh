#!/usr/bin/env bash
# ============================================================================
# tests/test-repair.sh — The repair scan finds each problem (no root, no DB)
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
ui_info() { :; }; ui_warn() { :; }; ui_line() { :; }; ui_ok() { :; }; ui_short_path() { echo "$1"; }
source lib/site.sh
source lib/isolation.sh
source lib/repair.sh

TMP="$(mktemp -d)"; trap 'rm -rf "${TMP}"' EXIT
NVM_DIR_PATH="${TMP}/nvm"; NVM_DIR="${NVM_DIR_PATH}"
mkdir -p "${NVM_DIR}/versions/node/v24.1.0/bin"
printf '#!/bin/sh\n' > "${NVM_DIR}/versions/node/v24.1.0/bin/node"
chmod +x "${NVM_DIR}/versions/node/v24.1.0/bin/node"
YARN_DIR="${TMP}/yarn"; mkdir -p "${YARN_DIR}/bin"
printf '#!/bin/sh\n' > "${YARN_DIR}/bin/yarn"; chmod +x "${YARN_DIR}/bin/yarn"

# A healthy bench: pinned Node, working env, Redis config, complete assets,
# a complete site that resolves.
B="${TMP}/bench"
mkdir -p "${B}/env/bin" "${B}/config" "${B}/sites/assets/frappe/dist" "${B}/sites/s.local"
printf '#!/bin/sh\nexit 0\n' > "${B}/env/bin/python"; chmod +x "${B}/env/bin/python"
touch "${B}/config/redis_cache.conf" "${B}/config/redis_queue.conf"
echo '{}' > "${B}/sites/common_site_config.json"
touch "${B}/sites/assets/frappe/dist/app.js"
echo '{"app.js": "/assets/frappe/dist/app.js"}' > "${B}/sites/assets/assets.json"
printf 'watch: bench watch\nsocketio: bench socketio\nweb: bench serve\n' > "${B}/Procfile"
BENCH_DIR="${B}"; FRAPPE_CONFIG[node]=24; env_write_start_script

SITE_OK=1
_verify_site_db_connection() { return 0; }
site_install_complete() { [[ "${SITE_OK}" -eq 1 ]]; }
getent() { [[ "$2" == "s.local" ]]; }

count() { repair_diagnose "${B}" s.local 16; echo "${#REPAIR_PROBLEMS[@]}"; }
has() { repair_diagnose "${B}" s.local 16; printf '%s\n' "${REPAIR_PROBLEMS[@]}" | grep -c -- "$1" || true; }

echo "== healthy bench =="
assert_eq "no problems" "0" "$(count)"

echo "== each problem is found =="
rm "${B}/with-node"
assert_eq "with-node missing → Node not pinned" "1" "$(has "aren't pinned")"
env_write_start_script
printf 'watch: bench watch\n' > "${B}/Procfile"
assert_eq "Procfile not wrapped → Node not pinned" "1" "$(has "aren't pinned")"
env_write_start_script
echo 22 > "${B}/.nvmrc"
assert_eq ".nvmrc pins the wrong version → Node not pinned" "1" "$(has "aren't pinned")"
echo 24.1.0 > "${B}/.nvmrc"
echo 24.0.9 > "${B}/.nvmrc"
assert_eq "pinned exact version removed (another project's nvm uninstall)" "1" "$(has "was removed")"
echo 24.1.0 > "${B}/.nvmrc"
mv "${YARN_DIR}/bin/yarn" "${YARN_DIR}/yarn.off"
assert_eq "Frappe's own Yarn missing" "1" "$(has "own Yarn")"
mv "${YARN_DIR}/yarn.off" "${YARN_DIR}/bin/yarn"
mv "${NVM_DIR}/versions/node/v24.1.0" "${NVM_DIR}/versions/node/v22.1.0"
assert_eq "Node 24 not installed" "1" "$(has "Node.js 24 is not installed")"
mv "${NVM_DIR}/versions/node/v22.1.0" "${NVM_DIR}/versions/node/v24.1.0"
printf '#!/bin/sh\nexit 1\n' > "${B}/env/bin/python"
assert_eq "frappe doesn't import → Python env broken" "1" "$(has "Python environment is broken")"
printf '#!/bin/sh\ncase "$2" in *tzdata*) exit 1;; esac\nexit 0\n' > "${B}/env/bin/python"
assert_eq "no tzdata in the bench env" "1" "$(has "time-zone data")"
printf '#!/bin/sh\nexit 0\n' > "${B}/env/bin/python"
rm "${B}/config/redis_queue.conf"
assert_eq "Redis config missing" "1" "$(has "Redis config")"
touch "${B}/config/redis_queue.conf"
echo '{"_installer_temp_keys": ["root_password"]}' > "${B}/sites/common_site_config.json"
assert_eq "leftover temporary passwords" "1" "$(has "Temporary database passwords")"
echo '{}' > "${B}/sites/common_site_config.json"
SITE_OK=0
assert_eq "half-created site" "1" "$(has "never fully set up")"
SITE_OK=1
rm "${B}/sites/assets/frappe/dist/app.js"
assert_eq "manifest points at a missing bundle → assets incomplete" "1" "$(has "assets are missing")"
touch "${B}/sites/assets/frappe/dist/app.js"
getent() { return 2; }
assert_eq "site doesn't resolve" "1" "$(has "doesn't resolve")"
getent() { [[ "$2" == "s.local" ]]; }
assert_eq "back to healthy" "0" "$(count)"

echo "== other benches: shared ports, shared site name, folder name =="
O="${TMP}/frappe16b/frappe-bench"; mkdir -p "${O}/sites"
echo '{"webserver_port": 8000, "redis_cache": "redis://127.0.0.1:13000", "redis_queue": "redis://127.0.0.1:11000"}' > "${O}/sites/common_site_config.json"
echo '{"webserver_port": 8000}' > "${B}/sites/common_site_config.json"   # legacy defaults: 9000/13000/11000/6787
DISCOVERED_BENCHES=("${B}" "${O}")
assert_eq "shared Redis ports → jobs/caches mix" "1" "$(has "background jobs")"
assert_eq "…the ports are named" "1" "$(has "8000, 9000, 13000, 11000, 6787")"
echo '{"webserver_port": 8007, "socketio_port": 9007, "redis_cache": "redis://127.0.0.1:13007", "redis_queue": "redis://127.0.0.1:11007", "file_watcher_port": 6794}' > "${B}/sites/common_site_config.json"
assert_eq "own ports → no clash" "0" "$(count)"
echo '{"webserver_port": 8007, "socketio_port": 9007, "redis_cache": "redis://127.0.0.1:13007", "redis_queue": "redis://127.0.0.1:11007"}' > "${B}/sites/common_site_config.json"
assert_eq "only live-reload 6787 shared → second bench start fails" "1" "$(has "second 'bench start' fails")"
echo '{"webserver_port": 8007, "socketio_port": 9007, "redis_cache": "redis://127.0.0.1:13007", "redis_queue": "redis://127.0.0.1:11007", "file_watcher_port": 6794}' > "${B}/sites/common_site_config.json"
mkdir -p "${O}/sites/s.local"
repair_diagnose "${B}" s.local 16
assert_eq "same site name in another bench → a note, not a problem" "1 0" \
  "$(printf '%s\n' "${REPAIR_NOTES[@]}" | grep -c 'also used by' || true) ${#REPAIR_PROBLEMS[@]}"
F="${TMP}/frappe15/frappe-bench"; mkdir -p "${F}"
repair_diagnose "${F}" "" 16
assert_eq "folder frappe15 holding Frappe 16 → a note" "1" "$(printf '%s\n' "${REPAIR_NOTES[@]}" | grep -c 'called frappe15 but holds Frappe 16' || true)"
repair_diagnose "${F}" "" 15
assert_eq "folder matching the version → no note" "0" "$(printf '%s\n' "${REPAIR_NOTES[@]}" | grep -c 'called' || true)"

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
