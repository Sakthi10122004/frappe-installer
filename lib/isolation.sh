#!/usr/bin/env bash
# ============================================================================
# lib/isolation.sh — One isolated environment per install
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.
#
# Layers:
#   SYSTEM       apt packages, MariaDB/Redis/nginx binaries, nvm, uv
#                → shared; only ever ADDED (never upgraded/reconfigured/removed)
#   ENVIRONMENT  one per install, id e.g. "frappe16-2", everything owned:
#                bench dir + Python venv, pinned Node (./start), its own
#                MariaDB instance (lib/db_instance.sh), its own Redis, and
#                its own ports — allocated here and recorded in the registry
#   SITE         Frappe's own: one database per site
#
# Existing benches are never written to unless the user explicitly picks one
# (Keep / Update / Upgrade). isolation_snapshot + _verify_isolation prove it.

ENV_ID=""
ENV_SLOT=""
WEB_PORT=8000
SOCKETIO_PORT=9000
REDIS_CACHE_PORT=13000
REDIS_QUEUE_PORT=11000
WATCHER_PORT=6787     # `bench watch` live-reload server (file_watcher_port)
DB_INSTANCE_PORT=""
DB_MODE=""            # instance | shared | external

# ---- Planning ------------------------------------------------------------------

# env_plan — decide this environment's id, ports and database mode. A bench
# already in the registry (resume, keep, update, upgrade) keeps what it has.
env_plan() {
  local entry
  entry="$(registry_env_get "${BENCH_DIR}")"

  if mariadb_is_external; then
    DB_MODE="external"
  fi

  if [[ -n "${entry}" ]]; then
    # Known environment: reuse everything recorded for it.
    local slot db_mode
    IFS=$'\x1f' read -r ENV_ID slot WEB_PORT SOCKETIO_PORT REDIS_CACHE_PORT REDIS_QUEUE_PORT \
      DB_INSTANCE_PORT db_mode <<< "${entry}"
    ENV_SLOT="${slot}"
    WATCHER_PORT=$((6787 + slot))
    if [[ -z "${DB_MODE}" ]]; then DB_MODE="${db_mode:-shared}"; fi
  elif [[ "${INSTALL_MODE}" =~ ^(keep|update|upgrade)$ ]] || is_valid_bench_dir "${BENCH_DIR}"; then
    # A bench made before environments existed: leave it exactly as it is —
    # its own ports, on the shared MariaDB server.
    ENV_ID="$(_env_id_from_path)"
    _read_bench_ports
    if [[ -z "${DB_MODE}" ]]; then DB_MODE="shared"; fi
    # Repair of a local bench whose ports another bench also uses (benches
    # from installer versions before environments all got 8000/9000/13000/
    # 11000/6787): give it a set of its own. Its database stays where it is.
    if [[ "${INSTALL_MODE}" == "keep" && "${ENVIRONMENT_TYPE:-local}" != "prod" ]] \
       && [[ -n "$(bench_port_clashes "${BENCH_DIR}")" ]]; then
      ENV_ID="$(_env_unique_id "${ENV_ID}")"
      _allocate_slot
      DB_INSTANCE_PORT=""
      ui_info "${ENV_ID} shares ports with another bench — it gets its own: web ${WEB_PORT}, socketio ${SOCKETIO_PORT}, redis ${REDIS_CACHE_PORT}/${REDIS_QUEUE_PORT}, live reload ${WATCHER_PORT}"
    fi
  else
    ENV_ID="$(_env_unique_id "$(_env_id_from_path)")"
    _allocate_slot
    if [[ -z "${DB_MODE}" ]]; then
      if svc_has_systemd; then
        DB_MODE="instance"
      else
        DB_MODE="shared"
        ui_warn "No systemd here: this environment's databases go on the shared MariaDB server."
      fi
    fi
    # Production benches are named after the environment: bench names its
    # supervisor programs and nginx upstreams after the folder, so two
    # "frappe-bench" folders would overwrite each other's services.
    if [[ "${ENVIRONMENT_TYPE:-}" == "prod" ]]; then
      BENCH_SUBDIR="${ENV_ID}-bench"
      BENCH_DIR="${INSTALL_PATH%/}/${BENCH_SUBDIR}"
    fi
  fi

  registry_env_save
  log_only "environment ${ENV_ID}: slot=${ENV_SLOT} web=${WEB_PORT} socketio=${SOCKETIO_PORT} redis=${REDIS_CACHE_PORT}/${REDIS_QUEUE_PORT} db=${DB_MODE}:${DB_INSTANCE_PORT}"
}

_env_id_from_path() {
  local id
  id="$(basename "${INSTALL_PATH%/}" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-')"
  id="${id#-}"; id="${id%-}"
  echo "${id:-frappe}"
}

# _env_unique_id ID — ID, or ID-2, ID-3… if another environment already has it.
_env_unique_id() {
  local id="$1" n=2 candidate="$1"
  while registry_env_id_taken "${candidate}"; do
    candidate="${id}-${n}"; n=$((n + 1))
  done
  echo "${candidate}"
}

# _allocate_slot — the first slot N ≥ 1 whose ports are neither recorded for
# another environment nor in use. Slot 0 (8000/9000/13000/11000/3306) is
# left to benches made before environments existed and to the system MariaDB.
_allocate_slot() {
  local n used
  used=" $(registry_env_ports) "
  for (( n = 1; n < 100; n++ )); do
    local -a ports=($((8000 + n)) $((9000 + n)) $((13000 + n)) $((11000 + n)) $((3306 + n)) $((6787 + n)))
    local p clash=0
    for p in "${ports[@]}"; do
      if [[ "${used}" == *" ${p} "* ]] || port_in_use "${p}"; then clash=1; break; fi
    done
    if [[ "${clash}" -eq 0 ]]; then
      ENV_SLOT="${n}"
      WEB_PORT="${ports[0]}"; SOCKETIO_PORT="${ports[1]}"
      REDIS_CACHE_PORT="${ports[2]}"; REDIS_QUEUE_PORT="${ports[3]}"
      DB_INSTANCE_PORT="${ports[4]}"; WATCHER_PORT="${ports[5]}"
      return 0
    fi
  done
  fail_fatal "No free set of ports found for a new environment (slots 1–99 all taken)."
  exit 1
}

# bench_ports BENCH — "web socketio redis_cache redis_queue watcher" of BENCH,
# from its own config (bench's defaults where a value isn't set).
bench_ports() {
  local conf="$1/sites/common_site_config.json"
  [[ -f "${conf}" ]] || return 0
  python3 - "${conf}" <<'PYEOF' 2>/dev/null || true
import json, sys
from urllib.parse import urlparse
c = json.load(open(sys.argv[1]))
print(c.get("webserver_port") or 8000, c.get("socketio_port") or 9000,
      urlparse(c.get("redis_cache") or "redis://127.0.0.1:13000").port or 13000,
      urlparse(c.get("redis_queue") or "redis://127.0.0.1:11000").port or 11000,
      c.get("file_watcher_port") or 6787)
PYEOF
}

# bench_port_clashes BENCH — "other-bench: port port…" for every other known
# bench using one of BENCH's ports (empty when BENCH's ports are its own).
# Two benches on one Redis run each other's background jobs and mix caches;
# on one web/live-reload port, the second `bench start` fails.
bench_port_clashes() {
  local bench="$1" other mine theirs p shared
  mine=" $(bench_ports "${bench}") "
  [[ -n "${mine// /}" ]] || return 0
  for other in "${DISCOVERED_BENCHES[@]}"; do
    [[ "${other}" == "${bench}" || ! -d "${other}" ]] && continue
    theirs="$(bench_ports "${other}")"
    shared=""
    for p in ${theirs}; do
      [[ "${mine}" == *" ${p} "* ]] && shared+=" ${p}"
    done
    if [[ -n "${shared}" ]]; then echo "${other}:${shared}"; fi
  done
}

# _read_bench_ports — an existing bench's ports, from its own config.
_read_bench_ports() {
  local conf="${BENCH_DIR}/sites/common_site_config.json" values
  [[ -f "${conf}" ]] || return 0
  values="$(python3 - "${conf}" <<'PYEOF'
import json, sys
from urllib.parse import urlparse
c = json.load(open(sys.argv[1]))
print(c.get("webserver_port") or 8000)
print(c.get("socketio_port") or 9000)
print(urlparse(c.get("redis_cache", "redis://127.0.0.1:13000")).port or 13000)
print(urlparse(c.get("redis_queue", "redis://127.0.0.1:11000")).port or 11000)
print(c.get("file_watcher_port") or 6787)
PYEOF
)" || return 0
  { read -r WEB_PORT; read -r SOCKETIO_PORT; read -r REDIS_CACHE_PORT; read -r REDIS_QUEUE_PORT; read -r WATCHER_PORT; } <<< "${values}"
}

# ---- Applying the plan to the bench --------------------------------------------

# env_apply_ports — write this environment's ports into a bench the installer
# just created, and regenerate the files bench derives from them.
env_apply_ports() {
  [[ -n "${ENV_SLOT}" ]] || return 0      # existing bench: keep its ports
  cd "${BENCH_DIR}"
  export PATH="${HOME}/.local/bin:${PATH}"
  run_step "Giving ${ENV_ID} its own ports (web ${WEB_PORT}, socketio ${SOCKETIO_PORT}, redis ${REDIS_CACHE_PORT}/${REDIS_QUEUE_PORT}, live reload ${WATCHER_PORT})" \
    "environment ports" _env_write_ports
}

# _env_write_db_default — own database instance: make it the bench's default
# database server (common_site_config db_host/db_port), so a plain
# `bench new-site NAME` creates the site there, not on the system MariaDB.
# Run inside the bench.
_env_write_db_default() {
  [[ "${DB_MODE}" == "instance" && -n "${DB_INSTANCE_PORT}" ]] || return 0
  python3 - sites/common_site_config.json "${DB_INSTANCE_PORT}" <<'PYEOF'
import json, os, sys
path, port = sys.argv[1], int(sys.argv[2])
conf = json.load(open(path))
if conf.get("db_host") != "127.0.0.1" or conf.get("db_port") != port:
    conf.update(db_host="127.0.0.1", db_port=port)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(conf, f, indent=1, sort_keys=True)
    os.replace(tmp, path)
PYEOF
}

_env_write_ports() {
  bench set-config -g webserver_port "${WEB_PORT}"
  bench set-config -g socketio_port "${SOCKETIO_PORT}"
  bench set-config -g redis_cache "redis://127.0.0.1:${REDIS_CACHE_PORT}"
  bench set-config -g redis_queue "redis://127.0.0.1:${REDIS_QUEUE_PORT}"
  bench set-config -g redis_socketio "redis://127.0.0.1:${REDIS_QUEUE_PORT}"
  # Two benches watching on the same live-reload port: the second `bench
  # watch` dies with EADDRINUSE, and honcho stops its whole `bench start`.
  bench set-config -g file_watcher_port "${WATCHER_PORT}"
  _env_write_db_default
  bench setup redis
  # `bench setup procfile` has no --yes (it asks before overwriting), and
  # only the web port in the Procfile depends on the environment — socketio
  # and redis read theirs from the config just written. Set it in place.
  python3 - Procfile "${WEB_PORT}" <<'PYEOF'
import re, sys
path, port = sys.argv[1], sys.argv[2]
lines = open(path).read().split("\n")
for i, line in enumerate(lines):
    if line.startswith("web:"):
        line = re.sub(r"\s+--port\s+\d+", "", line).rstrip()
        lines[i] = f"{line} --port {port}"
open(path, "w").write("\n".join(lines))
PYEOF
}

# env_write_start_script — <bench>/with-node runs any command with this
# environment's exact Node.js (.nvmrc) and Frappe's own Yarn; <bench>/start
# is `with-node bench start`. The Procfile's Node-using processes (watch,
# socketio) go through with-node too, so even a plain `bench start` works
# whatever Node.js/Yarn the terminal (or another project) has selected.
#
# Isolation, both ways:
#   - nothing machine-wide changes: no nvm default, no shell profile edit,
#     no global yarn — other projects keep the Node.js/Yarn they had;
#   - nothing machine-wide is relied on: .nvmrc pins the exact version (so
#     another project's `nvm install 24.x` doesn't change it), with-node
#     puts that version's bin/ on PATH itself (no nvm.sh, no nvm default,
#     no ~/.npmrc involved), and Yarn is Frappe's private copy (a project's
#     `corepack enable` can't swap it). If another project uninstalls the
#     pinned version, the newest installed one of the same major is used,
#     with a warning.
env_write_start_script() {
  local major="${FRAPPE_CONFIG[node]}" exact=""
  if declare -F nvm_newest_installed >/dev/null; then
    exact="$(nvm_newest_installed "${major}")"
  fi
  # Keep an existing exact pin of the right major (repair must not move it).
  local current=""
  current="$(cat "${BENCH_DIR}/.nvmrc" 2>/dev/null || true)"
  if [[ "${current}" == "${major}".*.* && -d "${NVM_DIR_PATH}/versions/node/v${current}" ]]; then
    exact="${current}"
  fi
  echo "${exact:-${major}}" > "${BENCH_DIR}/.nvmrc"

  {
    echo '#!/usr/bin/env bash'
    echo '# Run a command with the Node.js version this Frappe environment needs'
    echo '# (.nvmrc) and Frappe'"'"'s own Yarn, whatever the terminal or other projects'
    echo '# have selected. Example:  ./with-node bench build'
    echo '# Generated by frappe-installer.'
    printf 'nvm_dir=%q\n' "${NVM_DIR_PATH}"
    printf 'yarn_bin=%q\n' "${YARN_DIR}/bin"
    cat <<'EOF'
set -e
bench_dir="$(dirname "$(readlink -f "$0")")"
want="$(cat "${bench_dir}/.nvmrc")"
node_bin="${nvm_dir}/versions/node/v${want}/bin"
if [ ! -x "${node_bin}/node" ]; then
  # Pinned version gone (or only a major is pinned): newest of that major.
  major="${want%%.*}"
  found="$(ls -d "${nvm_dir}/versions/node/v${major}."*/bin 2>/dev/null | sort -V | tail -n 1 || true)"
  if [ -z "${found}" ] || [ ! -x "${found}/node" ]; then
    echo "Node.js ${want} (needed by this Frappe) is not installed in ${nvm_dir}." >&2
    echo "Fix it with: NVM_DIR=\"${nvm_dir}\" bash -c '. \"\$NVM_DIR/nvm.sh\" && nvm install ${want}'" >&2
    echo "  or re-run the Frappe installer with --repair" >&2
    exit 1
  fi
  if [ "${want}" != "${major}" ]; then
    echo "with-node: Node.js ${want} is gone, using $("${found}/node" --version) instead." >&2
  fi
  node_bin="${found}"
fi
export PATH="${node_bin}:${yarn_bin}:${HOME}/.local/bin:${PATH}"
# Frappe's own tools only: ignore the terminal's npm global prefix and
# corepack-managed yarn versions.
unset npm_config_prefix NPM_CONFIG_PREFIX
export COREPACK_ENABLE_AUTO_PIN=0
exec "$@"
EOF
  } > "${BENCH_DIR}/with-node"
  cat > "${BENCH_DIR}/start" <<'EOF'
#!/usr/bin/env bash
# Start this Frappe environment with the Node.js version it needs (.nvmrc),
# independent of the terminal's default Node. Generated by frappe-installer.
set -e
cd "$(dirname "$(readlink -f "$0")")"
exec ./with-node bench start "$@"
EOF
  chmod 755 "${BENCH_DIR}/with-node" "${BENCH_DIR}/start"
  _env_procfile_with_node
}

# _env_procfile_with_node — prefix the Procfile's watch and socketio commands
# with ./with-node (idempotent). An absolute node path (Frappe 15 writes
# `/path/to/node apps/frappe/socketio.js`) becomes plain `node`, so the
# version comes from .nvmrc, not from whichever Node ran `bench init`.
_env_procfile_with_node() {
  [[ -f "${BENCH_DIR}/Procfile" ]] || return 0
  python3 - "${BENCH_DIR}/Procfile" <<'PYEOF'
import re, sys
path = sys.argv[1]
lines = open(path).read().split("\n")
for i, line in enumerate(lines):
    m = re.match(r"^(watch|socketio):\s*(.*)$", line)
    if not m or m.group(2).startswith("./with-node "):
        continue
    cmd = re.sub(r"^\S*/node(?=\s)", "node", m.group(2))
    lines[i] = f"{m.group(1)}: ./with-node {cmd}"
open(path, "w").write("\n".join(lines))
PYEOF
}

# ---- Registry --------------------------------------------------------------------
# environments.json entries: bench_path, framework_version, sites, plus
# id, slot, ports{web,socketio,redis_cache,redis_queue,db}, db_mode, type.

registry_env_save() {
  installer_home_init
  python3 - "${INSTALLER_REGISTRY}" "${BENCH_DIR}" "${ENV_ID}" "${ENV_SLOT}" \
    "${WEB_PORT}" "${SOCKETIO_PORT}" "${REDIS_CACHE_PORT}" "${REDIS_QUEUE_PORT}" \
    "${DB_INSTANCE_PORT}" "${DB_MODE}" "${ENVIRONMENT_TYPE:-}" "${SELECTED_FRAPPE_VERSION}" <<'PYEOF'
import json, os, sys
(reg, bench, env_id, slot, web, sio, rc, rq, db, db_mode, env_type, version) = sys.argv[1:13]
try:
    data = json.load(open(reg))
except (FileNotFoundError, json.JSONDecodeError):
    data = {"environments": []}
entry = next((e for e in data["environments"] if e.get("bench_path") == bench), None)
if entry is None:
    entry = {"bench_path": bench, "sites": []}
    data["environments"].append(entry)
entry.update({"id": env_id, "framework_version": version, "db_mode": db_mode,
              "environment_type": env_type})
if slot:
    entry["slot"] = int(slot)
    entry["ports"] = {"web": int(web), "socketio": int(sio), "redis_cache": int(rc),
                      "redis_queue": int(rq), "db": int(db) if db else None,
                      "watcher": 6787 + int(slot)}
os.umask(0o077)
tmp = reg + ".tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
os.replace(tmp, reg)
PYEOF
}

# registry_env_get BENCH — "id\x1fslot\x1fweb\x1fsio\x1frc\x1frq\x1fdb\x1fdb_mode"
# for a bench recorded with a slot; empty otherwise.
registry_env_get() {
  [[ -f "${INSTALLER_REGISTRY}" ]] || return 0
  python3 - "${INSTALLER_REGISTRY}" "$1" <<'PYEOF'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for e in data.get("environments", []):
    if e.get("bench_path") == sys.argv[2] and e.get("slot"):
        p = e.get("ports", {})
        print("\x1f".join(str(x if x is not None else "") for x in (
            e.get("id", ""), e["slot"], p.get("web"), p.get("socketio"),
            p.get("redis_cache"), p.get("redis_queue"), p.get("db"), e.get("db_mode", ""))))
PYEOF
}

registry_env_id_taken() {
  [[ -f "${INSTALLER_REGISTRY}" ]] || return 1
  python3 - "${INSTALLER_REGISTRY}" "$1" "${BENCH_DIR}" <<'PYEOF'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(1)
taken = any(e.get("id") == sys.argv[2] and e.get("bench_path") != sys.argv[3]
            for e in data.get("environments", []))
sys.exit(0 if taken else 1)
PYEOF
}

# registry_env_ports — every port recorded for any environment.
registry_env_ports() {
  [[ -f "${INSTALLER_REGISTRY}" ]] || return 0
  python3 - "${INSTALLER_REGISTRY}" <<'PYEOF'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
ports = [str(v) for e in data.get("environments", []) for v in (e.get("ports") or {}).values() if v]
print(" ".join(ports))
PYEOF
}

# ---- Isolation proof ---------------------------------------------------------------
# A fingerprint of everything the install must not touch: every other bench's
# configs, and — when this environment has its own database — the shared
# MariaDB server's config. Taken before installing, compared after.

ISOLATION_BEFORE=""
ISOLATION_PROOF=""

# _hash_files FILE... — short hash of the readable files among FILE...
# (names included, so a file appearing or vanishing changes it too). Missing
# or root-only files are skipped the same way every time; never fails.
_hash_files() {
  local f
  {
    for f in "$@"; do
      if [[ -f "${f}" && -r "${f}" ]]; then
        printf '%s\n' "${f}"
        cat -- "${f}"
      fi
    done
  } | sha256sum | cut -c1-16 || true
}

_isolation_fingerprint() {
  local b
  for b in "${DISCOVERED_BENCHES[@]}"; do
    if [[ "${b}" == "${BENCH_DIR}" || ! -d "${b}" ]]; then continue; fi
    local -a files=("${b}/sites/common_site_config.json" "${b}/Procfile" "${b}/apps.txt")
    files+=("${b}"/sites/*/site_config.json "${b}"/config/*.conf)
    printf '%s\t%s\n' "${b}" "$(_hash_files "${files[@]}")"
  done
  # The shared server's config — only if that server existed before (a first
  # install of the mariadb-server package legitimately adds files there).
  if [[ "${DB_MODE}" != "shared" && "${ISOLATION_SERVER_EXISTED:-0}" -eq 1 && -d /etc/mysql ]]; then
    local -a conf=()
    mapfile -t conf < <(find /etc/mysql -type f 2>/dev/null | sort || true)
    printf '%s\t%s\n' "/etc/mysql" "$(_hash_files "${conf[@]}")"
  fi
}

isolation_snapshot() {
  ISOLATION_SERVER_EXISTED=0
  if dpkg -s mariadb-server >/dev/null 2>&1; then ISOLATION_SERVER_EXISTED=1; fi
  ISOLATION_BEFORE="$(_isolation_fingerprint)"
}

# _verify_isolation — every other environment is byte-for-byte unchanged.
_verify_isolation() {
  [[ -n "${ISOLATION_BEFORE}" ]] || return 0
  local after changed="" line
  after="$(_isolation_fingerprint)"
  while IFS=$'\t' read -r path hash; do
    [[ -n "${path}" ]] || continue
    if ! grep -qxF "${path}"$'\t'"${hash}" <<< "${after}"; then
      changed+=" $(ui_short_path "${path}")"
    fi
  done <<< "${ISOLATION_BEFORE}"
  local count
  count="$(grep -c . <<< "${ISOLATION_BEFORE}" || true)"
  if [[ -z "${changed}" ]]; then
    _vpass "Isolation: ${count} other environment item(s) untouched"
    ISOLATION_PROOF="Isolated: ${count} other environment item(s) verified untouched"
  else
    _vfail "Isolation: changed outside this environment:${changed}"
  fi
}

# ---- Impact report ----------------------------------------------------------------

# isolation_summary_fields — the environment part of the installation summary.
isolation_summary_fields() {
  ui_summary_field "Environment" "${ENV_ID}"
  ui_summary_field "Ports" "web ${WEB_PORT} · socketio ${SOCKETIO_PORT} · redis ${REDIS_CACHE_PORT}/${REDIS_QUEUE_PORT}"
  case "${DB_MODE}" in
    instance) ui_summary_field "Database" "own MariaDB instance (frappe-db@${ENV_ID}, 127.0.0.1:${DB_INSTANCE_PORT})" ;;
    external) ui_summary_field "Database" "external server (${MARIADB_EXTERNAL_CNF})" ;;
    *)        ui_summary_field "Database" "shared local MariaDB server (as this bench already uses)" ;;
  esac
  local others="${#DISCOVERED_BENCHES[@]}"
  [[ " ${DISCOVERED_BENCHES[*]} " == *" ${BENCH_DIR} "* ]] && others=$((others - 1))
  if [[ "${others}" -gt 0 ]]; then
    ui_summary_field "Not touched" "${others} other Frappe environment(s)$([[ "${DB_MODE}" == "instance" ]] && echo ", the shared MariaDB server")"
  fi
}
