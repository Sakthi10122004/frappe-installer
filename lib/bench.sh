#!/usr/bin/env bash
# ============================================================================
# lib/bench.sh — Bench CLI installation and bench init
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.

install_bench_cli() {
  nvm_load
  export PATH="${HOME}/.local/bin:${PATH}"

  if command -v bench >/dev/null 2>&1; then
    local have
    have="$(bench --version 2>/dev/null | head -n1 || true)"
    ui_skip "Bench CLI (${have})"
    # bench is shared by every bench on this machine (system layer): an
    # existing one is never replaced, just compared with the tested version.
    if [[ -n "${have}" && "${have}" != "${BENCH_CLI_VERSION}" ]]; then
      ui_warn "This installer was tested with bench ${BENCH_CLI_VERSION}; you have ${have} (left as is)."
    fi
    return 0
  fi

  # Pinned: an untested new bench release must not change what users get
  # (bench 5.x once dropped an option the installer relied on).
  run_step "Installing Bench CLI ${BENCH_CLI_VERSION} (the tested version)" \
    "uv tool install frappe-bench" \
    uv tool install "frappe-bench==${BENCH_CLI_VERSION}"

  export PATH="${HOME}/.local/bin:${PATH}"
  command -v bench >/dev/null 2>&1 || {
    fail_fatal "bench installed but not found on PATH (~/.local/bin)"
    return 1
  }
  ui_ok "Bench CLI installed: $(bench --version 2>/dev/null | head -n1)"
}

# ---- Bench initialization ---------------------------------------------------

init_bench() {
  local required_python="${FRAPPE_CONFIG[python]}"
  local required_node="${FRAPPE_CONFIG[node]}"

  mkdir -p "${INSTALL_PATH}"

  if is_valid_bench_dir "${BENCH_DIR}"; then
    # Verify the bench is for the correct Frappe version
    local bench_ver
    bench_ver="$(detect_bench_frappe_version "${BENCH_DIR}")"
    if [[ "${bench_ver}" != "${SELECTED_FRAPPE_VERSION}" && "${bench_ver}" != "unknown" \
          && "${INSTALL_MODE}" != "upgrade" ]]; then
      ui_warn "Existing bench at ${BENCH_DIR} is Frappe ${bench_ver}, not ${SELECTED_FRAPPE_VERSION}."
      ui_warn "The installer will NOT switch this bench to a different major version."
      ui_line "  Use a different --path, or create a separate environment."
      if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
        fail_fatal "Cannot use existing bench for different Frappe version in non-interactive mode."
        return 1
      fi
      if ! ui_confirm "Use this existing Frappe ${bench_ver} bench anyway?"; then
        user_cancel "You chose not to reuse the Frappe ${bench_ver} bench at ${BENCH_DIR} for Frappe ${SELECTED_FRAPPE_VERSION}."
      fi
    fi
    ui_skip "Bench directory (${BENCH_DIR})"
    update_state "bench_ready" "true"
    return 0
  fi

  if [[ -e "${BENCH_DIR}" ]]; then
    # Typically a `bench init` that was interrupted. Offer to move it aside
    # (never delete) and start the bench again.
    ui_warn "${BENCH_DIR} exists but is not a complete bench (an interrupted bench init?)."
    local aside
    aside="${BENCH_DIR}.incomplete-$(date '+%Y%m%d_%H%M%S')"
    if [[ "${NON_INTERACTIVE}" -eq 1 ]] || ! ui_confirm "Move it aside to $(basename "${aside}") and create the bench again?" 0; then
      fail_fatal "${BENCH_DIR} already exists but is not a valid Bench directory."
      ui_line "  Refusing to touch it. Move or remove it, or choose a different --path."
      return 1
    fi
    mv "${BENCH_DIR}" "${aside}"
    ui_ok "Moved to ${aside}"
  fi

  nvm_load
  nvm use "${required_node}" >/dev/null 2>&1 || true
  export PATH="${HOME}/.local/bin:${PATH}"

  cd "${INSTALL_PATH}"
  run_step "Creating bench (frappe ${FRAPPE_BRANCH}) — this usually takes 2-5 mins" \
    "bench init" \
    env UV_PYTHON="${required_python}" bench init \
      --frappe-branch "${FRAPPE_BRANCH}" \
      "${BENCH_SUBDIR}"

  is_valid_bench_dir "${BENCH_DIR}" || {
    fail_fatal "bench init reported success but ${BENCH_DIR} is not a valid bench"
    return 1
  }

  ui_ok "Bench created: ${BENCH_DIR}"
  update_state "bench_ready" "true"
}

# ---- Time-zone data inside the bench ------------------------------------------
# Python's zoneinfo reads the system's /usr/share/zoneinfo, and falls back to
# the `tzdata` package in the env. Newer Ubuntu/Debian moved old names such
# as Asia/Calcutta out of the system tzdata (into tzdata-legacy), and a site
# created with one then fails every request. The env's own tzdata has every
# name, so the bench no longer depends on what the system (or another
# project) has installed — and nothing system-wide is changed for it.
bench_ensure_tzdata() {
  [[ -x "${BENCH_DIR}/env/bin/python" ]] || return 0
  if "${BENCH_DIR}/env/bin/python" -c "import tzdata" >/dev/null 2>&1; then
    ui_skip "Time-zone data in the bench's Python environment"
    return 0
  fi
  run_step "Adding time-zone data to the bench's Python environment" "pip install tzdata" \
    _bench_pip_install tzdata
}

# _bench_pip_install PACKAGE... — into the bench's env (uv when available).
_bench_pip_install() {
  if command -v uv >/dev/null 2>&1; then
    uv pip install --quiet --python "${BENCH_DIR}/env/bin/python" "$@"
  else
    "${BENCH_DIR}/env/bin/python" -m pip install --quiet "$@"
  fi
}
