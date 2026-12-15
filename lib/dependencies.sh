#!/usr/bin/env bash
# ============================================================================
# lib/dependencies.sh — Dependency resolution engine, apt management
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.

# ---- APT management ---------------------------------------------------------

apt_update_once() {
  if [[ "${APT_UPDATED}" -eq 0 ]]; then
    run_step "Refreshing package lists" "apt-get update" \
      "${SUDO[@]}" "${APT_GET[@]}" update -y
    APT_UPDATED=1
  fi
}

# ---- apt: add only, never remove ------------------------------------------------
# The system layer is shared with every other project on the machine, so the
# installer may only ADD packages. Some installs would make apt remove
# something instead — the classic case: mariadb-server replaces an installed
# MySQL server that another project uses. Each install is simulated first;
# if apt plans to remove anything, nothing is installed and the user is told
# exactly what would have gone, and what to do instead.

# apt_removals PACKAGE_OR_DEB... — the packages apt would remove to install
# these (one per line; empty when the install only adds).
apt_removals() {
  local sim=""
  sim="$(LC_ALL=C apt-get -s -o Debug::NoLocking=1 install -y "$@" 2>&1 || true)"
  awk '$1 == "Remv" { print $2 }' <<< "${sim}"
}

# apt_install_add_only LABEL PACKAGE_OR_DEB... — install, unless that would
# remove an installed package (then explain, change nothing, return 1).
apt_install_add_only() {
  local label="$1"; shift
  apt_update_once
  local removals=""
  removals="$(apt_removals "$@")"
  if [[ -n "${removals}" ]]; then
    local list
    list="$(tr '\n' ' ' <<< "${removals}" | sed 's/ *$//')"
    log_only "apt would remove (${list}) to install: $*"
    fail_fatal "Installing $* would REMOVE packages other software uses: ${list}"
    ui_line "  The installer never removes or replaces system packages, so nothing was changed."
    if grep -qiE '^mysql-' <<< "${removals}"; then
      ui_line "  MySQL is installed (another project?), and MariaDB can't be installed next to it."
      ui_line "  Use MariaDB without installing it here, e.g. in Docker, then point Frappe at it:"
      ui_line "    ${INSTALLER_RERUN} --doctor --component mariadb    (choose: external server)"
    else
      ui_line "  Remove or reconfigure those packages yourself if you're sure, then re-run."
    fi
    return 1
  fi
  run_step "${label}" "apt-get install $*" \
    "${SUDO[@]}" "${APT_GET[@]}" install -y "$@"
}

# apt_install_missing PACKAGE... — install only packages that aren't already installed.
apt_install_missing() {
  local -a missing=()
  for p in "$@"; do
    dpkg -s "${p}" >/dev/null 2>&1 || missing+=("${p}")
  done

  if [[ "${#missing[@]}" -eq 0 ]]; then
    return 0
  fi

  apt_install_add_only "Installing packages (${#missing[@]} missing)" "${missing[@]}"
}

# ---- Bootstrap essentials ------------------------------------------------------
# Minimal server/container images can lack the tools the installer itself
# needs before stage 4: curl (internet check, downloads), python3 (state and
# registry files), iproute2 (`ss`, port checks).

bootstrap_essentials() {
  local -a missing=() p
  for p in curl ca-certificates python3 iproute2; do
    dpkg -s "${p}" >/dev/null 2>&1 || missing+=("${p}")
  done
  [[ "${#missing[@]}" -gt 0 ]] || return 0
  apt_update_once
  run_step "Installing installer prerequisites (${missing[*]})" "bootstrap essentials" \
    "${SUDO[@]}" "${APT_GET[@]}" install -y "${missing[@]}"
}

# ---- Base system packages ---------------------------------------------------

install_base_packages() {
  local -a pkgs=(
    git curl wget ca-certificates gnupg lsb-release
    build-essential pkg-config
    xz-utils cron          # nvm's Node tarballs; bench's backup crontab
    tzdata                 # time zones: new-site fails without it on minimal images
    python3-dev
    libffi-dev libssl-dev
    xvfb libfontconfig1
  )

  # Check which are missing
  local -a missing=()
  for p in "${pkgs[@]}"; do
    dpkg -s "${p}" >/dev/null 2>&1 || missing+=("${p}")
  done

  if [[ "${#missing[@]}" -eq 0 ]]; then
    ui_skip "Base build/runtime packages"
    return 0
  fi

  apt_update_once
  run_step "Installing base packages (${#missing[@]} missing)" \
    "apt-get install base packages" \
    "${SUDO[@]}" "${APT_GET[@]}" install -y "${missing[@]}"
}

# ---- MariaDB dev library (version-aware) -----------------------------------
# Ubuntu 26.04+ ships libmariadb-dev and libmysqlclient-dev as conflicting
# packages. We prefer libmariadb-dev since we're using MariaDB.

install_mariadb_dev_lib() {
  if dpkg -s libmariadb-dev >/dev/null 2>&1; then
    ui_skip "MariaDB development library (libmariadb-dev)"
    return 0
  fi

  # Try libmariadb-dev first (preferred for MariaDB)
  if apt-cache show libmariadb-dev >/dev/null 2>&1; then
    apt_update_once
    run_step "Installing MariaDB development library" \
      "apt-get install libmariadb-dev" \
      "${SUDO[@]}" "${APT_GET[@]}" install -y libmariadb-dev
    return 0
  fi

  # Fallback to libmysqlclient-dev if libmariadb-dev is not available
  if ! dpkg -s libmysqlclient-dev >/dev/null 2>&1; then
    apt_update_once
    run_step "Installing MySQL client development library" \
      "apt-get install libmysqlclient-dev" \
      "${SUDO[@]}" "${APT_GET[@]}" install -y libmysqlclient-dev
  else
    ui_skip "MySQL client development library (libmysqlclient-dev)"
  fi
}

# ---- Optional packages (only where the OS has them) ----------------------------
# tzdata-legacy: old time-zone names (e.g. Asia/Calcutta) moved out of tzdata
# into this package on Ubuntu 24.04+/Debian 13+. Frappe 15 sites often use
# such names (Frappe 15 used pytz, which still knows them); Frappe 16 reads
# the system's zone files and fails without them ("No time zone found").

OPTIONAL_PACKAGES=(tzdata-legacy)

install_optional_packages() {
  local p
  local -a wanted=()
  for p in "${OPTIONAL_PACKAGES[@]}"; do
    dpkg -s "${p}" >/dev/null 2>&1 && continue
    if apt-cache policy "${p}" 2>/dev/null | grep -E "Candidate: [0-9]" >/dev/null; then
      wanted+=("${p}")
    fi
  done
  if [[ "${#wanted[@]}" -gt 0 ]]; then
    apt_install_missing "${wanted[@]}"
  fi
}

# ---- Interrupted package installs -------------------------------------------
# Ctrl+C during apt can leave packages half-configured, and every later apt
# call then fails until `dpkg --configure -a` runs. Finish that first.

repair_interrupted_dpkg() {
  if [[ -n "$(dpkg --audit 2>/dev/null)" ]]; then
    run_step "Finishing an interrupted package installation" "dpkg --configure -a" \
      "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive dpkg --configure -a
  fi
}

# ---- Dependency resolution orchestrator ------------------------------------
# Called after the Frappe version is selected. Detects what's already installed,
# determines what needs to be installed/upgraded, and installs in order.

resolve_dependencies() {
  ui_info "Resolving dependencies for Frappe ${SELECTED_FRAPPE_VERSION}..."
  log_only "Dependency resolution for Frappe ${SELECTED_FRAPPE_VERSION}"

  repair_interrupted_dpkg
  install_base_packages
  install_optional_packages
  install_mariadb_dev_lib

  update_state "dependencies_ready" "true"
}
