#!/usr/bin/env bash
# ============================================================================
# lib/dashboard.sh — `--dashboard`: the bench manager web page
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.
#
# Starts lib/dashboard/server.py (Python standard library only) on 127.0.0.1
# and opens the one-time sign-in link in the browser. sudo is confirmed first
# and kept alive while the page runs, because Repair and New site need it.
# Ctrl+C stops the page (and any bench started from it).

DASHBOARD_PORT="${DASHBOARD_PORT:-8790}"

# _dashboard_free_port FROM — the first free 127.0.0.1 port from FROM on.
_dashboard_free_port() {
  local p="$1" end=$(( $1 + 30 ))
  while [[ "${p}" -le "${end}" ]]; do
    if ! (exec 3<>"/dev/tcp/127.0.0.1/${p}") 2>/dev/null; then
      echo "${p}"; return 0
    fi
    p=$((p + 1))
  done
  return 1
}

run_dashboard() {
  ui_banner
  log_init
  if ! command -v python3 >/dev/null 2>&1; then
    fail_fatal "python3 is needed for the bench manager page."
    exit 1
  fi
  ui_line "  ${C_BOLD}Bench manager${C_RESET} ${C_DIM}— every bench, site, app and database on this machine, live${C_RESET}"
  ui_blank
  # Creating sites and installing apps go through the admin helper (no sudo
  # session needed); Repair installs packages, so it uses the sudo confirmed
  # here, kept alive while the page runs.
  priv_helper_install
  ui_info "Repair (from the page) installs packages and needs sudo — confirm it once:"
  check_sudo

  local port token url
  port="$(_dashboard_free_port "${DASHBOARD_PORT}")" || {
    fail_fatal "No free port between ${DASHBOARD_PORT} and $((DASHBOARD_PORT + 30)) on 127.0.0.1."
    exit 1
  }
  token="$(gen_secret 40)"
  url="http://127.0.0.1:${port}/?token=${token}"

  ui_blank
  ui_box "${C_CYAN}" \
    "${C_BOLD}Bench manager is running${C_RESET}" "" \
    "  ${C_DIM}Open   ${C_RESET} ${C_BOLD}${url}${C_RESET}" \
    "  ${C_DIM}Who    ${C_RESET} this computer only (127.0.0.1) — the link works once" \
    "  ${C_DIM}Stop   ${C_RESET} Ctrl+C ${C_DIM}(benches started from the page stop too)${C_RESET}"
  if [[ "${DASHBOARD_OPEN:-1}" -eq 1 && ( -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ) ]] && command -v xdg-open >/dev/null 2>&1; then
    ( sleep 1; xdg-open "${url}" >/dev/null 2>&1 ) &
    ui_info "Opening it in your browser…"
  fi
  log_only "Bench manager on 127.0.0.1:${port}"

  # The secret goes in through the environment, not the command line.
  # Not `exec`: this shell keeps sudo alive (check_sudo) while the page runs.
  local rc=0
  FIM_TOKEN="${token}" FIM_PORT="${port}" FIM_INSTALLER="${SCRIPT_DIR}/install-frappe.sh" \
  INSTALLER_HOME="${INSTALLER_HOME}" python3 "${SCRIPT_DIR}/lib/dashboard/server.py" || rc=$?
  ui_blank
  ui_info "Bench manager stopped."
  [[ "${rc}" -eq 0 || "${rc}" -eq 130 ]] && exit 0
  exit "${rc}"
}
