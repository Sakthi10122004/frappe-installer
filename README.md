# Frappe Installer

Install the [Frappe Framework](https://frappeframework.com/) (v15 or v16) on Ubuntu or Debian
with one command — for local development or a production server. Every install is isolated,
resumable and verified before it says it's done.

## Quick start

```bash
npm create frappe@latest
```

Answer a few questions; the installer does the rest (10–15 minutes on a fresh machine). When it
finishes it shows the address and how to start:

```bash
cd ~/frappe16/frappe-bench && ./start      # then open the URL shown, e.g. http://frappe.local:8001
```

## Install with npm

The installer is published on npm as [`create-frappe`](https://www.npmjs.com/package/create-frappe).

### 1. What you need

- **Ubuntu 22.04+ or Debian 12+** (Frappe 16 needs Ubuntu 24.04+ / Debian 13+), x86_64 or
  arm64 (arm64 is supported but not yet tested in CI)
- A user with **sudo** (for production: a regular user, not root)
- An internet connection
- **Node.js 16+ with npm** — only to *start* the installer. It installs the Node.js version
  Frappe needs by itself (via nvm), without touching yours.

No Node.js yet? Either install it (`sudo apt install -y nodejs npm`), or skip npm entirely and
use the [download without Node.js](#without-nodejs).

### 2. Run it

| Way | Command | Good for |
|---|---|---|
| **npm create** (recommended) | `npm create frappe@latest` | always the newest version |
| npx | `npx create-frappe@latest` | the same, with npx |
| global command | `npm install -g create-frappe`, then `create-frappe` | running it often |

Pass installer options after `--` with `npm create` (npx needs no `--`):

```bash
npm create frappe@latest -- --env local --version 16
npx create-frappe@latest --env prod --version 16 --domain erp.example.com
npm create frappe@latest -- --non-interactive --env local --version 15 --site dev.local
```

All options: `npx create-frappe@latest --help` (and [Options](#options) below).

### 3. Check, update, remove

```bash
npm view create-frappe version             # newest published version
npx create-frappe@latest --help | head -1  # the version you would run
npm update -g create-frappe                # update the global command
npm uninstall -g create-frappe             # remove the command (your Frappe installs stay)
```

### Good to know

- **`npm install create-frappe` (without `-g`) does not run anything.** It only downloads the
  package into `./node_modules`. Use `npm create frappe@latest` or `npx create-frappe@latest`.
- **Run it from your home folder**, not from inside a folder that has its own copy in
  `node_modules` — npm would run that (possibly old) copy instead.
- **Re-run the same command any time:** it resumes an unfinished install, or offers to keep,
  update or upgrade the Frappe it finds.
- **`npm install -g` may need `sudo`** if your Node.js came from apt; with nvm it doesn't.
- **Release candidates:** `npm create frappe@next`.

### Without Node.js

Every [GitHub Release](https://github.com/Sakthi10122004/frappe-installer/releases) has the
package and its checksum. Download, verify, run:

```bash
v=1.0.0-rc.1   # pick the version from the Releases page
base="https://github.com/Sakthi10122004/frappe-installer/releases/download/v${v}"
curl -fLO "${base}/create-frappe-${v}.tgz" -fLO "${base}/SHA256SUMS"
sha256sum -c SHA256SUMS && tar -xzf "create-frappe-${v}.tgz"
./package/install-frappe.sh
```

### From a git checkout

```bash
git clone https://github.com/Sakthi10122004/frappe-installer.git
cd frappe-installer
./install-frappe.sh
```

Releases are published by CI only after the full test matrix passes, with
[npm provenance](https://docs.npmjs.com/generating-provenance-statements) linking each package
to the commit it was built from. See [CHANGELOG.md](CHANGELOG.md) for release notes.

## Features

- **Frappe 15 and 16**, each with the exact Python, Node.js and MariaDB versions it needs.
- **Isolated environments:** every install gets its own MariaDB instance, Redis, ports and
  Node.js version. Other Frappe installs are never changed — and the installer proves it.
- **Existing installs:** fix problems (`--repair`), update, upgrade 15 → 16 in place (after a full backup),
  or install another version alongside. ("Downgrade" installs the older version alongside —
  Frappe migrations only go forward.)
- **Install apps:** ERPNext, HR, CRM, Helpdesk, LMS and more from a list, or any app from a
  Git link with the branch you choose, into the bench and site you pick (`--apps`).
- **Resume and self-heal:** Ctrl+C or a failure saves progress; known problems (network
  glitches, apt locks, stale package lists, missing time-zone data …) are fixed and retried.
- **Clear failures:** every failure shows where, why and how to fix it.
- **Production mode:** supervisor + nginx, scheduler, served by domain; HTTPS and firewall (beta).
- **You know every password:** the MariaDB root password (set if root had none, so the usual
  `bench new-site NAME` works) and the site's Administrator password are shown at the end and
  saved in the bench's private `credentials/` file.
- **Secure by default:** verified downloads, an existing MariaDB root password is never changed,
  passwords never on a command line, credential files private (chmod 600), network-exposure checks.
- **Verification:** 20+ health checks, including an HTTP request to the new site.

## Requirements

The installer checks these itself and warns or stops if they are not met.

| | Frappe 15 | Frappe 16 |
|---|---|---|
| **OS** | Ubuntu 22.04+, Debian 12+ | Ubuntu 24.04+, Debian 13+ |
| **Python** (installed for you) | 3.11 | 3.14 |
| **Node.js** (installed for you) | 18 | 24 |
| **MariaDB** | 10.6+ | 11.8 recommended |
| **RAM / disk** | 2 GB+ / 5 GB+ free | 2 GB+ / 5 GB+ free |
| **CPU** | x86_64 or arm64 | x86_64 or arm64 |

### Options

```text
create-frappe [OPTIONS]        (or ./install-frappe.sh [OPTIONS])

  --version VERSION    Frappe version: 15 or 16 (default: asks)
  --env TYPE           local or prod (required with --non-interactive)
  --path PATH          Where to install (default: ~/frappe<VERSION>)
  --site SITE_NAME     Site to create (default: frappe.local)
  --non-interactive    Never ask; fail instead
  --domain NAME        Production: the site's domain, e.g. erp.example.com
  --letsencrypt-email EMAIL
                       Production: get a Let's Encrypt HTTPS certificate (beta)
  --no-firewall        Production: don't enable ufw
  --repair             Find and fix problems in an existing install (see below)
  --action ACTION      Existing bench at --path: repair | update | upgrade
  --apps               Install apps into an existing bench and site (see below)
  --add-app APP        In scripts: an app name (see --list-apps), a Git link, or
                       owner/repo. Repeat for more apps; use with --path and --site
  --branch BRANCH      Branch for the --add-app just before it
  --list-apps          List the apps you can install by name
  --new-site [NAME]    Create another site in an existing bench (see below)
  --dashboard          Bench manager web page on this computer (see below)
  --no-fallback        Fail instead of using the shared MariaDB server when the
                       environment's own database can't be created
  --no-animation       Static output (NO_COLOR=1 also disables colors)
  --list               List the Frappe environments on this machine
  --check              System check only — change nothing
  --doctor --component mariadb
                       Diagnose MariaDB problems
  -h, --help           Show help
```

## Isolated Environments

Every install is its own **environment** (e.g. `frappe16-2`). Installing one never
changes another Frappe install or its data — and the installer proves it at the end.

```
SYSTEM LAYER (shared)        apt packages · MariaDB/Redis/nginx programs · nvm · uv
  rule: add only             installed if missing; never upgraded, reconfigured or removed;
                             an apt install that would remove a package is refused
ENVIRONMENT LAYER (owned)    one per install — nothing shared between environments:
                               bench folder + Python venv (with its own time-zone data)
                               exact Node.js pinned in .nvmrc + Frappe's own Yarn 1,
                               used through ./with-node and ./start
                               own MariaDB instance  frappe-db@<id>  127.0.0.1:33xx
                               own Redis (cache + queue) and own web/socketio ports
SITE LAYER (Frappe)          one database per site, never dropped
```

| | Each environment gets | Where |
|---|---|---|
| Ports | web 800N · socketio 900N · Redis 1300N/1100N · DB 330(6+N) | `~/.frappe-installer/environments.json` |
| Database | its own MariaDB server process, data, socket, logs, admin login | `frappe-db@<id>`, `/var/lib/frappe-mariadb/<id>`, `~/.frappe-installer/envs/<id>/` |
| Node.js | the version its Frappe needs, without changing nvm's default | `<bench>/.nvmrc`, `<bench>/start` |
| Production | its own supervisor programs and nginx config (bench folder `<id>-bench`) | `/etc/supervisor/conf.d/`, `/etc/nginx/conf.d/` |

**Guarantees**
- Other benches are read-only. Only a bench you explicitly choose (Keep / Update / Upgrade) is modified.
- A new environment never connects to the system's own MariaDB server, so its settings
  (e.g. the faster local write mode), restarts and accounts can't affect existing databases.
- The summary lists what will *not* be touched; after installing, a check compares
  fingerprints of every other environment (and the shared MariaDB config) with the ones
  taken beforehand.
- Benches made before environments existed keep working exactly as they are (default
  ports, shared MariaDB server).

### Other projects on the same machine

Your other projects (Node.js, Yarn, MySQL and so on) and your Frappe environments don't affect
each other, in either direction:

| | Frappe never changes it | Changes to it can't break Frappe |
|---|---|---|
| **Node.js / nvm** | nvm's default, `~/.bashrc`/`~/.zshrc` and the Node.js versions you have stay as they are (Frappe only *adds* a version). Without your own nvm, Frappe uses a private copy in `~/.frappe-installer/nvm` that your shell never sees | Each bench pins an **exact** version (`.nvmrc`, e.g. `24.24.0`), which `./with-node` puts on PATH itself. Your terminal's Node.js, `nvm use`/`nvm alias default`, or a newer `nvm install` don't change it. If the pinned version is uninstalled, the newest of the same major is used, with a warning |
| **Yarn** | Your global yarn and corepack setup stay as they are | Frappe has its own Yarn 1.22.22 in `~/.frappe-installer/tools/`, used first by `./with-node`, so `corepack enable` or `npm i -g yarn@4` can't swap it |
| **npm** | `~/.npmrc` is never edited | The installer's npm uses a private copy of it without `prefix=` (which nvm refuses) |
| **MySQL / MariaDB** | An install that would remove a package (for example, MariaDB replacing your MySQL) is refused, with the alternatives shown. The system MariaDB server's data, config, accounts and service are left alone | Each environment has its own database server process, data, port and admin login |
| **Redis** | The system `redis-server` service isn't enabled, started or restarted | Each environment runs its own Redis on its own ports, so whatever uses port 6379 doesn't matter |
| **Python** | System Python is untouched (uv-managed Python) | Each bench has its own venv, including time-zone data, so a system without `tzdata-legacy` can't break sites that use old names like `Asia/Calcutta` |

One limit remains: all environments share the MariaDB **programs** installed by apt. If something
upgrades the `mariadb-server` package, every environment's database server runs the new version
after its next restart.

Start an environment: `cd <bench> && ./start` (uses the right Node.js automatically).
For any other command that needs Node.js, use `./with-node`, e.g. `./with-node bench build`.
Even a plain `bench start` works: the Procfile runs `bench watch` and socketio through
`./with-node`, so a terminal whose default Node.js is a different version can't break it.

Remove an environment completely:

```bash
id=frappe16-2; bench=~/frappe16-2/frappe-bench          # from environments.json
sudo systemctl disable --now "frappe-db@${id}"
sudo rm -rf "/var/lib/frappe-mariadb/${id}" "/etc/frappe-mariadb/${id}.cnf"
rm -rf "${bench}" ~/.frappe-installer/envs/"${id}"
# production only:
sudo rm -f /etc/nginx/conf.d/"$(basename "${bench}")".conf /etc/supervisor/conf.d/"$(basename "${bench}")".conf
sudo supervisorctl update && sudo systemctl reload nginx
```

## Fixing an Existing Install

Something broken in a bench that's already installed? For example, every page shows an error,
`bench start` stops right away, or styles are missing:

```bash
npx create-frappe@latest --repair                     # or: ./install-frappe.sh --repair
npx create-frappe@latest --repair --path ~/frappe16   # pick the bench, when there are several
```

The same thing is the **Fix problems** choice when you run the installer without options and it
finds Frappe. First it scans the bench and lists what's wrong, without changing anything:

| It finds | It fixes it by |
|---|---|
| Node.js not pinned (`bench start` uses the terminal's Node) | writing `.nvmrc`, `./start`, `./with-node` and pointing the Procfile at them |
| The needed Node.js version not installed | installing it with nvm (your default stays as it is) |
| Broken Python environment | reinstalling its packages, or rebuilding it (the old one goes to `archived/envs/`) |
| Missing Redis config | `bench setup redis` |
| A site that can't reach its database, or was never fully set up (HTTP 500 on every page) | recreating it. The old folder goes to `archived/sites/` and the old database is kept |
| Missing or incomplete frontend assets | `bench build` |
| A site name that doesn't resolve | adding it to `/etc/hosts` (local installs) |
| Temporary passwords left by a crashed run | removing them from `common_site_config.json` |

Database and Redis services are started if they're stopped, migrations run, and every health
check runs again. At the end each problem is reported as **Fixed** or **Still there**. Nothing is
upgraded and no data is deleted. In scripts:
`--non-interactive --repair --path ~/frappe16` (a broken site is then recreated without asking).

## Bench Manager (web page)

```bash
npx create-frappe@latest --dashboard          # or: ./install-frappe.sh --dashboard
```

A web page on this computer that shows **every bench** the installer can find, live (refreshed
every 3 seconds). It's also the **Bench manager** choice in the "Frappe found" menu. What it shows:

- **Each bench:** running or stopped, with its processes (web, workers, Redis, socketio, watch),
  ports, Node.js pin and database (its own instance or the system MariaDB)
- **Each site:** its apps and versions, database size, table, DocType and user counts, plus its
  credentials (on request)
- **Database explorer:** every table with its module, estimated row count and size, filterable by
  module or name. Pick a table to see its columns with their types, keys and DocType fields. It
  reads structure only, never row data.
- **Apps:** version, branch, source and which sites each app is installed on, with a flag on apps
  left half set up

Actions, each confirmed first, with live output in the Activity panel:

- **Start / Stop** the bench
- **Repair** (same as `--repair`)
- **New site** (same as `--new-site`)
- **Install app** (from the list, or a Git link and branch)
- **Backup** of a site

**Who can open it:** only this computer. It listens on `127.0.0.1` and prints a sign-in link. That
link works **once**: it's swapped for a session cookie (HttpOnly, SameSite=Strict), and a fresh link
is printed for another browser. Requests from other sites, other host names and cross-origin
scripts are refused. Bench paths, site names, app names, links and branches are checked, and
commands never go through a shell. Database passwords are never sent to the page. **Root access, kept small.** Creating a site or installing an app needs root for
only three things: adding the site name to `/etc/hosts`, starting a stopped Frappe database, and
reloading nginx. These go through the **admin helper**, a tiny root-owned script
(`/usr/local/libexec/frappe-installer-helper`) that does exactly those three things and refuses
anything else. A sudoers rule lets your user run that one file without a password. The installer
offers to set it up the first time you start the page, and you can remove it with
`sudo rm /usr/local/libexec/frappe-installer-helper /etc/sudoers.d/frappe-installer-helper`.

Without the helper, a site is still created; the page shows the one command to run by hand, and
names ending in `.localhost` need no hosts entry at all. Repair installs packages, so it needs real
sudo, which is confirmed when the page starts and kept alive while it runs. Ctrl+C stops
the page, together with any bench started from it. `--port N` picks the port (default 8790), and
`--no-open` doesn't open a browser.

## Creating More Sites

Let the installer do it. You pick the bench and type a name; it handles the rest:

```bash
npx create-frappe@latest --new-site                     # or: ./install-frappe.sh --new-site
npx create-frappe@latest --new-site shop.local --path ~/frappe16
```

It's also the **New site** choice when the installer finds Frappe. It takes care of:

- the bench's database: it starts the bench's own database if that's stopped, and makes sure the
  admin login and root password are known
- `bench new-site`
- the `/etc/hosts` entry (local), or nginx (production)
- the credentials file

At the end it shows the site's URL, the Administrator password and the MariaDB root password, then
offers to install apps on the new site.

The usual Frappe way works too:

```bash
cd ~/frappe16/frappe-bench
bench new-site mysite.local          # asks for the MySQL root password: enter the MariaDB root password
bench --site mysite.local add-to-hosts
```

**The MariaDB root password** is shown at the end of the install and saved in
`<bench>/credentials/<site>.txt` (section "MARIADB ROOT").

- On Debian and Ubuntu, MariaDB's root has no password: it can only log in with `sudo mariadb`. The
  installer then adds one, which you choose or it generates. It's added next to the `sudo mariadb`
  login, so that keeps working, and so do the system's own MariaDB tools.
- If root already has a password, it's never changed. The installer asks you for it, so it can be
  saved for you.
- Each environment with its own database (port 3307, 3308, …) has its own root password. That bench's
  `common_site_config.json` points `bench new-site` at its database automatically.
- Benches made by older versions get all of this with `--repair`.

## Installing Apps

Add Frappe apps to a bench you already have:

```bash
npx create-frappe@latest --apps                       # or: ./install-frappe.sh --apps
```

It is also the **Install apps** choice when you run the installer without options and it finds
Frappe. You pick the bench (when there are several), then the site, then the apps:

- **From the list:** ERPNext, Frappe HR, CRM, Helpdesk, LMS, Insights, Builder, Wiki, Drive,
  Print Designer, Payments, Webshop, Lending, E-commerce Integrations, Education,
  India Compliance, Raven. The installer checks GitHub and offers only apps that have a branch for
  your Frappe version: `version-15`/`version-16` when the app has one, otherwise its main branch.
  Apps already on the site aren't shown again. `--list-apps` prints the list.
- **Custom app:** paste a Git link and choose the branch. GitHub, GitLab or any Git server works,
  and so does a local repository. A browser link to a branch (`…/tree/develop`) fills in the
  branch for you. For a private repository, use its SSH link (`git@github.com:owner/app.git`)
  with an SSH key added to your account, or a git credential helper (`gh auth setup-git`). Links
  with a token or password inside are refused, because they would be saved in plain text. The
  installer never stops to ask for a password. A custom app runs its own code on your machine and
  in your site, so install only apps you trust.

Before downloading anything, it checks which Frappe each app needs (from the app's
`pyproject.toml`). If the bench's Frappe is too old (for example, ERPNext `version-16` needs 16.60+),
it offers to update the bench first: every site is backed up, then `bench update` runs.
Apps an app needs (its `required_apps`, e.g. HR needs ERPNext) are added first, automatically.
An app the bench already has isn't downloaded again. One that an earlier run left half set up is
finished instead of skipped. **The site is backed up before any app is installed.** If an
install fails, you're told what was already installed and the exact `bench restore` command to
undo it. Everything runs through the bench's `./with-node`, so the bench's own Node.js and Yarn
are used. Git is limited to https, ssh and local repositories. The installer also checks for
2 GB of free disk space, and refuses a second app installation into the same bench while one is
running. A production bench is restarted at the end. On a local bench, restart `./start`.

In scripts:

```bash
create-frappe --non-interactive --path ~/frappe16 --site erp.local --add-app erpnext --add-app hrms
create-frappe --path ~/frappe15 --add-app https://github.com/owner/my_app --branch develop
```

## Self-Healing and Fallbacks

When a step fails, the installer reads its output. If it recognises the cause, it fixes
it and retries the step (at most twice), showing `↻ Self-healing: …`:

| Recognised problem | What it does |
|---|---|
| Network glitch (DNS, timeout, reset, 5xx) | waits (10s, then 20s) and retries |
| apt lock held (e.g. automatic updates) | waits for it and retries |
| Interrupted package install | runs `dpkg --configure -a`, retries |
| Stale package lists | runs `apt-get update`, retries |
| Half-made bench after a failed `bench init` | moves it aside (never deletes), retries |
| Wrong Node.js active | switches to the environment's Node, retries |

Steps that aren't safe to repeat (creating a site, `bench update`, certificate requests)
are never retried, and nothing unrecognised is retried blindly — those stop with a
failure screen that says where, why and how to fix it.

**Database fallback:** if an environment's private MariaDB instance can't be created
even after healing, the installer falls back to the system's shared MariaDB server (the
environment still gets its own databases; other databases there are not touched) and
reports *"Isolation reduced"* as a warning. Use `--no-fallback` to fail instead.

## Production Deployment

Run as a regular user with sudo (not root), on a server whose DNS points at it:

```bash
sudo adduser frappe && sudo usermod -aG sudo frappe && sudo -iu frappe
git clone https://github.com/Sakthi10122004/frappe-installer.git && cd frappe-installer
./install-frappe.sh --env prod --version 16 \
    --domain erp.example.com --letsencrypt-email admin@example.com
```

Production mode sets up:

| | |
|---|---|
| **Processes** | gunicorn (bound to 127.0.0.1), workers, scheduler, socketio and Redis under supervisor — restarted on failure and at boot |
| **Web** | nginx in front on 80/443; the site is served by its domain (`dns_multitenant`). Other nginx sites are left untouched |
| **HTTPS** *(beta)* | Let's Encrypt certificate (renews automatically), installed the Frappe way so `bench setup nginx` keeps it |
| **Firewall** *(beta)* | ufw allowing only SSH (detected port), 80 and 443; fail2ban for SSH brute force |
| **Permissions** | nginx reads assets through group membership (home isn't opened to everyone); site configs, private files and backups are owner-only |
| **Database** | full per-commit durability (the local-only speed-up is not applied) |
| **Backups** | bench's cron backups every 6 hours — copy them off the server |

*Beta:* HTTPS and the firewall need a real server with a public domain, so CI cannot run
them; everything else in production mode is tested on every release.

Scripted maintenance of an existing bench:

```bash
./install-frappe.sh --non-interactive --env prod --path ~/frappe16 --action update
./install-frappe.sh --non-interactive --env prod --path ~/frappe15 --action upgrade --version 16
```

## Project Structure

`install-frappe.sh` parses the options and runs the install stages; everything else lives in
`lib/`, one module per concern:

| Module | What it does |
|---|---|
| `config/versions.yaml` | Documented version requirements (checked against `lib/constants.sh` by the tests) |
| `lib/constants.sh` | Runtime version matrix, pinned downloads and their SHA-256 sums |
| `lib/ui.sh`, `lib/logging.sh` | Terminal UI (banner, spinner, prompts) and the log file, with secret masking |
| `lib/errors.sh`, `lib/heal.sh` | Failure screens and traps; recognising known failures and retrying them |
| `lib/os.sh`, `lib/diagnostics.sh` | OS/CPU/disk/network checks; `--check`, `--doctor`, `--list` |
| `lib/state.sh`, `lib/lifecycle.sh` | Environment registry and resume; repair / update / upgrade of existing benches |
| `lib/dashboard.sh`, `lib/dashboard/` | `--dashboard`: the bench manager web page (Python standard library server, `index.html`, `app.js`) |
| `lib/newsite.sh` | `--new-site`: another site in an existing bench, end to end |
| `lib/apps.sh` | `--apps`: the app list, Git links and branches, requirements, `bench get-app` / `install-app` |
| `lib/repair.sh` | `--repair`: the read-only problem scan, extra bench fixes, the before/after report |
| `lib/dependencies.sh`, `lib/python.sh`, `lib/node.sh`, `lib/wkhtmltopdf.sh` | apt packages, uv + Python, nvm + Node.js + Yarn, PDF support |
| `lib/download.sh` | HTTPS-only downloads with SHA-256 verification |
| `lib/mariadb.sh`, `lib/db_instance.sh`, `lib/redis.sh` | Shared MariaDB, the private instance per environment, Redis |
| `lib/isolation.sh` | Environment ids, ports, `./start` and `./with-node`, the isolation proof |
| `lib/bench.sh`, `lib/site.sh`, `lib/credentials.sh` | Bench CLI and `bench init`; site creation and repair; the credentials file |
| `lib/production.sh`, `lib/verification.sh` | supervisor, nginx, HTTPS, firewall; the health checks at the end |
| `tools/` | Manual last-resort MariaDB repairs (they ask before deleting anything) |

## Development & Testing

Unit tests (no root, no network):

```bash
for t in tests/test-*.sh; do bash "$t"; done
```

End-to-end installs on a fresh machine (Docker container running systemd; takes 5–15 minutes):

```bash
tests/e2e/run.sh ubuntu:24.04 16 local
tests/e2e/run.sh ubuntu:24.04 16 prod -- --domain erp.example.test --no-firewall
THEN="--action upgrade --version 16 --path /home/frappe/frappe15" tests/e2e/run.sh ubuntu:24.04 15 local
```

CI (`.github/workflows/ci.yml`) runs shellcheck and the unit tests on every push, then the end-to-end matrix: Frappe 15 on Ubuntu 22.04 and Debian 12, Frappe 16 local and production on Ubuntu 24.04, a 15 → 16 upgrade, two environments side by side (isolation), and an install started through `npm create`.
