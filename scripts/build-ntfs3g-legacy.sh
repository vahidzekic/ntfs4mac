#!/usr/bin/env bash
#
# build-ntfs3g-legacy.sh — build the upstream NTFS-3G FUSE driver and a few
# ntfsprogs tools for the NTFS4Mac *Legacy* variant (macOS 12.0 – 15.3), which
# mounts through macFUSE instead of FSKit.
#
# Output (all universal arm64 + x86_64, deployment target macOS 12.0, unsigned):
#
#   ThirdParty/ntfs-3g-legacy/bin/ntfs-3g     FUSE mount driver (libfuse 2 API, links
#                                             /usr/local/lib/libfuse.2.dylib from macFUSE)
#   ThirdParty/ntfs-3g-legacy/bin/mkntfs      format
#   ThirdParty/ntfs-3g-legacy/bin/ntfsfix     clear dirty flag / reset $LogFile
#   ThirdParty/ntfs-3g-legacy/bin/ntfslabel   read/set the volume label
#   ThirdParty/ntfs-3g-legacy/BUILDINFO       version, sha256, archs, flags, linkage
#   ThirdParty/ntfs-3g-legacy/COPYING{,.LIB}  GPL/LGPL texts
#   ThirdParty/ntfs-3g-legacy/<source tarball>  corresponding source (GPL)
#
# libntfs-3g is linked statically into every tool. The only non-system
# dependency allowed is macFUSE's libfuse (ntfs-3g only); the script checks
# this with otool and fails otherwise.
#
# Signing is NOT done here. The packaging script signs with Developer ID +
# hardened runtime + com.apple.security.cs.disable-library-validation (libfuse
# is signed by macFUSE's team, so library validation would refuse to load it).
#
# Usage:   scripts/build-ntfs3g-legacy.sh [--clean]
#          scripts/build-ntfs3g-legacy.sh --print-configure-flags
#              (prints the platform-independent configure flags, one per line;
#               works on any OS — used to validate the flag set on Linux)
# Env:     ARCHS            (default "arm64 x86_64")
#          NTFS3G_VERSION   (default 2022.10.3)
#          NTFS3G_SHA256    expected sha256 of the tarball (default: pinned value for 2022.10.3)
#          NTFS3G_URL       override the download URL
#          NTFS3G_SKIP_VERIFY=1  accept an unverified tarball (prints its hash)
#          NTFS3G_JOBS      parallel make jobs
#          MACFUSE_PREFIX   (default /usr/local) where macFUSE put include/fuse, lib/libfuse.2.dylib
#
# Prerequisites (macOS host, Intel or Apple Silicon):
#   xcode-select --install
#   brew install autoconf automake libtool pkg-config
#   brew install --cask macfuse      # provides /usr/local/include/fuse/*.h,
#                                    # /usr/local/lib/libfuse.2.dylib (universal),
#                                    # /usr/local/lib/pkgconfig/fuse.pc
#
# Recipe sources: Homebrew gromgit/homebrew-fuse `ntfs-3g-mac` formula
# (--with-fuse=external, --exec-prefix, -lintl because it links Homebrew gettext —
# which we avoid instead), MacPorts fuse/ntfs-3g Portfile (--with-fuse=external,
# --with-uuid, -D_FILE_OFFSET_BITS=64, -framework CoreFoundation for nfconv, strips
# the PKG_CONFIG_PATH override in configure so a stray /usr/local FUSE isn't picked
# up — we sidestep that by passing FUSE_MODULE_* explicitly), and macFUSE's own
# fuse.pc (Cflags: -I${includedir}/fuse -D_FILE_OFFSET_BITS=64; Libs: -lfuse -pthread).
# NTFS-3G 2022.10.3 needs no source patches for macFUSE 4.x: its Darwin code paths
# (getxattr with position, getxtimes/setcrtime/setbkuptime/setchgtime, nfconv) match
# the __APPLE__ members of macFUSE's struct fuse_operations.
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration — every knob in one place.
# ---------------------------------------------------------------------------
NTFS3G_VERSION="${NTFS3G_VERSION:-2022.10.3}"
# Same pin as scripts/build-libntfs3g.sh (FreeBSD ports + Arch PKGBUILD agree).
PINNED_SHA256_2022_10_3="f20e36ee68074b845e3629e6bced4706ad053804cbaf062fbae60738f854170c"

DEPLOYMENT_TARGET="12.0"
ARCHS="${ARCHS:-arm64 x86_64}"
MACFUSE_PREFIX="${MACFUSE_PREFIX:-/usr/local}"
TOOLS=(mkntfs ntfsfix ntfslabel)          # from ntfsprogs/
# ntfs-3g (from src/) is always built.

# Platform-independent configure flags (validated on Linux with libfuse 2.9.9):
#   --disable-shared --enable-static
#                         libntfs-3g.la is static-only, so libtool links it into each
#                         tool; no libntfs-3g.dylib to ship, sign or find at runtime.
#   --enable-ntfs-3g --with-fuse=external
#                         build the FUSE driver against an external libfuse 2 (macFUSE).
#                         On darwin configure forces "external" anyway; stated for clarity.
#   --enable-ntfsprogs    mkntfs/ntfsfix/ntfslabel.
#   --disable-crypto      no gnutls/libgcrypt (EFS tools only).
#   --disable-ldconfig    no ldconfig at install time (meaningless on macOS).
#   --disable-mtab        defines IGNORE_MTAB: no /etc/mtab on macOS.
#   --disable-plugins     no dlopen()ed reparse plugins; otherwise PLUGIN_DIR would be
#                         compiled in pointing at the build prefix, and we ship none.
#   --disable-posix-acls  macOS/macFUSE has no POSIX ACLs (default, made explicit).
#   --disable-xattr-mappings  (default, explicit) no xattrmapping= support needed.
#   --with-uuid           mkntfs makes a DCE volume GUID; uuid_generate is in libSystem.
#   --without-hd          no libhd geometry probing (Linux only).
CONFIGURE_FLAGS=(
    --disable-shared
    --enable-static
    --enable-ntfs-3g
    --with-fuse=external
    --enable-ntfsprogs
    --disable-crypto
    --disable-ldconfig
    --disable-mtab
    --disable-plugins
    --disable-posix-acls
    --disable-xattr-mappings
    --with-uuid
    --without-hd
)
# macOS-only configure flags: none on purpose.
#   nfconv (Unicode normalisation: names shown to macOS in NFD, stored on NTFS in
#   NFC as Windows expects; needs CoreFoundation) is ON by default on darwin.
#   Do NOT pass --enable-nfconv: in ntfs-3g 2022.10.3 configure.ac the
#   action-if-given of AC_ARG_ENABLE([nfconv]) is `enable_nfconv="no"`, so ANY
#   explicit --enable-nfconv/--disable-nfconv disables it. The config.h check
#   below verifies ENABLE_NFCONV is defined. Mount options nfconv/nonfconv
#   toggle it at runtime.
DARWIN_CONFIGURE_FLAGS=()

# ---------------------------------------------------------------------------
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/ThirdParty/ntfs-3g-legacy"
WORK="$ROOT/build/ntfs-3g-legacy"
SHARED_CACHE="$ROOT/build/ntfs-3g"       # scripts/build-libntfs3g.sh downloads here
TARBALL_NAME="ntfs-3g_ntfsprogs-${NTFS3G_VERSION}.tgz"
SRC="$WORK/src/ntfs-3g_ntfsprogs-${NTFS3G_VERSION}"

log()  { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "'$1' not found. $2"; }

case "${1:-}" in
    --print-configure-flags)
        printf '%s\n' "${CONFIGURE_FLAGS[@]}"
        exit 0 ;;
    --clean)
        log "removing $WORK and $OUT"
        rm -rf "$WORK" "$OUT"
        shift ;;
    -h|--help)
        sed -n '2,45p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
        exit 0 ;;
esac
[[ $# -eq 0 ]] || die "unknown argument: $1 (usage: $0 [--clean | --print-configure-flags])"

[[ "$(uname -s)" == "Darwin" ]] || die "this script builds macOS binaries and must run on macOS"
need xcrun      "Install Xcode or the Command Line Tools: xcode-select --install"
need make       "Install Xcode or the Command Line Tools: xcode-select --install"
need curl       "curl ships with macOS"
need shasum     "shasum ships with macOS"
# configure.ac aborts in the --with-fuse=external branch if pkg-config is missing,
# even though FUSE_MODULE_CFLAGS/LIBS (below) mean it is never asked about fuse.
need pkg-config "brew install pkg-config"

SDK="$(xcrun --sdk macosx --show-sdk-path)"
CLANG="$(xcrun -f clang)"
JOBS="${NTFS3G_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"
HOST_ARCH="$(uname -m)"
export MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET"
# Homebrew gettext ships a libintl.h that #defines setlocale -> libintl_setlocale,
# which would drag in libintl.dylib (ntfsprogs/utils.c includes it if found).
# NTFS-3G does no translation, so pretend the header doesn't exist. (The gromgit
# formula instead adds -lintl and depends on gettext; we must not.)
export ac_cv_header_libintl_h=no

read -r -a ARCH_LIST <<<"$ARCHS"
[[ ${#ARCH_LIST[@]} -gt 0 ]] || die "ARCHS is empty"

# ---------------------------------------------------------------------------
# 0. macFUSE
# ---------------------------------------------------------------------------
FUSE_INC="$MACFUSE_PREFIX/include/fuse"
FUSE_DYLIB="$MACFUSE_PREFIX/lib/libfuse.2.dylib"
[[ -f "$FUSE_INC/fuse.h" ]] || die "$FUSE_INC/fuse.h not found. Install macFUSE (brew install --cask macfuse) or set MACFUSE_PREFIX"
[[ -f "$FUSE_DYLIB" ]]      || die "$FUSE_DYLIB not found. Install macFUSE (brew install --cask macfuse) or set MACFUSE_PREFIX"
FUSE_ARCHS="$(xcrun lipo -archs "$FUSE_DYLIB")"
for arch in "${ARCH_LIST[@]}"; do
    [[ " $FUSE_ARCHS " == *" $arch "* ]] || die "$FUSE_DYLIB lacks $arch (has: $FUSE_ARCHS); macFUSE 4.x ships a universal libfuse"
done
# The install name (LC_ID_DYLIB) is what ends up in ntfs-3g's LC_LOAD_DYLIB, i.e.
# where dyld looks at runtime. For the macFUSE installer that is /usr/local/lib/libfuse.2.dylib.
FUSE_INSTALL_NAME="$(xcrun otool -arch "${ARCH_LIST[0]}" -D "$FUSE_DYLIB" | tail -n 1)"   # line 1 is the "<path> (architecture …):" header
[[ -n "$FUSE_INSTALL_NAME" ]] || die "could not read the install name of $FUSE_DYLIB"
[[ "$FUSE_INSTALL_NAME" == "/usr/local/lib/libfuse.2.dylib" ]] \
    || warn "libfuse install name is $FUSE_INSTALL_NAME, not /usr/local/lib/libfuse.2.dylib (is this the macFUSE installer's copy?)"
MACFUSE_VERSION="unknown"
if [[ -f "$MACFUSE_PREFIX/lib/pkgconfig/fuse.pc" ]]; then
    MACFUSE_VERSION="$(sed -n 's/^Version:[[:space:]]*//p' "$MACFUSE_PREFIX/lib/pkgconfig/fuse.pc")"
fi
if [[ -f /Library/Filesystems/macfuse.fs/Contents/Info.plist ]]; then
    MACFUSE_VERSION="$MACFUSE_VERSION (macfuse.fs $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' /Library/Filesystems/macfuse.fs/Contents/Info.plist 2>/dev/null || echo '?'))"
fi
log "macFUSE: libfuse $MACFUSE_VERSION, $FUSE_DYLIB [$FUSE_ARCHS], install name $FUSE_INSTALL_NAME"

# What configure would get from `pkg-config fuse`, set explicitly so that the
# same values are used for the native and the cross-compiled slice, and no
# other fuse.pc on PKG_CONFIG_PATH (configure appends /usr/local/lib/pkgconfig
# and friends itself) can interfere. PKG_CHECK_MODULES skips pkg-config when
# both <PREFIX>_CFLAGS and <PREFIX>_LIBS are set.
#   -D_FILE_OFFSET_BITS=64        required by fuse_common.h (#error otherwise)
#   -D_DARWIN_USE_64_BIT_INODE    64-bit ino_t/struct stat, matching macFUSE's ABI
#                                 (already the default for arm64 / 10.6+ targets)
# libfuse is linked by full path rather than -L$MACFUSE_PREFIX/lib -lfuse so that
# nothing else under /usr/local/lib (Intel Homebrew!) can be found by -l lookups.
FUSE_MODULE_CFLAGS="-I$FUSE_INC -D_FILE_OFFSET_BITS=64 -D_DARWIN_USE_64_BIT_INODE"
FUSE_MODULE_LIBS="$FUSE_DYLIB -pthread"

mkdir -p "$WORK" "$SHARED_CACHE"

# ---------------------------------------------------------------------------
# 1. Fetch + verify (reuses build-libntfs3g.sh's cached tarball if it verifies)
# ---------------------------------------------------------------------------
case "$NTFS3G_VERSION" in
    2022.10.3) DEFAULT_SHA256="$PINNED_SHA256_2022_10_3" ;;
    *)         DEFAULT_SHA256="" ;;
esac
EXPECTED_SHA256="${NTFS3G_SHA256:-$DEFAULT_SHA256}"
sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

TARBALL="$WORK/$TARBALL_NAME"
FROM_GITHUB=0
if [[ ! -s "$TARBALL" && -n "$EXPECTED_SHA256" && -s "$SHARED_CACHE/$TARBALL_NAME" ]]; then
    if [[ "$(sha256_of "$SHARED_CACHE/$TARBALL_NAME")" == "$EXPECTED_SHA256" ]]; then
        log "reusing $SHARED_CACHE/$TARBALL_NAME"
        cp "$SHARED_CACHE/$TARBALL_NAME" "$TARBALL"
    fi
fi

URLS=()
if [[ -n "${NTFS3G_URL:-}" ]]; then
    URLS+=("$NTFS3G_URL")
else
    URLS+=("https://tuxera.com/opensource/$TARBALL_NAME"
           "https://download.tuxera.com/opensource/$TARBALL_NAME")
fi
GITHUB_URL="https://github.com/tuxera/ntfs-3g/archive/refs/tags/${NTFS3G_VERSION}.tar.gz"
GITHUB_TARBALL="$WORK/ntfs-3g-${NTFS3G_VERSION}.tar.gz"

if [[ ! -s "$TARBALL" && -s "$GITHUB_TARBALL" ]]; then
    TARBALL="$GITHUB_TARBALL"; FROM_GITHUB=1
    [[ -n "${NTFS3G_SHA256:-}" ]] || EXPECTED_SHA256=""
fi
if [[ ! -s "$TARBALL" ]]; then
    fetched=0
    for url in "${URLS[@]}"; do
        log "fetching $url"
        if curl -fL --retry 3 --connect-timeout 20 -o "$TARBALL.part" "$url"; then
            mv "$TARBALL.part" "$TARBALL"; fetched=1; break
        fi
        warn "download failed: $url"
    done
    if [[ $fetched -eq 0 ]]; then
        rm -f "$TARBALL.part"
        log "release tarball unavailable; falling back to the GitHub tag (no ./configure; needs autotools)"
        curl -fL --retry 3 --connect-timeout 20 -o "$GITHUB_TARBALL.part" "$GITHUB_URL" \
            || die "could not download NTFS-3G $NTFS3G_VERSION from any source"
        mv "$GITHUB_TARBALL.part" "$GITHUB_TARBALL"
        TARBALL="$GITHUB_TARBALL"; FROM_GITHUB=1
        # The pinned hash is for the Tuxera tarball, not GitHub's archive.
        [[ -n "${NTFS3G_SHA256:-}" ]] || EXPECTED_SHA256=""
    fi
fi

ACTUAL_SHA256="$(sha256_of "$TARBALL")"
log "sha256($(basename "$TARBALL")) = $ACTUAL_SHA256"
if [[ -n "$EXPECTED_SHA256" ]]; then
    if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
        rm -f "$TARBALL"
        die "sha256 mismatch: expected $EXPECTED_SHA256 (override with NTFS3G_SHA256=... if you trust the new file)"
    fi
    log "sha256 verified"
elif [[ "${NTFS3G_SKIP_VERIFY:-0}" == "1" ]]; then
    warn "no expected sha256 for this tarball; continuing because NTFS3G_SKIP_VERIFY=1"
else
    die "no expected sha256 for $(basename "$TARBALL"). Verify the hash printed above out of band, then re-run with NTFS3G_SHA256=$ACTUAL_SHA256 (or NTFS3G_SKIP_VERIFY=1)"
fi

# ---------------------------------------------------------------------------
# 2. Unpack (fresh every time, so stale objects never leak into a build)
# ---------------------------------------------------------------------------
rm -rf "$WORK/src" && mkdir -p "$WORK/src"
tar -xzf "$TARBALL" -C "$WORK/src"
if [[ ! -d "$SRC" ]]; then
    # GitHub archives unpack to ntfs-3g-<tag>/
    alt="$(find "$WORK/src" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    [[ -n "$alt" ]] || die "tarball did not unpack"
    mv "$alt" "$SRC"
fi
if [[ ! -x "$SRC/configure" ]]; then
    log "no ./configure (GitHub tag); running autoreconf"
    need autoreconf "brew install autoconf automake libtool"
    need automake   "brew install automake"
    if command -v glibtoolize >/dev/null 2>&1; then export LIBTOOLIZE=glibtoolize
    else need libtoolize "brew install libtool"; fi
    # configure.ac references AM_PATH_LIBGCRYPT even with --disable-crypto; without
    # libgcrypt's m4 autoconf aborts, so supply a stub taking the "not found" branch.
    mkdir -p "$SRC/m4"
    if ! compgen -G "$(brew --prefix 2>/dev/null || echo /nonexistent)/share/aclocal/libgcrypt.m4" >/dev/null; then
        # shellcheck disable=SC2016 # $3 is an m4 argument, not a shell variable
        printf 'AC_DEFUN([AM_PATH_LIBGCRYPT],[$3])\n' >"$SRC/m4/zz-libgcrypt-stub.m4"
    fi
    (cd "$SRC" && autoreconf -fi -I m4) >"$WORK/autoreconf.log" 2>&1 \
        || { tail -n 40 "$WORK/autoreconf.log" >&2; die "autoreconf failed (log: $WORK/autoreconf.log)"; }
fi
[[ -f "$SRC/COPYING" ]] || die "COPYING missing from source tree"

# ---------------------------------------------------------------------------
# 3. Per-architecture configure + build
# ---------------------------------------------------------------------------
BUILD_TRIPLET="$("$SRC/config.guess")"

# Answers for AC_RUN_IFELSE-style checks that autoconf cannot execute when
# cross-compiling (all true for macOS 12+; same list as build-libntfs3g.sh).
CROSS_CACHE=(ac_cv_func_memcmp_working=yes
             ac_cv_func_lstat_dereferences_slashed_symlink=yes
             ac_cv_func_stat_empty_string_bug=no
             ac_cv_func_malloc_0_nonnull=yes
             ac_cv_func_realloc_0_nonnull=yes)

# Compiler flags:
#   -isysroot $SDK -mmacosx-version-min=12.0
#                    build against the current SDK but run on macOS 12.0+
#                    (LC_BUILD_VERSION minos 12.0, checked below).
#   (no -Werror=unguarded-availability-new: it made configure's
#                    CoreFoundation header check fail with newer SDKs, which
#                    silently disabled nfconv. minos is still verified below.)
#   -fno-common      tentative definitions -> errors (clang default since 11; explicit).
#   -Wl,-headerpad_max_install_names
#                    leave room so packaging can install_name_tool the libfuse path
#                    if ever needed (e.g. a bundled libfuse) without relinking.
build_arch() {
    local arch="$1" host bdir cflags ldflags
    case "$arch" in
        arm64)  host="aarch64-apple-darwin" ;;
        x86_64) host="x86_64-apple-darwin" ;;
        *) die "unsupported arch $arch (supported: arm64 x86_64)" ;;
    esac
    local cache=()
    if [[ "$arch" == "$HOST_ARCH" ]]; then
        host="$BUILD_TRIPLET"          # native build: no cross-compilation mode
    else
        cache=("${CROSS_CACHE[@]}")
    fi
    bdir="$WORK/build-$arch"
    rm -rf "$bdir" && mkdir -p "$bdir"
    cflags="-isysroot $SDK -mmacosx-version-min=$DEPLOYMENT_TARGET -O2 -g -fno-common"
    ldflags="-isysroot $SDK -mmacosx-version-min=$DEPLOYMENT_TARGET -Wl,-headerpad_max_install_names"

    # --prefix/--exec-prefix: point into the build tree (nothing is installed;
    # binaries are taken from the build tree). Passing --exec-prefix also stops
    # configure from hard-wiring rootbindir=/bin, rootsbindir=/sbin (the gromgit
    # formula does the same).
    log "[$arch] configure (host=$host)"
    (
        cd "$bdir"
        env ${cache[@]+"${cache[@]}"} \
            CC="$CLANG -arch $arch" \
            CFLAGS="$cflags" \
            LDFLAGS="$ldflags" \
            FUSE_MODULE_CFLAGS="$FUSE_MODULE_CFLAGS" \
            FUSE_MODULE_LIBS="$FUSE_MODULE_LIBS" \
            "$SRC/configure" \
                --build="$BUILD_TRIPLET" --host="$host" \
                --prefix="$bdir/install" --exec-prefix="$bdir/install" \
                "${CONFIGURE_FLAGS[@]}" ${DARWIN_CONFIGURE_FLAGS[@]+"${DARWIN_CONFIGURE_FLAGS[@]}"} \
            >"$bdir/configure.log" 2>&1 \
            || { tail -n 40 "$bdir/configure.log" >&2; die "[$arch] configure failed (full log: $bdir/configure.log)"; }
    )
    if ! grep -q '^#define ENABLE_NFCONV 1' "$bdir/config.h"; then
        echo "--- configure.log (CoreFoundation/nfconv/target) ---" >&2
        grep -n -i -E 'corefoundation|nfconv|checking (build|host|target) system' "$bdir/configure.log" >&2 || true
        echo "--- config.log around CoreFoundation ---" >&2
        grep -n -i -A25 'CoreFoundation/CoreFoundation.h' "$bdir/config.log" | head -80 >&2 || true
        die "[$arch] nfconv not enabled (CoreFoundation not found?)"
    fi
    grep -q '^#define IGNORE_MTAB 1'   "$bdir/config.h" || die "[$arch] IGNORE_MTAB not set"
    if grep -q '^#define FUSE_INTERNAL 1' "$bdir/config.h"; then die "[$arch] configured with internal fuse-lite"; fi
    if grep -q '^#define HAVE_LIBINTL_H 1' "$bdir/config.h"; then die "[$arch] libintl.h detected; would link gettext"; fi

    log "[$arch] make libntfs-3g, ntfs-3g, ${TOOLS[*]}"
    {
        make -C "$bdir/libntfs-3g" -j"$JOBS" &&
        make -C "$bdir/src"        -j"$JOBS" ntfs-3g &&
        make -C "$bdir/ntfsprogs"  -j"$JOBS" "${TOOLS[@]}"
    } >"$bdir/make.log" 2>&1 \
        || { tail -n 60 "$bdir/make.log" >&2; die "[$arch] build failed (log: $bdir/make.log)"; }

    # libtool may leave a wrapper script and the real binary in .libs/ when a
    # shared libntfs-3g is involved; with --disable-shared the top-level file is
    # the binary. Check that it really is a Mach-O of the right arch.
    local f
    for f in "$bdir/src/ntfs-3g" "${TOOLS[@]/#/$bdir/ntfsprogs/}"; do
        [[ -f "$f" ]] || die "[$arch] $f not produced"
        [[ "$(xcrun lipo -archs "$f" 2>/dev/null)" == "$arch" ]] || die "[$arch] $f is not a $arch Mach-O (libtool wrapper?)"
    done
}

for arch in "${ARCH_LIST[@]}"; do
    build_arch "$arch"
done

# ---------------------------------------------------------------------------
# 4. lipo into ThirdParty/ntfs-3g-legacy + verify linkage
# ---------------------------------------------------------------------------
log "installing into $OUT"
rm -rf "$OUT"
mkdir -p "$OUT/bin"

lipo_tool() {   # $1 = binary name, $2 = subdir in the build tree
    local name="$1" sub="$2" inputs=() arch
    for arch in "${ARCH_LIST[@]}"; do
        inputs+=("$WORK/build-$arch/$sub/$name")
    done
    xcrun lipo -create "${inputs[@]}" -output "$OUT/bin/$name"
    # Drop DWARF debug-map entries (they only point at build-tree .o paths);
    # keep the symbol table so crash logs stay readable. Unsigned at this point.
    xcrun strip -S "$OUT/bin/$name"
    chmod 0755 "$OUT/bin/$name"
}
lipo_tool ntfs-3g src
for t in "${TOOLS[@]}"; do lipo_tool "$t" ntfsprogs; done

# Allowed load commands: libSystem & friends under /usr/lib, Apple frameworks
# (CoreFoundation for nfconv), and — for ntfs-3g only — macFUSE's libfuse by its
# install name. Anything else (Homebrew gettext/libintl, a stray libfuse,
# @rpath, …) fails the build.
LINKAGE=""
verify_binary() {
    local bin="$1" allow_fuse="$2" arch deps dep minos saw_fuse=0
    for arch in "${ARCH_LIST[@]}"; do
        xcrun lipo "$bin" -verify_arch "$arch" || die "$bin lacks $arch"
        deps="$(xcrun otool -arch "$arch" -L "$bin" | tail -n +2 | awk '{print $1}')"
        while IFS= read -r dep; do
            [[ -n "$dep" ]] || continue
            case "$dep" in
                /usr/lib/*|/System/Library/Frameworks/*) ;;
                "$FUSE_INSTALL_NAME")
                    [[ "$allow_fuse" == "1" ]] || die "$(basename "$bin") [$arch] must not link libfuse"
                    saw_fuse=1 ;;
                *) die "$(basename "$bin") [$arch] links non-system library: $dep" ;;
            esac
        done <<<"$deps"
        if xcrun otool -arch "$arch" -l "$bin" | grep -q LC_RPATH; then
            die "$(basename "$bin") [$arch] has an LC_RPATH; expected none"
        fi
        minos="$(xcrun otool -arch "$arch" -l "$bin" | awk '/LC_BUILD_VERSION/{f=1} f&&$1=="minos"{print $2; exit}')"
        if [[ -z "$minos" ]]; then   # LC_VERSION_MIN_MACOSX on very old toolchains
            minos="$(xcrun otool -arch "$arch" -l "$bin" | awk '/LC_VERSION_MIN_MACOSX/{f=1} f&&$1=="version"{print $2; exit}')"
        fi
        [[ "$minos" == "$DEPLOYMENT_TARGET" ]] || die "$(basename "$bin") [$arch] minos is '$minos', expected $DEPLOYMENT_TARGET"
        LINKAGE+="$(basename "$bin") [$arch] minos $minos: $(tr '\n' ' ' <<<"$deps")"$'\n'
    done
    if [[ "$allow_fuse" == "1" && $saw_fuse -eq 0 ]]; then
        die "$(basename "$bin") does not link $FUSE_INSTALL_NAME"
    fi
}
verify_binary "$OUT/bin/ntfs-3g" 1
for t in "${TOOLS[@]}"; do verify_binary "$OUT/bin/$t" 0; done

# Native slice smoke test (no mount, no root needed).
"$OUT/bin/ntfs-3g" --version >/dev/null 2>&1 \
    || warn "ntfs-3g --version failed (is macFUSE's libfuse loadable on this Mac?)"
"$OUT/bin/mkntfs" --version >/dev/null 2>&1 || die "mkntfs --version failed"

cp "$TARBALL" "$OUT/"
cp "$SRC/COPYING" "$OUT/COPYING"
[[ -f "$SRC/COPYING.LIB" ]] && cp "$SRC/COPYING.LIB" "$OUT/COPYING.LIB"

{
    echo "NTFS-3G version : $NTFS3G_VERSION"
    echo "source tarball  : $(basename "$TARBALL")"
    echo "tarball sha256  : $ACTUAL_SHA256"
    echo "from GitHub tag : $FROM_GITHUB"
    echo "architectures   : ${ARCH_LIST[*]}"
    echo "deployment      : macOS $DEPLOYMENT_TARGET"
    echo "SDK             : $SDK"
    echo "clang           : $("$CLANG" --version | head -n 1)"
    echo "macFUSE         : libfuse $MACFUSE_VERSION; $FUSE_DYLIB [$FUSE_ARCHS]; install name $FUSE_INSTALL_NAME"
    echo "configure flags : ${CONFIGURE_FLAGS[*]} ${DARWIN_CONFIGURE_FLAGS[*]:-}"
    echo "FUSE_MODULE     : CFLAGS=$FUSE_MODULE_CFLAGS LIBS=$FUSE_MODULE_LIBS"
    echo "cross cache     : ${CROSS_CACHE[*]} (non-native slices only)"
    echo "env             : ac_cv_header_libintl_h=no MACOSX_DEPLOYMENT_TARGET=$DEPLOYMENT_TARGET"
    echo "binaries        : ntfs-3g ${TOOLS[*]} (libntfs-3g static, strip -S, unsigned)"
    echo "built           : $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "linkage:"
    printf '%s' "$LINKAGE" | sed 's/^/  /'
} >"$OUT/BUILDINFO"

log "done"
for f in "$OUT"/bin/*; do
    printf '    %s  (%s)\n' "$f" "$(xcrun lipo -archs "$f")"
done
echo "    unsigned — sign with hardened runtime + com.apple.security.cs.disable-library-validation"
