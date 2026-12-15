#!/usr/bin/env bash
# ============================================================================
# lib/redis.sh — Redis installation and health check
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.

install_redis() {
  local required_min="${FRAPPE_CONFIG[redis_min]}"
  local ver=""

  if command -v redis-server >/dev/null 2>&1; then
    ver="$(redis-server --version 2>/dev/null | grep -oE 'v=[0-9]+\.[0-9]+' | cut -d= -f2 || true)"
  fi

  if [[ -n "${ver}" ]] && [[ "$(version_major "${ver}")" -ge "${required_min}" ]]; then
    ui_skip "Redis ${ver}"
  else
    apt_install_add_only "Installing Redis" redis-server || return 1
    ver="$(redis-server --version 2>/dev/null | grep -oE 'v=[0-9]+\.[0-9]+' | cut -d= -f2 || true)"
  fi

  # Only the redis-server program is needed: every environment runs its own
  # Redis processes on its own ports (config/redis_*.conf — `bench start`
  # locally, supervisor in production). The system's redis-server service is
  # left exactly as it is — not enabled, started, restarted or reconfigured —
  # so whatever another project does with it (or with port 6379) can't affect
  # Frappe, and Frappe can't affect it.
  if ! redis-server --version >/dev/null 2>&1; then
    fail_fatal "redis-server is installed but does not run."
    return 1
  fi
  ui_ok "Redis ${ver:-?} program ready (each environment runs its own Redis; the system service is untouched)"
  update_state "redis_ready" "true"
}
