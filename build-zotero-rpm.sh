#!/usr/bin/env bash
#
# build-zotero-rpm.sh
#
# Builds an RPM package for Zotero from the official upstream Linux
# tarball. Package metadata (name, deps, description, desktop entry, ...)
# is read from config.yml beside this script.
#
# Mirrors build-zotero-deb.sh but calls rpmbuild instead of dpkg-deb.
# Run this script on a Fedora machine with rpm-build installed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_START="$(date +%s)"
TOTAL_STEPS=11

# ---- output helpers --------------------------------------------------------
step() {
    local n="$1"; shift
    printf '\n==> [%d/%d] %s\n' "$n" "$TOTAL_STEPS" "$*"
}
info()  { printf '    %s\n' "$*"; }
ok()    { printf '    \xe2\x9c\x93 %s\n' "$*"; }   # ✓
warn()  { printf '    ! %s\n' "$*" >&2; }
hr()    { printf '%s\n' "============================================================================"; }
human_size() {
    local b="${1:-0}"
    if command -v numfmt >/dev/null 2>&1; then
        numfmt --to=iec --suffix=B --format='%.1f' "$b"
    else
        echo "${b} B"
    fi
}
elapsed() {
    local s=$(( $(date +%s) - SCRIPT_START ))
    local m=$(( s / 60 ))
    s=$(( s % 60 ))
    if (( m > 0 )); then printf '%dm %ds' "$m" "$s"; else printf '%ds' "$s"; fi
}
# Tarball extension from its magic bytes (upstream ships .tar.xz, but the
# cache file is named zotero.tar.bz2, so the name says nothing).
tarball_ext() {
    case "$(head -c 6 "$1" | od -An -tx1 | tr -d ' \n')" in
        fd377a585a00*) echo tar.xz  ;;
        425a68*)       echo tar.bz2 ;;
        1f8b*)         echo tar.gz  ;;
        28b52ffd*)     echo tar.zst ;;
        *)             echo tar     ;;
    esac
}

INSTALL=0
PRINT_CHECKSUMS=0
OUTPUT_DIR="$(pwd)"
CONFIG_FILE="$SCRIPT_DIR/config.yml"

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Builds <package>-<version>-1.<arch>.rpm from an upstream Linux tarball.
Metadata is read from config.yml beside this script.
Requires: rpm-build wget (dnf install -y rpm-build wget)

Options:
  --config FILE       Path to config.yml (default: $SCRIPT_DIR/config.yml).
  --output-dir DIR    Where the .rpm is written (default: cwd).
  --print-checksums   Download the tarball, print its version + sha256,
                      and exit without building. Use the printed values
                      to pin expected_version / expected_sha256 in
                      config.yml.
  -h, --help          Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install) INSTALL=1; shift;;
        --print-checksums) PRINT_CHECKSUMS=1; shift;;
        --output-dir)
            [[ $# -ge 2 ]] || { echo "Error: --output-dir needs an argument" >&2; exit 1; }
            OUTPUT_DIR="$2"; shift 2;;
        --config)
            [[ $# -ge 2 ]] || { echo "Error: --config needs an argument" >&2; exit 1; }
            CONFIG_FILE="$2"; shift 2;;
        -h|--help) usage; exit 0;;
        *) echo "Error: unknown argument '$1'" >&2; usage >&2; exit 1;;
    esac
done

# ---------------------------------------------------------------------------
# Flat-YAML reader (identical to build-zotero-deb.sh).
# ---------------------------------------------------------------------------
read_config_value() {
    local key="$1" file="$2" line value
    line="$(grep -E "^${key}:" "$file" 2>/dev/null | head -n1 || true)"
    [[ -n "$line" ]] || { printf ''; return 0; }
    value="${line#*:}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="$(printf '%s' "$value" | sed -E 's/[[:space:]]+#.*$//')"
    value="${value%"${value##*[![:space:]]}"}"
    if [[ "$value" =~ ^\"(.*)\"$ ]]; then
        value="${BASH_REMATCH[1]}"
    elif [[ "$value" =~ ^\'(.*)\'$ ]]; then
        value="${BASH_REMATCH[1]}"
    fi
    printf '%s' "$value"
}

require_config() {
    local key="$1" file="$2" value
    value="$(read_config_value "$key" "$file")"
    if [[ -z "$value" ]]; then
        echo "Error: required config key '$key' is missing or empty in $file" >&2
        exit 1
    fi
    printf '%s' "$value"
}

[[ -f "$CONFIG_FILE" ]] || { echo "Error: config file '$CONFIG_FILE' not found" >&2; exit 1; }

URL=$(require_config url "$CONFIG_FILE")
PACKAGE=$(require_config package "$CONFIG_FILE")
ARCHITECTURE=$(require_config architecture "$CONFIG_FILE")
SECTION=$(require_config section "$CONFIG_FILE")
DEPENDS=$(require_config depends "$CONFIG_FILE")
DESC_SHORT=$(require_config description_short "$CONFIG_FILE")
DESC_LONG=$(require_config description_long "$CONFIG_FILE")
MAINTAINER_CFG=$(read_config_value maintainer "$CONFIG_FILE")
EXPECTED_VERSION=$(read_config_value expected_version "$CONFIG_FILE")
EXPECTED_SHA256=$(read_config_value expected_sha256 "$CONFIG_FILE")

DESKTOP_NAME=$(require_config desktop_name "$CONFIG_FILE")
DESKTOP_COMMENT=$(require_config desktop_comment "$CONFIG_FILE")
DESKTOP_EXEC=$(require_config desktop_exec "$CONFIG_FILE")
DESKTOP_ICON=$(require_config desktop_icon "$CONFIG_FILE")
DESKTOP_CATEGORIES=$(require_config desktop_categories "$CONFIG_FILE")
DESKTOP_MIMETYPE=$(require_config desktop_mimetype "$CONFIG_FILE")
DESKTOP_STARTUP_WM_CLASS=$(require_config desktop_startup_wm_class "$CONFIG_FILE")

# Map deb architecture name to RPM
case "$ARCHITECTURE" in
    amd64)   RPM_ARCH="x86_64"  ;;
    arm64)   RPM_ARCH="aarch64" ;;
    i386)    RPM_ARCH="i686"    ;;
    *)       RPM_ARCH="$ARCHITECTURE" ;;
esac

# Map comma-separated deb deps to space-separated RPM requires
RPM_REQUIRES="$(printf '%s' "$DEPENDS" | tr ',' '\n' | sed 's/^ *//' | sed 's/ *$//' | tr '\n' ' ')"

for cmd in wget tar sha256sum rpmbuild; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "Error: '$cmd' required." >&2; exit 1; }
done

[[ -d "$OUTPUT_DIR" ]] || { echo "Error: output dir '$OUTPUT_DIR' missing." >&2; exit 1; }
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

# Work in ./build under the current directory (shared with
# build-zotero-deb.sh, which uses the same layout):
#   build/zotero.tar.bz2              cached tarball, reused by the next run
#   build/tarballs/<pkg>-<ver>.tar.*  one kept copy per upstream version
#   build/archive/<timestamp>-rpm/    extract/, pkg/, the .rpm, manifest.txt
#   build/rpmbuild/                   rpmbuild scratch, removed after the build
BUILD_DIR="$(pwd)/build"
RUN_TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE_DIR="$BUILD_DIR/archive/${RUN_TIMESTAMP}-rpm"
TARBALL_STORE="$BUILD_DIR/tarballs"
mkdir -p "$BUILD_DIR/archive"

# ---- run banner -----------------------------------------------------------
hr
printf '  build-zotero-rpm  -  run %s\n' "$RUN_TIMESTAMP"
hr
info "Config file:    $CONFIG_FILE"
info "Package:        $PACKAGE  (rpm arch=$RPM_ARCH, section=$SECTION)"
info "Depends:        $DEPENDS"
info "Upstream URL:   $URL"
if [[ -n "$EXPECTED_VERSION" || -n "$EXPECTED_SHA256" ]]; then
    info "Version pin:    ${EXPECTED_VERSION:-<unset>}"
    info "SHA256 pin:     ${EXPECTED_SHA256:-<unset>}"
else
    info "Pins:           none (tarball will be accepted whatever it is)"
fi
info "Build dir:      $BUILD_DIR"
info "Output dir:     $OUTPUT_DIR"
info "Archive dir:    $ARCHIVE_DIR"
if [[ "$PRINT_CHECKSUMS" -eq 1 ]]; then
    info "Mode:           --print-checksums (will exit after version+sha256 are known)"
fi

# Park leftover extract/pkg from a crashed prior run
if [[ -d "$BUILD_DIR/extract" || -d "$BUILD_DIR/pkg" ]]; then
    INCOMPLETE_DIR="$BUILD_DIR/archive/${RUN_TIMESTAMP}-incomplete-prior"
    mkdir -p "$INCOMPLETE_DIR"
    [[ -d "$BUILD_DIR/extract" ]] && mv "$BUILD_DIR/extract" "$INCOMPLETE_DIR/"
    [[ -d "$BUILD_DIR/pkg"     ]] && mv "$BUILD_DIR/pkg"     "$INCOMPLETE_DIR/"
    warn "Quarantined incomplete prior run -> $INCOMPLETE_DIR"
fi

# ---- 1. download ----------------------------------------------------------
TARBALL="$BUILD_DIR/zotero.tar.bz2"
USED_CACHE=0
step 1 "Download"
if [[ -s "$TARBALL" && -n "$EXPECTED_SHA256" ]]; then
    info "Cache candidate exists: $TARBALL"
    CACHED_SHA256="$(sha256sum "$TARBALL" | awk '{print $1}')"
    if [[ "$CACHED_SHA256" == "$EXPECTED_SHA256" ]]; then
        ok "Cached tarball sha256 matches pin; skipping download"
        USED_CACHE=1
    else
        info "Cached sha256 does NOT match pin; re-downloading"
    fi
fi
if [[ "$USED_CACHE" -eq 0 ]]; then
    info "URL:    $URL"
    info "Output: $TARBALL"
    if ! wget -q --show-progress -O "$TARBALL" "$URL"; then
        echo "Error: download failed." >&2
        exit 1
    fi
    [[ -s "$TARBALL" ]] || { echo "Error: downloaded tarball is empty." >&2; exit 1; }
fi
TARBALL_BYTES="$(stat -c %s "$TARBALL")"
info "Tarball size:    $(human_size "$TARBALL_BYTES")  ($TARBALL_BYTES bytes)"

# ---- 2. sha256 check ------------------------------------------------------
step 2 "Verify SHA256"
ACTUAL_SHA256="$(sha256sum "$TARBALL" | awk '{print $1}')"
info "SHA256:          $ACTUAL_SHA256"
if [[ -n "$EXPECTED_SHA256" ]]; then
    if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
        echo "Error: sha256 mismatch." >&2
        echo "       expected: $EXPECTED_SHA256" >&2
        echo "       actual:   $ACTUAL_SHA256"   >&2
        exit 1
    fi
    ok "matches expected_sha256 in $CONFIG_FILE"
else
    info "No expected_sha256 pin set; accepting whatever was downloaded."
fi

# ---- 3. extract -----------------------------------------------------------
EXTRACT_DIR="$BUILD_DIR/extract"
mkdir -p "$EXTRACT_DIR"
step 3 "Extract tarball"
info "Into:            $EXTRACT_DIR"
tar -xf "$TARBALL" -C "$EXTRACT_DIR"
EXTRACT_FILE_COUNT="$(find "$EXTRACT_DIR" -type f | wc -l)"
EXTRACT_BYTES="$(du -sb "$EXTRACT_DIR" | awk '{print $1}')"
info "Extracted:       $EXTRACT_FILE_COUNT files, $(human_size "$EXTRACT_BYTES")"

APP_INI="$(find "$EXTRACT_DIR" -maxdepth 4 -name application.ini -print -quit)"
if [[ -z "${APP_INI:-}" || ! -f "$APP_INI" ]]; then
    echo "Error: could not locate application.ini in extracted tree." >&2
    exit 1
fi
APP_DIR="$(dirname "$APP_INI")"
if [[ "$(basename "$APP_DIR")" == "app" ]]; then
    ZOTERO_SRC="$(dirname "$APP_DIR")"
else
    ZOTERO_SRC="$APP_DIR"
fi
if [[ ! -f "$ZOTERO_SRC/zotero" ]]; then
    echo "Error: '$ZOTERO_SRC' has no 'zotero' launcher; unexpected tarball layout." >&2
    exit 1
fi
info "application.ini: $APP_INI"
info "Install root:    $ZOTERO_SRC"
info "Launcher:        $ZOTERO_SRC/zotero"

# ---- 4. detect + verify version ------------------------------------------
step 4 "Verify version"
VERSION="$(grep -E '^Version=' "$APP_INI" | head -n1 | cut -d= -f2 | tr -d '[:space:]')"
[[ -n "$VERSION" ]] || { echo "Error: version not found in application.ini." >&2; exit 1; }
# RPM versions must not contain hyphens
RPM_VERSION="${VERSION//-/_}"
info "Detected:        $VERSION  (rpm: $RPM_VERSION)"
if [[ -n "$EXPECTED_VERSION" ]]; then
    if [[ "$VERSION" != "$EXPECTED_VERSION" ]]; then
        echo "Error: version mismatch." >&2
        echo "       expected: $EXPECTED_VERSION" >&2
        echo "       actual:   $VERSION"          >&2
        exit 1
    fi
    ok "matches expected_version in $CONFIG_FILE"
else
    info "No expected_version pin set; accepting whatever upstream serves."
fi

# ---- 5. --print-checksums short-circuit ----------------------------------
if [[ "$PRINT_CHECKSUMS" -eq 1 ]]; then
    step 5 "Print checksums and exit"
    info "Use the lines below to pin this exact tarball in $CONFIG_FILE:"
    printf '\nexpected_version: "%s"\nexpected_sha256: "%s"\n\n' \
        "$VERSION" "$ACTUAL_SHA256"
    info "Elapsed: $(elapsed)"
    exit 0
fi

# ---- 6. resolve maintainer -----------------------------------------------
step 6 "Resolve maintainer"
MAINTAINER_SOURCE=""
if [[ -n "$MAINTAINER_CFG" ]]; then
    MAINTAINER="$MAINTAINER_CFG"
    MAINTAINER_SOURCE="config.yml"
else
    GIT_NAME=""; GIT_EMAIL=""
    if command -v git >/dev/null 2>&1; then
        GIT_NAME="$(git config --get user.name 2>/dev/null || true)"
        GIT_EMAIL="$(git config --get user.email 2>/dev/null || true)"
    fi
    if [[ -n "$GIT_NAME" && -n "$GIT_EMAIL" ]]; then
        MAINTAINER="$GIT_NAME <$GIT_EMAIL>"
        MAINTAINER_SOURCE="git config user.name/user.email"
    else
        MAINTAINER="Local User <user@localhost>"
        MAINTAINER_SOURCE="fallback (no maintainer in config, no git identity)"
    fi
fi
info "Maintainer:      $MAINTAINER"
info "Source:          $MAINTAINER_SOURCE"

# ---- 7. assemble staging tree --------------------------------------------
PKG_DIR="$BUILD_DIR/pkg"
step 7 "Assemble staging tree"
info "Pkg root:        $PKG_DIR"
mkdir -p "$PKG_DIR/opt/${PACKAGE}" \
         "$PKG_DIR/usr/local/bin" \
         "$PKG_DIR/usr/share/applications"

cp -a "$ZOTERO_SRC/." "$PKG_DIR/opt/${PACKAGE}/"
info "Copied:          $PKG_DIR/opt/${PACKAGE}/  <-  $ZOTERO_SRC"

ln -s "/opt/${PACKAGE}/${PACKAGE}" "$PKG_DIR/usr/local/bin/${PACKAGE}"
info "Symlinked:       /usr/local/bin/${PACKAGE} -> /opt/${PACKAGE}/${PACKAGE}"

cat > "$PKG_DIR/usr/share/applications/${PACKAGE}.desktop" <<EOF
[Desktop Entry]
Name=${DESKTOP_NAME}
Comment=${DESKTOP_COMMENT}
Exec=${DESKTOP_EXEC}
Icon=${DESKTOP_ICON}
Type=Application
Terminal=false
Categories=${DESKTOP_CATEGORIES}
MimeType=${DESKTOP_MIMETYPE}
StartupWMClass=${DESKTOP_STARTUP_WM_CLASS}
StartupNotify=true
EOF
info "Desktop file:    $PKG_DIR/usr/share/applications/${PACKAGE}.desktop"

PKG_FILE_COUNT="$(find "$PKG_DIR/opt" "$PKG_DIR/usr" -type f | wc -l)"
PKG_BYTES="$(du -sb "$PKG_DIR/opt" "$PKG_DIR/usr" | awk '{s+=$1} END {print s+0}')"
info "Staged content:  $PKG_FILE_COUNT files, $(human_size "$PKG_BYTES")"

# ---- 8. write .spec file -------------------------------------------------
step 8 "Write .spec file"
# Inside pkg/, next to opt/ and usr/, like DEBIAN/ in the .deb build, so
# both scripts archive the same layout. Only opt/ and usr/ are packaged.
SPEC_DIR="$PKG_DIR/SPECS"
mkdir -p "$SPEC_DIR"
SPEC_FILE="$SPEC_DIR/${PACKAGE}.spec"

# Build %requires lines from the dep list
REQUIRES_LINES=""
for dep in $(printf '%s' "$DEPENDS" | tr ',' '\n' | sed 's/^ *//;s/ *$//'); do
    [[ -n "$dep" ]] && REQUIRES_LINES="${REQUIRES_LINES}Requires: ${dep}"$'\n'
done

cat > "$SPEC_FILE" <<EOF
Name:       ${PACKAGE}
Version:    ${RPM_VERSION}
Release:    1%{?dist}
Summary:    ${DESC_SHORT}
License:    Proprietary
Packager:   ${MAINTAINER}
Group:      ${SECTION}
AutoReqProv: no

${REQUIRES_LINES}
%description
${DESC_LONG}

%install
cp -a %{_sourcedir}/opt      %{buildroot}/
cp -a %{_sourcedir}/usr      %{buildroot}/

%post
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database -q || true
fi

%postun
if [ "\$1" -eq 0 ]; then
    rm -rf /opt/${PACKAGE}
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database -q || true
    fi
fi

%files
/opt/${PACKAGE}
/usr/local/bin/${PACKAGE}
/usr/share/applications/${PACKAGE}.desktop

%changelog
* $(date '+%a %b %d %Y') ${MAINTAINER} - ${RPM_VERSION}-1
- Package upstream Zotero ${VERSION} Linux build
EOF
info "Wrote:           $SPEC_FILE"

# ---- 9. build RPM --------------------------------------------------------
step 9 "Build .rpm"

RPM_FILENAME="${PACKAGE}-${RPM_VERSION}-1.${RPM_ARCH}.rpm"
RPM_PATH="$OUTPUT_DIR/$RPM_FILENAME"

# Start from an empty topdir: cp -a below merges into an existing
# SOURCES/opt, so files left by an older version would end up in this RPM.
RPM_TOPDIR="$BUILD_DIR/rpmbuild"
rm -rf "$RPM_TOPDIR"
mkdir -p "$RPM_TOPDIR"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}

cp -a "$PKG_DIR/opt" "$RPM_TOPDIR/SOURCES/"
cp -a "$PKG_DIR/usr" "$RPM_TOPDIR/SOURCES/"
cp "$SPEC_DIR/${PACKAGE}.spec" "$RPM_TOPDIR/SPECS/"
info "Running rpmbuild -bb (topdir: $RPM_TOPDIR)"
rpmbuild -bb \
    --define "_topdir $RPM_TOPDIR" \
    "$RPM_TOPDIR/SPECS/${PACKAGE}.spec"

BUILT_RPM="$(find "$RPM_TOPDIR/RPMS" -name "${PACKAGE}-*.rpm" | head -n1)"
if [[ -z "$BUILT_RPM" ]]; then
    echo "Error: rpmbuild produced no .rpm" >&2
    exit 1
fi
mv "$BUILT_RPM" "$RPM_PATH"
rm -rf "$RPM_TOPDIR"   # only copies of pkg/ and the spec; both are archived

RPM_BYTES="$(stat -c %s "$RPM_PATH")"
ok "Built $(basename "$RPM_PATH")  ($(human_size "$RPM_BYTES"))"

# ---- 10. archive this run ------------------------------------------------
# Keep a versioned copy of the upstream tarball, move the rebuildable
# artifacts under archive/<timestamp>-rpm/, copy the .rpm in for
# record-keeping, and write a manifest.txt summarizing what produced this
# build. Cached tarball stays at $BUILD_DIR/zotero.tar.bz2.
step 10 "Archive this run"
# A copy, not a hard link: the next download writes over the cache file
# in place, which would also overwrite a linked backup.
mkdir -p "$TARBALL_STORE"
TARBALL_EXT="$(tarball_ext "$TARBALL")"
TARBALL_BACKUP="$TARBALL_STORE/${PACKAGE}-${VERSION}.${TARBALL_EXT}"
if [[ -f "$TARBALL_BACKUP" && "$(sha256sum "$TARBALL_BACKUP" | awk '{print $1}')" != "$ACTUAL_SHA256" ]]; then
    warn "A different tarball is already kept for $VERSION; keeping both (upstream re-released it)"
    TARBALL_BACKUP="$TARBALL_STORE/${PACKAGE}-${VERSION}-${ACTUAL_SHA256:0:12}.${TARBALL_EXT}"
fi
if [[ -f "$TARBALL_BACKUP" ]]; then
    TARBALL_BACKUP_NOTE="already kept"
else
    cp --reflink=auto "$TARBALL" "$TARBALL_BACKUP.part"
    printf '%s  %s\n' "$ACTUAL_SHA256" "$(basename "$TARBALL_BACKUP")" > "$TARBALL_BACKUP.sha256"
    mv "$TARBALL_BACKUP.part" "$TARBALL_BACKUP"
    TARBALL_BACKUP_NOTE="copied from $TARBALL"
fi
info "Tarball backup:  $TARBALL_BACKUP  ($TARBALL_BACKUP_NOTE)"
mkdir -p "$ARCHIVE_DIR"
mv "$EXTRACT_DIR" "$ARCHIVE_DIR/"
mv "$PKG_DIR"     "$ARCHIVE_DIR/"
cp "$RPM_PATH"    "$ARCHIVE_DIR/"
cat > "$ARCHIVE_DIR/manifest.txt" <<EOF
Run timestamp:   $(date '+%Y-%m-%d %H:%M:%S %z')
Run id:          ${RUN_TIMESTAMP}-rpm

Package:         ${PACKAGE}
Version:         ${VERSION}
RPM version:     ${RPM_VERSION}
Architecture:    ${RPM_ARCH}
SHA256:          ${ACTUAL_SHA256}
Maintainer:      ${MAINTAINER}

Upstream URL:    ${URL}
Tarball bytes:   ${TARBALL_BYTES}
Tarball backup:  ${TARBALL_BACKUP}
RPM output:      ${RPM_PATH}
RPM archived:    ${ARCHIVE_DIR}/$(basename "$RPM_PATH")
RPM bytes:       ${RPM_BYTES}

Built on host:   $(hostname)
Config file:     ${CONFIG_FILE}
EOF
info "Archive:         $ARCHIVE_DIR"
info "  extract/       moved from $BUILD_DIR/extract"
info "  pkg/           moved from $BUILD_DIR/pkg  (includes SPECS/)"
info "  $(basename "$RPM_PATH")   copied from $OUTPUT_DIR"
info "  manifest.txt   written"

# ---- 11. optional install ------------------------------------------------
if [[ "$INSTALL" -eq 1 ]]; then
    step 11 "Install (sudo rpm)"
    info "Running: sudo rpm -i $RPM_PATH"
    sudo rpm -i "$RPM_PATH"
    ok "Install complete"
else
    info ""
    info "Skipping step 11/install (re-run with --install to install on Fedora,"
    info "or install manually with: sudo rpm -i $RPM_PATH)"
fi

# ---- final summary -------------------------------------------------------
echo
hr
printf '  Build complete in %s\n' "$(elapsed)"
hr
info "Package:         $PACKAGE"
info "Version:         $VERSION  (rpm: $RPM_VERSION)"
info "Architecture:    $RPM_ARCH"
info "SHA256:          $ACTUAL_SHA256"
info ".rpm size:       $(human_size "$RPM_BYTES")  ($RPM_BYTES bytes)"
info ""
info "RPM file:        $RPM_PATH"
info "Tarball backup:  $TARBALL_BACKUP"
info "Archive:         $ARCHIVE_DIR"
info "Manifest:        $ARCHIVE_DIR/manifest.txt"
hr
