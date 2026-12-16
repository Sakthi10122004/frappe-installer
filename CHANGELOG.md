# Changelog

## Unreleased

### Added

- **Admin helper (privilege separation):** site creation, app installs and the bench manager page
  no longer need your sudo session. Their three root steps (`hosts-add NAME`, `db-start ID`,
  `nginx-reload`) go through a validated, root-owned helper that one sudoers rule lets your user run
  without a password. It is offered with consent and installed as a copy, never a link. Without it,
  a site is still created and the page names the command to run by hand. `--non-interactive` runs
  use `sudo -n`, so nothing ever waits for a password. This fixes "New site" on the bench manager
  page failing with "sudo privileges are required". Unit tests are in `tests/test-privileged.sh`,
  and a CI job creates a site with only the helper (no general sudo).
- **Bench manager web page:** `--dashboard`, and **Bench manager** in the "Frappe found" menu.
  - **What it shows, live:** every bench (running or stopped, its processes, ports, Node.js pin and
    database), each site's apps and versions and database size, and a database explorer: tables
    by module with row estimates and sizes, plus each table's columns with their DocType fields.
    It reads structure only, never row data.
  - **Confirmed actions with live output:** start/stop, repair, new site, install app, backup.
  - **Only on this computer:** it listens on 127.0.0.1 and the sign-in link works once (then a
    session cookie, HttpOnly + SameSite=Strict). The Host header is checked, POSTs must be
    same-origin JSON, and CSP denies frames. Every input is validated, nothing runs through a shell,
    and no database password reaches the page.
  - Uses only Python's standard library (`lib/dashboard/`); 18 unit tests are in
    `tests/test-dashboard.sh`.
- **Create another site with one command:** `--new-site [NAME]`, and **New site** in the "Frappe
  found" menu. You pick the bench and type a name. The installer then takes care of the database
  (it starts the bench's own database if that's stopped), the admin login and root password,
  `bench new-site`, the hosts entry (or nginx in production) and the credentials file. It shows
  every password at the end, then offers to install apps on the site. CI runs it on a fresh
  machine (`tests/test-newsite.sh` for unit tests).
- **You know the MariaDB root password, so the usual `bench new-site NAME` works.** Before, root
  kept its Debian/Ubuntu socket-only login, so the password bench asks for didn't exist.
  - When root has no password, the installer adds one, which you choose or it generates. It's added
    next to the socket login (`IDENTIFIED VIA unix_socket OR mysql_native_password`), so `sudo mariadb`
    and the system's MariaDB tools keep working.
  - A password root already has is never changed: you're asked for it, so it can be saved.
  - Each private database instance gets its own root password.
  - The password is saved in a chmod-600 file (`~/.frappe-installer/mariadb-root.cnf` or
    `envs/<id>/db-root.cnf`) and in the bench's credentials file.
  - The final screen shows the root and Administrator passwords, with the exact `bench new-site`
    command. `--non-interactive` runs only point to the file, since their output often ends up in
    CI or deploy logs.
- Benches with their own database get `db_host`/`db_port` in `common_site_config.json`, so a plain
  `bench new-site` creates the site in that database, not the system MariaDB.
- CI creates a second site the usual way (root password only) on Ubuntu 24.04/Frappe 16 and
  Debian 12/Frappe 15, and checks that root's `sudo mariadb` login still works. Unit tests are in
  `tests/test-mariadb-root.sh`.

- **Password prompts you can follow:**
  - Live feedback on the line you type in: a dot per character, an `n/8` counter, and a strength
    rating with the exact tip ("add symbols", "12+ characters makes it strong").
  - A live ✔ matches / ✘ doesn't match on the confirmation. A mismatch only asks for the
    confirmation again; Esc starts over and Ctrl+U clears.
  - For the MariaDB root password: a short explanation, then **Generate one / Choose my own / Skip
    for now**. It is never generated without asking.
  - A generated root password is shown at once in a box (with where it's saved and how to use it),
    together with a check that `sudo mariadb` still works. The final green box shows the
    Administrator and root passwords.

### Fixed

- **Installing an app on a bench whose Frappe is too old failed half-way.** For example, ERPNext
  `version-16` now needs Frappe ≥ 16.60, and a bench on 16.33 failed while building ERPNext's assets.
  bench only warns about this, then carries on.
  - The installer now reads each app's Frappe requirement from GitHub before downloading anything
    (including the apps it needs, like ERPNext for HR).
  - When the bench's Frappe is too old, it offers to update it first: every site is backed up, then
    `bench update` runs. In scripts it stops with the command to run.
- The app failure screen named a download error when the download had worked and setting the app up
  had failed. It also showed install stages ("Existing environment detection", "continues from this
  step") that don't apply to apps. It now says what actually failed, names the bench and site, and
  says how to rerun.
- An app whose setup failed after downloading is remembered, and the next run finishes it
  (`bench setup requirements` + build). Before, the next run took it for ready, because bench had
  already listed it in `sites/apps.txt`.
- `update_bench` and `backup_all_sites` now stop on a failed step even when called from the app
  installer, where bash doesn't stop on errors by itself.

## 1.0.0 — 2026-12-15

### Added

- **Install Frappe apps into an existing bench and site:** `--apps`, and an **Install apps**
  choice in the "Frappe found" menu. You pick the bench, the site and the apps:
  - from a list (ERPNext, HR, CRM, Helpdesk, LMS, Insights, Builder, Wiki, Drive, Print Designer,
    Payments, Webshop, Lending, E-commerce Integrations, Education, India Compliance, Raven). Only
    apps with a branch for the bench's Frappe version are offered.
  - or a custom app from any Git link, with the branch you choose (a `…/tree/BRANCH` link fills it in)

  Required apps are added first, and apps the bench already has aren't downloaded again. It uses
  the bench's own Node.js through `./with-node`, and restarts production benches. Safeguards:
  - the site is backed up before installing. A failure says what was installed and how to restore
  - links with tokens are refused
  - git is limited to https, ssh and local repositories, and ssh hosts are checked
  - requirement names from hooks.py are checked
  - a download retried after a network error starts clean, and a half-set-up app is finished
  - one run per bench at a time, and 2 GB free disk space is checked
  - custom apps get a "trusted code only" warning

  For scripts:
  `--add-app NAME|LINK` (repeatable) with `--branch`, and `--list-apps`. Unit tests are in
  `tests/test-apps.sh`, and a CI job installs HR (which pulls in ERPNext) plus CRM from a Git link.
- **Fix an existing Frappe install:** `--repair` (or `--action repair`), and a **Fix problems**
  choice in the "Frappe found" menu. It first scans the bench and lists what's wrong, without
  changing anything:
  - Node.js not pinned, or the needed version not installed
  - a broken Python environment
  - missing Redis config
  - temporary passwords left behind by a crashed run
  - a site that can't reach its database, or was never fully set up
  - a site name that doesn't resolve
  - missing or incomplete frontend assets

  It then fixes them and reruns every health check. At the end it reports each problem as
  *Fixed* or *Still there*. Nothing is upgraded and no data is deleted: a site that has to be
  recreated is archived first. With several benches it asks which one to fix
  (`--path` in scripts).

### Changed: other projects can't affect Frappe, and Frappe can't affect them

- **nvm:** the installer no longer edits `~/.bashrc`/`~/.zshrc` or sets nvm's default Node.js,
  which used to change the Node.js in every terminal. Without your own `~/.nvm`, it uses a
  private copy in `~/.frappe-installer/nvm`.
- **Node.js:** `.nvmrc` pins the exact version, and `./with-node` puts it on PATH without
  loading nvm. Another project's `nvm install`, `nvm use` or `nvm alias default` doesn't change
  it. If that project uninstalls the version, the newest of the same major is used, with a
  warning, and `--repair` reports it.
- **Yarn:** Frappe has its own Yarn 1.22.22 in `~/.frappe-installer/tools/` instead of
  `npm install -g yarn`. Corepack or Yarn 4 elsewhere can't swap it, and your global yarn is
  untouched.
- **`~/.npmrc`:** never edited anymore. Before, its `prefix=` line was commented out. The
  installer now uses a private copy without that line.
- **apt:** installs are simulated first. If one would remove a package (for example,
  `mariadb-server` replacing another project's MySQL), it's refused, the packages are named,
  and the alternatives are shown. wkhtmltopdf is installed the same way (no more
  `dpkg -i` + `apt-get install -f`).
- **Redis:** the system `redis-server` service is no longer enabled or started. Environments
  run their own Redis, and the health check now tests that.
- **Time zones:** each bench's Python environment gets its own `tzdata`, so sites using old
  names like `Asia/Calcutta` work even when the system has no `tzdata-legacy`.

### Fixed
- Node.js is installed from the prebuilt download only (`nvm install -b`). Before, one failed download made nvm silently compile Node from source for many minutes. A failed download is now retried as a network glitch.
- **Frappe 15 installs failed: it now needs Python 3.11.** Frappe 15.130 raised
  `requires-python` from `>=3.10` to `>=3.11`, and `bench init` failed on the old 3.10 pin.
  Frappe 15 now gets Python 3.11. *Update* moves an existing bench's environment to 3.11 first
  (the old one is kept in `archived/envs/`). A weekly CI job
  (`tests/check-upstream-pins.sh`) now compares the pins with Frappe's own requirements.
- **PDF support on Debian:** the Ubuntu (jammy) wkhtmltopdf package can't be installed there.
  Debian now gets the upstream bookworm build (checksum-pinned).
- "/dev/tty: No such device or address" was printed when there was no terminal (CI, Docker).
- **Benches sharing ports.** Benches from older installer versions all used web 8000 and Redis
  13000/11000, so two running at once shared one Redis: one bench's workers ran the other's
  background jobs, and their caches mixed. `--repair` now detects this and gives the bench its
  own ports (its database stays where it is).
- **The live-reload port (`file_watcher_port`, 6787) is now per environment.** Before, a second
  bench's `bench watch` failed with "address in use", and that stopped its whole `bench start`.
- `--repair` notes when a site name is also used by another bench (browsers share one login
  between them) and when a folder is named after another Frappe version (e.g. `frappe15`
  holding an in-place upgraded Frappe 16). New installs suggest a site name no other bench
  uses.
- A private database instance was labelled "(external)" on the final screen.
- "grep: binary file matches" appeared in the progress line during migrations.
- The success screen said "Administrator account created" after a repair; it now says "present".
- The installer no longer loads nvm into its own shell. nvm reads `~/.npmrc` directly and
  refused to run when another project had set `prefix=` there. nvm now runs only to download
  Node.js, with a private HOME, and the default alias it creates on first install is removed.
- **The time-zone self-heal never worked on newer Ubuntu.** It checked for `tzdata-legacy` with
  `apt-cache policy … | grep -q`. Under `pipefail`, `grep` quitting early makes `apt-cache` exit
  with SIGPIPE (141), so the check read as false and only `tzdata` was reinstalled. It now adds
  the data to the bench instead. The same pattern was fixed in several other places, including the
  port-in-use check, which could report a used port as free. A lint test now rejects it.
- **A half-created site is no longer taken for a working one.** If `bench new-site` was
  interrupted (Ctrl+C, a crash, the wrong Node.js), the site's database connects and has its
  tables but no users, so every page fails with HTTP 500. Re-running the installer now detects
  this and offers to recreate the site. The old folder is moved to `archived/sites` and the old
  database is left untouched. Non-interactive runs recreate it automatically.
- **Verification checks the site is really installed:** both the Administrator and Guest users
  must exist, and the frappe app must be installed on the site.
- **`bench start` no longer breaks when the terminal's default Node.js is a different version.**
  A new `<bench>/with-node` runs any command with the environment's Node.js. `./start` uses it,
  and so do the Procfile's `watch` and `socketio` processes. Re-running the installer on an
  existing bench (Keep & repair) adds both scripts.
- The success screen and the command reference now say `./start`, not `bench start`.
- The HTTP health check now starts the site with `./start`, the command users will actually run.
- A site recreated during a re-run now asks for its new Administrator password. Before, this
  step was skipped because the old folder still existed, so `bench new-site` stopped and waited
  for a password it couldn't be given.
- Frontend assets are rebuilt when the manifest lists bundles that are missing (an interrupted
  `bench build`), not only when there is no manifest at all.
- `tools/fix_mariadb.sh` (purges the MariaDB server) now asks you to type `DELETE ALL DATABASES`
  and lists the databases you'd lose first. All the `tools/` scripts refuse to run without root.

### Removed

- `--dry-run`: it was listed in `--help` but never implemented. It now stops with a pointer to
  `--check`.

### Internal

- `tests/test-version-matrix.sh` checks every value in `config/versions.yaml` against
  `lib/constants.sh`, so the two can't drift apart.
- New `tests/test-site.sh` and `tests/test-repair.sh`; removed the unused `lib/recovery.sh` placeholder and the old `lib/apps.sh` stub (replaced by the real app installer above).
- The README now documents arm64 support (not yet tested in CI) and has an up-to-date module list.

## 1.0.0-rc.1 — 2026-10-22

**Release candidate for 1.0.0.** Feature-complete and tested on every supported
platform. Please try it and report problems before the final 1.0.0.

```bash
npm create frappe@next
```

### Highlights

- **One command installs Frappe 15 or 16** on Ubuntu or Debian — local development or a
  production server — and checks the result before calling it done.
- **Every install is isolated.** It gets its own database server, its own ports and its own
  Node.js version, so installing it can never change or break another Frappe install.
- **It resumes, heals itself and explains failures.** Interrupted? Run it again and it continues
  where it stopped. Common problems are fixed automatically; anything else stops with a clear
  *where / why / how to fix* screen.
- **Existing Frappe is respected.** Keep & repair it, update it, upgrade 15 → 16 in place
  (after a full backup), or install another version alongside.

### Installation and platforms

- Frappe **15** (Python 3.10, Node 18) and **16** (Python 3.14, Node 24) with their exact
  required versions installed automatically.
- Tested on every release: **Ubuntu 22.04, 24.04, 26.04** and **Debian 12, 13**.
- Python via `uv` and Node.js via `nvm` — the system's own Python and Node are never touched.
- `bench` is pinned to the tested version (5.31.0), so an untested bench release can't change
  what you get.
- Installs what minimal servers and containers lack (curl, python3, time-zone data, cron).
- Old time-zone names such as `Asia/Calcutta` work on newer Ubuntu/Debian (`tzdata-legacy`).

### Isolated environments

- Each install is an **environment** with its own MariaDB instance (`frappe-db@<id>`, on
  127.0.0.1), its own Redis, and its own web/socketio ports (8001, 8002, …).
- Start an environment with **`./start`** in its bench — it always uses the right Node.js,
  whatever your terminal's default is.
- The installer never changes nvm's default Node, the system MariaDB server's settings, or
  another bench's files. At the end it **proves** this: a fingerprint of every other environment
  must be unchanged.
- Benches made by older versions keep working exactly as before (default ports, shared server).

### Existing installs

- Found Frappe already? Choose **Keep & repair**, **Update**, **Upgrade 15 → 16**, or **New
  install** alongside.
- **Upgrade 15 → 16:** backs up every site, switches the apps to version-16, rebuilds the
  Python environment on 3.14 (the old one is archived), migrates and rebuilds assets. A stopped
  upgrade is offered as **Finish upgrade** next time.
- **Downgrade** isn't possible in place (Frappe migrations only go forward), so it installs the
  older version as a separate bench and leaves the newer one untouched.

### Reliability

- **Resume:** Ctrl+C or a failure saves progress; the next run offers to continue.
- **Self-healing:** recognised failures are fixed and the step retried — network glitches,
  a busy apt lock, interrupted package installs, stale package lists, a half-made bench,
  missing time-zone data, the wrong Node.js.
- **Fallback:** if an environment's private database can't be created, the installer falls back
  to the shared MariaDB server and reports *"Isolation reduced"* (`--no-fallback` to fail instead).
- **Failure screen:** every failure shows where it stopped, why, and how to fix it, plus the
  failed step's own output.
- Patient downloads (longer network timeouts) for slow connections.

### Production mode (`--env prod`)

- gunicorn, workers, scheduler and socketio under supervisor (restart on failure and at boot),
  nginx in front, the site served by its domain, scheduler enabled.
- Each environment gets its own supervisor programs and nginx config; other nginx sites are
  left untouched.
- Refuses to run as root; secrets (site configs, backups, credentials) are owner-only.
- **Beta:** Let's Encrypt HTTPS and the ufw firewall + fail2ban — they need a real server with a
  public domain, so they aren't covered by automated tests yet.

### Security

- Nothing is piped from the internet into a shell: uv and wkhtmltopdf are SHA-256 verified,
  nvm is verified against its exact git commit.
- MariaDB `root` is never changed; each environment has its own admin account, credentials in
  chmod-600 files.
- Passwords are kept off the command line (invisible to other users' `ps`) and never printed —
  the Administrator password is in the credentials file.
- Checks at the end: database and Redis only on localhost, credential files private, no
  anonymous MariaDB accounts.
- On Ubuntu with an active MariaDB AppArmor profile, the profile is extended for the
  environment's database (never switched off).

### Terminal experience

- Animated FRAPPE INSTALLER banner, step progress bar, live spinner with the current log line.
- Arrow-key option cards, Yes/No toggles, clear success, cancel, pause and failure screens.
- Success screen says *why* it's ready (checks passed, HTTP 200, database, security) and how to
  start. Plain output automatically for pipes, CI, `NO_COLOR` and `--no-animation`.

### Distribution

- Published on npm as **`create-frappe`**: `npm create frappe@latest`.
- Every release is built and published by CI only after the full test matrix passes, with npm
  provenance. Release candidates go to `npm create frappe@next`.
- Each GitHub Release also has the package tarball and `SHA256SUMS` for servers without Node.js.

### Changes from 0.0.x

- New environments run their **own MariaDB instance on their own ports** (8001, 3307, …)
  instead of sharing port 8000 and the system MariaDB server. Start them with `./start`.
- The faster-writes MariaDB setting is now applied only to a local environment's own instance,
  never to the shared server.
- The installer no longer sets a MariaDB `root` password; an old saved root password is moved
  to a private file and removed from the state file.
- The package is proprietary (UNLICENSED) — the MIT license file was removed.

### Known limitations

- Not yet tested: ARM (aarch64), upgrading benches that include ERPNext or custom apps, the
  external-database fallback, HTTPS/firewall (beta).
- `--doctor` diagnoses the system MariaDB only, not environment instances.
- No uninstall command yet — see *Remove an environment completely* in the README.

## 0.0.1 – 0.0.10 — pre-releases

Development releases leading to 1.0.0-rc.1. Upgrading from any of them is safe: benches they
created keep working, and running the new version offers to keep, update or upgrade them.
