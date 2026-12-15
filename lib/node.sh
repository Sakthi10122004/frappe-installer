#!/usr/bin/env bash
# ============================================================================
# lib/node.sh — Node.js + Yarn management via NVM (system Node never touched)
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.

# ---- NVM loader (handles non-interactive shells) ----------------------------

nvm_load() {
  export NVM_DIR="${NVM_DIR_PATH}"
  _installer_npmrc
  # Frappe's own pinned Yarn comes before any other yarn on PATH.
  if [[ -x "${YARN_DIR}/bin/yarn" && ":${PATH}:" != *":${YARN_DIR}/bin:"* ]]; then
    export PATH="${YARN_DIR}/bin:${PATH}"
  fi
  # shellcheck source=/dev/null
  [[ -s "${NVM_DIR}/nvm.sh" ]] && source "${NVM_DIR}/nvm.sh"
  # Sourcing nvm.sh in a non-interactive shell doesn't put any Node on PATH.
  # Activate the version the selected Frappe needs — not simply the newest
  # one, which would run a Frappe 15 bench on Node 24 when both exist.
  local required_node="${FRAPPE_CONFIG[node]:-}"
  [[ -n "${required_node}" ]] || return 0
  if command -v nvm >/dev/null 2>&1; then
    nvm use --silent "${required_node}" >/dev/null 2>&1 || true
  fi
  # Fallback when `nvm use` fails (it is fragile under set -u in subshells):
  # put the newest installed vREQUIRED.x on PATH directly.
  if ! node --version 2>/dev/null | grep "^v${required_node}\." >/dev/null; then
    local node_bin
    node_bin="$(find "${NVM_DIR}/versions/node" -mindepth 2 -maxdepth 2 -type d \
      -path "*/v${required_node}.*/bin" 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "${node_bin}" ]]; then
      export PATH="${node_bin}:${PATH}"
    fi
  fi
  return 0
}

# nvm_newest_installed MAJOR — "24.24.0": the newest installed vMAJOR.x in
# the installer's nvm (empty if none).
nvm_newest_installed() {
  find "${NVM_DIR_PATH}/versions/node" -mindepth 1 -maxdepth 1 -type d -name "v$1.*" \
    -printf '%f\n' 2>/dev/null | sed 's/^v//' | sort -V | tail -n 1 || true
}

# _installer_npmrc — the installer's npm/nvm read INSTALLER_NPMRC: the user's
# ~/.npmrc (registry, proxy, auth stay in effect) minus `prefix` and
# `globalconfig`, which make nvm refuse to run. ~/.npmrc itself is never
# changed, so other projects' npm keeps behaving exactly as before.
_installer_npmrc() {
  mkdir -p "${INSTALLER_HOME}"
  if [[ -f "${HOME}/.npmrc" ]]; then
    ( umask 077; grep -vE '^[[:space:]]*(prefix|globalconfig)[[:space:]]*=' "${HOME}/.npmrc" \
        > "${INSTALLER_NPMRC}" || true )
  else
    ( umask 077; : > "${INSTALLER_NPMRC}" )
  fi
  export NPM_CONFIG_USERCONFIG="${INSTALLER_NPMRC}"
  unset NPM_CONFIG_PREFIX npm_config_prefix 2>/dev/null || true
}

# ---- Install NVM (pinned commit) --------------------------------------------
# Replaces `curl .../install.sh | bash`: clone the release tag and refuse it
# unless it is exactly the pinned commit. Node itself is then installed by
# `nvm install`, which checks nodejs.org's SHA-256 sums.

_install_nvm_verified() {
  # Clone next to the target and move it into place only once verified, so
  # an interrupted or failed download never leaves a half-made ~/.nvm (and
  # a self-healing retry can simply start over).
  local tmp="${NVM_DIR_PATH}.download-$$"
  rm -rf -- "${tmp}"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "${NVM_VERSION}" \
    https://github.com/nvm-sh/nvm.git "${tmp}" || { rm -rf -- "${tmp}"; return 1; }

  local actual
  actual="$(git -C "${tmp}" rev-parse HEAD)"
  if [[ "${actual}" != "${NVM_COMMIT}" ]]; then
    echo "NVM ${NVM_VERSION} is commit ${actual}, expected ${NVM_COMMIT} — refusing it." >&2
    rm -rf -- "${tmp}"
    return 1
  fi
  if [[ -d "${NVM_DIR_PATH}" ]]; then rmdir "${NVM_DIR_PATH}"; fi   # empty (checked by the caller)
  mkdir -p "$(dirname "${NVM_DIR_PATH}")"
  mv "${tmp}" "${NVM_DIR_PATH}"
  # Deliberately NOT added to ~/.bashrc / ~/.zshrc: this nvm is Frappe's
  # own. Benches find their Node through ./with-node; the user's terminals
  # (and other projects) keep whatever Node.js they had.
}

# ---- Install Node.js -------------------------------------------------------

install_node() {
  local required_node="${FRAPPE_CONFIG[node]}"

  nvm_load   # also prepares the installer's own npm config (~/.npmrc untouched)

  # ---- Install NVM ----------------------------------------------------------
  if [[ ! -s "${NVM_DIR_PATH}/nvm.sh" ]]; then
    if [[ -e "${NVM_DIR_PATH}" && -n "$(ls -A "${NVM_DIR_PATH}" 2>/dev/null)" ]]; then
      fail_fatal "${NVM_DIR_PATH} exists but has no nvm.sh (incomplete NVM install)."
      ui_line "  Move it aside (mv ~/.nvm ~/.nvm.old) and re-run."
      return 1
    fi
    run_step "Installing NVM ${NVM_VERSION} (commit-verified)" "install nvm" \
      _install_nvm_verified
  else
    ui_skip "NVM"
  fi

  nvm_load
  command -v nvm >/dev/null 2>&1 || {
    fail_fatal "NVM installed but the 'nvm' function is not available."
    return 1
  }

  # ---- Install required Node.js version -------------------------------------
  local have_major=""
  if nvm ls "${required_node}" >/dev/null 2>&1; then
    have_major="$(nvm ls "${required_node}" --no-colors 2>/dev/null | grep -oE "v${required_node}\.[0-9]+\.[0-9]+" | sort -V | tail -n1 || true)"
  fi

  if [[ -n "${have_major}" ]]; then
    ui_skip "Node.js ${have_major}"
  else
    run_step "Installing Node.js ${required_node}" "nvm install node" \
      bash -c "export NVM_DIR='${NVM_DIR_PATH}'; source '${NVM_DIR_PATH}/nvm.sh'; nvm install ${required_node}"
  fi

  # nvm's default alias is NOT set or changed: it decides which Node every
  # terminal gets, i.e. other projects'. Each bench pins its own exact
  # version in .nvmrc and runs it through ./with-node.
  nvm use "${required_node}" >/dev/null 2>&1 || true

  local node_v
  node_v="$(node --version 2>/dev/null || echo 'unknown')"
  ui_ok "Node.js active: ${node_v} (via nvm, system Node untouched)"

  update_state "node_ready" "true"
}

# ---- Install Yarn -----------------------------------------------------------
# Frappe's own Yarn ${YARN_VERSION} in ${YARN_DIR}: not in any Node.js's global
# packages (where `npm i -g yarn` would put it, shared with — and replaceable
# by — every other project on that Node). Any yarn already on the machine is
# left exactly as it is.

install_yarn() {
  nvm_load
  if [[ -x "${YARN_DIR}/bin/yarn" ]] && \
     [[ "$("${YARN_DIR}/bin/yarn" --version 2>/dev/null || true)" == "${YARN_VERSION}" ]]; then
    ui_skip "Yarn ${YARN_VERSION} (Frappe's own)"
    return 0
  fi
  mkdir -p "${YARN_DIR}"
  run_step "Installing Yarn ${YARN_VERSION} for Frappe (private; your global yarn untouched)" "install yarn" \
    npm install --global --prefix "${YARN_DIR}" --no-fund --no-audit "yarn@${YARN_VERSION}"
  nvm_load   # puts it on PATH for the rest of the install
  ui_ok "Yarn active: $(yarn --version 2>/dev/null || echo unknown) (${YARN_DIR/#${HOME}/\~})"
}
