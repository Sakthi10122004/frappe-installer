#!/usr/bin/env bash
# ============================================================================
# tests/e2e/run.sh — Full install on a fresh machine (Docker + systemd)
# ============================================================================
# Usage:
#   tests/e2e/run.sh [BASE_IMAGE] [FRAPPE_VERSION] [ENV] [-- extra installer args]
#
# Examples:
#   tests/e2e/run.sh ubuntu:24.04 16 local
#   tests/e2e/run.sh ubuntu:22.04 15 local
#   tests/e2e/run.sh ubuntu:24.04 16 prod -- --domain erp.example.test --no-firewall
#
#   THEN="--action upgrade --version 16 --path /home/frappe/frappe15" \
#     tests/e2e/run.sh ubuntu:24.04 15 local   # install, then run again with THEN
#
#   THEN="--path /home/frappe/frappe16 --add-app hrms" CHECK_APPS="erpnext hrms" \
#     tests/e2e/run.sh ubuntu:24.04 16 local   # install, add apps, check them
#
#   VIA_NPM=1 tests/e2e/run.sh ubuntu:24.04 16 local
#     # as users run it: Node/npm preinstalled, started like `npm create frappe`
#     # (npm exec on the packed tarball, with npm's environment variables)
#
# Needs Docker with permission to run privileged containers (systemd as PID 1).
# The container is removed afterwards; set KEEP=1 to keep it for debugging.
# Exit code is the installer's exit code (0 = installed and verified).
# Runs use --no-fallback: a broken private-database path must fail the test,
# not be hidden by the fallback to the shared server.
set -uo pipefail

# Everything runs inside main(): bash parses a function completely before
# running it, so editing this file while a test runs can't corrupt that run.
main() {
base="${1:-ubuntu:24.04}"
version="${2:-16}"
env_type="${3:-local}"
shift $(( $# < 3 ? $# : 3 ))
[[ "${1:-}" == "--" ]] && shift

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# AppArmor profiles loaded on the *host* also confine processes in privileged
# containers. A host running its own MariaDB (profile "mariadbd") blocks the
# container's mariadbd with "Errcode: 13 Permission denied" — a test-host
# artifact, not an installer bug. GitHub's runners don't have this profile.
local p
for p in /etc/apparmor.d/mariadbd /etc/apparmor.d/usr.sbin.mariadbd; do
  if [[ -f "${p}" && ! -e "/etc/apparmor.d/disable/$(basename "${p}")" ]]; then
    echo "WARNING: this host has an active MariaDB AppArmor profile (${p})."
    echo "         The container's MariaDB will likely fail with 'Errcode: 13 Permission denied'."
    echo "         Run this test in CI or on a host without MariaDB."
  fi
done
tag="frappe-installer-e2e:${base//[:\/]/-}"
name="frappe-e2e-${version}-${env_type}-$$"

echo "==> Building ${tag}"
docker build -q -t "${tag}" --build-arg BASE="${base}" "${root}/tests/e2e" >/dev/null || exit 1

echo "==> Starting ${name} (${base}, systemd)"
docker run -d --name "${name}" --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --tmpfs /tmp --tmpfs /run --tmpfs /run/lock \
  "${tag}" >/dev/null || exit 1
if [[ "${KEEP:-0}" != "1" ]]; then
  trap 'docker rm -f "${name}" >/dev/null 2>&1' EXIT
fi

# A snapshot of the installer (not a bind mount: bash reads scripts while
# running them, so editing the checkout mid-run would change a live install).
docker cp "${root}/." "${name}:/installer" >/dev/null || exit 1
docker exec "${name}" chmod -R a+rX /installer

for _ in $(seq 60); do
  state="$(docker exec "${name}" systemctl is-system-running 2>/dev/null)"
  [[ "${state}" == "running" || "${state}" == "degraded" ]] && break
  sleep 1
done

# How the installer is started: directly, or through npm like real users.
local -a launch=(/installer/install-frappe.sh)
if [[ "${VIA_NPM:-0}" == "1" ]]; then
  echo "==> Packing the npm package and preinstalling Node.js + npm (distro packages)"
  local pkgdir tarball
  pkgdir="$(mktemp -d)"
  tarball="$(cd "${root}" && npm pack --silent --pack-destination "${pkgdir}")" || exit 1
  docker cp "${pkgdir}/${tarball}" "${name}:/opt/create-frappe.tgz" >/dev/null || exit 1
  docker exec "${name}" chmod a+r /opt/create-frappe.tgz
  docker exec -e DEBIAN_FRONTEND=noninteractive "${name}" bash -c \
    'apt-get update -qq && apt-get install -y -qq nodejs npm >/dev/null' || exit 1
  launch=(npm exec --yes --package=/opt/create-frappe.tgz -- create-frappe)
fi

# Another project's settings in the same account — the install must leave
# them exactly as they are: an ~/.npmrc with a global prefix (which nvm
# refuses; the old installer commented it out) and the shell profiles (the
# old installer added nvm to ~/.bashrc and set nvm's default Node.js).
# shellcheck disable=SC2016  # expanded inside the container
docker exec -u frappe "${name}" bash -c '
  printf "prefix=\$HOME/.npm-global\n" > ~/.npmrc
  touch ~/.bashrc ~/.profile
  sha256sum ~/.bashrc ~/.profile ~/.npmrc > /tmp/neighbours.sha256' || exit 1

echo "==> Installing Frappe ${version} (${env_type}) via ${launch[*]} — $*"
start=$(date +%s)
docker exec -u frappe -w /home/frappe -e TERM=dumb "${name}" \
  "${launch[@]}" --non-interactive --no-fallback --env "${env_type}" --version "${version}" "$@"
rc=$?
echo "==> Installer exit code: ${rc} after $(( $(date +%s) - start ))s"

# BREAK=1: damage the install the way real ones break, so the second run
# (--repair) has something to fix: the site's users gone (an interrupted
# new-site: HTTP 500 on every page), ./with-node gone (unpinned Node.js) and
# the built JS bundles gone (an interrupted build). The repair run's own
# verification then has to pass.
if [[ "${rc}" -eq 0 && "${BREAK:-0}" == "1" ]]; then
  echo "==> Breaking the install (users, with-node, JS bundles) before repairing it"
  # shellcheck disable=SC2016  # expanded inside the container
  docker exec -u frappe -w "/home/frappe/frappe${version}/frappe-bench" -e TERM=dumb "${name}" bash -c '
    set -e
    export PATH="$HOME/.local/bin:$PATH"
    site="$(python3 -c "import json; print(json.load(open(\"sites/common_site_config.json\"))[\"default_site\"])")"
    bench --site "${site}" mariadb -e "DELETE FROM tabUser WHERE name IN (\"Administrator\", \"Guest\");"
    rm -f with-node
    rm -f sites/assets/frappe/dist/js/*.js
  ' || exit 1
fi

# HELPER_ONLY=1: the bench manager's situation — after the install, frappe
# loses its general sudo and keeps only the admin helper (as installed by
# priv_helper_install). The second run must then manage without a password.
if [[ "${rc}" -eq 0 && "${HELPER_ONLY:-0}" == "1" ]]; then
  echo "==> Admin helper only: installing it, then removing frappe's general sudo"
  docker exec "${name}" bash -c '
    set -e
    install -o root -g root -m 0755 -D /installer/lib/helper/frappe-installer-helper /usr/local/libexec/frappe-installer-helper
    echo "frappe ALL=(root) NOPASSWD: /usr/local/libexec/frappe-installer-helper" > /etc/sudoers.d/frappe-installer-helper
    chmod 440 /etc/sudoers.d/frappe-installer-helper
    visudo -cf /etc/sudoers.d/frappe-installer-helper
    rm -f /etc/sudoers.d/frappe' || exit 1
  if docker exec -u frappe "${name}" sudo -n true 2>/dev/null; then
    echo "==> FAIL: frappe still has general sudo"; rc=1
  fi
fi

# Optional second run on the same machine (e.g. an upgrade).
if [[ "${rc}" -eq 0 && -n "${THEN:-}" ]]; then
  echo "==> Second run: ${THEN}"
  start=$(date +%s)
  # shellcheck disable=SC2086  # THEN is a list of arguments
  docker exec -u frappe -w /home/frappe -e TERM=dumb "${name}" \
    "${launch[@]}" --non-interactive --no-fallback --env "${env_type}" ${THEN}
  rc=$?
  echo "==> Second run exit code: ${rc} after $(( $(date +%s) - start ))s"
fi

# NEW_SITE_CHECK=1: the usual Frappe way must work — `bench new-site NAME`
# with only the MariaDB root password (the one the installer set and saved),
# no --db-host/--db-root-username. And root's `sudo mariadb` login must still
# work next to the password.
if [[ "${rc}" -eq 0 && "${NEW_SITE_CHECK:-0}" == "1" ]]; then
  echo "==> Creating a second site the usual way: bench new-site check.local (root password only)"
  # shellcheck disable=SC2016  # expanded inside the container
  if ! docker exec -u frappe -w "/home/frappe/frappe${version}/frappe-bench" -e TERM=dumb "${name}" bash -c '
      set -e
      export PATH="$HOME/.local/bin:$PATH"
      cnf="$(ls ~/.frappe-installer/envs/*/db-root.cnf ~/.frappe-installer/mariadb-root.cnf 2>/dev/null | head -n1)"
      [ -n "${cnf}" ] || { echo "no saved root password"; exit 1; }
      pw="$(sed -n "s/^password=\"\(.*\)\"$/\1/p" "${cnf}")"
      ./with-node bench new-site check.local --db-root-password "${pw}" --admin-password check-admin-123
      ./with-node bench --site check.local list-apps
      grep -h "check.local" credentials/*.txt >/dev/null || true
      grep -q "MARIADB ROOT" credentials/*.txt'; then
    echo "==> FAIL: bench new-site with the root password did not work"
    rc=1
  fi
  if ! docker exec "${name}" bash -c 'for s in /run/frappe-mariadb/*/mysqld.sock /run/mysqld/mysqld.sock; do [ -S "$s" ] && mariadb --socket="$s" -u root -e "SELECT 1" >/dev/null && exit 0; done; exit 1'; then
    echo "==> FAIL: root lost its sudo (socket) login"
    rc=1
  fi
fi

# CHECK_SITE=shop.local: a site the second run (--new-site) created must work,
# and its credentials file must hold the root password.
if [[ "${rc}" -eq 0 && -n "${CHECK_SITE:-}" ]]; then
  echo "==> Checking the new site ${CHECK_SITE}"
  # shellcheck disable=SC2016  # expanded inside the container
  if ! docker exec -u frappe -w "/home/frappe/frappe${version}/frappe-bench" -e SITE="${CHECK_SITE}" "${name}" bash -c '
      set -e
      export PATH="$HOME/.local/bin:$PATH"
      ./with-node bench --site "${SITE}" list-apps
      grep -q "^MARIADB ROOT" "credentials/${SITE}.txt"
      sed -n "/^MARIADB ROOT/,/^MARIADB ADMIN/p" "credentials/${SITE}.txt" | grep -A1 "^Password:" | tail -n1 | grep -v "not known" | grep -q "[^[:space:]]"
      getent hosts "${SITE}" >/dev/null'; then
    echo "==> FAIL: the new site ${CHECK_SITE} isn't working"
    rc=1
  fi
fi

# CHECK_APPS="erpnext hrms": after the runs, these apps must be installed on
# the bench's default site (the --apps / --add-app test).
if [[ "${rc}" -eq 0 && -n "${CHECK_APPS:-}" ]]; then
  echo "==> Checking apps on the site: ${CHECK_APPS}"
  # shellcheck disable=SC2016  # expanded inside the container
  on_site="$(docker exec -u frappe -w "/home/frappe/frappe${version}/frappe-bench" "${name}" bash -c '
    export PATH="$HOME/.local/bin:$PATH"
    site="$(python3 -c "import json; print(json.load(open(\"sites/common_site_config.json\"))[\"default_site\"])")"
    ./with-node bench --site "${site}" list-apps' 2>&1)"
  echo "${on_site}"
  for app in ${CHECK_APPS}; do
    if ! awk '{print $1}' <<< "${on_site}" | grep -x "${app}" >/dev/null; then
      echo "==> FAIL: ${app} is not installed on the site"
      rc=1
    fi
  done
fi

# Nothing outside the environments changed for other projects.
if [[ "${rc}" -eq 0 ]]; then
  echo "==> Checking other projects' settings are untouched (~/.bashrc, ~/.profile, ~/.npmrc)"
  if ! docker exec -u frappe "${name}" sha256sum -c --quiet /tmp/neighbours.sha256; then
    echo "==> FAIL: the installer changed another project's settings"
    rc=1
  fi
  # shellcheck disable=SC2016  # expanded inside the container
  if docker exec -u frappe "${name}" bash -c '[ -s ~/.nvm/alias/default ] || [ -s ~/.frappe-installer/nvm/alias/default ]'; then
    echo "==> FAIL: the installer set nvm's default Node.js (every terminal's Node)"
    rc=1
  fi
fi

if [[ "${rc}" -ne 0 ]]; then
  echo "==> Last 60 lines of the installer log:"
  docker exec -u frappe "${name}" bash -c 'tail -n 60 "$(ls -t ~/.frappe-installer/logs/*.log | head -n1)"'
  # On GitHub, surface the failing step as an annotation: those are public,
  # unlike job logs, so a failure can be read without signing in.
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    docker exec -u frappe "${name}" bash /installer/tests/e2e/annotate.sh
  fi
fi
exit "${rc}"
}

main "$@"
