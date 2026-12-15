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
  # Put the Node.js the selected Frappe needs first on PATH — directly, the
  # way ./with-node does, without sourcing nvm.sh into the installer: nvm's
  # own checks read ~/.npmrc (another project may set a prefix there) and
  # would refuse to run. The bench's exact pin wins when there is one.
  local required_node="${FRAPPE_CONFIG[node]:-}"
  [[ -n "${required_node}" ]] || return 0
  local want="" node_bin=""
  want="$(cat "${BENCH_DIR:-/nonexistent}/.nvmrc" 2>/dev/null || true)"
  if [[ "${want}" == "${required_node}".*.* && -x "${NVM_DIR_PATH}/versions/node/v${want}/bin/node" ]]; then
    node_bin="${NVM_DIR_PATH}/versions/node/v${want}/bin"
  else
    want="$(nvm_newest_installed "${required_node}")"
    [[ -n "${want}" ]] && node_bin="${NVM_DIR_PATH}/versions/node/v${want}/bin"
  fi
  if [[ -n "${node_bin}" && "${PATH%%:*}" != "${node_bin}" ]]; then
    export PATH="${node_bin}:${PATH}"
  fi
  return 0
}

# _nvm ARGS... — run nvm (only needed to download Node.js) in its own shell.
# nvm refuses to run when ~/.npmrc has `prefix`/`globalconfig` — a setting
# that belongs to the user's other projects and must stay. So nvm gets a
# private HOME whose .npmrc is the user's minus those two lines; its NVM_DIR
# is explicit, so nothing else changes.
_nvm() {
  local home="${INSTALLER_HOME}/nvm-home"
  mkdir -p "${home}"
  _installer_npmrc
  cp "${INSTALLER_NPMRC}" "${home}/.npmrc"
  env -u NPM_CONFIG_PREFIX -u npm_config_prefix HOME="${home}" NVM_DIR="${NVM_DIR_PATH}" \
    bash -c '. "$NVM_DIR/nvm.sh" && nvm "$@"' _ "$@"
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

  # ---- Install required Node.js version (only adds one; nothing else changes) --
  local have_major=""
  have_major="$(nvm_newest_installed "${required_node}")"

  if [[ -n "${have_major}" ]]; then
    ui_skip "Node.js v${have_major}"
  else
    # `nvm install` makes the version nvm's default when there is none —
    # which would change the Node.js of every terminal. Undo exactly that.
    local had_default=0
    [[ -e "${NVM_DIR_PATH}/alias/default" ]] && had_default=1
    # -b: the official prebuilt binary only (checksum-verified by nvm).
    # Without it, one failed download makes nvm silently compile Node.js
    # from source — an hour or more, needing a full toolchain. A failed
    # download now fails the step, and self-healing retries it.
    run_step "Installing Node.js ${required_node}" "nvm install node" \
      _nvm install -b "${required_node}"
    if [[ "${had_default}" -eq 0 ]]; then rm -f "${NVM_DIR_PATH}/alias/default"; fi
  fi

  # nvm's default alias is NOT set or changed: it decides which Node every
  # terminal gets, i.e. other projects'. Each bench pins its own exact
  # version in .nvmrc and runs it through ./with-node.
  nvm_load
  if ! node --version 2>/dev/null | grep "^v${required_node}\." >/dev/null; then
    fail_fatal "Node.js ${required_node} was installed but can't be found in ${NVM_DIR_PATH}/versions/node."
    return 1
  fi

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
