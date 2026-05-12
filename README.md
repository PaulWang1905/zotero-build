# zotero-deb

A single bash script that builds a Debian package for
[Zotero](https://www.zotero.org/) from the official upstream Linux
tarball.

Same approach as the Spotify / Brave / Slack-style "repackage an upstream
tarball as `.deb`" scripts and the community `zotero-deb` repo: no
`debhelper`, no PPAs, no third-party tooling — just `wget`, `tar`,
`dpkg-deb`, `sha256sum`, and `grep`.

## Quick start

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

## Runtime dependencies

The built `.deb` declares these `Depends:` (and the script will refuse
to configure without them):

| Package | Why Zotero needs it |
|---|---|
| `libnss3` | Mozilla NSS — TLS, certificate handling. Always linked. |
| `libgtk-3-0` | GTK3 — UI toolkit for the main window, menus, dialogs. |
| `libdbus-glib-1-2` | `dlopen`'d at runtime by Zotero's IPC layer; doesn't show in `ldd` but the install fails without it. |

The list lives in [config.yml](config.yml) under `depends:` — edit it
there if a future Zotero release changes its dependencies.

## Reproducible builds (pin version + sha256)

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

## Configuration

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

## CLI options

```
./build-zotero-deb.sh [options]

  --config FILE       Path to config.yml (default: ./config.yml).
  --output-dir DIR    Where the .deb is written (default: cwd).
  --install           Run sudo dpkg -i + apt install -f after building.
  --print-checksums   Download, print version + sha256, exit without
                      building. Use this to grab values for pinning.
  -h, --help          Show help.
```

## Pipeline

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
| 10 | archive run      | Move `extract/` and `pkg/` to `./build/archive/<timestamp>/`, copy the .deb in, write `manifest.txt`. |
| 11 | optional install | If `--install` was passed, `sudo dpkg -i` then `sudo apt install -f`. |

### Working directory & build history

All intermediate artifacts live in `./build/` next to where you run the
script. Each successful run is archived under a timestamped subdir, so
you can always go back and see exactly which inputs produced which
`.deb`:

```
build/
  zotero.tar.bz2                       # cached tarball (reused on next run)
  archive/
    20260512-143022/                   # one run = one dated dir
      extract/                         #   the upstream tree as built from
      pkg/                             #   the .deb staging tree
      zotero_7.0.11_amd64.deb          #   copy of the produced .deb
      manifest.txt                     #   version, sha256, maintainer, host, ...
    20260512-150244/
      ...
    20260512-150244-incomplete-prior/  # leftovers from an interrupted run
      extract/                         #   (auto-quarantined on next run)
```

Behaviour:

- **No data is wiped.** A successful run *moves* `extract/` and `pkg/`
  into `archive/<timestamp>/` so the top of `./build/` is clean for the
  next run.
- **Interrupted runs are quarantined.** If a previous run died before
  archiving and left `extract/` or `pkg/` at the top of `./build/`, the
  next run will move them to `archive/<new-timestamp>-incomplete-prior/`
  before doing anything else.
- **Cached tarball.** `./build/zotero.tar.bz2` is reused when its
  sha256 matches `expected_sha256`. Set the pin in `config.yml` and
  subsequent runs skip the download entirely.
- **`manifest.txt`** in each archive directory records the run id,
  timestamp, package version, sha256, maintainer, upstream URL, output
  `.deb` path, and build host — enough to reproduce or audit the build
  later.

When you don't need the history, `rm -rf ./build/archive`. The cached
tarball at the top of `./build` is independent.

## Resulting package layout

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

## Build-time requirements

What the **script** needs to build the `.deb` (distinct from the runtime
deps the *built package* declares — see
[Runtime dependencies](#runtime-dependencies) above for those):

- `bash` (>= 4)
- `wget`, `tar`, `dpkg-deb` (from `dpkg`)
- `grep`, `find`, `du`, `awk`, `cut`, `sha256sum`, `numfmt`, `stat`,
  `date`, `hostname` (all from `coreutils` / base)

All standard on any Debian / Ubuntu install.

## Notes

- Architecture is `amd64` by default; change `architecture:` in `config.yml`
  and the `url:` if you ever build for a different platform.
- Without pinning, the tarball is fetched fresh on every run and the
  resulting `.deb` tracks whatever upstream currently marks as the
  `release` channel — pin the version + sha256 if you want builds to be
  reproducible.
