#!/bin/bash
# ci-legacy.sh — end-to-end check of NTFS4Mac Legacy on a macOS CI runner
# (GitHub Actions macos-14 / macos-15 / macos-15-intel). Each step's result is
# recorded; the script exits non-zero if a required step fails.
#
# What it can test on a hosted runner: macFUSE SDK install, the universal
# ntfs-3g build, the helper test suite, packaging, installing the .pkg,
# Disk Arbitration / diskutil seeing the "NTFS4Mac" personality, formatting a
# RAM disk as NTFS through diskutil, the probe tool and fsck helper.
# What it cannot: a real macFUSE mount. The macFUSE kernel extension needs a
# user's approval and a restart, which hosted runners cannot do, so the mount
# step is informational ("expected to fail without the kext").
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
VERSION="${VERSION:-1.0.0}"
RESULTS=""
FAILED=0

step() { printf '\n\n======== %s ========\n' "$*"; }
record() { # name status(PASS/FAIL/INFO) [required]
    RESULTS="${RESULTS}$(printf '%-5s %s' "$2" "$1")"$'\n'
    if [[ "$2" == FAIL && "${3:-}" == required ]]; then FAILED=1; fi
}
run() { # name required|optional command...
    local name="$1" req="$2"; shift 2
    step "$name"
    echo "+ $*"
    if "$@"; then record "$name" PASS; return 0; fi
    record "$name" FAIL "$req"; return 1
}

step "Environment"
sw_vers; uname -m; xcodebuild -version 2>/dev/null | head -1; sysctl -n machdep.cpu.brand_string 2>/dev/null || true
csrutil status 2>/dev/null || true

run "brew build tools" required brew install autoconf automake libtool pkg-config || true

step "macFUSE"
if [[ ! -e /usr/local/lib/libfuse.2.dylib ]]; then
    HOMEBREW_NO_AUTO_UPDATE=1 brew install --cask macfuse || true
fi
ls -l /usr/local/lib/libfuse.2.dylib /usr/local/include/fuse/fuse.h /Library/Filesystems/macfuse.fs 2>&1 || true
if [[ -e /usr/local/lib/libfuse.2.dylib && -e /Library/Filesystems/macfuse.fs ]]; then
    lipo -archs /usr/local/lib/libfuse.2.dylib; record "macFUSE installed" PASS
else
    record "macFUSE installed" FAIL required
fi

run "build ntfs-3g legacy (universal)" required ./scripts/build-ntfs3g-legacy.sh
step "build outputs"
ls -l ThirdParty/ntfs-3g-legacy/bin/ 2>&1 || true
for b in ThirdParty/ntfs-3g-legacy/bin/*; do echo "$b: $(lipo -archs "$b" 2>&1)"; otool -L "$b" 2>&1 | sed 1d; done
cat ThirdParty/ntfs-3g-legacy/BUILDINFO 2>/dev/null || true
ThirdParty/ntfs-3g-legacy/bin/ntfs-3g --version 2>&1 | head -3 || true
ThirdParty/ntfs-3g-legacy/bin/mkntfs --version 2>&1 | head -3 || true

run "helper test suite" required ./Tests/legacy/run-tests.sh

# Bundle the macFUSE dmg Homebrew downloaded above, if it is in the cache.
MF_DMG="$(brew --cache --cask macfuse 2>/dev/null || true)"
if [[ -n "$MF_DMG" && -f "$MF_DMG" ]]; then
    run "package (adhoc, macFUSE bundled)" required \
        env VERSION="$VERSION" MACFUSE_DMG="$MF_DMG" ./scripts/make-legacy-release.sh
else
    run "package (adhoc, without macFUSE)" required \
        env VERSION="$VERSION" ./scripts/make-legacy-release.sh --without-macfuse
fi
PKG="build/release-legacy/NTFS4Mac-Legacy-$VERSION.pkg"
pkgutil --check-signature "$PKG" 2>&1 || true
pkgutil --payload-files "$PKG" 2>/dev/null | head -30 || true

run "install pkg" required sudo installer -pkg "$PKG" -target / -verboseR
step "installed bundle"
ls -lR /Library/Filesystems/ntfs4mac.fs 2>&1 | head -40
codesign -dv /Library/Filesystems/ntfs4mac.fs/Contents/Resources/ntfs-3g 2>&1 | head -8 || true
codesign -d --entitlements - /Library/Filesystems/ntfs4mac.fs/Contents/Resources/ntfs-3g 2>&1 | tail -5 || true

step "diskutil listFilesystems"
diskutil listFilesystems | tee /tmp/fslist.txt
if grep -q NTFS4Mac /tmp/fslist.txt; then record "NTFS4Mac personality listed" PASS; else record "NTFS4Mac personality listed" FAIL required; fi

RES=/Library/Filesystems/ntfs4mac.fs/Contents/Resources

step "format RAM disk via diskutil eraseDisk"
DEV=$(sudo hdiutil attach -nomount ram://1048576 | awk '{print $1}' | head -1)
echo "RAM disk: $DEV"
if sudo diskutil eraseDisk NTFS4Mac CITEST GPT "$DEV"; then record "diskutil eraseDisk NTFS4Mac" PASS
else record "diskutil eraseDisk NTFS4Mac" FAIL required; fi
diskutil list "$DEV" || true
PART="${DEV}s2"; [[ -e "$PART" ]] || PART="${DEV}s1"
diskutil info "$PART" 2>/dev/null | grep -E "Type|File System|Mounted|Volume Name|Partition" || true
mount | grep -i -E "ntfs|fuse|CITEST" || echo "(nothing mounted)"

step "probe tool"
sudo diskutil unmount "$PART" 2>/dev/null || true
sudo "$RES/ntfs4mac.util" -p "${PART#/dev/}" removable writable; rc=$?
echo "probe rc=$rc (255 = recognized)"
if [[ $rc -eq 255 ]]; then record "probe recognizes NTFS" PASS; else record "probe recognizes NTFS" FAIL required; fi
sudo "$RES/ntfs4mac.util" -k "${PART#/dev/}"; echo "uuid rc=$?"
sudo "$RES/../Resources/ntfslabel" "$PART" 2>&1 || true

step "fsck helper"
if sudo "$RES/fsck_ntfs4mac" -q "$PART"; then record "fsck -q clean volume" PASS; else record "fsck -q clean volume" FAIL required; fi
sudo "$RES/fsck_ntfs4mac" -n "$PART"; echo "fsck -n rc=$?"

step "newfs helper directly"
DEV2=$(sudo hdiutil attach -nomount ram://262144 | awk '{print $1}' | head -1)
if sudo "$RES/newfs_ntfs4mac" -v DIRECT "$DEV2"; then record "newfs_ntfs4mac on whole disk" PASS
else record "newfs_ntfs4mac on whole disk" FAIL required; fi
sudo "$RES/ntfslabel" "$DEV2" 2>&1 || true

step "mount (informational: macFUSE kext cannot be approved on hosted runners)"
kmutil showloaded 2>/dev/null | grep -i fuse || echo "(macFUSE kext not loaded)"
sudo mkdir -p /Volumes/CIMNT
sudo mount -t ntfs4mac "$PART" /Volumes/CIMNT; mrc=$?
echo "mount rc=$mrc"
if [[ $mrc -eq 0 ]] && mount | grep -F " on /Volumes/CIMNT (" ; then
    record "mount via macFUSE" PASS
    if echo hello | sudo tee /Volumes/CIMNT/hello.txt >/dev/null && [[ "$(cat /Volumes/CIMNT/hello.txt)" == hello ]]; then
        record "write/read file" PASS; else record "write/read file" FAIL; fi
    sudo umount /Volumes/CIMNT || sudo diskutil unmount force /Volumes/CIMNT || true
elif [[ $mrc -ne 0 ]]; then
    record "mount via macFUSE fails cleanly without the kext (rc=$mrc)" PASS
else
    record "mount helper reported success but nothing is mounted" FAIL required
fi

step "logs"
log show --last 10m --style compact --predicate 'eventMessage CONTAINS "ntfs4mac" OR process == "ntfs-3g" OR process == "diskarbitrationd"' 2>/dev/null | tail -60 || true

sudo hdiutil detach "$DEV" >/dev/null 2>&1 || true
sudo hdiutil detach "$DEV2" >/dev/null 2>&1 || true

step "SUMMARY ($(sw_vers -productVersion) $(uname -m))"
printf '%s' "$RESULTS"
exit "$FAILED"
