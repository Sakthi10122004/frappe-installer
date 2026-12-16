#!/usr/bin/env bash
# ============================================================================
# lib/privileged.sh — the few root operations of everyday bench management
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.
#
# Creating a site or installing an app needs root for very little: a line in
# /etc/hosts, starting a stopped private database, reloading nginx. Those go
# through lib/helper/frappe-installer-helper — three validated commands —
# instead of general sudo. Once installed (priv_helper_install, with the
# user's consent) the helper runs from a root-owned copy that sudo allows
# without a password, so the bench manager page and --non-interactive runs
# can do these steps without ever holding the user's sudo session.

PRIV_HELPER_SRC="${SCRIPT_DIR}/lib/helper/frappe-installer-helper"
PRIV_HELPER="/usr/local/libexec/frappe-installer-helper"
PRIV_SUDOERS="/etc/sudoers.d/frappe-installer-helper"

# priv_helper_ready — the installed helper runs through sudo without a password.
priv_helper_ready() {
  [[ -x "${PRIV_HELPER}" ]] && sudo -n "${PRIV_HELPER}" version >/dev/null 2>&1
}

# priv COMMAND ARGS… — run one helper command as root, the safest way available:
#   1. as root already: the helper directly;
#   2. the installed helper (passwordless for exactly that file);
#   3. sudo that works without a prompt right now;
#   4. interactive runs: sudo, which may ask for the password.
# Returns 77 (and changes nothing) when none of these is possible — the caller
# then says what to run by hand. Never waits for a password nobody can type.
priv() {
  if [[ "${EUID}" -eq 0 ]]; then
    bash "${PRIV_HELPER_SRC}" "$@"; return
  fi
  if priv_helper_ready; then
    sudo -n "${PRIV_HELPER}" "$@"; return
  fi
  if sudo -n true 2>/dev/null; then
    sudo -n bash "${PRIV_HELPER_SRC}" "$@"; return
  fi
  if [[ "${NON_INTERACTIVE}" -ne 1 && -t 0 ]]; then
    sudo bash "${PRIV_HELPER_SRC}" "$@"; return
  fi
  return 77
}

# priv_helper_install — copy the helper to a root-owned place and allow this
# user to run it (and only it) without a password. Asks first; uses sudo once.
priv_helper_install() {
  [[ "${EUID}" -eq 0 ]] && return 0
  local user="${REAL_USER}"
  if priv_helper_ready && cmp -s <(sudo -n cat "${PRIV_HELPER}" 2>/dev/null) "${PRIV_HELPER_SRC}"; then
    ui_skip "Admin helper for the bench manager (${PRIV_HELPER})"
    return 0
  fi
  [[ "${NON_INTERACTIVE}" -eq 1 ]] && return 0
  if [[ ! "${user}" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]]; then
    ui_warn "Unusual user name '${user}' — the admin helper isn't set up; actions needing root will ask for sudo."
    return 0
  fi

  ui_blank
  ui_line "  ${C_BOLD}Admin helper${C_RESET} ${C_DIM}— so the bench manager never needs your sudo session${C_RESET}"
  ui_line "  ${C_DIM}Creating sites and installing apps need root for only three small things:${C_RESET}"
  ui_line "  ${C_DIM}  • add a site name to /etc/hosts   • start a stopped Frappe database   • reload nginx${C_RESET}"
  ui_line "  ${C_DIM}A tiny root-owned script does exactly these (and refuses anything else), and sudo lets${C_RESET}"
  ui_line "  ${C_DIM}'${user}' run that one script without a password. Remove it any time:${C_RESET}"
  ui_line "  ${C_DIM}  sudo rm ${PRIV_HELPER} ${PRIV_SUDOERS}${C_RESET}"
  if ! ui_confirm "Set up the admin helper?" 0; then
    ui_info "Skipped — the page will tell you the command to run when one of those steps needs root."
    return 0
  fi
  if ! sudo -v; then
    ui_warn "No sudo — the admin helper wasn't set up."
    return 0
  fi

  local rule tmp
  rule="${user} ALL=(root) NOPASSWD: ${PRIV_HELPER}"
  tmp="$(mktemp)"
  printf '# frappe-installer: lets %s run the bench manager'"'"'s admin helper (and nothing else)\n%s\n' "${user}" "${rule}" > "${tmp}"
  if ! sudo visudo -cf "${tmp}" >/dev/null 2>&1; then
    rm -f "${tmp}"
    ui_warn "The sudoers rule didn't validate — the admin helper wasn't set up."
    return 0
  fi
  # A copy, not a link: the user must not be able to change what root runs.
  sudo install -o root -g root -m 0755 -D "${PRIV_HELPER_SRC}" "${PRIV_HELPER}" \
    && sudo install -o root -g root -m 0440 "${tmp}" "${PRIV_SUDOERS}"
  rm -f "${tmp}"
  if priv_helper_ready; then
    ui_ok "Admin helper ready (${PRIV_HELPER}; rule in ${PRIV_SUDOERS})"
  else
    ui_warn "The admin helper was installed but doesn't run without a password — check ${PRIV_SUDOERS}."
  fi
}

# priv_manual_hint COMMAND ARGS… — what the user can run by hand instead.
priv_manual_hint() {
  case "$1" in
    hosts-add)    echo "echo '127.0.0.1 $2' | sudo tee -a /etc/hosts" ;;
    db-start)     echo "sudo systemctl start frappe-db@$2" ;;
    nginx-reload) echo "sudo nginx -t && sudo systemctl reload nginx" ;;
  esac
}
