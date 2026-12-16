#!/usr/bin/env bash
# ============================================================================
# lib/newsite.sh — Create another site in an existing bench
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.
#
# `--new-site [NAME]`, or "New site" in the "Frappe found" menu. The user picks
# the bench and types a name; everything else is done here: the bench's
# database (its own instance, started if stopped, or the system MariaDB), the
# admin login and root password, `bench new-site`, the hosts entry (local) or
# nginx (production), the credentials file — and, if wanted, apps.

# pick_existing_bench PROMPT — BENCH_DIR from --path, the only bench, or a menu.
pick_existing_bench() {
  local prompt="$1" bench=""
  if [[ -n "${INSTALL_PATH}" ]]; then
    bench="${INSTALL_PATH%/}/${BENCH_SUBDIR}"
    # --path may be the bench itself.
    if ! is_valid_bench_dir "${bench}" && is_valid_bench_dir "${INSTALL_PATH%/}"; then
      bench="${INSTALL_PATH%/}"
    fi
  elif [[ "${#DISCOVERED_BENCHES[@]}" -eq 1 ]]; then
    bench="${DISCOVERED_BENCHES[0]}"
  elif [[ "${#DISCOVERED_BENCHES[@]}" -gt 1 && "${NON_INTERACTIVE}" -ne 1 ]]; then
    local -a cards=() b
    for b in "${DISCOVERED_BENCHES[@]}"; do
      cards+=("Frappe $(detect_bench_frappe_version "${b}")|$(ui_short_path "${b}")|Sites: $(bench_site_names "${b}")")
    done
    cards+=("Exit")
    local pick
    pick="$(ui_select "${prompt}" 1 "${cards[@]}")"
    if [[ "${pick}" -eq "${#cards[@]}" ]]; then
      user_cancel "You chose Exit when picking the bench."
    fi
    bench="${DISCOVERED_BENCHES[pick-1]}"
  elif [[ "${#DISCOVERED_BENCHES[@]}" -eq 0 ]]; then
    fail_fatal "No Frappe bench found on this machine. Install Frappe first: ${INSTALLER_RERUN}"
    exit 2
  else
    fail_fatal "Several benches found: say which one with --path, e.g. --path ~/frappe16"
    exit 2
  fi
  if ! is_valid_bench_dir "${bench}"; then
    fail_fatal "No bench found at ${bench}"
    exit 2
  fi
  BENCH_DIR="${bench}"
}

# _newsite_ask_name — SITE_NAME from --new-site NAME, or asked; a valid name
# this bench doesn't have yet.
_newsite_ask_name() {
  local name="${SITE_NAME}" other tries=0
  while true; do
    if [[ -z "${name}" ]]; then
      if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
        fail_fatal "--non-interactive needs the name: --new-site NAME"
        exit 2
      fi
      name="$(ui_ask "Name of the new site (e.g. mysite.local)" "")"
    fi
    name="$(echo "${name}" | tr '[:upper:]' '[:lower:]')"
    if ! _validate_site_name "${name}"; then
      ui_warn "'${name}' isn't a valid site name: letters, digits, dots and dashes, with at least one dot (mysite.local)."
    elif [[ -d "${BENCH_DIR}/sites/${name}" ]]; then
      ui_warn "This bench already has a site called ${name}."
    else
      other="$(site_name_used_elsewhere "${name}")"
      if [[ -n "${other}" ]]; then
        ui_warn "${name} is also a site in $(ui_short_path "${other}") — the browser can only reach one of them by that name."
        if [[ "${NON_INTERACTIVE}" -eq 1 ]] || ui_confirm "Use ${name} anyway?" 1; then
          SITE_NAME="${name}"; return 0
        fi
      else
        SITE_NAME="${name}"; return 0
      fi
    fi
    [[ "${NON_INTERACTIVE}" -eq 1 ]] && exit 2
    name=""
    tries=$((tries + 1))
    [[ "${tries}" -lt 5 ]] || user_cancel "No usable site name was given."
  done
}

# _newsite_db_start — start the private database and wait until it answers.
_newsite_db_start() {
  priv db-start "${ENV_ID}" || return 1
  local i
  for i in $(seq 1 60); do
    _mariadb_cnf_works "$(db_instance_admin_cnf)" && return 0
    sleep 1
  done
  echo "$(db_instance_unit) started but doesn't answer yet"
  return 1
}

# _newsite_database — make the bench's database reachable and its admin
# login and root password known (sets DB_MODE, ENV_ID, MARIADB_ADMIN_*, DB_HOST…).
_newsite_database() {
  local entry id slot w s rc rq dbp mode
  entry="$(registry_env_get "${BENCH_DIR}")"
  IFS=$'\x1f' read -r id slot w s rc rq dbp mode <<< "${entry}"

  if [[ "${mode}" == "instance" && "${id}" =~ ^[A-Za-z0-9_.-]+$ && "${dbp}" =~ ^[0-9]+$ ]]; then
    DB_MODE="instance"; ENV_ID="${id}"; ENV_SLOT="${slot}"; DB_INSTANCE_PORT="${dbp}"
    # Is it running? (no root needed to ask) — if not, the admin helper starts it.
    if ! systemctl is-active --quiet "$(db_instance_unit)" 2>/dev/null; then
      if ! run_step "Starting this environment's database ($(db_instance_unit))" "start db instance" \
          _newsite_db_start; then
        fail_fatal "$(db_instance_unit) isn't running, and starting it needs root (no sudo was available)."
        ui_line "  Start it yourself, then run this again:  $(priv_manual_hint db-start "${ENV_ID}")"
        exit 1
      fi
    fi
    if ! _db_instance_admin; then
      fail_fatal "Could not get an admin login for $(db_instance_unit)."
      exit 1
    fi
    mariadb_root_password_ensure "${ENV_ID}'s own database" "${INSTALLER_HOME}/envs/${ENV_ID}/db-root.cnf" \
      127.0.0.1 "${DB_INSTANCE_PORT}" "${SUDO[@]}" mariadb --socket="$(db_instance_socket)" -u root
    _use_admin_cnf "$(db_instance_admin_cnf)"
    # So that a plain `bench new-site` later also finds this database.
    (cd "${BENCH_DIR}" && _env_write_db_default)
    ui_ok "Database: $(db_instance_unit) on 127.0.0.1:${DB_INSTANCE_PORT} (this environment's own)"
  else
    DB_MODE="shared"
    ENV_ID="${id:-$(basename "$(dirname "${BENCH_DIR}")")}"
    if ! mariadb_is_external; then
      if ! svc_is_active mariadb; then
        run_step "Starting MariaDB" "start mariadb" svc_start mariadb || { fail_fatal "MariaDB did not start."; exit 1; }
      fi
    fi
    detect_mariadb_admin_auth || exit 1
    if ! mariadb_is_external; then
      mariadb_root_password_ensure "this machine's MariaDB server" "${MARIADB_ROOT_CNF_SHARED}" "" "" \
        "${SUDO[@]}" mariadb -u root
    fi
    ui_ok "Database: this machine's MariaDB server"
  fi
}

# new_site_manager — create a site in BENCH_DIR (set), end to end.
new_site_manager() {
  APPS_RUNNING=1
  TASK_FAIL_TITLE="SITE CREATION FAILED"
  TASK_RERUN="--new-site"
  CURRENT_STAGE="Creating a site"

  SELECTED_FRAPPE_VERSION="$(detect_bench_frappe_version "${BENCH_DIR}")"
  case "${SELECTED_FRAPPE_VERSION}" in
    15|16) _apply_version_config "${SELECTED_FRAPPE_VERSION}" ;;
    *)
      fail_fatal "Sites can be created in Frappe 15 and 16 benches; $(ui_short_path "${BENCH_DIR}") is '${SELECTED_FRAPPE_VERSION}'."
      exit 2 ;;
  esac
  INSTALL_PATH="$(dirname "${BENCH_DIR}")"
  BENCH_SUBDIR="$(basename "${BENCH_DIR}")"
  export PATH="${HOME}/.local/bin:${PATH}"
  ENVIRONMENT_TYPE="local"
  _apps_is_production && ENVIRONMENT_TYPE="prod"
  WEB_PORT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("webserver_port", 8000))' \
    "${BENCH_DIR}/sites/common_site_config.json" 2>/dev/null || echo 8000)"

  ui_blank
  ui_info "New site in $(ui_short_path "${BENCH_DIR}") (Frappe ${SELECTED_FRAPPE_VERSION})"
  _newsite_ask_name
  ADMIN_PASSWORD=""
  prompt_admin_password
  # No general sudo: the database logins are saved, and the few root steps
  # (hosts entry, starting a stopped database, nginx) use the admin helper.
  _newsite_database

  cd "${BENCH_DIR}"
  nvm_load
  bench_redis_start
  create_site || exit 1
  configure_hosts_file
  if [[ "${ENVIRONMENT_TYPE}" == "prod" ]]; then
    run_step "Enabling the scheduler for ${SITE_NAME}" "bench enable-scheduler" \
      bench --site "${SITE_NAME}" enable-scheduler || true
    if run_step "Adding ${SITE_NAME} to nginx" "bench setup nginx" \
        bench setup nginx --yes --logging combined --log_format combined; then
      priv nginx-reload >> "${LOG_FILE}" 2>&1 || \
        ui_warn "nginx wasn't reloaded (needs root). Run: $(priv_manual_hint nginx-reload)"
    fi
  fi
  bench_redis_stop
  write_credentials_file

  local show=1
  [[ "${NON_INTERACTIVE}" -eq 1 ]] && show=0
  local -a lines=("✔ Site ${SITE_NAME} created" ""
    "Open        http://${SITE_NAME}$([[ "${ENVIRONMENT_TYPE}" == "prod" ]] || echo ":${WEB_PORT}")"
    "Login       Administrator")
  if [[ "${show}" -eq 1 ]]; then
    lines+=("Password    ${ADMIN_PASSWORD}")
    [[ -n "${MARIADB_ROOT_PASSWORD}" ]] && lines+=("" "MariaDB root password (bench new-site asks for it): ${MARIADB_ROOT_PASSWORD}")
  fi
  lines+=("" "All passwords: ${CREDENTIALS_FILE}")
  if [[ "${ENVIRONMENT_TYPE}" != "prod" ]]; then
    if [[ -x "${BENCH_DIR}/start" ]]; then
      lines+=("Start Frappe: cd $(ui_short_path "${BENCH_DIR}") && ./start   (if it's running, restart it)")
    else
      lines+=("Start Frappe: cd $(ui_short_path "${BENCH_DIR}") && bench start   (if it's running, restart it)")
    fi
  fi
  ui_blank
  ui_box "${C_GREEN}" "${lines[@]}"

  if [[ "${NON_INTERACTIVE}" -ne 1 ]] && ui_confirm "Install apps on ${SITE_NAME} now (ERPNext, HR, CRM… or a Git link)?" 1; then
    apps_manager
  fi
}

# run_new_site — the `--new-site` run.
run_new_site() {
  ui_banner
  log_init
  ui_line "${C_DIM}Log: ${LOG_FILE}${C_RESET}"
  detect_os >/dev/null
  registry_init
  ui_blank
  discover_environments
  pick_existing_bench "Create the new site in which Frappe bench?"
  new_site_manager
  exit 0
}
