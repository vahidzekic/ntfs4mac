#!/bin/bash
# uninstall.sh — remove NTFS4Mac: the FSKit variant (app, FSKit extension and
# file-system bundle) and/or the Legacy variant (macFUSE + ntfs-3g
# file-system bundle). macFUSE itself is not touched.
# Unmount any NTFS4Mac volumes first.
set -euo pipefail

FS=/Library/Filesystems/ntfs4mac.fs
APP=/Applications/NTFS4Mac.app

busy=0
if mount | grep -E "\(ntfs.*fskit" >/dev/null; then
    echo "Unmount NTFS volumes mounted through NTFS4Mac first:" >&2
    mount | grep -E "\(ntfs.*fskit" >&2
    busy=1
fi
# Legacy: ntfs-3g volumes show up as macfuse mounts whose source is a disk.
if mount | grep -E "^/dev/disk[0-9s]+ on .*\((macfuse|osxfuse)" >/dev/null; then
    echo "Unmount NTFS volumes mounted through NTFS4Mac Legacy (ntfs-3g / macFUSE) first:" >&2
    mount | grep -E "^/dev/disk[0-9s]+ on .*\((macfuse|osxfuse)" >&2
    busy=1
fi
[[ $busy == 0 ]] || exit 1

legacy=0
if pkgutil --pkg-info com.vahidzekic.ntfs4mac.legacy.pkg >/dev/null 2>&1 \
   || [[ -x "$FS/Contents/Resources/ntfs-3g" ]]; then
    legacy=1
fi

# FSKit variant
if [[ -d "$APP" ]]; then
    pluginkit -r "$APP/Contents/Extensions/NTFSExtension.appex" 2>/dev/null || true
fi
sudo rm -rf "$APP" "$FS"
sudo pkgutil --forget com.vahidzekic.ntfs4mac.pkg >/dev/null 2>&1 || true
# Legacy variant
sudo pkgutil --forget com.vahidzekic.ntfs4mac.legacy.pkg >/dev/null 2>&1 || true

sudo touch /Library/Filesystems     # make diskarbitrationd re-read its file-system list
sudo killall storagekitd 2>/dev/null || true
killall fskit_agent 2>/dev/null || true
if [[ $legacy == 1 ]]; then
    echo "NTFS4Mac Legacy removed. macFUSE is still installed; remove it with its own uninstaller if you no longer need it."
else
    echo "NTFS4Mac removed."
fi
