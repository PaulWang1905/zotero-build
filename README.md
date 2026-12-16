# zotero-deb / zotero-rpm

Two bash scripts that repackage the official upstream Zotero Linux tarball
into a native package — `.deb` for Debian/Ubuntu or `.rpm` for Fedora/RHEL.

No `debhelper`, no PPAs, no third-party tooling. All metadata (version pins,
deps, desktop entry, maintainer) comes from a single [`config.yml`](config.yml).

---

## RPM — Fedora / RHEL

### Prerequisites (Fedora)

```sh
sudo dnf install -y rpm-build rpmdevtools wget
```

### Build the `.rpm`

```sh
./build-zotero-rpm.sh
# -> zotero-<version>-1.x86_64.rpm in the current directory
```

### Install on Fedora

```sh
sudo rpm -i zotero-*.rpm
```

Or in one step with the `--install` flag:

```sh
./build-zotero-rpm.sh --install
```

### Runtime dependencies on Fedora

The Fedora package names differ from the Debian ones in `config.yml`.
Before installing, make sure the Fedora equivalents are present:

| Fedora package | Debian name in config.yml | What it does |
|---|---|---|
| `nss` | `libnss3` | Mozilla NSS — TLS, certificate handling |
| `gtk3` | `libgtk-3-0` | GTK3 — main window, menus, dialogs |
| `dbus-glib` | `libdbus-glib-1-2` | `dlopen`'d at runtime by Zotero's IPC layer |

```sh
sudo dnf install -y nss gtk3 dbus-glib
```

> **Note:** The `depends:` field in `config.yml` uses Debian package names
> (they are written into the `.spec` `Requires:` lines as-is). Since the spec
> sets `AutoReqProv: no`, RPM won't reject the build, but `dnf` may warn that
> the listed names don't exist. Install the Fedora equivalents above and the
> package will work correctly regardless.

### Uninstall

```sh
sudo rpm -e zotero
```

This removes the package and purges `/opt/zotero`.

### RPM CLI options

```
./build-zotero-rpm.sh [options]

  --config FILE       Path to config.yml (default: ./config.yml).
  --output-dir DIR    Where the .rpm is written (default: cwd).
  --print-checksums   Download, print version + sha256, exit without building.
  -h, --help          Show help.
```

### RPM pipeline

| # | Phase | Action |
|---|---|---|
| 1 | download | Fetch tarball into `./build/`. Skipped if cached and sha256 matches. |
| 2 | sha256 check | Verify against `expected_sha256` if pinned. |
| 3 | extract | `tar -xf` into `./build/extract/`; locate `application.ini`. |
| 4 | version check | Parse `Version=` from `application.ini`; verify against `expected_version` if pinned. |
| 5 | print-checksums | If `--print-checksums`, print pin-ready lines and exit. |
| 6 | maintainer | Use config value, else `git config user.name/email`, else fallback. |
| 7 | assemble tree | Stage `opt/zotero/`, `usr/local/bin/zotero` symlink, `.desktop` file. |
| 8 | write .spec | Generate `./build/pkg/SPECS/zotero.spec` from config values. |
| 9 | rpmbuild | `rpmbuild -bb` in a fresh `./build/rpmbuild/` (deleted afterwards) — produces the binary `.rpm`. |
| 10 | archive run | Keep a versioned copy of the tarball in `./build/tarballs/`; move `extract/` and `pkg/` to `./build/archive/<timestamp>-rpm/`, copy the .rpm in, write `manifest.txt`. |
| 11 | optional install | If `--install`, run `sudo rpm -i`. |

---

### Quick start

**1. Install the runtime dependencies** (so `dpkg -i` won't refuse to
configure the package later):

```sh
sudo apt install libnss3 libgtk-3-0 libdbus-glib-1-2
```

These are the three libraries Zotero needs at runtime (see
[Runtime dependencies](#runtime-dependencies) below for what each does).

**2. Build the `.deb`:**

```sh
./build-zotero-deb.sh
# -> zotero_<version>_amd64.deb in the current directory
```

**3. Install it:**

```sh
sudo dpkg -i zotero_*.deb
```

If you skipped step 1, `dpkg` will fail with a "depends on … is not
installed" error. The fix is either:

```sh
sudo apt install -f              # auto-pulls the missing deps
```

…or rerun the build with `--install`, which does it for you in one shot:

```sh
./build-zotero-deb.sh --install
```

### Runtime dependencies

The built `.deb` declares these `Depends:` (and the script will refuse
to configure without them):

| Package | Why Zotero needs it |
|---|---|
| `libnss3` | Mozilla NSS — TLS, certificate handling. Always linked. |
| `libgtk-3-0` | GTK3 — UI toolkit for the main window, menus, dialogs. |
| `libdbus-glib-1-2` | `dlopen`'d at runtime by Zotero's IPC layer; doesn't show in `ldd` but the install fails without it. |

The list lives in [config.yml](config.yml) under `depends:` — edit it
there if a future Zotero release changes its dependencies.

### Reproducible builds (pin version + sha256)

`config.yml` has two optional keys that lock the build to a known-good
upstream tarball:

```yaml
expected_version: "7.0.11"
expected_sha256:  "abc123def4567890..."
```

Both default to blank. When set, the script fails fast with an
`expected: ... actual: ...` diff if the downloaded tarball doesn't match.

To find the current values:

```sh
./build-zotero-deb.sh --print-checksums
```

This downloads, prints the version and sha256, and exits without
building. Copy the two lines it prints into `config.yml` and you're
pinned. Re-running the build will now verify against the pins on every
download.

### Configuration

All package metadata lives in [config.yml](config.yml) — edit it to
change the package name, dependencies, description, or desktop entry
without touching the script. Format is **flat YAML** (`key: value`, one
per line):

```yaml
# Upstream
url: "https://www.zotero.org/download/client/dl?channel=release&platform=linux-x86_64"
expected_version: ""    # blank -> no check
expected_sha256:  ""    # blank -> no check

# DEBIAN/control
package: zotero
architecture: amd64
section: science
priority: optional
depends: "libnss3, libgtk-3-0, libdbus-glib-1-2"
description_short: "Zotero reference manager"
description_long: "Zotero is a free, easy-to-use tool..."
maintainer: ""          # blank -> git config / fallback

# Desktop entry
desktop_name: Zotero
desktop_exec: "/opt/zotero/zotero %u"
desktop_icon: "/opt/zotero/icons/icon128.png"
desktop_categories: "Office;Education;Science;"
desktop_mimetype: "x-scheme-handler/zotero;application/x-research-info-systems;text/x-bibtex;"
desktop_comment: "Collect, organize, cite, and share your research sources"
desktop_startup_wm_class: Zotero
```

The parser is intentionally small (grep + sed + a bash regex), so there
are no extra runtime deps. Limitations:

- **No nesting**, no arrays, no multi-line strings.
- Outer matched quotes (`"..."` or `'...'`) are stripped.
- A trailing `# comment` is stripped when preceded by whitespace.

Install paths are derived from `package:` — change it to `foo` and the
`.deb` installs to `/opt/foo`, symlinks `/usr/local/bin/foo`, writes
`foo.desktop`, and purges `/opt/foo` on `apt purge`. (Only works if the
upstream tarball's top-level launcher binary has the same name as the
package, as Zotero's does.)

### CLI options

```
./build-zotero-deb.sh [options]

  --config FILE       Path to config.yml (default: ./config.yml).
  --output-dir DIR    Where the .deb is written (default: cwd).
  --install           Run sudo dpkg -i + apt install -f after building.
  --print-checksums   Download, print version + sha256, exit without
                      building. Use this to grab values for pinning.
  -h, --help          Show help.
```

### Pipeline

The script runs ten labelled phases:

| # | Phase | Action |
|---|---|---|
| 1 | download         | Fetch the tarball from `url` into `./build/`. Skipped if `./build/zotero.tar.bz2` already exists and its sha256 matches `expected_sha256`. |
| 2 | sha256 check     | Compute SHA256; verify against `expected_sha256` if pinned. |
| 3 | extract          | `tar -xf` into `./build/extract/`; find `application.ini`. |
| 4 | version check    | Parse `Version=` from `application.ini`; verify against `expected_version` if pinned. |
| 5 | print-checksums  | If `--print-checksums` was passed, print the pin-ready lines and exit. |
| 6 | maintainer       | Use config value if set, else `git config user.name/email`, else `Local User <user@localhost>`. |
| 7 | assemble tree    | Lay out `opt/<package>/`, `usr/local/bin/<package>` symlink, and `.desktop` file from the desktop_* config. |
| 8 | DEBIAN metadata  | Write `control` (with computed `Installed-Size`), `postinst` (refreshes desktop DB), `postrm` (purges `/opt/<package>` on `purge`). |
| 9 | build the deb    | `dpkg-deb --build --root-owner-group` → `<package>_<version>_<arch>.deb`. |
| 10 | archive run      | Keep a versioned copy of the tarball in `./build/tarballs/`; move `extract/` and `pkg/` to `./build/archive/<timestamp>-deb/`, copy the .deb in, write `manifest.txt`. |
| 11 | optional install | If `--install` was passed, `sudo dpkg -i` then `sudo apt install -f`. |

### Working directory & build history

All intermediate artifacts live in `./build/` next to where you run the
script. Each successful run is archived under a timestamped subdir, so
you can always go back and see exactly which inputs produced which
`.deb`:

```
build/
  zotero.tar.bz2                       # cached tarball (reused on next run)
  tarballs/                            # one kept copy per upstream version
    zotero-10.0.10.tar.xz
    zotero-10.0.10.tar.xz.sha256
  archive/
    20260512-143022-deb/               # one run = one dated dir
      extract/                         #   the upstream tree as built from
      pkg/                             #   the .deb staging tree (incl. DEBIAN/)
      zotero_10.0.10_amd64.deb         #   copy of the produced .deb
      manifest.txt                     #   version, sha256, maintainer, host, ...
    20260512-150244-deb/
      ...
    20260512-150244-incomplete-prior/  # leftovers from an interrupted run
      extract/                         #   (auto-quarantined on next run)
```

Behaviour:

- **No data is wiped.** A successful run *moves* `extract/` and `pkg/`
  into `archive/<timestamp>-deb/` so the top of `./build/` is clean for the
  next run.
- **Interrupted runs are quarantined.** If a previous run died before
  archiving and left `extract/` or `pkg/` at the top of `./build/`, the
  next run will move them to `archive/<new-timestamp>-incomplete-prior/`
  before doing anything else.
- **Cached tarball.** `./build/zotero.tar.bz2` is reused when its
  sha256 matches `expected_sha256`. Set the pin in `config.yml` and
  subsequent runs skip the download entirely.
- **Tarball backups.** Every successful build keeps a copy of the
  upstream tarball as `./build/tarballs/<package>-<version>.tar.xz`, with
  a `.sha256` file beside it (`cd build/tarballs && sha256sum -c *.sha256`).
  A version already kept is not copied again. If upstream ever re-releases
  the same version with different bytes, both are kept; the new one gets
  the first 12 characters of its sha256 in its name.
- **`manifest.txt`** in each archive directory records the run id,
  timestamp, package version, sha256, tarball backup path, maintainer,
  upstream URL, output `.deb` path, and build host — enough to reproduce
  or audit the build later.

When you don't need the history, `rm -rf ./build/archive`. The cached
tarball at the top of `./build` and the backups in `./build/tarballs/`
are independent.

### Resulting package layout

```
/opt/<package>/                                 # full upstream tree
/usr/local/bin/<package>  -> /opt/<package>/<package>
/usr/share/applications/<package>.desktop
```

`control` looks like:

```
Package:        <from config.yml>
Version:        <auto-detected from application.ini>
Architecture:   <from config.yml>
Section:        <from config.yml>
Priority:       <from config.yml>
Depends:        <from config.yml>
Installed-Size: <computed>
Maintainer:     <config / git / fallback>
Description:    <description_short>
                 <description_long>
```

### Build-time requirements

What the **script** needs to build the `.deb` (distinct from the runtime
deps the *built package* declares — see
[Runtime dependencies](#runtime-dependencies) above for those):

- `bash` (>= 4)
- `wget`, `tar`, `dpkg-deb` (from `dpkg`)
- `grep`, `find`, `du`, `awk`, `cut`, `sha256sum`, `numfmt`, `stat`,
  `date`, `hostname` (all from `coreutils` / base)

All standard on any Debian / Ubuntu install.

### Notes

- Architecture is `amd64` by default; change `architecture:` in `config.yml`
  and the `url:` if you ever build for a different platform.
- Without pinning, the tarball is fetched fresh on every run and the
  resulting `.deb` tracks whatever upstream currently marks as the
  `release` channel — pin the version + sha256 if you want builds to be
  reproducible.

---

## Shared: configuration & build history

Both scripts read the same [`config.yml`](config.yml) and write to the same
`./build/` tree in the same layout, so the cached tarball and the tarball
backups are shared between them.

### build/ layout

```
build/
  zotero.tar.bz2                         # cached tarball (shared; xz inside despite the name)
  tarballs/                              # one kept copy per upstream version (shared)
    zotero-9.0.3.tar.xz      zotero-9.0.3.tar.xz.sha256
    zotero-10.0.10.tar.xz    zotero-10.0.10.tar.xz.sha256
  archive/
    20261216-111844-deb/                 # .deb run
      extract/  pkg/{DEBIAN,opt,usr}/  zotero_10.0.10_amd64.deb     manifest.txt
    20261216-111915-rpm/                 # .rpm run: same layout
      extract/  pkg/{SPECS,opt,usr}/   zotero-10.0.10-1.x86_64.rpm  manifest.txt
    20260512-150244-incomplete-prior/    # quarantined crashed run
```

- A successful run **moves** intermediate dirs into
  `archive/<timestamp>-deb/` or `archive/<timestamp>-rpm/` so the top of
  `./build/` is always clean for the next run. The RPM script's
  `rpmbuild/` scratch dir is recreated empty for each build and deleted
  afterwards (it only holds copies of `pkg/`).
- A crashed run's leftovers are **auto-quarantined** into
  `archive/<timestamp>-incomplete-prior/` at the start of the next run.
- `manifest.txt` in each archive dir records the run id, package version,
  sha256, tarball backup path, maintainer, upstream URL, output file path,
  and build host.
- To clear history: `rm -rf ./build/archive`. The cached tarball at
  `./build/zotero.tar.bz2` and the backups in `./build/tarballs/` are
  independent and unaffected.

Archive dirs from before 2026-12-16 use the older names: `<timestamp>/`
for .deb runs, and `.rpm` runs keep `SPECS/` beside `pkg/` instead of
inside it.

### Pinning versions (both scripts)

```sh
# Get current version + sha256 without building. Blank both pins in
# config.yml first: with old pins set, the sha256 check stops the run
# before anything is printed.
./build-zotero-deb.sh --print-checksums   # or build-zotero-rpm.sh
```

Copy the output into `config.yml`:

```yaml
expected_version: "9.0.3"
expected_sha256:  "eac751d855b68cfbcf9628699d1bbd19765004ed845d56a77faa035f17a97f6c"
```

Both scripts then verify every download against these pins and fail fast
on mismatch.

---

## GitHub Actions

[`.github/workflows/build.yml`](.github/workflows/build.yml) builds both
packages on GitHub:

| Job | Runs on | What it does |
|---|---|---|
| `.deb (Ubuntu)` | `ubuntu-latest` | `./build-zotero-deb.sh`, then installs the `.deb` with `apt-get` to check its dependencies resolve. |
| `.rpm (Fedora)` | `fedora:latest` container | `./build-zotero-rpm.sh`, then `rpm -qip`. Not installed, because `depends:` uses Debian names. |
| `GitHub Release` | `ubuntu-latest` | Tag pushes only: publishes both packages plus `SHA256SUMS` as a release. |

It runs on pushes to `main`, on pull requests, and by hand from the
Actions tab (**Run workflow**). Changes to Markdown files alone don't
trigger it. The packages are attached to each run as the `zotero-deb` and
`zotero-rpm` artifacts. The upstream tarball is cached between runs, keyed
on `config.yml`.

### Publishing a new Zotero version

1. Update the pins in `config.yml` (see [Pinning versions](#pinning-versions-both-scripts)).
2. Commit and push to `main`; check that both jobs pass.
3. Tag the commit with the Zotero version and push the tag:

   ```sh
   git tag v10.0.10
   git push origin v10.0.10
   ```

The release job refuses a tag that doesn't match the packaged version
(for example `v10.0.9` on a 10.0.10 build).
