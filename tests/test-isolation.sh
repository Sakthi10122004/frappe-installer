#!/usr/bin/env bash
# ============================================================================
# tests/test-isolation.sh — Unit tests for per-environment isolation
# ============================================================================
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

TMP="$(mktemp -d)"
trap 'rm -rf -- "${TMP}"' EXIT
export HOME="${TMP}/home"
mkdir -p "${HOME}"

source lib/constants.sh
for f in ui logging errors os state dependencies node mariadb isolation db_instance verification production; do
  source "lib/${f}.sh"
done
LOG_FILE="${TMP}/test.log"; : > "${LOG_FILE}"
installer_home_init

PASS=0; FAIL=0
assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "${expected}" == "${actual}" ]]; then
    echo "  ok   - ${desc}"; PASS=$((PASS+1))
  else
    echo "  FAIL - ${desc} (expected '${expected}', got '${actual}')"; FAIL=$((FAIL+1))
  fi
}

echo "== port slots =="
BUSY=" "
port_in_use() { [[ "${BUSY}" == *" $1 "* ]]; }
_allocate_slot
assert_eq "first environment gets slot 1" "1 8001 9001 13001 11001 3307" \
  "${ENV_SLOT} ${WEB_PORT} ${SOCKETIO_PORT} ${REDIS_CACHE_PORT} ${REDIS_QUEUE_PORT} ${DB_INSTANCE_PORT}"

ENV_ID="frappe16"; BENCH_DIR="${HOME}/frappe16/frappe-bench"; SELECTED_FRAPPE_VERSION=16; DB_MODE=instance
registry_env_save
_allocate_slot
assert_eq "slot recorded in the registry is skipped" "2" "${ENV_SLOT}"
BUSY=" 8002 "
_allocate_slot
assert_eq "slot with a port in use is skipped" "3 3309" "${ENV_SLOT} ${DB_INSTANCE_PORT}"
BUSY=" "

echo "== registry =="
IFS=$'\x1f' read -r id slot web _ _ _ db mode <<< "$(registry_env_get "${HOME}/frappe16/frappe-bench")"
assert_eq "environment read back" "frappe16 1 8001 3307 instance" "${id} ${slot} ${web} ${db} ${mode}"
BENCH_DIR="${HOME}/other/frappe-bench"
assert_eq "id taken by another bench" "frappe16-2" "$(_env_unique_id frappe16)"
assert_eq "free id kept" "frappe15" "$(_env_unique_id frappe15)"
assert_eq "registry is private" "600" "$(stat -c %a "${INSTALLER_REGISTRY}")"

echo "== isolation proof =="
other="${HOME}/frappe15/frappe-bench"
mkdir -p "${other}/sites/a.local"
echo '{"db_name": "_a"}' > "${other}/sites/a.local/site_config.json"
echo '{}' > "${other}/sites/common_site_config.json"
DISCOVERED_BENCHES=("${other}" "${BENCH_DIR}")
DB_MODE=shared
VERIFY_FAILED_LIST=(); VERIFY_PASSED=0; VERIFY_TOTAL=0
isolation_snapshot
mkdir -p "${BENCH_DIR}/sites"; echo '{"x": 1}' > "${BENCH_DIR}/sites/common_site_config.json"
_verify_isolation >/dev/null
assert_eq "changes inside this environment are fine" "0" "${#VERIFY_FAILED_LIST[@]}"
echo '{"db_name": "_changed"}' > "${other}/sites/a.local/site_config.json"
_verify_isolation >/dev/null
assert_eq "a change to another bench is caught" "1" "${#VERIFY_FAILED_LIST[@]}"

echo "== fingerprint under strict mode (as in a real run) =="
cat > "${TMP}/strict.sh" <<'EOF'
set -Eeuo pipefail
cd "$1"; export HOME="$2"
source lib/constants.sh
for f in ui logging errors os state isolation verification; do source "lib/${f}.sh"; done
LOG_FILE=/dev/null
install_traps
b="${HOME}/partial/frappe-bench"; mkdir -p "${b}/sites"   # no Procfile, apps.txt, configs
echo '{}' > "${b}/sites/common_site_config.json"
secret="${HOME}/rootonly.cnf"; echo "x" > "${secret}"; chmod 000 "${secret}"
DISCOVERED_BENCHES=("${b}"); BENCH_DIR="${HOME}/new/frappe-bench"; DB_MODE=instance
first="$(_isolation_fingerprint)"; second="$(_isolation_fingerprint)"
[[ "${first}" == "${second}" ]] || { echo "UNSTABLE"; exit 1; }
[[ "$(_hash_files "${secret}" /nonexistent)" =~ ^[0-9a-f]{16}$ ]] || { echo "BADHASH"; exit 1; }
echo '{"changed": 1}' > "${b}/sites/common_site_config.json"
[[ "$(_isolation_fingerprint)" != "${first}" ]] || { echo "MISSED CHANGE"; exit 1; }
echo "STRICT-OK"
EOF
strict_out="$(bash "${TMP}/strict.sh" "$(pwd)" "${TMP}/strict_home" 2>&1)"
assert_eq "no crash with missing/unreadable files; stable; still detects change" "STRICT-OK" "$(tail -n1 <<< "${strict_out}")"

echo "== production: per-environment Node for supervisor =="
BENCH_DIR="${TMP}/prod-bench"; mkdir -p "${BENCH_DIR}/config"
printf '[program:p-web]\ncommand=x\n\n[program:p-socketio]\ncommand=bench socketio\n\n[group:p]\nprograms=p-web\n' \
  > "${BENCH_DIR}/config/supervisor.conf"
mkdir -p "${TMP}/nodebin"; printf '#!/bin/sh\n' > "${TMP}/nodebin/node"; chmod +x "${TMP}/nodebin/node"
PATH="${TMP}/nodebin:${PATH}"
_production_supervisor_node; _production_supervisor_node
assert_eq "one PATH line per program, even when applied twice" "2" \
  "$(grep -c '^environment=PATH="'"${TMP}"'/nodebin:' "${BENCH_DIR}/config/supervisor.conf")"
assert_eq "group section untouched" "programs=p-web" "$(tail -n1 "${BENCH_DIR}/config/supervisor.conf")"

echo "== ./start script =="
FRAPPE_CONFIG[node]=24
env_write_start_script
assert_eq ".nvmrc pins the environment's Node" "24" "$(cat "${BENCH_DIR}/.nvmrc")"
assert_eq "./start is executable" "755" "$(stat -c %a "${BENCH_DIR}/start")"
bash -n "${BENCH_DIR}/start"
assert_eq "./start is valid bash" "0" "$?"
assert_eq "./with-node is executable" "755" "$(stat -c %a "${BENCH_DIR}/with-node")"
bash -n "${BENCH_DIR}/with-node"
assert_eq "./with-node is valid bash" "0" "$?"
assert_eq "./start goes through ./with-node" "1" "$(grep -c '^exec ./with-node bench start' "${BENCH_DIR}/start" || true)"

echo "== Procfile: watch and socketio use the environment's Node =="
cat > "${BENCH_DIR}/Procfile" <<'EOF'
redis_cache: redis-server config/redis_cache.conf
web: bench serve  --port 8000
socketio: /home/u/.nvm/versions/node/v18.20.8/bin/node apps/frappe/socketio.js
watch: bench watch
worker:  bench worker 1>> logs/worker.log 2>> logs/worker.error.log
EOF
env_write_start_script; env_write_start_script   # twice: must not double-prefix
assert_eq "watch wrapped" "watch: ./with-node bench watch" "$(grep '^watch:' "${BENCH_DIR}/Procfile")"
assert_eq "absolute node path replaced, wrapped once" \
  "socketio: ./with-node node apps/frappe/socketio.js" "$(grep '^socketio:' "${BENCH_DIR}/Procfile")"
assert_eq "web untouched" "web: bench serve  --port 8000" "$(grep '^web:' "${BENCH_DIR}/Procfile")"
assert_eq "worker untouched" "worker:  bench worker 1>> logs/worker.log 2>> logs/worker.error.log" \
  "$(grep '^worker:' "${BENCH_DIR}/Procfile")"

echo "== live-reload (file_watcher_port) is per environment =="
_allocate_slot
assert_eq "slot N gets live reload 6787+N" "$((6787 + ENV_SLOT))" "${WATCHER_PORT}"

echo "== repair gives a bench that shares ports with another its own =="
L1="${HOME}/old1/frappe-bench"; L2="${HOME}/old2/frappe-bench"
mkdir -p "${L1}/sites" "${L2}/sites" "${L1}/apps/frappe" "${L2}/apps/frappe"
echo '{}' > "${L1}/sites/common_site_config.json"; echo '{}' > "${L2}/sites/common_site_config.json"
DISCOVERED_BENCHES=("${L1}" "${L2}")
assert_eq "two legacy benches on bench defaults clash" "${L2}: 8000 9000 13000 11000 6787" "$(bench_port_clashes "${L1}")"
is_valid_bench_dir() { [[ -d "$1/apps/frappe" ]]; }
svc_has_systemd() { return 0; }
saved=("${BENCH_DIR}" "${INSTALL_PATH:-}" "${INSTALL_MODE}" "${DB_MODE}")
BENCH_DIR="${L1}"; INSTALL_PATH="${HOME}/old1"; INSTALL_MODE=keep; DB_MODE=""; ENV_SLOT=""; ENVIRONMENT_TYPE=local
env_plan >/dev/null
assert_eq "repair: clashing legacy bench gets a slot" "1" "$([[ -n "${ENV_SLOT}" && "${WEB_PORT}" != 8000 ]] && echo 1 || echo 0)"
assert_eq "…its database stays on the shared server" "shared" "${DB_MODE}"
BENCH_DIR="${L2}"; INSTALL_PATH="${HOME}/old2"; INSTALL_MODE=update; DB_MODE=""; ENV_SLOT=""
env_plan >/dev/null
assert_eq "update (not repair) keeps a legacy bench's ports" "8000 " "${WEB_PORT} ${ENV_SLOT}"
BENCH_DIR="${saved[0]}"; INSTALL_PATH="${saved[1]}"; INSTALL_MODE="${saved[2]}"; DB_MODE="${saved[3]}"
DISCOVERED_BENCHES=()

echo "== with-node: other projects' Node.js / Yarn can't affect Frappe =="
# Fake nvm with three Node versions, each node printing its version; a
# "terminal" PATH whose node is 22 and whose yarn is a corepack Yarn 4.
NVM_DIR_PATH="${TMP}/nvm"
mknode() { mkdir -p "${NVM_DIR_PATH}/versions/node/v$1/bin"
  printf '#!/bin/sh\necho v%s\n' "$1" > "${NVM_DIR_PATH}/versions/node/v$1/bin/node"
  chmod +x "${NVM_DIR_PATH}/versions/node/v$1/bin/node"; }
mknode 22.23.5; mknode 24.20.0; mknode 24.24.0
YARN_DIR="${TMP}/frappe-yarn"; mkdir -p "${YARN_DIR}/bin"
printf '#!/bin/sh\necho 1.22.22\n' > "${YARN_DIR}/bin/yarn"; chmod +x "${YARN_DIR}/bin/yarn"
mkdir -p "${TMP}/terminal"
printf '#!/bin/sh\necho v22.23.5\n' > "${TMP}/terminal/node"
printf '#!/bin/sh\necho 4.5.0\n' > "${TMP}/terminal/yarn"; chmod +x "${TMP}/terminal/"*
rm -f "${BENCH_DIR}/.nvmrc"
FRAPPE_CONFIG[node]=24; env_write_start_script
assert_eq ".nvmrc pins the exact newest 24.x" "24.24.0" "$(cat "${BENCH_DIR}/.nvmrc")"
wn() { env -i HOME="${HOME}" PATH="${TMP}/terminal:/usr/bin:/bin" "${BENCH_DIR}/with-node" "$@" 2>/dev/null; }
assert_eq "terminal's Node 22 ignored" "v24.24.0" "$(wn node)"
assert_eq "terminal's corepack Yarn 4 ignored" "1.22.22" "$(wn yarn)"
mknode 24.30.0   # another project installs a newer 24.x
assert_eq "another project's newer 24.x doesn't move the pin" "v24.24.0" "$(wn node)"
env_write_start_script
assert_eq "repair keeps the existing exact pin" "24.24.0" "$(cat "${BENCH_DIR}/.nvmrc")"
rm -rf "${NVM_DIR_PATH}/versions/node/v24.24.0"   # another project uninstalls it
assert_eq "pinned version removed → newest 24.x, not 22" "v24.30.0" "$(wn node)"
assert_eq "…with a warning" "1" "$(env -i HOME="${HOME}" PATH=/usr/bin:/bin "${BENCH_DIR}/with-node" node 2>&1 >/dev/null | grep -c 'is gone' || true)"
rm -rf "${NVM_DIR_PATH}/versions/node/v24."*
wn node >/dev/null; assert_eq "no 24.x at all → clear failure (exit 1)" "1" "$?"
assert_eq "with-node doesn't load nvm or use its default" "0" "$(grep -vE '^\s*(#|echo)' "${BENCH_DIR}/with-node" | grep -cE '(^|\s)(\.|source)\s.*nvm\.sh|nvm use|alias default' || true)"

echo "== nvm: nothing machine-wide changes =="
assert_eq "no ~/.bashrc / ~/.zshrc edits in node.sh" "0" "$(grep -vE '^\s*#' lib/node.sh | grep -cE 'bashrc|zshrc|profile' || true)"
assert_eq "nvm default alias never set" "0" "$(grep -c 'nvm alias default' lib/node.sh || true)"
printf 'prefix=/home/u/.npm-global\nregistry=https://r.example\n' > "${HOME}/.npmrc"
before="$(sha256sum "${HOME}/.npmrc")"
_installer_npmrc
assert_eq "~/.npmrc untouched" "${before}" "$(sha256sum "${HOME}/.npmrc")"
assert_eq "installer's npmrc keeps the registry" "1" "$(grep -c '^registry=' "${INSTALLER_NPMRC}" || true)"
assert_eq "…but not the prefix nvm refuses" "0" "$(grep -c '^prefix' "${INSTALLER_NPMRC}" || true)"
assert_eq "installer's npm uses it" "${INSTALLER_NPMRC}" "${NPM_CONFIG_USERCONFIG}"

echo "== apt: add only, never remove (e.g. another project's MySQL) =="
SIM=""
apt-get() { printf '%s\n' "${SIM}"; }
apt_update_once() { :; }
fail_fatal() { echo "FATAL: $*" >> "${TMP}/fatal"; }
run_step() { echo "RAN" >> "${TMP}/ran"; }
SIM=$'Inst mariadb-server (1:11.8)\nConf mariadb-server (1:11.8)'
assert_eq "plain install: no removals" "" "$(apt_removals mariadb-server)"
apt_install_add_only "Installing MariaDB" mariadb-server >/dev/null
assert_eq "…and it is installed" "RAN" "$(cat "${TMP}/ran" 2>/dev/null)"
rm -f "${TMP}/ran"
SIM=$'Remv mysql-server-8.0 [8.0.40]\nRemv mysql-server [8.0.40]\nInst mariadb-server (1:11.8)'
assert_eq "MySQL would be removed: detected" "mysql-server-8.0 mysql-server" "$(apt_removals mariadb-server | tr '\n' ' ' | sed 's/ $//')"
apt_install_add_only "Installing MariaDB" mariadb-server >/dev/null; rc=$?
assert_eq "…install refused" "1" "${rc}"
assert_eq "…nothing run" "" "$(cat "${TMP}/ran" 2>/dev/null)"
assert_eq "…and the user is told what would go" "1" "$(grep -c 'mysql-server-8.0' "${TMP}/fatal" || true)"
unset -f apt-get

echo "== Redis: the system service is never enabled/started =="
assert_eq "no svc_enable/start/restart redis" "0" "$(grep -cE 'svc_(enable|start|restart) redis' lib/redis.sh || true)"

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
