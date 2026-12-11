#!/bin/bash
# Tests/legacy/run-tests.sh — host-side tests for the NTFS4Mac Legacy
# file-system bundle helpers (legacy/ntfs4mac.fs/Contents/Resources).
#
# Runs on Linux or macOS without macFUSE: devices are image files in a fake
# /dev directory, macFUSE is a fake directory, and ntfs-3g is a stub that
# records its arguments and exits with scripted codes. If the real ntfsprogs
# tools (mkntfs, ntfslabel, ntfsfix; e.g. `apt install ntfs-3g`) are on PATH,
# probing, labels, the dirty-flag reader, fsck and newfs are tested against a
# real NTFS image; otherwise those tests are skipped.
#
# Every helper is run with dash (if installed) to catch bashisms, else sh.
#
# Usage: Tests/legacy/run-tests.sh
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RES="$ROOT/legacy/ntfs4mac.fs/Contents/Resources"
SH=$(command -v dash || command -v sh)
W=$(mktemp -d "${TMPDIR:-/tmp}/n4m-test.XXXXXX")
trap 'rm -rf "$W"' EXIT

PASS=0
FAIL=0
SKIP=0
ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; }
skip() { SKIP=$((SKIP + 1)); printf 'skip %s\n' "$1"; }
expect_rc() { # name expected actual [detail]
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected exit $2, got $3 ${4:-}"; fi
}
expect_has() { # name haystack needle
    case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "missing '$3' in: $2" ;; esac
}
expect_not() {
    case "$2" in *"$3"*) bad "$1" "unexpected '$3' in: $2" ;; *) ok "$1" ;; esac
}

# --- fake environment ------------------------------------------------------
mkdir -p "$W/dev" "$W/bin" "$W/macfuse.fs" "$W/mnt"
touch "$W/libfuse.2.dylib"
export NTFS4MAC_BIN_DIR="$W/bin"
export NTFS4MAC_DEV_DIR="$W/dev"
export NTFS4MAC_MACFUSE_FS="$W/macfuse.fs"
export NTFS4MAC_LIBFUSE="$W/libfuse.2.dylib"
export NTFS4MAC_NO_SYSLOG=1
export NTFS4MAC_MOUNT_WAIT=0
export NTFS4MAC_ALLOW_NONROOT=1
# Test devices are plain files owned by whoever runs the tests; treat them as
# root-owned like real disks (the owner check itself is tested as root below).
export NTFS4MAC_TEST_OWNER=0

# Stub ntfs-3g: logs "ARGS" lines; exit codes come from $W/rcseq (one per call).
cat > "$W/bin/ntfs-3g" <<EOF
#!/bin/sh
printf 'ARGS %s\n' "\$*" >> "$W/ntfs3g.log"
rc=0
if [ -s "$W/rcseq" ]; then
    rc=\$(head -n 1 "$W/rcseq"); sed -i.bak '1d' "$W/rcseq"
fi
if [ -f "$W/stderr" ]; then cat "$W/stderr" >&2; fi
exit \$rc
EOF
chmod 755 "$W/bin/ntfs-3g"

REAL=1
for t in mkntfs ntfslabel ntfsfix; do
    p=$(PATH="$PATH:/usr/sbin:/sbin" command -v $t) || { REAL=0; continue; }
    ln -s "$p" "$W/bin/$t"
done

mkimg() { # name -> image at $W/dev/disk9sN and rdisk9sN (symlink)
    rm -f "$W/dev/$1" "$W/dev/r$1"
    truncate -s 64M "$W/dev/$1"
    ln -s "$W/dev/$1" "$W/dev/r$1"
}

run() { # tool args... -> sets OUT, ERR, RC
    OUT=$("$SH" "$RES/$1" "${@:2}" 2>"$W/err"); RC=$?
    ERR=$(cat "$W/err")
}

echo "# shell: $SH; real ntfsprogs: $REAL"

# --- shellcheck ------------------------------------------------------------
if command -v shellcheck >/dev/null; then
    if (cd "$RES" && shellcheck -s sh -x ntfs4mac.util mount_ntfs4mac newfs_ntfs4mac fsck_ntfs4mac ntfs4mac-lib.sh); then
        ok "shellcheck helpers"
    else bad "shellcheck helpers"; fi
else skip "shellcheck not installed"; fi

# --- probe: not NTFS -------------------------------------------------------
mkimg disk9s1
printf 'MSDOS5.0' | dd of="$W/dev/disk9s1" bs=1 seek=3 conv=notrunc 2>/dev/null
run ntfs4mac.util -p disk9s1 removable readonly
expect_rc "probe: FAT boot sector -> FSUR_UNRECOGNIZED (254)" 254 $RC
run ntfs4mac.util -p disk42s9 removable readonly
expect_rc "probe: unreadable device -> 254" 254 $RC
run ntfs4mac.util -x disk9s1
expect_rc "util: unknown verb -> FSUR_INVAL (250)" 250 $RC
run ntfs4mac.util -p
expect_rc "util: missing device -> 250" 250 $RC

# --- probe with a fake NTFS boot sector (no real tools needed) --------------
mkimg disk9s2
printf 'NTFS    ' | dd of="$W/dev/disk9s2" bs=1 seek=3 conv=notrunc 2>/dev/null
printf '\x88\x77\x66\x55\x44\x33\x22\x11' | dd of="$W/dev/disk9s2" bs=1 seek=72 conv=notrunc 2>/dev/null
mv "$W/bin/ntfslabel" "$W/ntfslabel.real" 2>/dev/null
run ntfs4mac.util -p /dev/rdisk9s2 removable readonly
expect_rc "probe: NTFS + macFUSE -> FSUR_RECOGNIZED (255)" 255 $RC
[ "$OUT" = Untitled ] && ok "probe: no label -> 'Untitled'" || bad "probe: no label -> 'Untitled'" "got '$OUT'"
mv "$W/ntfslabel.real" "$W/bin/ntfslabel" 2>/dev/null
NTFS4MAC_MACFUSE_FS="$W/nonexistent" run ntfs4mac.util -p disk9s2 removable readonly
expect_rc "probe: NTFS without macFUSE -> 254 (Apple read-only driver)" 254 $RC
expect_has "probe: macFUSE-missing message" "$ERR" "macFUSE is not installed"
NTFS4MAC_LIBFUSE="$W/nonexistent" run ntfs4mac.util -p disk9s2 removable readonly
expect_rc "probe: macfuse.fs without libfuse -> 254" 254 $RC
run ntfs4mac.util -k disk9s2
expect_rc "-k: FSUR_IO_SUCCESS (253)" 253 $RC
if printf '%s' "$OUT" | grep -Eq '^[0-9A-F]{8}-[0-9A-F]{4}-3[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}$'; then
    ok "-k: v3 UUID format ($OUT)"; else bad "-k: v3 UUID format" "got '$OUT'"; fi
U1=$OUT
run ntfs4mac.util -k rdisk9s2
[ "$OUT" = "$U1" ] && ok "-k: stable across disk/rdisk names" || bad "-k stable" "$OUT vs $U1"
printf '\x89' | dd of="$W/dev/disk9s2" bs=1 seek=72 conv=notrunc 2>/dev/null
run ntfs4mac.util -k disk9s2
[ "$OUT" != "$U1" ] && ok "-k: different serial -> different UUID" || bad "-k differs"
run ntfs4mac.util -k disk9s1
expect_rc "-k: non-NTFS -> FSUR_IO_FAIL (252)" 252 $RC
# serial byte order
SER=$(NTFS4MAC_DEV_DIR="$W/dev" "$SH" -c ". '$RES/ntfs4mac-lib.sh'; n4m_serial '$W/dev/disk9s2'" 2>/dev/null)
[ "$SER" = 1122334455667789 ] && ok "serial read little-endian ($SER)" || bad "serial" "got $SER"
# owner check
NTFS4MAC_TEST_OWNER=501 run ntfs4mac.util -p disk9s2 removable readonly
expect_rc "probe: user-owned device node -> 254" 254 $RC

# --- mount: option translation ----------------------------------------------
# ntfs-3g "succeeds" but nothing appears in the mount table (macFUSE kext not
# loaded): the helper must fail with the FUSE error code, never report success.
: > "$W/ntfs3g.log"; : > "$W/rcseq"; rm -f "$W/stderr"
NTFS4MAC_MOUNT_WAIT=1 run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
expect_rc "mount: not in mount table after wait -> FUSE error (21)" 21 $RC
expect_has "mount: hints at macFUSE approval" "$ERR" "macFUSE system extension approved"
: > "$W/ntfs3g.log"; : > "$W/rcseq"; rm -f "$W/stderr"
run mount_ntfs4mac -o nodev -o noowners -o nosuid -o nobrowse,force,nofollow,uid=501,gid=20 /dev/disk9s2 "$W/mnt"
expect_rc "mount: DA-style options -> exit 0" 0 $RC
L=$(cat "$W/ntfs3g.log")
expect_has "mount: block device + mount point" "$L" "$W/dev/disk9s2 $W/mnt"
expect_has "mount: macFUSE defaults (volname from mount point when no label)" "$L" "local,volname=mnt,allow_other,defer_permissions,negative_vncache,auto_cache"
expect_has "mount: ntfs-3g defaults" "$L" "noatime,windows_names,streams_interface=openxattr,inherit,uid=501,gid=20"
expect_has "mount: nodev/nosuid/nobrowse passed" "$L" ",nodev,nosuid,nobrowse"
expect_has "mount: big_writes" "$L" ",big_writes"
expect_not "mount: noowners dropped" "$L" "noowners"
expect_not "mount: force dropped" "$L" "force"
expect_not "mount: nofollow dropped" "$L" "nofollow"
expect_not "mount: no auto_xattr" "$L" "auto_xattr"
expect_not "mount: rw by default" "$L" "-o ro,"

: > "$W/ntfs3g.log"
run mount_ntfs4mac -o rdonly,windows_names,hide_dot_files,bogus=1,user_xattr -ofmask=133 "$W/dev/disk9s2" "$W/mnt"
L=$(cat "$W/ntfs3g.log")
expect_has "mount: rdonly -> ro first" "$L" "-o ro,local,"
expect_has "mount: ntfs-3g passthrough" "$L" "hide_dot_files,fmask=133"
expect_not "mount: unknown option dropped" "$L" "bogus"
n=$(grep -o windows_names "$W/ntfs3g.log" | wc -l | tr -d ' ')
[ "$n" = 1 ] && ok "mount: windows_names not duplicated" || bad "windows_names dup" "$n"

# label with comma (real ntfslabel needed) is tested below.

# --- mount: retries -----------------------------------------------------------
: > "$W/ntfs3g.log"; printf '14\n0\n' > "$W/rcseq"
run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
expect_rc "mount: exit 14 (hibernated) -> retried, exit 0" 0 $RC
[ "$(wc -l < "$W/ntfs3g.log" | tr -d ' ')" = 2 ] && ok "mount: two ntfs-3g calls" || bad "two calls"
expect_has "mount: retry is read-only" "$(sed -n 2p "$W/ntfs3g.log")" "-o ro,"
expect_not "mount: first try rw" "$(sed -n 1p "$W/ntfs3g.log")" "-o ro,"
expect_has "mount: hibernated logged" "$ERR" "READ-ONLY"

: > "$W/ntfs3g.log"; printf '15\n0\n' > "$W/rcseq"
run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
expect_rc "mount: exit 15 (unclean) -> retried ro, exit 0" 0 $RC
expect_has "mount: unclean retry ro" "$(sed -n 2p "$W/ntfs3g.log")" "-o ro,"

: > "$W/ntfs3g.log"; printf '14\n14\n' > "$W/rcseq"
run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
expect_rc "mount: ro retry also fails -> its exit code (14)" 14 $RC

: > "$W/ntfs3g.log"; printf '14\n' > "$W/rcseq"
run mount_ntfs4mac -o ro /dev/disk9s2 "$W/mnt"
expect_rc "mount: already ro -> no retry, exit 14" 14 $RC
[ "$(wc -l < "$W/ntfs3g.log" | tr -d ' ')" = 1 ] && ok "mount: single call when ro" || bad "single call"

: > "$W/ntfs3g.log"; printf '11\n0\n' > "$W/rcseq"
run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
expect_rc "mount: exit 11 -> retried without big_writes" 0 $RC
expect_not "mount: second call without big_writes" "$(sed -n 2p "$W/ntfs3g.log")" "big_writes"

: > "$W/ntfs3g.log"; printf '16\n' > "$W/rcseq"
run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
expect_rc "mount: exit 16 (locked) -> passed through" 16 $RC
[ "$(wc -l < "$W/ntfs3g.log" | tr -d ' ')" = 1 ] && ok "mount: no retry on 16" || bad "no retry 16"

: > "$W/ntfs3g.log"; : > "$W/rcseq"
printf 'Falling back to read-only mount because the NTFS partition is in an\nunsafe state. Please resume and shutdown Windows fully.\n' > "$W/stderr"
run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
expect_rc "mount: ntfs-3g's own ro fallback (exit 0)" 0 $RC
expect_has "mount: fallback message logged" "$ERR" "ntfs-3g: Falling back to read-only"
expect_has "mount: reported read-only" "$ERR" "(read-only)"
rm -f "$W/stderr"

: > "$W/rcseq"
NTFS4MAC_MACFUSE_FS="$W/nonexistent" run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
expect_rc "mount: macFUSE missing -> exit 1" 1 $RC
expect_has "mount: macFUSE hint" "$ERR" "https://macfuse.github.io"
run mount_ntfs4mac /dev/disk9s2 "$W/no-such-dir"
expect_rc "mount: missing mount point -> 1" 1 $RC
run mount_ntfs4mac /dev/disk9s2
expect_rc "mount: usage -> 64" 64 $RC
if [ "$(id -u)" = 0 ]; then
    NTFS4MAC_ALLOW_NONROOT=0 run mount_ntfs4mac /dev/disk9s2 "$W/mnt"
    expect_rc "mount: as root (no non-root guard)" 0 $RC
fi

# --- real NTFS image ----------------------------------------------------------
if [ $REAL = 1 ]; then
    mkimg disk9s3
    "$W/bin/mkntfs" -q -F -f -L "Data, Ünï" "$W/dev/disk9s3" >/dev/null 2>&1
    run ntfs4mac.util -p disk9s3 removable readonly
    expect_rc "real: probe -> 255" 255 $RC
    # ntfs-3g built with nfconv (macOS) returns names in NFD, elsewhere NFC.
    LBL_NFC=$'Data, \xc3\x9cn\xc3\xaf'
    LBL_NFD=$'Data, U\xcc\x88ni\xcc\x88'
    ESC_NFC=$'Data\\, \xc3\x9cn\xc3\xaf'      # mount_ntfs4mac escapes "," as "\,"
    ESC_NFD=$'Data\\, U\xcc\x88ni\xcc\x88'
    case "$OUT" in "$LBL_NFC"|"$LBL_NFD") ok "real: label via ntfslabel (UTF-8)" ;; *) bad "real label" "got '$OUT'" ;; esac
    : > "$W/ntfs3g.log"
    run mount_ntfs4mac /dev/disk9s3 "$W/mnt"
    case "$(cat "$W/ntfs3g.log")" in
        *"volname=$ESC_NFC,"*|*"volname=$ESC_NFD,"*) ok "real: volname escaped" ;;
        *) bad "real: volname escaped" "in: $(cat "$W/ntfs3g.log")" ;;
    esac

    run fsck_ntfs4mac -q /dev/rdisk9s3
    expect_rc "real: fsck -q on fresh volume -> 0 (clean)" 0 $RC
    run fsck_ntfs4mac -n /dev/rdisk9s3
    expect_rc "real: fsck -n -> 0" 0 $RC
    "$W/bin/ntfsfix" "$W/dev/disk9s3" >/dev/null 2>&1   # plain ntfsfix SETS the dirty flag
    run fsck_ntfs4mac -q /dev/rdisk9s3
    expect_rc "real: fsck -q on dirty volume -> 3" 3 $RC
    run fsck_ntfs4mac -y -X /dev/rdisk9s3
    expect_rc "real: fsck -y -X -> 0" 0 $RC
    run fsck_ntfs4mac -q /dev/rdisk9s3
    expect_rc "real: fsck -q after -y -> 0 (dirty cleared)" 0 $RC
    run fsck_ntfs4mac -n /dev/rdisk9s1
    expect_rc "real: fsck -n on non-NTFS -> 8" 8 $RC
    run fsck_ntfs4mac -q /dev/rdisk9s1
    expect_rc "real: fsck -q on non-NTFS -> 3" 3 $RC
    run fsck_ntfs4mac
    expect_rc "fsck: usage -> 64" 64 $RC

    # 4 KiB clusters and 512-byte clusters change the MFT/record geometry.
    for cs in 512 65536; do
        mkimg disk9s4
        "$W/bin/mkntfs" -q -F -f -c $cs "$W/dev/disk9s4" >/dev/null 2>&1
        "$W/bin/ntfsfix" "$W/dev/disk9s4" >/dev/null 2>&1
        run fsck_ntfs4mac -q disk9s4
        expect_rc "real: dirty flag read with ${cs}-byte clusters" 3 $RC
    done

    # newfs: real mkntfs on an image
    mkimg disk9s5
    run newfs_ntfs4mac -v "Fresh Vol" -c 4096 -J /dev/rdisk9s5
    expect_rc "real: newfs -> 0" 0 $RC
    expect_has "newfs: mkntfs args" "$ERR" "mkntfs --force --fast --label Fresh Vol --cluster-size 4096 $W/dev/disk9s5"
    run ntfs4mac.util -p disk9s5 removable readonly
    [ "$OUT" = "Fresh Vol" ] && ok "real: newfs label readable" || bad "newfs label" "$OUT"
    run fsck_ntfs4mac -q disk9s5
    expect_rc "real: newfs volume clean" 0 $RC
else
    skip "real ntfsprogs not installed (apt install ntfs-3g): probe/label/fsck/newfs on a real image"
fi

# --- newfs argument handling (stub mkntfs) ----------------------------------
mkdir -p "$W/bin2"
cp "$W/bin/ntfs-3g" "$W/bin2/"
cat > "$W/bin2/mkntfs" <<EOF
#!/bin/sh
printf 'MKNTFS %s\n' "\$*" >> "$W/mkntfs.log"
exit \${MKNTFS_RC:-0}
EOF
chmod 755 "$W/bin2/mkntfs"
: > "$W/mkntfs.log"
NTFS4MAC_BIN_DIR="$W/bin2" run newfs_ntfs4mac -L x -f -C -p 2048 disk9s5
L=$(cat "$W/mkntfs.log")
expect_has "newfs: full format, compression, partition start" "$L" "MKNTFS --force --label x --enable-compression --partition-start 2048 --heads 255 --sectors-per-track 63 $W/dev/disk9s5"
: > "$W/mkntfs.log"
NTFS4MAC_BIN_DIR="$W/bin2" run newfs_ntfs4mac -c 3000 disk9s5
expect_rc "newfs: bad cluster size -> 64" 64 $RC
NTFS4MAC_BIN_DIR="$W/bin2" run newfs_ntfs4mac
expect_rc "newfs: usage -> 64" 64 $RC
NTFS4MAC_BIN_DIR="$W/bin2" MKNTFS_RC=1 run newfs_ntfs4mac disk9s5
expect_rc "newfs: mkntfs failure propagated" 1 $RC

echo
echo "passed: $PASS  failed: $FAIL  skipped: $SKIP"
[ $FAIL = 0 ]
