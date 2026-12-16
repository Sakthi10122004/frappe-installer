#!/usr/bin/env bash
#
# install-frappe.sh — Universal Frappe Framework Installer & Environment Manager
#
# Supports: Frappe 15, Frappe 16
# Target OS: Ubuntu 22.04+, Debian 12+ (version-aware warnings)
# Target arch: x86_64/amd64, aarch64/arm64
#
# Usage:
#   ./install-frappe.sh                        # interactive install
#   ./install-frappe.sh --version 16           # specify Frappe version
#   ./install-frappe.sh --path /custom/path    # custom install path
#   ./install-frappe.sh --site mysite.local    # custom site name
#   ./install-frappe.sh --non-interactive      # no prompts
#   ./install-frappe.sh --check                # system check (no changes)
#   ./install-frappe.sh --doctor --component mariadb   # diagnose MariaDB
#   ./install-frappe.sh --list                 # list environments
#   ./install-frappe.sh --repair               # find and fix problems in an existing install
#   ./install-frappe.sh --apps                 # install apps (ERPNext, HR, CRM… or a Git link) into a site
#   ./install-frappe.sh --new-site             # create another site in an existing bench
#   ./install-frappe.sh --dashboard            # bench manager web page (all benches, sites, apps, DBs)
#   ./install-frappe.sh --help                 # show help
#
# See README.md for full documentation.

set -Eeuo pipefail

# The terminal's own PATH, before the installer adds nvm/uv to it — used to
# tell whether *this* terminal will find the right Node.js afterwards.
INSTALLER_ORIGINAL_PATH="${PATH}"

# ---- Determine script directory (handles spaces in paths) -------------------
# Installed with npm, this file is run through a symlink in node_modules/.bin;
# resolve it so lib/ is found next to the real file.
SCRIPT_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

# ---- Source all library modules ---------------------------------------------
source "${SCRIPT_DIR}/lib/constants.sh"
source "${SCRIPT_DIR}/lib/ui.sh"
source "${SCRIPT_DIR}/lib/logging.sh"
source "${SCRIPT_DIR}/lib/errors.sh"
source "${SCRIPT_DIR}/lib/download.sh"
source "${SCRIPT_DIR}/lib/heal.sh"
source "${SCRIPT_DIR}/lib/os.sh"
source "${SCRIPT_DIR}/lib/state.sh"
source "${SCRIPT_DIR}/lib/dependencies.sh"
source "${SCRIPT_DIR}/lib/python.sh"
source "${SCRIPT_DIR}/lib/node.sh"
source "${SCRIPT_DIR}/lib/mariadb.sh"
source "${SCRIPT_DIR}/lib/db_instance.sh"
source "${SCRIPT_DIR}/lib/isolation.sh"
source "${SCRIPT_DIR}/lib/redis.sh"
source "${SCRIPT_DIR}/lib/wkhtmltopdf.sh"
source "${SCRIPT_DIR}/lib/bench.sh"
source "${SCRIPT_DIR}/lib/site.sh"
source "${SCRIPT_DIR}/lib/credentials.sh"
source "${SCRIPT_DIR}/lib/verification.sh"
source "${SCRIPT_DIR}/lib/repair.sh"
source "${SCRIPT_DIR}/lib/privileged.sh"
source "${SCRIPT_DIR}/lib/apps.sh"
source "${SCRIPT_DIR}/lib/newsite.sh"
source "${SCRIPT_DIR}/lib/dashboard.sh"
source "${SCRIPT_DIR}/lib/diagnostics.sh"
source "${SCRIPT_DIR}/lib/lifecycle.sh"
source "${SCRIPT_DIR}/lib/production.sh"

# ============================================================================
# ARGUMENT PARSING
# ============================================================================

print_help() {
  cat <<EOF
${INSTALLER_NAME} v${INSTALLER_VERSION}

Universal Frappe Framework Installer & Environment Manager.

USAGE:
  ${INSTALLER_RERUN} [OPTIONS]

OPTIONS:
  --version VERSION    Frappe version to install (15 or 16). Default: interactive
  --path PATH          Installation directory. Default: ~/frappe<VERSION>
                       The bench will be created at PATH/frappe-bench
  --site SITE_NAME     Site name to create. Default: frappe.local
  --env TYPE           Environment type (local or prod). Default: interactive
  --domain NAME        Production: the site's domain (e.g. erp.example.com)
  --letsencrypt-email EMAIL
                       Production: get a Let's Encrypt HTTPS certificate
  --no-firewall        Production: don't enable ufw
  --no-fallback        Fail instead of falling back to the shared MariaDB server
                       when this environment's private database can't be created
  --repair             Find and fix problems in an existing Frappe install
                       (same as --action repair). Nothing is upgraded and no
                       data is deleted. Several benches: it asks which one
                       (in scripts, add --path).
  --action ACTION      Existing bench at --path: repair | update | upgrade
                       (keep = repair)
  --apps               Install Frappe apps into an existing bench and site:
                       pick from a list (ERPNext, HR, CRM, Helpdesk, LMS, …)
                       or paste a Git link and choose its branch.
  --add-app APP        For scripts: install APP (a name from --list-apps, a Git
                       link, or owner/repo for GitHub). Repeat for more apps.
                       Use with --path and --site.
  --branch BRANCH      Branch for the --add-app just before it. Default: the
                       branch matching the bench (version-15/16), else main.
  --list-apps          List the apps you can install by name.
  --dashboard          Bench manager web page on this computer: every bench,
                       its sites, apps and database structure, live; start/stop,
                       backup, repair, new site, install app. --port N to pick
                       the port (default 8790).
  --new-site [NAME]    Create another site in an existing bench (pick it, or
                       --path). Handles the database login, root password,
                       hosts entry and credentials; offers apps afterwards.
  --non-interactive    Never prompt. Fail instead of asking.
  --no-animation       Plain, static output (also: FRAPPE_INSTALLER_NO_ANIMATION=1;
                       NO_COLOR=1 turns off colors too).
  --check              System check — make no changes, report status.
  --doctor --component mariadb
                       Diagnose MariaDB problems and suggest fixes.
  --list               List all detected Frappe environments.
  -h, --help           Show this help and exit.

EXAMPLES:
  ${INSTALLER_RERUN}
  ${INSTALLER_RERUN} --version 16
  ${INSTALLER_RERUN} --version 15 --site college.local
  ${INSTALLER_RERUN} --env prod --version 16
  ${INSTALLER_RERUN} --non-interactive --env local --version 16 --site dev.local
  ${INSTALLER_RERUN} --non-interactive --env prod --version 16 \
      --domain erp.example.com --letsencrypt-email admin@example.com
  ${INSTALLER_RERUN} --non-interactive --env local --path ~/frappe15 --action upgrade --version 16
  ${INSTALLER_RERUN} --repair --path ~/frappe16
  ${INSTALLER_RERUN} --apps
  ${INSTALLER_RERUN} --new-site shop.local --path ~/frappe16
  ${INSTALLER_RERUN} --non-interactive --path ~/frappe16 --site erp.local --add-app erpnext --add-app hrms
  ${INSTALLER_RERUN} --path ~/frappe15 --add-app https://github.com/owner/my_app --branch develop

Re-running this script is safe: it detects what is already installed and
configured, and only performs the steps that are still needed.
EOF
}

parse_args() {
  RUN_MODE="install"  # install, check, doctor, list, apps, list-apps, new-site, dashboard

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version)
        [[ $# -ge 2 ]] || { echo "Error: --version requires a value (15 or 16)" >&2; exit 2; }
        SELECTED_FRAPPE_VERSION="$2"; shift 2 ;;
      --version=*)
        SELECTED_FRAPPE_VERSION="${1#*=}"; shift ;;
      --path)
        [[ $# -ge 2 ]] || { echo "Error: --path requires a value" >&2; exit 2; }
        INSTALL_PATH="$2"; shift 2 ;;
      --path=*)
        INSTALL_PATH="${1#*=}"; shift ;;
      --site)
        [[ $# -ge 2 ]] || { echo "Error: --site requires a value" >&2; exit 2; }
        SITE_NAME="$2"; shift 2 ;;
      --site=*)
        SITE_NAME="${1#*=}"; shift ;;
      --env)
        [[ $# -ge 2 ]] || { echo "Error: --env requires a value (local or prod)" >&2; exit 2; }
        ENVIRONMENT_TYPE="$2"; shift 2 ;;
      --env=*)
        ENVIRONMENT_TYPE="${1#*=}"; shift ;;
      --non-interactive)
        NON_INTERACTIVE=1; shift ;;
      --no-animation)
        UI_ANIMATE=0; shift ;;
      --domain)
        [[ $# -ge 2 ]] || { echo "Error: --domain requires a value" >&2; exit 2; }
        PROD_DOMAIN="$2"; shift 2 ;;
      --domain=*)
        PROD_DOMAIN="${1#*=}"; shift ;;
      --letsencrypt-email)
        [[ $# -ge 2 ]] || { echo "Error: --letsencrypt-email requires a value" >&2; exit 2; }
        PROD_LETSENCRYPT_EMAIL="$2"; shift 2 ;;
      --letsencrypt-email=*)
        PROD_LETSENCRYPT_EMAIL="${1#*=}"; shift ;;
      --no-firewall)
        PROD_FIREWALL=0; shift ;;
      --no-fallback)
        DB_FALLBACK=0; shift ;;
      --action)
        [[ $# -ge 2 ]] || { echo "Error: --action requires a value (keep, update or upgrade)" >&2; exit 2; }
        CLI_ACTION="$2"; shift 2 ;;
      --action=*)
        CLI_ACTION="${1#*=}"; shift ;;
      --check)
        RUN_MODE="check"; shift ;;
      --doctor)
        RUN_MODE="doctor"; shift ;;
      --component)
        [[ $# -ge 2 ]] || { echo "Error: --component requires a value" >&2; exit 2; }
        DOCTOR_COMPONENT="$2"; shift 2 ;;
      --component=*)
        DOCTOR_COMPONENT="${1#*=}"; shift ;;
      --list)
        RUN_MODE="list"; shift ;;
      --repair|--fix)
        CLI_ACTION="repair"; shift ;;
      --apps|--install-apps)
        RUN_MODE="apps"; shift ;;
      --add-app)
        [[ $# -ge 2 ]] || { echo "Error: --add-app requires an app name or a Git link" >&2; exit 2; }
        APPS_REQUESTED+=("$2"); RUN_MODE="apps"; shift 2 ;;
      --add-app=*)
        APPS_REQUESTED+=("${1#*=}"); RUN_MODE="apps"; shift ;;
      --branch|--branch=*)
        local branch_value
        if [[ "$1" == --branch=* ]]; then branch_value="${1#*=}"; shift
        else
          [[ $# -ge 2 ]] || { echo "Error: --branch requires a value" >&2; exit 2; }
          branch_value="$2"; shift 2
        fi
        if [[ "${#APPS_REQUESTED[@]}" -eq 0 ]]; then
          echo "Error: --branch goes after the --add-app it is for (--add-app LINK --branch BRANCH)" >&2; exit 2
        fi
        if [[ "${APPS_REQUESTED[-1]}" == *"|"* ]]; then
          echo "Error: --branch given twice for --add-app ${APPS_REQUESTED[-1]%%|*}" >&2; exit 2
        fi
        APPS_REQUESTED[-1]+="|${branch_value}" ;;
      --list-apps)
        RUN_MODE="list-apps"; shift ;;
      --dashboard|--manager)
        RUN_MODE="dashboard"; shift ;;
      --port)
        [[ $# -ge 2 && "$2" =~ ^[0-9]+$ && "$2" -ge 1024 && "$2" -le 65000 ]] || { echo "Error: --port needs a number between 1024 and 65000" >&2; exit 2; }
        DASHBOARD_PORT="$2"; shift 2 ;;
      --no-open)
        DASHBOARD_OPEN=0; shift ;;
      --new-site)
        RUN_MODE="new-site"; NEW_SITE_ASKED=1; shift
        if [[ $# -gt 0 && "$1" != -* ]]; then SITE_NAME="$1"; shift; fi ;;
      --new-site=*)
        RUN_MODE="new-site"; NEW_SITE_ASKED=1; SITE_NAME="${1#*=}"; shift ;;
      --dry-run)
        # Announced in early versions, never implemented.
        echo "Error: --dry-run is not available. Use --check for a system check that changes nothing." >&2
        exit 2 ;;
      -h|--help)
        print_help; exit 0 ;;
      *)
        echo "Error: unknown option '$1'" >&2
        echo "Run '${INSTALLER_RERUN} --help' for usage." >&2
        exit 2 ;;
    esac
  done

  # Normalize INSTALL_PATH to absolute path (if set)
  if [[ -n "${INSTALL_PATH}" ]]; then
    case "${INSTALL_PATH}" in
      /*) : ;;
      ~*) INSTALL_PATH="${INSTALL_PATH/#\~/${HOME}}" ;;
      *)  INSTALL_PATH="$(pwd)/${INSTALL_PATH}" ;;
    esac
  fi

  # Validate --version if specified
  if [[ -n "${SELECTED_FRAPPE_VERSION}" ]]; then
    case "${SELECTED_FRAPPE_VERSION}" in
      15|16) : ;;
      *)
        echo "Error: --version must be 15 or 16 (got '${SELECTED_FRAPPE_VERSION}')" >&2
        exit 2
        ;;
    esac
  fi

  # Validate --action if specified
  if [[ -n "${CLI_ACTION}" ]]; then
    case "${CLI_ACTION}" in
      keep|repair|fix) CLI_ACTION="keep" ;;   # one mode: fix what's broken, keep the rest
      update|upgrade) : ;;
      *)
        echo "Error: --action must be repair, update or upgrade (got '${CLI_ACTION}')" >&2
        exit 2
        ;;
    esac
  fi

  if [[ "${NEW_SITE_ASKED:-0}" -eq 1 && ( -n "${CLI_ACTION}" || "${#APPS_REQUESTED[@]}" -gt 0 || "${RUN_MODE}" != "new-site" ) ]]; then
    echo "Error: --new-site can't be combined with --repair/--action/--add-app; it offers apps after creating the site" >&2
    exit 2
  fi
  if [[ "${RUN_MODE}" == "apps" && -n "${CLI_ACTION}" ]]; then
    echo "Error: --apps/--add-app can't be combined with --repair/--action; run them one after the other" >&2
    exit 2
  fi

  # --domain is the production site name
  if [[ -n "${PROD_DOMAIN}" && -z "${SITE_NAME}" ]]; then
    SITE_NAME="${PROD_DOMAIN}"
  fi

  # Validate --env if specified
  if [[ -n "${ENVIRONMENT_TYPE:-}" ]]; then
    case "${ENVIRONMENT_TYPE}" in
      local|prod) : ;;
      *)
        echo "Error: --env must be local or prod (got '${ENVIRONMENT_TYPE}')" >&2
        exit 2
        ;;
    esac
  fi
}

# ============================================================================
# MAIN INSTALLATION FLOW
# ============================================================================

main_install() {
  # ---- Stage 1: System detection -------------------------------------------
  ui_stage "System detection"
  detect_os
  check_sudo
  bootstrap_essentials
  check_internet
  check_memory

  # ---- Stage 2: Existing environment detection ------------------------------
  ui_stage "Existing environment detection"
  registry_init
  discover_environments
  apply_cli_action               # --action keep|update|upgrade
  resume_wizard                  # unfinished install? continue / start fresh
  existing_environment_wizard    # Frappe found? keep / update / upgrade / downgrade

  # ---- Stage 3: Version & Environment selection -----------------------------
  ui_stage "Environment setup"
  select_environment_type
  production_preflight
  if [[ "${ENVIRONMENT_TYPE}" == "prod" ]]; then TOTAL_STAGES=11; fi
  select_frappe_version
  choose_alongside_path
  env_plan                       # this environment: id, own ports, own database
  check_os_compatibility "${SELECTED_FRAPPE_VERSION}"
  check_disk_space "${INSTALL_PATH}"
  isolation_snapshot             # fingerprint of everything that must stay untouched

  # Initialize state tracking now that BENCH_DIR is known
  state_init
  check_resume

  # Site wizard (get site name + admin password)
  production_domain_wizard
  site_wizard
  prompt_admin_password
  save_state

  # Repair: name the problems before anything changes
  repair_report_before

  # Show summary and confirm
  show_installation_summary

  # ---- Stage 4: Dependency resolution ---------------------------------------
  ui_stage "Dependency resolution"
  resolve_dependencies

  # ---- Stage 5: MariaDB ----------------------------------------------------
  ui_stage "MariaDB"
  install_mariadb
  load_existing_credentials
  if [[ "${DB_MODE}" == "instance" ]]; then
    # Private instance; the system server is not touched. If it can't be
    # created even after self-healing, fall back to the shared server.
    if ! db_instance_setup; then
      db_fallback_to_shared
      install_mariadb            # now prepares the shared server instead
    fi
  fi
  if [[ "${DB_MODE}" != "instance" ]]; then
    configure_mariadb            # shared server (older benches, or the fallback)
    detect_mariadb_admin_auth
    if ! mariadb_is_external; then
      mariadb_root_password_ensure "this machine's MariaDB server" "${MARIADB_ROOT_CNF_SHARED}" "" "" \
        "${SUDO[@]}" mariadb -u root
    fi
  fi

  # ---- Stage 6: Redis ------------------------------------------------------
  ui_stage "Redis"
  install_redis

  # ---- Stage 7: Node.js + Yarn + Python ------------------------------------
  ui_stage "Node.js + Yarn + Python"
  install_node
  install_yarn
  install_uv_and_python

  # wkhtmltopdf (feature-level, non-blocking)
  install_wkhtmltopdf

  # ---- Stage 8: Bench CLI + Bench init -------------------------------------
  ui_stage "Bench preparation"
  install_bench_cli
  init_bench
  repair_bench_files             # repair mode: Python env, Redis config
  bench_ensure_tzdata            # time zones from the bench, not the system
  env_apply_ports
  env_write_start_script
  case "${INSTALL_MODE}" in
    update)  update_bench ;;
    upgrade) upgrade_bench ;;
  esac

  # ---- Stage 9: Site creation -----------------------------------------------
  ui_stage "Site creation"
  load_existing_credentials  # bench dir now exists; pick up any prior creds
  _bench_secrets clear       # leftovers from a crashed earlier run, if any
  bench_redis_start
  create_site
  configure_hosts_file
  set_default_site
  run_migrations
  build_assets
  bench_redis_stop
  write_credentials_file

  # Update registry
  registry_add "${SELECTED_FRAPPE_VERSION}" "${BENCH_DIR}" "${SITE_NAME}"

  # ---- Stage 10 (prod): Production services ---------------------------------
  if [[ "${ENVIRONMENT_TYPE}" == "prod" ]]; then
    ui_stage "Production services"
    production_setup
  fi

  # ---- Stage 10: Verification -----------------------------------------------
  ui_stage "Verification"
  verify_all
  repair_report_after            # repair mode: fixed / still there

  # ---- Final output ---------------------------------------------------------
  # `if !` keeps a failed verification from also firing the ERR trap, which
  # would print a second failure banner.
  if ! print_final_output; then
    exit 1
  fi
}

# ============================================================================
# ENTRY POINT
# ============================================================================

# When started by `npm create frappe` / npx, npm exports its own settings as
# npm_config_* variables. nvm refuses to run while npm_config_prefix is set,
# and they would also redirect the installer's own `npm install -g yarn`.
# (INSTALLER_RERUN in constants.sh has already read npm_command.)
clear_npm_environment() {
  local var
  while IFS='=' read -r var _; do
    case "${var}" in
      npm_config_*|NPM_CONFIG_*) unset "${var}" ;;
    esac
  done < <(env)
  unset PREFIX
}

# Patient downloads: bench init fetches hundreds of packages, and one slow
# response under the tools' short default timeouts fails the whole step.
# Set for the installer's own process only — no user or system config changes.
export UV_HTTP_TIMEOUT="${UV_HTTP_TIMEOUT:-120}"
export PIP_DEFAULT_TIMEOUT="${PIP_DEFAULT_TIMEOUT:-120}"
export YARN_NETWORK_TIMEOUT="${YARN_NETWORK_TIMEOUT:-300000}"

main() {
  clear_npm_environment
  parse_args "$@"
  # --non-interactive: sudo must never wait for a password nobody can type
  # (e.g. a run started from the bench manager page).
  if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then SUDO=(sudo -n); fi

  # Install traps
  install_traps

  case "${RUN_MODE}" in
    check)   run_check ;;
    doctor)  run_doctor ;;
    list)    run_list ;;
    list-apps) run_list_apps ;;
    apps)    run_apps ;;
    new-site) run_new_site ;;
    dashboard) run_dashboard ;;
    install)
      ui_banner
      log_init
      ui_line "${C_DIM}Log: ${LOG_FILE}${C_RESET}"
      main_install
      ;;
  esac
}

main "$@"
