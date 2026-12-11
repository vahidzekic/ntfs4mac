#!/bin/bash
# make-legacy-release.sh — package NTFS4Mac Legacy (macOS 12 – 15,
# macFUSE + ntfs-3g) as a macOS installer (.pkg) for a GitHub release.
# No Xcode project is involved: the payload is the file-system bundle
# legacy/ntfs4mac.fs plus the ntfs-3g tools built by
# scripts/build-ntfs3g-legacy.sh.
#
# Usage:
#   scripts/make-legacy-release.sh [--signing adhoc|developer-id] [--without-macfuse]
#
# macFUSE: the installer carries macFUSE's own, unmodified "Install
# macFUSE.pkg" (signed by its author) and installs it from its preinstall
# script when /Library/Filesystems/macfuse.fs or libfuse.2.dylib is missing.
# macFUSE's license allows redistributing it with free software (its clause 4
# only restricts bundling with commercial software); its license text is
# shipped in the installer and in Contents/Resources/Licenses. Where the pkg
# comes from (first match):
#   MACFUSE_DMG=/path/macfuse-X.Y.Z.dmg       a downloaded macFUSE release
#   MACFUSE_VERSION=X.Y.Z MACFUSE_SHA256=...  download that release from
#                                             github.com/macfuse/macfuse
#   Homebrew's cached cask download           `brew --cache --cask macfuse`
# The pkg must carry a valid Apple-issued signature of Benjamin Fleischer
# (team 3T5GSNBU6W), checked here and again before it is installed.
# --without-macfuse builds the old installer that stops when macFUSE is
# missing.
#
# Signing modes:
#   adhoc         (default) ad-hoc signatures. Fine for your own Macs and for
#                 testing in a VM; Gatekeeper on other Macs will refuse the
#                 unsigned installer unless it is opened with right-click > Open.
#   developer-id  Developer ID Application signature with hardened runtime and
#                 a secure timestamp on every Mach-O binary (ntfs-3g also gets
#                 packaging/legacy/helpers.entitlements: disable library
#                 validation, because it loads macFUSE's libfuse). Set
#                 DEVELOPER_ID_INSTALLER to sign the .pkg and NOTARY_PROFILE to
#                 notarize and staple it.
#
# Environment:
#   VERSION                  default: MARKETING_VERSION in project.yml
#   DEVELOPMENT_TEAM         team ID, used to find the Developer ID Application identity
#   DEVELOPER_ID_APPLICATION full identity name, overrides the lookup, e.g.
#                            "Developer ID Application: Your Name (TEAMID)"
#   DEVELOPER_ID_INSTALLER   e.g. "Developer ID Installer: Your Name (TEAMID)"
#   NOTARY_PROFILE           keychain profile from `xcrun notarytool store-credentials`
#   MACFUSE_DMG, MACFUSE_VERSION, MACFUSE_SHA256  see "macFUSE" above
#
# Input (from scripts/build-ntfs3g-legacy.sh, universal arm64 + x86_64, unsigned):
#   ThirdParty/ntfs-3g-legacy/bin/{ntfs-3g,mkntfs,ntfsfix,ntfslabel}
#   ThirdParty/ntfs-3g-legacy/ntfs-3g_ntfsprogs-<ver>.tgz, BUILDINFO, COPYING*
#
# Output (build/release-legacy/):
#   NTFS4Mac-Legacy-<version>.pkg     installer
#   ntfs-3g_ntfsprogs-<ver>.tgz       corresponding ntfs-3g source (GPL)
#   SHA256SUMS
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/build/release-legacy"
TP="$ROOT/ThirdParty/ntfs-3g-legacy"
BUNDLE_SRC="$ROOT/legacy/ntfs4mac.fs"
ENTITLEMENTS="$ROOT/packaging/legacy/helpers.entitlements"
PKG_ID="com.vahidzekic.ntfs4mac.legacy.pkg"
TOOLS="ntfs-3g mkntfs ntfsfix ntfslabel"
HELPERS="ntfs4mac.util mount_ntfs4mac newfs_ntfs4mac fsck_ntfs4mac"
SIGNING="adhoc"
WITH_MACFUSE=1
MACFUSE_TEAM="3T5GSNBU6W"   # Developer ID of Benjamin Fleischer (macFUSE)

while [[ $# -gt 0 ]]; do
    case "$1" in
        --signing) SIGNING="${2:?}"; shift ;;
        --without-macfuse) WITH_MACFUSE=0 ;;
        -h|--help) sed -n '2,60p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
case "$SIGNING" in adhoc|developer-id) ;; *) echo "bad --signing: $SIGNING (adhoc|developer-id)" >&2; exit 2 ;; esac

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin ]] || die "run this on macOS (needs codesign, pkgbuild, productbuild)"

VERSION="${VERSION:-$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' "$ROOT/project.yml")}"
[[ -n "$VERSION" ]] || die "could not read MARKETING_VERSION from project.yml (or set VERSION)"

# 0. Credentials first, so we fail before doing any work ------------------------
SIGN_ID="-"
if [[ "$SIGNING" == "developer-id" ]]; then
    if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
        SIGN_ID="$DEVELOPER_ID_APPLICATION"
    else
        : "${DEVELOPMENT_TEAM:?set DEVELOPMENT_TEAM (team ID) or DEVELOPER_ID_APPLICATION}"
        SIGN_ID="$(security find-identity -v -p codesigning | awk -F'"' "/Developer ID Application:.*\\($DEVELOPMENT_TEAM\\)/ {print \$2; exit}")"
    fi
    if [[ -z "$SIGN_ID" ]] || ! security find-identity -v -p codesigning | grep -qF "$SIGN_ID"; then die "\
no 'Developer ID Application' identity${DEVELOPMENT_TEAM:+ for team $DEVELOPMENT_TEAM} in the keychain.
Create it in Xcode > Settings > Accounts > (team) > Manage Certificates > + >
Developer ID Application (Account Holder only), then check with:
  security find-identity -v -p codesigning | grep 'Developer ID Application'"; fi
fi
if [[ -n "${DEVELOPER_ID_INSTALLER:-}" ]]; then
    security find-identity -v | grep -qF "$DEVELOPER_ID_INSTALLER" || die "\
no '$DEVELOPER_ID_INSTALLER' identity in the keychain.
Create it in Xcode > Settings > Accounts > (team) > Manage Certificates > + >
Developer ID Installer (Account Holder only), then check with:
  security find-identity -v | grep 'Developer ID Installer'"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    [[ "$SIGNING" == "developer-id" ]] || die "notarization needs --signing developer-id"
    [[ -n "${DEVELOPER_ID_INSTALLER:-}" ]] || die "notarization needs a signed pkg (set DEVELOPER_ID_INSTALLER)"
    xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 || die "\
notary profile '$NOTARY_PROFILE' not found or invalid. Create it with:
  xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <apple-id> --team-id <TEAMID>"
fi

# 1. Check the ntfs-3g build ---------------------------------------------------
log "checking ThirdParty/ntfs-3g-legacy"
for t in $TOOLS; do
    [[ -f "$TP/bin/$t" ]] || die "$TP/bin/$t not found.
Build the ntfs-3g tools first (needs macFUSE installed on this Mac):
  scripts/build-ntfs3g-legacy.sh"
    archs="$(lipo -archs "$TP/bin/$t")"
    for a in arm64 x86_64; do
        tr ' ' '\n' <<<"$archs" | grep -qx "$a" \
            || die "$t has no $a slice (has: $archs); re-run scripts/build-ntfs3g-legacy.sh"
    done
    printf '    %-10s %s\n' "$t" "$archs"
done
otool -L "$TP/bin/ntfs-3g" | grep -q "/usr/local/lib/libfuse.2.dylib" \
    || die "ntfs-3g does not link /usr/local/lib/libfuse.2.dylib (macFUSE); check the build"
for t in mkntfs ntfsfix ntfslabel; do
    for a in arm64 x86_64; do
        # -arch prints a single "file:" header line, then one line per library.
        if otool -arch "$a" -L "$TP/bin/$t" | tail -n +2 \
            | grep -v -e "^[[:space:]]*/usr/lib/" -e "^[[:space:]]*/System/Library/" >/dev/null; then
            die "$t ($a) links a non-system library:
$(otool -arch "$a" -L "$TP/bin/$t")"
        fi
    done
done
minos="$(otool -arch x86_64 -l "$TP/bin/ntfs-3g" | awk '/minos/ {print $2; exit}')"
[[ -z "$minos" || "$minos" == 12.0 ]] || echo "warning: ntfs-3g minimum macOS is $minos, expected 12.0" >&2
TGZ="$(find "$TP" -maxdepth 1 -name 'ntfs-3g_ntfsprogs-*.tgz' | head -1 || true)"
[[ -n "$TGZ" ]] || die "ntfs-3g source tarball missing in $TP (GPL requires shipping it); re-run scripts/build-ntfs3g-legacy.sh"

# 1b. macFUSE installer to bundle --------------------------------------------------
# Check that a macFUSE pkg is Apple-signed by its author (also used by the
# preinstall script, which repeats the check on the user's Mac).
macfuse_pkg_ok() {
    local out
    out="$(pkgutil --check-signature "$1" 2>&1)" || return 1
    grep -q "Status: signed by a developer certificate issued by Apple" <<<"$out" || return 1
    grep -qF "($MACFUSE_TEAM)" <<<"$out"
}
MACFUSE_PKG=""
MACFUSE_LABEL=""
if [[ "$WITH_MACFUSE" == 1 ]]; then
    log "macFUSE installer"
    MF_WORK="$(mktemp -d)"
    trap 'hdiutil detach -quiet "$MF_WORK/mnt" 2>/dev/null || true; rm -rf "$MF_WORK"' EXIT
    DMG="${MACFUSE_DMG:-}"
    if [[ -z "$DMG" && -n "${MACFUSE_VERSION:-}" ]]; then
        : "${MACFUSE_SHA256:?set MACFUSE_SHA256 (sha256 of macfuse-$MACFUSE_VERSION.dmg) with MACFUSE_VERSION}"
        DMG="$MF_WORK/macfuse-$MACFUSE_VERSION.dmg"
        curl -fL --retry 3 -o "$DMG" \
            "https://github.com/macfuse/macfuse/releases/download/macfuse-$MACFUSE_VERSION/macfuse-$MACFUSE_VERSION.dmg" \
            || die "download of macFUSE $MACFUSE_VERSION failed"
        got="$(shasum -a 256 "$DMG" | awk '{print $1}')"
        [[ "$got" == "$MACFUSE_SHA256" ]] || die "macfuse-$MACFUSE_VERSION.dmg sha256 is $got, expected $MACFUSE_SHA256"
    fi
    if [[ -z "$DMG" ]] && command -v brew >/dev/null 2>&1; then
        c="$(brew --cache --cask macfuse 2>/dev/null || true)"
        [[ -n "$c" && -f "$c" ]] && DMG="$c"
    fi
    [[ -n "$DMG" && -f "$DMG" ]] || die "no macFUSE installer to bundle. Download the macFUSE .dmg from
https://macfuse.github.io (a version that supports macOS 12) and run:
  MACFUSE_DMG=/path/to/macfuse-X.Y.Z.dmg $0
or set MACFUSE_VERSION and MACFUSE_SHA256, or build without it: $0 --without-macfuse"
    mkdir -p "$MF_WORK/mnt"
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MF_WORK/mnt" "$DMG" \
        || die "could not open $DMG"
    src="$(find "$MF_WORK/mnt" -maxdepth 3 -name 'Install macFUSE.pkg' | head -1)"
    [[ -n "$src" ]] || die "'Install macFUSE.pkg' not found in $DMG"
    MACFUSE_PKG="$MF_WORK/macFUSE.pkg"
    ditto "$src" "$MACFUSE_PKG"
    hdiutil detach -quiet "$MF_WORK/mnt" || true
    macfuse_pkg_ok "$MACFUSE_PKG" || die "'Install macFUSE.pkg' in $DMG is not signed by macFUSE's developer ($MACFUSE_TEAM):
$(pkgutil --check-signature "$MACFUSE_PKG" 2>&1)"
    MACFUSE_LABEL="$(basename "$DMG" .dmg)"
    MACFUSE_LABEL="${MACFUSE_LABEL##*--}"   # Homebrew cache names are <sha256>--macfuse-X.Y.Z
    echo "    bundling $MACFUSE_LABEL ($(du -h "$MACFUSE_PKG" | awk '{print $1}'))"
fi

rm -rf "$OUT"
mkdir -p "$OUT"

# 2. Payload ----------------------------------------------------------------------
log "staging payload ($VERSION)"
PAYLOAD="$OUT/payload"
FS="$PAYLOAD/Library/Filesystems/ntfs4mac.fs"
RESDIR="$FS/Contents/Resources"
mkdir -p "$PAYLOAD/Library/Filesystems"
ditto "$BUNDLE_SRC" "$FS"
find "$FS" -name '.DS_Store' -delete
for t in $TOOLS; do
    ditto "$TP/bin/$t" "$RESDIR/$t"
    chmod 755 "$RESDIR/$t"
done
for h in $HELPERS; do chmod 755 "$RESDIR/$h"; done
chmod 644 "$RESDIR/ntfs4mac-lib.sh"
mkdir -p "$RESDIR/Licenses"
cp "$ROOT/LICENSE" "$RESDIR/Licenses/NTFS4Mac-LICENSE.txt"
for f in COPYING COPYING.LIB BUILDINFO; do
    [[ -f "$TP/$f" ]] && cp "$TP/$f" "$RESDIR/Licenses/ntfs-3g-$f.txt"
done
[[ -n "$MACFUSE_PKG" ]] && cp "$ROOT/packaging/legacy/macFUSE-LICENSE.txt" "$RESDIR/Licenses/macFUSE-LICENSE.txt"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$FS/Contents/Info.plist"
plutil -lint "$FS/Contents/Info.plist" >/dev/null

# 3. Sign -------------------------------------------------------------------------
log "signing ($SIGNING)"
for t in $TOOLS; do
    if [[ "$SIGN_ID" == "-" ]]; then
        codesign --force --sign - "$RESDIR/$t"
    elif [[ "$t" == ntfs-3g ]]; then
        codesign --force --timestamp --options runtime \
            --entitlements "$ENTITLEMENTS" --sign "$SIGN_ID" "$RESDIR/$t"
    else
        codesign --force --timestamp --options runtime --sign "$SIGN_ID" "$RESDIR/$t"
    fi
done
# The bundle signature seals Info.plist and the helper scripts.
if [[ "$SIGN_ID" == "-" ]]; then
    codesign --force --sign - "$FS"
else
    codesign --force --timestamp --sign "$SIGN_ID" "$FS"
fi
codesign --verify --strict --verbose=1 "$FS"
for t in $TOOLS; do codesign --verify --strict "$RESDIR/$t"; done
if [[ "$SIGN_ID" != "-" ]]; then
    codesign -d --entitlements - "$RESDIR/ntfs-3g" 2>/dev/null | grep -q disable-library-validation \
        || die "ntfs-3g lacks com.apple.security.cs.disable-library-validation"
fi

# 4. Component and product packages ----------------------------------------------
log "pkgbuild"
SCRIPTS="$OUT/scripts"
ditto "$ROOT/packaging/legacy/scripts" "$SCRIPTS"
# The preinstall script installs this when macFUSE is missing.
[[ -n "$MACFUSE_PKG" ]] && ditto "$MACFUSE_PKG" "$SCRIPTS/macFUSE.pkg"
COMPONENTS="$OUT/components.plist"
pkgbuild --analyze --root "$PAYLOAD" "$COMPONENTS"
i=0
while /usr/libexec/PlistBuddy -c "Print :$i" "$COMPONENTS" >/dev/null 2>&1; do
    /usr/libexec/PlistBuddy -c "Delete :$i:BundleIsRelocatable" "$COMPONENTS" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :$i:BundleIsRelocatable bool false" "$COMPONENTS"
    i=$((i + 1))
done
pkgbuild \
    --root "$PAYLOAD" \
    --component-plist "$COMPONENTS" \
    --identifier "$PKG_ID" \
    --version "$VERSION" \
    --scripts "$SCRIPTS" \
    --install-location / \
    "$OUT/NTFS4Mac-Legacy-component.pkg"

log "productbuild"
RES="$OUT/resources"
mkdir -p "$RES"
cp "$ROOT/packaging/legacy/resources/"*.html "$RES/"
cp "$ROOT/LICENSE" "$RES/LICENSE.txt"
if [[ -n "$MACFUSE_PKG" ]]; then
    { printf '\n\n==============================================================================\n'
      printf 'macFUSE (%s), installed by this installer if it is missing\n' "$MACFUSE_LABEL"
      printf '==============================================================================\n\n'
      cat "$ROOT/packaging/legacy/macFUSE-LICENSE.txt"; } >> "$RES/LICENSE.txt"
    BUNDLED=true
else
    BUNDLED=false
fi
sed -e "s/@VERSION@/$VERSION/g" -e "s/@MACFUSE_BUNDLED@/$BUNDLED/g" \
    "$ROOT/packaging/legacy/Distribution.xml" > "$OUT/Distribution.xml"
PKG="$OUT/NTFS4Mac-Legacy-$VERSION.pkg"
sign_args=()
if [[ -n "${DEVELOPER_ID_INSTALLER:-}" ]]; then
    sign_args=(--sign "$DEVELOPER_ID_INSTALLER" --timestamp)
fi
productbuild \
    --distribution "$OUT/Distribution.xml" \
    --resources "$RES" \
    --package-path "$OUT" \
    ${sign_args[@]+"${sign_args[@]}"} \
    "$PKG"

# 5. Notarize ---------------------------------------------------------------------
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    log "notarizing"
    xcrun notarytool submit "$PKG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$PKG"
    xcrun stapler validate "$PKG"
fi

# 6. GPL source and checksums -------------------------------------------------------
cp "$TGZ" "$OUT/"
rm -rf "$PAYLOAD" "$RES" "$SCRIPTS" "$OUT/NTFS4Mac-Legacy-component.pkg" \
       "$OUT/components.plist" "$OUT/Distribution.xml"
[[ -n "$MACFUSE_PKG" ]] && cp "$ROOT/packaging/legacy/macFUSE-LICENSE.txt" "$OUT/"
(cd "$OUT" && shasum -a 256 ./*.pkg ./*.tgz > SHA256SUMS)

log "done"
ls -lh "$OUT"
pkgutil --check-signature "$PKG" || true
TGZ_NAME="$(basename "$TGZ")"
cat <<MSG

Installer: $PKG
macFUSE:   ${MACFUSE_LABEL:-not bundled (--without-macfuse)}
Signing:   $SIGNING$( [[ -n "${DEVELOPER_ID_INSTALLER:-}" ]] && echo ", pkg signed" )$( [[ -n "${NOTARY_PROFILE:-}" ]] && echo ", notarized" )

Test (in a macOS 12-15 VM or Mac with macFUSE approved), see docs/LEGACY.md:
  sudo installer -pkg "$PKG" -target /
  diskutil listFilesystems | grep -i ntfs

Publish: attach to the v$VERSION release (create it first if needed, see docs/RELEASING.md):
  gh release upload v$VERSION "$PKG" "$OUT/$TGZ_NAME" --clobber
  # SHA256SUMS: merge with the FSKit release's checksums, or upload under its own name:
  cp "$OUT/SHA256SUMS" "$OUT/SHA256SUMS-legacy" && gh release upload v$VERSION "$OUT/SHA256SUMS-legacy" --clobber
MSG
