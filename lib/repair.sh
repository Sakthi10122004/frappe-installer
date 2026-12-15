#!/usr/bin/env bash
# ============================================================================
# lib/repair.sh — Fix an existing Frappe install (--repair, "Fix problems")
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.
#
# Repair is the "keep" install mode: the normal install flow runs on the
# existing bench, and every step that finds its part already in place skips
# it, so only what is missing or broken gets done (services started, the
# right Node.js installed, migrations run, ...). This module adds:
#   - repair_diagnose: a read-only scan that names the problems up front,
#   - fixes for bench-level damage the install steps don't cover
#     (Python environment, Redis config), and
#   - a before/after report at the end.
# Data is never deleted: a site that has to be recreated is archived first.

REPAIR_PROBLEMS=()          # found by the last repair_diagnose
REPAIR_PROBLEMS_BEFORE=()   # found before repairing, for the final report
REPAIR_FIXED_COUNT=0
REPAIR_NOTES=()             # worth knowing, but not something repair changes

# repair_diagnose BENCH SITE VERSION — fill REPAIR_PROBLEMS with what is
# wrong with BENCH (and its site SITE). Read-only: changes nothing.
repair_diagnose() {
  # `local` scoping: the helpers called below read BENCH_DIR.
  local BENCH_DIR="$1" site="$2" ver="$3"
  REPAIR_PROBLEMS=()
  REPAIR_NOTES=()
  [[ -d "${BENCH_DIR}" ]] || return 0

  local node=""
  case "${ver}" in
    15) node="${FRAPPE_15_CONFIG[node]}" ;;
    16) node="${FRAPPE_16_CONFIG[node]}" ;;
  esac

  # Node.js: the bench must pin its own version, or `bench start` uses
  # whatever the terminal has (Frappe 16 on Node 22: `bench watch` fails and
  # takes every other process down with it).
  if [[ -n "${node}" ]]; then
    local pinned=""
    pinned="$(cat "${BENCH_DIR}/.nvmrc" 2>/dev/null || true)"
    if [[ ! -x "${BENCH_DIR}/with-node" || ! -x "${BENCH_DIR}/start" || "${pinned%%.*}" != "${node}" ]] \
       || ! grep -q '^yarn_bin=' "${BENCH_DIR}/with-node" 2>/dev/null \
       || ! _repair_procfile_pinned; then
      REPAIR_PROBLEMS+=("Node.js/Yarn aren't pinned for this bench: 'bench start' uses whatever the terminal has (Frappe ${ver} needs Node.js ${node}, Yarn 1)")
    fi
    if ! _repair_nvm_has "${node}"; then
      REPAIR_PROBLEMS+=("Node.js ${node} is not installed")
    elif [[ "${pinned}" == "${node}".*.* && ! -x "${NVM_DIR_PATH}/versions/node/v${pinned}/bin/node" ]]; then
      REPAIR_PROBLEMS+=("Node.js ${pinned}, pinned for this bench, was removed (e.g. by another project's nvm uninstall)")
    fi
  fi

  # Frappe's own Yarn 1
  if [[ ! -x "${YARN_DIR}/bin/yarn" ]]; then
    REPAIR_PROBLEMS+=("Frappe's own Yarn ${YARN_VERSION} isn't installed (bench build would use whatever yarn is on PATH)")
  fi

  # Time-zone data inside the bench (old names such as Asia/Calcutta are no
  # longer in the system tzdata of newer Ubuntu/Debian)
  if [[ -x "${BENCH_DIR}/env/bin/python" ]] && \
     ! "${BENCH_DIR}/env/bin/python" -c "import tzdata" >/dev/null 2>&1; then
    REPAIR_PROBLEMS+=("The bench has no time-zone data of its own (sites using names like Asia/Calcutta fail on newer systems)")
  fi

  # Python environment
  if ! _repair_python_env_ok; then
    REPAIR_PROBLEMS+=("The bench's Python environment is broken (frappe can't be imported)")
  fi

  # Bench Redis config (bench start, migrate and build need it)
  if [[ ! -f "${BENCH_DIR}/config/redis_cache.conf" || ! -f "${BENCH_DIR}/config/redis_queue.conf" ]]; then
    REPAIR_PROBLEMS+=("The bench's Redis config files are missing (config/redis_*.conf)")
  fi

  # Passwords left behind by an installer run that crashed mid-way
  if grep -q '"_installer_temp_keys"' "${BENCH_DIR}/sites/common_site_config.json" 2>/dev/null; then
    REPAIR_PROBLEMS+=("Temporary database passwords were left in sites/common_site_config.json")
  fi

  # The site
  if [[ -n "${site}" ]]; then
    if [[ ! -d "${BENCH_DIR}/sites/${site}" ]]; then
      REPAIR_PROBLEMS+=("Site ${site} doesn't exist")
    elif ! _verify_site_db_connection "${site}"; then
      REPAIR_PROBLEMS+=("Site ${site} can't connect to its database (is MariaDB running?)")
    elif ! site_install_complete "${site}"; then
      REPAIR_PROBLEMS+=("Site ${site} was never fully set up (no users): every page fails with HTTP 500")
    fi
    if ! getent hosts "${site}" >/dev/null 2>&1; then
      REPAIR_PROBLEMS+=("${site} doesn't resolve to any address (no /etc/hosts entry)")
    fi
  fi

  # Ports shared with another bench (one Redis = each other's jobs/caches)
  local clash clashes="" redis_shared=0 mine_redis
  mine_redis="$(bench_ports "${BENCH_DIR}" | awk '{print " " $3 " " $4 " "}')"
  while IFS= read -r clash; do
    [[ -n "${clash}" ]] || continue
    local p list=""
    for p in ${clash#*:}; do
      list+="${list:+, }${p}"
      [[ "${mine_redis}" == *" ${p} "* ]] && redis_shared=1
    done
    clashes+="${clashes:+; }$(ui_short_path "$(dirname "${clash%%:*}")") (${list})"
  done < <(bench_port_clashes "${BENCH_DIR}")
  if [[ -n "${clashes}" ]]; then
    if [[ "${redis_shared}" -eq 1 ]]; then
      REPAIR_PROBLEMS+=("Shares ports with other benches — ${clashes}: run together, one bench's workers would run the other's background jobs and their caches would mix")
    else
      REPAIR_PROBLEMS+=("Shares ports with other benches — ${clashes}: run together, the second 'bench start' fails")
    fi
  fi

  # Site name also used by another bench: browsers keep login cookies per
  # host name (not per port), so signing in to one signs you out of the other.
  local other
  if [[ -n "${site}" ]]; then
    for other in "${DISCOVERED_BENCHES[@]}"; do
      [[ "${other}" != "${BENCH_DIR}" && -d "${other}/sites/${site}" ]] || continue
      REPAIR_NOTES+=("Site name ${site} is also used by $(ui_short_path "${other}"): the browser shares one login between them (signing in to one signs you out of the other). Create new sites with their own names, e.g. bench new-site $(basename "$(dirname "${BENCH_DIR}")").local")
    done
  fi

  # Folder named after another Frappe version (upgraded in place)
  local folder folder_ver
  folder="$(basename "$(dirname "${BENCH_DIR}")")"
  folder_ver="$(sed -nE 's/^frappe-?([0-9]+)([^0-9].*)?$/\1/p' <<< "${folder}")"
  if [[ -n "${folder_ver}" && -n "${ver}" && "${folder_ver}" != "${ver}" ]]; then
    REPAIR_NOTES+=("The folder is called ${folder} but holds Frappe ${ver} (upgraded in place). That's only a name: moving the bench would break it (its Python environment and services use the full path), so it's left as is.")
  fi

  # Frontend assets
  if ! assets_complete; then
    REPAIR_PROBLEMS+=("Frontend assets are missing or incomplete (pages load without styles/scripts)")
  fi
}

# repair_print_problems — show REPAIR_PROBLEMS (or that there are none).
repair_print_problems() {
  local p
  if [[ "${#REPAIR_PROBLEMS[@]}" -eq 0 ]]; then
    ui_ok "No problems found"
  else
    ui_warn "Found ${#REPAIR_PROBLEMS[@]} problem(s):"
    for p in "${REPAIR_PROBLEMS[@]}"; do
      ui_line "    ${C_YELLOW}•${C_RESET} ${p}"
    done
  fi
  for p in "${REPAIR_NOTES[@]}"; do
    ui_info "Note: ${p}"
  done
}

# repair_report_before — in repair mode, scan and list what will be fixed.
repair_report_before() {
  [[ "${INSTALL_MODE}" == "keep" ]] || return 0
  ui_info "Checking $(ui_short_path "${BENCH_DIR}") for problems (read-only)..."
  repair_diagnose "${BENCH_DIR}" "${SITE_NAME}" "${SELECTED_FRAPPE_VERSION}"
  repair_print_problems
  REPAIR_PROBLEMS_BEFORE=("${REPAIR_PROBLEMS[@]}")
  if [[ "${#REPAIR_PROBLEMS[@]}" -eq 0 ]]; then
    ui_line "  ${C_DIM}Every install step is still checked and the health checks run again.${C_RESET}"
  else
    ui_line "  ${C_DIM}These are fixed below. Nothing is upgraded and no data is deleted.${C_RESET}"
  fi
}

# repair_report_after — after verification: what was fixed, what is left.
repair_report_after() {
  [[ "${INSTALL_MODE}" == "keep" ]] || return 0
  [[ "${#REPAIR_PROBLEMS_BEFORE[@]}" -gt 0 ]] || return 0
  repair_diagnose "${BENCH_DIR}" "${SITE_NAME}" "${SELECTED_FRAPPE_VERSION}"
  local p q left fixed=0
  ui_blank
  ui_line "  ${C_BOLD}Repair results${C_RESET}"
  for p in "${REPAIR_PROBLEMS_BEFORE[@]}"; do
    left=0
    for q in "${REPAIR_PROBLEMS[@]}"; do
      [[ "${p}" == "${q}" ]] && left=1
    done
    if [[ "${left}" -eq 1 ]]; then
      ui_fail "Still there: ${p}"
    else
      ui_ok "Fixed: ${p}"
      fixed=$((fixed + 1))
    fi
  done
  REPAIR_FIXED_COUNT="${fixed}"
  _verify_highlights             # so the success screen mentions the repair
}

# repair_bench_files — repair-mode fixes for damage inside the bench that
# the install steps don't cover. Runs after init_bench (bench exists).
repair_bench_files() {
  [[ "${INSTALL_MODE}" == "keep" ]] || return 0
  cd "${BENCH_DIR}"
  export PATH="${HOME}/.local/bin:${PATH}"
  nvm_load

  _bench_secrets clear

  if ! _repair_python_env_ok; then
    if [[ ! -x env/bin/python ]] || ! env/bin/python -c "pass" >/dev/null 2>&1; then
      # The interpreter itself is gone (e.g. its Python was removed):
      # rebuild the env. bench keeps the old one in archived/envs/.
      local python_path
      python_path="$(uv python find "${FRAPPE_CONFIG[python]}")"
      run_step "Rebuilding the Python environment on Python ${FRAPPE_CONFIG[python]}" "bench migrate-env" \
        bench migrate-env "${python_path}"
    else
      run_step "Reinstalling the bench's Python packages" "bench setup requirements" \
        bench setup requirements --python
    fi
    if ! _repair_python_env_ok; then
      fail_fatal "The bench's Python environment is still broken (frappe can't be imported)."
      ui_line "  See the log for the pip error: ${LOG_FILE}"
      return 1
    fi
    ui_ok "Python environment repaired"
  fi

  if [[ ! -f config/redis_cache.conf || ! -f config/redis_queue.conf ]]; then
    run_step "Recreating the bench's Redis config" "bench setup redis" \
      bench setup redis
  fi
}

# ---- Helpers ------------------------------------------------------------------

# _repair_nvm_has MAJOR — an nvm-installed Node.js MAJOR.x exists.
_repair_nvm_has() {
  local d
  for d in "${NVM_DIR_PATH}"/versions/node/v"$1".*; do
    [[ -x "${d}/bin/node" ]] && return 0
  done
  return 1
}

# _repair_python_env_ok — the bench's env imports frappe.
_repair_python_env_ok() {
  [[ -x "${BENCH_DIR}/env/bin/python" ]] && \
    "${BENCH_DIR}/env/bin/python" -c "import frappe" >/dev/null 2>&1
}

# _repair_procfile_pinned — watch/socketio in the Procfile go through
# ./with-node (or there is no Procfile, e.g. production-only benches).
_repair_procfile_pinned() {
  local procfile="${BENCH_DIR}/Procfile"
  [[ -f "${procfile}" ]] || return 0
  awk '/^(watch|socketio):/ && !/^[a-z]+: \.\/with-node / { bad = 1 } END { exit bad }' "${procfile}"
}

# assets_complete — sites/assets/assets.json exists and every file it
# lists is on disk (an interrupted build leaves the manifest pointing at
# bundles that were never written).
assets_complete() {
  local manifest="${BENCH_DIR}/sites/assets/assets.json"
  [[ -s "${manifest}" ]] || return 1
  python3 - "${BENCH_DIR}/sites" "${manifest}" <<'PYEOF'
import json, os, sys
sites, manifest = sys.argv[1], sys.argv[2]
try:
    data = json.load(open(manifest))
except Exception:
    sys.exit(1)
for path in data.values():
    if isinstance(path, str) and path.startswith("/assets/"):
        if not os.path.exists(os.path.join(sites, path.lstrip("/"))):
            sys.exit(1)
PYEOF
}
