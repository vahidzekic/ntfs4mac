# ntfs4mac-lib.sh — shared helpers for the NTFS4Mac Legacy (macFUSE + ntfs-3g)
# file-system bundle. Sourced (not executed) by ntfs4mac.util, mount_ntfs4mac,
# newfs_ntfs4mac and fsck_ntfs4mac. POSIX sh.
#
# Copyright (C) 2026 Vahid Zekic. GPL-2.0-or-later.
#
# Test hooks (environment, used by Tests/legacy; never set on a real Mac):
#   NTFS4MAC_BIN_DIR      directory with ntfs-3g/mkntfs/ntfsfix/ntfslabel
#                         (default: this bundle's Contents/Resources)
#   NTFS4MAC_DEV_DIR      directory that holds disk*/rdisk* nodes (default /dev)
#   NTFS4MAC_MACFUSE_FS   macFUSE bundle (default /Library/Filesystems/macfuse.fs)
#   NTFS4MAC_LIBFUSE      macFUSE libfuse 2 (default /usr/local/lib/libfuse.2.dylib)
#   NTFS4MAC_NO_SYSLOG=1  do not call logger(1)

# shellcheck shell=sh

N4M_RES=$(cd "$(dirname "$0")" && pwd)
N4M_BIN=${NTFS4MAC_BIN_DIR:-$N4M_RES}
N4M_DEV_DIR=${NTFS4MAC_DEV_DIR:-/dev}
N4M_MACFUSE_FS=${NTFS4MAC_MACFUSE_FS:-/Library/Filesystems/macfuse.fs}
N4M_LIBFUSE=${NTFS4MAC_LIBFUSE:-/usr/local/lib/libfuse.2.dylib}
N4M_TMP=""

# Run with a predictable PATH: Disk Arbitration and storagekitd start helpers
# with a minimal environment.
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

n4m_log() {
    printf '%s: %s\n' "${N4M_TOOL:-ntfs4mac}" "$*" >&2
    if [ "${NTFS4MAC_NO_SYSLOG:-0}" != 1 ] && command -v logger >/dev/null 2>&1; then
        logger -t ntfs4mac -- "${N4M_TOOL:-ntfs4mac}: $*" 2>/dev/null || :
    fi
}

n4m_cleanup() {
    if [ -n "$N4M_TMP" ] && [ -d "$N4M_TMP" ]; then
        rm -rf "$N4M_TMP"
    fi
}

n4m_tmpdir() {
    if [ -z "$N4M_TMP" ]; then
        N4M_TMP=$(mktemp -d "${TMPDIR:-/tmp}/ntfs4mac.XXXXXX") || return 1
        trap n4m_cleanup EXIT
        trap 'n4m_cleanup; exit 130' INT TERM HUP
    fi
}

# n4m_owner PATH -> numeric owner uid (BSD or GNU stat), 0 if unknown.
n4m_owner() {
    # Tests only: pretend the device belongs to this uid.
    if [ -n "${NTFS4MAC_TEST_OWNER:-}" ]; then echo "$NTFS4MAC_TEST_OWNER"; return; fi
    if stat --version >/dev/null 2>&1; then
        stat -c %u "$1" 2>/dev/null || echo 0
    else
        stat -f %u "$1" 2>/dev/null || echo 0
    fi
}

# True when macFUSE (bundle + libfuse 2) is installed.
n4m_macfuse_installed() {
    [ -d "$N4M_MACFUSE_FS" ] && [ -e "$N4M_LIBFUSE" ]
}

# n4m_devname ARG -> "disk4s1" for disk4s1, rdisk4s1, /dev/disk4s1,
# /dev/rdisk4s1. Anything else (an image file, /dev/fd/N) is printed unchanged
# and n4m_is_disk_node returns false for it.
n4m_devname() {
    case "$1" in
        /dev/rdisk*) printf '%s\n' "disk${1#/dev/rdisk}" ;;
        /dev/disk*)  printf '%s\n' "${1#/dev/}" ;;
        rdisk*)      printf '%s\n' "disk${1#rdisk}" ;;
        disk*)       printf '%s\n' "$1" ;;
        "$N4M_DEV_DIR"/rdisk*) printf '%s\n' "disk${1#"$N4M_DEV_DIR"/rdisk}" ;;
        "$N4M_DEV_DIR"/disk*)  printf '%s\n' "${1#"$N4M_DEV_DIR"/}" ;;
        *)           printf '%s\n' "$1" ;;
    esac
}

n4m_is_disk_node() {
    case "$1" in disk[0-9]*) return 0 ;; *) return 1 ;; esac
}

# Block device (/dev/diskNsM). libntfs-3g's unix device layer does unaligned
# I/O, which the raw (character) device rejects, so every ntfs-3g tool gets
# the block device.
n4m_block_dev() {
    n=$(n4m_devname "$1")
    if n4m_is_disk_node "$n"; then printf '%s\n' "$N4M_DEV_DIR/$n"; else printf '%s\n' "$1"; fi
}

# Raw device (/dev/rdiskNsM), used only for our own sector-aligned dd reads.
n4m_raw_dev() {
    n=$(n4m_devname "$1")
    if n4m_is_disk_node "$n"; then printf '%s\n' "$N4M_DEV_DIR/r$n"; else printf '%s\n' "$1"; fi
}

# n4m_read_dev DEV OUTFILE SKIP_4K COUNT_4K — sector-aligned read (4 KiB units
# work on 512e and 4Kn media, raw or block devices, and plain files).
n4m_read_dev() {
    dd if="$1" of="$2" bs=4096 skip="$3" count="$4" 2>/dev/null || return 1
    [ -s "$2" ]
}

# n4m_u8 FILE OFFSET / n4m_le FILE OFFSET LEN -> unsigned little-endian value.
n4m_le() {
    # shellcheck disable=SC2046
    set -- $(od -An -tu1 -v -j "$2" -N "$3" "$1" 2>/dev/null)
    v=0; m=1
    for b in "$@"; do
        v=$((v + b * m)); m=$((m * 256))
    done
    printf '%s\n' "$v"
}

n4m_hex() {
    od -An -tx1 -v -j "$2" -N "$3" "$1" 2>/dev/null | tr -d ' \n'
}

# n4m_is_ntfs_bootsector FILE — OEM ID "NTFS    " at offset 3.
n4m_is_ntfs_bootsector() {
    [ "$(dd if="$1" bs=1 skip=3 count=8 2>/dev/null)" = "NTFS    " ]
}

# n4m_serial FILE -> 16 hex digits of the 64-bit volume serial (boot sector
# offset 0x48, little endian), most significant byte first, upper case.
n4m_serial() {
    h=$(n4m_hex "$1" 72 8)
    [ ${#h} -eq 16 ] || return 1
    out=""
    i=14
    while [ $i -ge 0 ]; do
        out="$out$(printf '%s' "$h" | cut -c$((i + 1))-$((i + 2)))"
        i=$((i - 2))
    done
    printf '%s\n' "$out" | tr 'abcdef' 'ABCDEF'
}

n4m_md5() {
    if command -v md5 >/dev/null 2>&1; then
        md5 -q -s "$1"
    else
        printf '%s' "$1" | md5sum | cut -c1-32
    fi
}

# n4m_uuid_from_serial SERIAL -> stable name-based (version 3 / MD5) UUID.
n4m_uuid_from_serial() {
    h=$(n4m_md5 "ntfs4mac-ntfs-serial:$1" | tr 'abcdef' 'ABCDEF')
    [ ${#h} -eq 32 ] || return 1
    # Version nibble 3; variant bits 10xx.
    v=$(printf '%s' "$h" | cut -c17)
    case "$v" in
        [0-3]) var=8 ;; [4-7]) var=9 ;; [89AB]) var=A ;; *) var=B ;;
    esac
    printf '%s-%s-3%s-%s%s-%s\n' \
        "$(printf '%s' "$h" | cut -c1-8)" \
        "$(printf '%s' "$h" | cut -c9-12)" \
        "$(printf '%s' "$h" | cut -c14-16)" \
        "$var" "$(printf '%s' "$h" | cut -c18-20)" \
        "$(printf '%s' "$h" | cut -c21-32)"
}

# n4m_label BLOCKDEV -> volume label via ntfslabel (read-only), or nothing.
n4m_label() {
    [ -x "$N4M_BIN/ntfslabel" ] || return 1
    l=$("$N4M_BIN/ntfslabel" "$1" 2>/dev/null | tail -n 1) || return 1
    printf '%s\n' "$l"
}

# n4m_volume_dirty RAWDEV — exit 0 if the NTFS dirty flag is set, 1 if it is
# clear, 2 if it could not be determined. Reads $Volume (MFT record 3) and its
# $VOLUME_INFORMATION attribute directly, without mounting.
n4m_volume_dirty() {
    n4m_tmpdir || return 2
    bs_file=$N4M_TMP/boot
    n4m_read_dev "$1" "$bs_file" 0 1 || return 2
    n4m_is_ntfs_bootsector "$bs_file" || return 2
    bps=$(n4m_le "$bs_file" 11 2)
    spc=$(n4m_le "$bs_file" 13 1)
    [ "$bps" -ge 256 ] && [ "$spc" -ge 1 ] || return 2
    if [ "$spc" -gt 128 ]; then
        cs=$((bps * (1 << (256 - spc))))
    else
        cs=$((bps * spc))
    fi
    mft_lcn=$(n4m_le "$bs_file" 48 8)
    cpr=$(n4m_le "$bs_file" 64 1)
    if [ "$cpr" -gt 127 ]; then
        rs=$((1 << (256 - cpr)))
    else
        rs=$((cpr * cs))
    fi
    [ "$rs" -ge 512 ] && [ "$rs" -le 65536 ] || return 2
    off=$((mft_lcn * cs + 3 * rs))
    skip=$((off / 4096))
    inner=$((off % 4096))
    count=$(((inner + rs + 4095) / 4096))
    rec_file=$N4M_TMP/rec
    n4m_read_dev "$1" "$rec_file" "$skip" "$count" || return 2
    # Cut the record out of the aligned buffer.
    dd if="$rec_file" of="$N4M_TMP/vol" bs=1 skip="$inner" count="$rs" 2>/dev/null || return 2
    rec=$N4M_TMP/vol
    [ "$(dd if="$rec" bs=1 count=4 2>/dev/null)" = "FILE" ] || return 2
    usa_ofs=$(n4m_le "$rec" 4 2)
    usa_cnt=$(n4m_le "$rec" 6 2)
    a=$(n4m_le "$rec" 20 2)
    guard=0
    while [ $((a + 8)) -le "$rs" ] && [ $guard -lt 64 ]; do
        guard=$((guard + 1))
        type=$(n4m_le "$rec" "$a" 4)
        [ "$type" -eq 4294967295 ] && return 2        # AT_END
        len=$(n4m_le "$rec" $((a + 4)) 4)
        [ "$len" -ge 16 ] || return 2
        if [ "$type" -eq 112 ]; then                    # $VOLUME_INFORMATION
            [ "$(n4m_le "$rec" $((a + 8)) 1)" -eq 0 ] || return 2   # must be resident
            voff=$(n4m_le "$rec" $((a + 20)) 2)
            fo=$((a + voff + 10))                       # VOLUME_INFORMATION.flags
            lo=$(n4m_fixup_byte "$rec" "$fo" "$usa_ofs" "$usa_cnt")
            [ -n "$lo" ] || return 2
            if [ $((lo % 2)) -eq 1 ]; then return 0; else return 1; fi
        fi
        a=$((a + len))
    done
    return 2
}

# n4m_fixup_byte REC OFFSET USA_OFS USA_CNT -> byte value with the update
# sequence array applied (only the last two bytes of each 512-byte block are
# protected by the fixup).
n4m_fixup_byte() {
    pos=$(($2 % 512))
    blk=$(($2 / 512))
    if [ $pos -ge 510 ] && [ $((blk + 1)) -lt "$4" ]; then
        n4m_le "$1" $(($3 + 2 * (blk + 1) + pos - 510)) 1
    else
        n4m_le "$1" "$2" 1
    fi
}
