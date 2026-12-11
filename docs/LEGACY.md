# NTFS4Mac Legacy — macOS 12 – 15 (macFUSE + ntfs-3g)

by Vahid Zekic · GPL-2.0-or-later

## What and why

NTFS4Mac is built on Apple's **FSKit**, which first shipped in macOS 15.4.
On older systems the regular installer refuses to install, because there is
nothing for it to plug into (a user on macOS Ventura 13.7.8 reported exactly
that).

**NTFS4Mac Legacy** covers **macOS 12 Monterey, 13 Ventura, 14 Sonoma and
15 Sequoia** with the classic approach used by NTFS-3G for Mac, Tuxera NTFS
and similar tools:

```
Finder / Disk Utility / diskutil
        │
diskarbitrationd ── ntfs4mac.util -p ──► recognises NTFS (FSProbeOrder before Apple's ntfs.fs)
        │           fsck_ntfs4mac -q / -y
        │  /sbin/mount -t ntfs4mac ...
        ▼
mount_ntfs4mac ──► ntfs-3g (upstream 2022.10.3, libntfs-3g linked statically)
                        │ libfuse 2 (/usr/local/lib/libfuse.2.dylib, from macFUSE)
                        ▼
                    macFUSE kernel extension ──► /Volumes/<label>
storagekitd (Disk Utility Erase) ──► newfs_ntfs4mac ──► mkntfs
```

It installs one thing, `/Library/Filesystems/ntfs4mac.fs`
(`com.vahidzekic.ntfs4mac.fs.legacy`, package id
`com.vahidzekic.ntfs4mac.legacy.pkg`). There is no app. The bundle contains:

| File (Contents/Resources) | Role |
|---|---|
| `ntfs4mac.util` | Disk Arbitration probe (`-p`: label, `-k`: UUID) |
| `mount_ntfs4mac` | mount helper, runs ntfs-3g with macFUSE options |
| `newfs_ntfs4mac` | format helper for Disk Utility / `diskutil eraseVolume`, runs mkntfs |
| `fsck_ntfs4mac` | quick check / First Aid, runs ntfsfix |
| `ntfs4mac-lib.sh` | shared shell code (sourced) |
| `ntfs-3g`, `mkntfs`, `ntfsfix`, `ntfslabel` | upstream ntfs-3g tools, universal, macOS 12.0+ |
| `Licenses/` | NTFS4Mac and ntfs-3g licenses, ntfs-3g BUILDINFO |

The helpers are POSIX `sh` scripts; tests: `Tests/legacy/run-tests.sh`.

## Requirements

- macOS **12 – 15**, Intel or Apple Silicon. On macOS 26 and later use the
  regular NTFS4Mac installer (the Legacy installer refuses 26+). On 15.4–15.x
  both installers install, but only Legacy mounts read-write there, because
  FSKit read-write mounting does not work on macOS 15 (see CHANGELOG 0.1.1).
- **macFUSE**. The release installer carries macFUSE's official, unmodified
  `Install macFUSE.pkg` and installs it from its preinstall script when
  `/Library/Filesystems/macfuse.fs` or `/usr/local/lib/libfuse.2.dylib` is
  missing (an existing macFUSE is left alone). Before installing it, the
  script checks that the pkg is Apple-signed by macFUSE's developer
  (team `3T5GSNBU6W`). macFUSE's license (BSD-style) allows redistributing
  the binary with free software; its clause 4 only forbids bundling with,
  or automated download/installation by, **commercial** software without
  permission. NTFS4Mac is free (GPL), so this is allowed; if NTFS4Mac is ever
  sold, ask macFUSE's author for permission or build with
  `--without-macfuse`. The macFUSE license text is shown in the installer
  and shipped in `Contents/Resources/Licenses/macFUSE-LICENSE.txt`.
  An installer built with `--without-macfuse` stops instead when macFUSE is
  missing (the previous behaviour).
- An administrator account.

## 1. Install NTFS4Mac Legacy (and macFUSE)

1. Download `NTFS4Mac-Legacy-<version>.pkg` from the
   [Releases](https://github.com/vahidzekic/ntfs4mac/releases) page and open
   it. If macFUSE is missing, it is installed first. (If you previously
   installed an older NTFS4Mac bundle, it is replaced.)
2. Or from Terminal: `sudo installer -pkg NTFS4Mac-Legacy-<version>.pkg -target /`
3. Verify: `diskutil listFilesystems | grep NTFS4Mac` should print a
   `NTFS4Mac   NTFS` line.

## 2. Allow macFUSE's system extension (once)

No installer can do this for you: macOS asks the user. Until it is done,
NTFS disks mount read-only with Apple's driver.

1. Allow the kernel extension:

   **Intel Macs**
   1. System Settings › **Privacy & Security** (macOS 12: System
      Preferences › Security & Privacy › General).
   2. Next to "System software from developer 'Benjamin Fleischer' was
      blocked from loading", click **Allow** and enter your password.
   3. Restart.

   **Apple Silicon Macs** (M1/M2/M3/M4) — third-party kernel extensions
   need *Reduced Security*:
   1. Shut down. Press and hold the power button until "Loading startup
      options" appears. Click **Options** › Continue.
   2. Menu **Utilities** › **Startup Security Utility**. Select the startup
      disk › **Security Policy…**.
   3. Choose **Reduced Security** and tick **"Allow user management of
      kernel extensions from identified developers"**. OK, enter your
      password, restart.
   4. Connect an NTFS disk (this loads macFUSE once), then System Settings ›
      **Privacy & Security** › "System software from developer 'Benjamin
      Fleischer' was blocked" › **Allow**.
   5. Restart again.

   Check: `kmutil showloaded | grep -i macfuse` (after a FUSE volume has been
   mounted at least once) or `systemextensionsctl list`.

## 3. Use it

- **Read/write:** connect an NTFS disk (or unplug and reconnect one that was
  already mounted by Apple's read-only driver). It appears in Finder under
  `/Volumes/<label>`, writable.
- **Format:** Disk Utility › select the disk (View › Show All Devices to
  erase the whole disk) › **Erase** › Format **NTFS** › Erase.
  Terminal: `diskutil eraseVolume NTFS4Mac "My Disk" disk4s2` or
  `diskutil eraseDisk NTFS4Mac "My Disk" GPT disk4`.
- **First Aid** in Disk Utility runs `fsck_ntfs4mac -y` (ntfsfix).
- **Manual mount:**
  `sudo mkdir -p /Volumes/NTFS && sudo mount -t ntfs4mac /dev/disk4s1 /Volumes/NTFS`
  (extra ntfs-3g options with `-o`, see below).
- **Eject** before unplugging, as with any disk: NTFS has no journal replay
  on macOS, an unplugged disk is left "unclean" for Windows.

### Mount options

`mount_ntfs4mac` always passes:

| Option | Meaning |
|---|---|
| `local` | macFUSE: show as a local disk in Finder |
| `volname=<label>` | macFUSE: Finder name (NTFS label, else the mount point name) |
| `allow_other`, `defer_permissions` | macFUSE: every user may access; permission checks left to ntfs-3g |
| `negative_vncache`, `auto_cache` | macFUSE: cache lookups / file data |
| `noatime` | ntfs-3g: no access-time updates |
| `windows_names` | ntfs-3g: refuse names Windows cannot use (`:"*?<>|`, trailing dot/space, CON, NUL, …) |
| `streams_interface=openxattr` | ntfs-3g: extended attributes (Finder tags, resource forks) stored as NTFS named streams |
| `inherit` | ntfs-3g: new files inherit the parent's Windows ACL |
| `uid=`, `gid=` | ntfs-3g: owner shown for all files: the console user (99 "unknown" at the login window) |
| `big_writes` | ntfs-3g: larger write requests (dropped automatically if the build rejects it) |

We deliberately **do not** use macFUSE's `auto_xattr`: it makes the kernel
store extended attributes in `._` AppleDouble files and bypasses ntfs-3g's
own xattr support. The option set follows gromgit/homebrew-fuse's
`mount_ntfs`.

From Disk Arbitration / mount(8) we translate `rdonly`/`ro` → `ro`, pass
`nobrowse nodev nosuid noexec sync atime relatime noappledouble noapplexattr`,
and drop `noowners force update nofollow` and unknown options. These
ntfs-3g options are passed through when given with `-o` (e.g. in
`/etc/fstab`): `uid= gid= umask= fmask= dmask= locale= hide_hid_files
hide_dot_files show_sys_files remove_hiberfile recover norecover compression
nocompression silent streams_interface= user_xattr nfconv nonfconv debug`.

### Hibernated (Fast Startup) and unclean volumes

- If Windows was **hibernated or used Fast Startup**, ntfs-3g itself falls
  back to a read-only mount ("Falling back to read-only mount because the
  NTFS partition is in an unsafe state") and exits 0. `mount_ntfs4mac` logs
  that. Shut Windows down fully (Shift + Shut down) or disable Fast Startup
  (`powercfg /h off`) to get write access.
- An **unclean `$LogFile`** (disk unplugged without ejecting) is reset by
  ntfs-3g (default `recover`) and mounted read-write.
- If ntfs-3g still exits 14 (hibernated, e.g. with `remove_hiberfile`) or
  15 (unclean, with `norecover`), `mount_ntfs4mac` retries read-only.

### Check and repair

| Call | What runs | Result |
|---|---|---|
| `fsck_ntfs4mac -q` (Disk Arbitration, before every mount) | reads the NTFS dirty flag from `$Volume` | 0 clean, 3 dirty |
| `fsck_ntfs4mac -n` (verify) | `ntfsfix --no-action` | 0 ok, 8 problems |
| `fsck_ntfs4mac -y` (repair; Disk Arbitration when `-q` said dirty; First Aid) | `ntfsfix --clear-dirty` | 0 ok, 8 failed |

**ntfsfix is not chkdsk.** It repairs the `$MFTMirr`, the backup boot
sector and `$UpCase`, resets the journal and clears the dirty flag so the
volume can be mounted. Clearing the dirty flag also cancels the `chkdsk`
Windows would otherwise run at the next boot. After any real problem, run
`chkdsk X: /f` on Windows.

## Limitations

- **Speed:** every request goes kernel → macFUSE → ntfs-3g (user space) and
  back. Large sequential copies are usually fine; many small files are
  noticeably slower than Apple's native file systems.
- **Apple Silicon security trade-off:** macFUSE (kernel extension variant)
  needs Reduced Security with user-managed kernel extensions. That lowers
  the boot security policy of the whole Mac. macOS 15.4+ with the FSKit
  build of NTFS4Mac needs none of that.
- **No NTFS4Mac app** and no status UI; logs go to the unified log.
- Disk images attached by a normal user (`hdiutil attach` without `sudo`)
  have a user-owned device node. Disk Arbitration then runs `mount` as that
  user, and ntfs-3g refuses to mount block devices without root, so
  `ntfs4mac.util` hands such volumes to Apple's read-only driver. Attach
  test images with `sudo hdiutil attach`.
- Windows features not supported by ntfs-3g: EFS-encrypted files are not
  readable, Windows ACLs are not mapped to macOS users (all files are owned
  by the console user), no `chkdsk`.
- When macFUSE is missing (or uninstalled later), NTFS volumes simply mount
  read-only with Apple's driver, and formatting still works (mkntfs does not
  need macFUSE).

## Troubleshooting

| Symptom | Fix |
|---|---|
| Installer: "Install macFUSE first" | Only from an installer built with `--without-macfuse`: install macFUSE, allow its extension, restart, reopen the installer. |
| Installer fails at "Running package scripts" | The bundled macFUSE could not be installed. `log show --last 15m --predicate 'eventMessage CONTAINS "ntfs4mac"'` and `/var/log/install.log` say why; install macFUSE from <https://macfuse.github.io> and run the installer again. |
| Installer: "This software cannot be installed on this computer" | You are on macOS 26+ (use the regular NTFS4Mac installer) or older than 12.0. |
| Disk mounts **read-only** | `mount | grep /Volumes/<name>`: `(ntfs, …, read-only)` = Apple's driver (macFUSE missing/not allowed, user-owned device, or mount failed — see the log); `(macfuse, …, read-only)` = ntfs-3g chose read-only (hibernated Windows). |
| Disk does not mount at all | `log show --last 10m --predicate 'eventMessage CONTAINS "ntfs4mac" OR process == "diskarbitrationd"'`. A "macFUSE error (exit 21)" means the macFUSE extension is not loaded: allow it and restart. |
| "Error: the volume is already mounted" (exit 16) | Unmount it first: `diskutil unmount disk4s1`. |
| Disk Utility has no NTFS format | `diskutil listFilesystems`; if missing: `sudo touch /Library/Filesystems; sudo killall storagekitd`, reopen Disk Utility. |
| Apple's driver still wins | `sudo diskutil unmount disk4s1 && sudo diskutil mount disk4s1`, or `sudo killall diskarbitrationd` (it restarts) and reconnect. |

Manual mount with full output:

```sh
sudo /Library/Filesystems/ntfs4mac.fs/Contents/Resources/mount_ntfs4mac -o debug /dev/disk4s1 /tmp/ntfs
sudo /Library/Filesystems/ntfs4mac.fs/Contents/Resources/ntfs4mac.util -p disk4s1 removable readonly; echo "exit $?"   # 255 = recognised
```

Logs:

```sh
log show --last 30m --info --predicate 'eventMessage CONTAINS "ntfs4mac" OR process == "ntfs-3g" OR process == "diskarbitrationd"'
```

Uninstall: `scripts/uninstall.sh` (or `sudo rm -rf /Library/Filesystems/ntfs4mac.fs && sudo pkgutil --forget com.vahidzekic.ntfs4mac.legacy.pkg`).
macFUSE stays installed.

## Building and releasing

On a Mac with Xcode command-line tools and macFUSE installed (the build
links against macFUSE's headers and libfuse):

```sh
xcode-select --install
brew install autoconf automake libtool pkg-config
brew install --cask macfuse            # build dependency only; never shipped

scripts/build-ntfs3g-legacy.sh         # -> ThirdParty/ntfs-3g-legacy/{bin/*,*.tgz,BUILDINFO,COPYING*}

# local / VM test build (ad-hoc signed)
VERSION=0.2.0 scripts/make-legacy-release.sh

# public release: Developer ID + notarization (same credentials as docs/RELEASING.md)
VERSION=0.2.0 DEVELOPMENT_TEAM=MW256GPMA4 \
DEVELOPER_ID_INSTALLER="Developer ID Installer: Your Name (MW256GPMA4)" \
NOTARY_PROFILE=ntfs4mac-notary \
scripts/make-legacy-release.sh --signing developer-id
```

Output in `build/release-legacy/`: `NTFS4Mac-Legacy-<version>.pkg`, the
ntfs-3g source tarball (GPL), `SHA256SUMS`. Every Mach-O binary is signed
with hardened runtime and a timestamp; `ntfs-3g` additionally gets
`packaging/legacy/helpers.entitlements`
(`com.apple.security.cs.disable-library-validation`), because it loads
macFUSE's libfuse, which is signed by a different team. The script prints
the `gh release upload` command at the end.

Host tests (Linux or macOS; real ntfsprogs optional, e.g. `apt install ntfs-3g`):

```sh
Tests/legacy/run-tests.sh
```

## Automated tests (CI)

`.github/workflows/legacy.yml` runs `scripts/ci-legacy.sh` on GitHub's
`macos-15` (Apple Silicon) and `macos-15-intel` runners on every push that
touches the Legacy files. It installs macFUSE, builds universal ntfs-3g,
runs `Tests/legacy/run-tests.sh`, builds and installs the package, checks
that `diskutil listFilesystems` shows NTFS4Mac, formats a RAM disk with
`diskutil eraseDisk NTFS4Mac`, and exercises the probe, fsck and newfs
helpers. Hosted runners cannot approve the macFUSE kernel extension, so the
mount step only checks that `mount_ntfs4mac` fails cleanly (exit 21) instead
of reporting success. A real read-write mount, and macOS 12–14 (GitHub no
longer offers those runners), must be tested in a VM or on a Mac as below.
The full log of each run is pushed to the `ci-logs/<runner>` branches.

## Testing in a VM

Kernel extensions are the hard part. Recommended setups:

### Intel Mac host (works end to end)

1. Get a Ventura installer:
   ```sh
   softwareupdate --list-full-installers
   softwareupdate --fetch-full-installer --full-installer-version 13.7.8
   ```
   (If 13.7.8 is not offered any more, take the newest 13.x listed.)
2. Make an ISO for the VM:
   ```sh
   hdiutil create -o /tmp/Ventura -size 16g -layout SPUD -fs HFS+J
   hdiutil attach /tmp/Ventura.dmg -noverify -mountpoint /Volumes/install_build
   sudo "/Applications/Install macOS Ventura.app/Contents/Resources/createinstallmedia" --volume /Volumes/install_build --nointeraction
   hdiutil detach "/Volumes/Install macOS Ventura"
   hdiutil convert /tmp/Ventura.dmg -format UDTO -o ~/Desktop/Ventura.cdr && mv ~/Desktop/Ventura.cdr ~/Desktop/Ventura.iso
   ```
3. Create a macOS 13 VM in **VMware Fusion** (free for personal use; choose
   "Install from disc or image" with the ISO), or Parallels / UTM (UTM on
   Intel emulates/virtualises x86 macOS only with extra setup — Fusion is the
   simplest). Give it ≥ 4 GB RAM and 60 GB disk.
4. In the VM: install macFUSE, Allow it in Privacy & Security, restart.
5. Copy `NTFS4Mac-Legacy-<version>.pkg` into the VM (shared folder or drag &
   drop) and install it.
6. Make an NTFS test disk inside the VM (attach as **root**, see
   Limitations):
   ```sh
   hdiutil create -size 1g -layout GPTSPUD -fs "MS-DOS FAT32" -volname T ~/ntfs-test   # any layout with a partition
   sudo hdiutil attach ~/ntfs-test.dmg            # note /dev/diskN, /dev/diskNs1
   sudo diskutil eraseVolume NTFS4Mac NTFSTEST diskNs1     # same as Disk Utility › Erase › NTFS
   diskutil info diskNs1 | grep -E "Type \(Bundle\)|Mounted|Read-Only"
   mount | grep NTFSTEST                          # expect: (macfuse, local, ...)
   ```
   Or add a second virtual disk in the VM settings and erase it as NTFS in
   Disk Utility, or pass through a real USB disk formatted on Windows.
7. Test: copy files in Finder, rename, delete, create folders, Finder tags,
   `xattr -w test 1 /Volumes/NTFSTEST/file`, eject and re-attach, First Aid
   in Disk Utility, Erase › NTFS again.
8. Logs:
   ```sh
   log show --last 15m --info --predicate 'process == "ntfs-3g" OR sender == "ntfs4mac" OR eventMessage CONTAINS "ntfs4mac"'
   ```
   (Messages from the shell helpers are sent with `logger -t ntfs4mac`;
   their process is `logger`, so the `eventMessage CONTAINS` clause is the
   one that matches them.)
9. Hibernation test: an NTFS disk from a Windows VM/PC shut down with Fast
   Startup on must mount read-only, with "Falling back to read-only" in the
   log.

### Apple Silicon host

UTM, Tart or Parallels can run a macOS 13 guest (Apple's Virtualization
framework, `UTM › New › Virtualize › macOS` with a Ventura IPSW). That is
enough to test **installing, probing and formatting** (mkntfs needs no
macFUSE). Mounting read-write **may not work**: the guest would need Reduced
Security and a loadable third-party kernel extension, which Apple's
virtualization framework generally does not support for macOS guests. Test
mounting on an Intel Mac (VM or real) or on real Apple Silicon hardware with
Reduced Security.

## Sources and verification status

Verified against source code:

- `<sys/loadable_fs.h>` (apple-oss-distributions/xnu): `FSUR_RECOGNIZED -1`,
  `FSUR_UNRECOGNIZED -2`, `FSUR_IO_SUCCESS -3`, `FSUR_IO_FAIL -4`,
  `FSUR_IO_UNCLEAN -5`, `FSUR_INVAL -6`. diskarbitrationd's DACommand.c casts
  the exit status to `char`, so the tools exit 255 / 254 / 253 / 252 / 250.
- DiskArbitration (apple-oss-distributions/DiskArbitration, current main):
  probes run as root as `<FSProbeExecutable> -p <diskNsM> removable readonly`,
  then `-k <diskNsM>` (UUID; must print a 36-character UUID and exit
  FSUR_IO_SUCCESS), then `<FSRepairExecutable> -q /dev/rdiskNsM`; repairs are
  `-y [-X] /dev/rdiskNsM`; candidates are sorted by `FSProbeOrder`; a failed
  repair remounts with `force,rdonly`; mounts run
  `/sbin/mount -t <bundle name> -k -o nodev,noowners,nosuid[,rdonly][,nobrowse] /dev/diskNsM <mountpoint>`
  as the disk's owner uid (root unless the media has an `owner-uid`); a bundle
  whose first `FSImplementation` entry is `UserFS` is mounted through UserFS
  instead of mount(8), so the Legacy bundle has no `FSImplementation`;
  the file-system list is re-read when the mtime of `/Library/Filesystems`
  changes (postinstall touches it).
- mount(8) (apple-oss-distributions/diskdev_cmds): finds
  `/Library/Filesystems/<type>.fs/Contents/Resources/mount_<type>` and passes
  each option as a separate `-o`.
- msdosfs.fs Info.plist (apple-oss-distributions/msdosfs): FSMediaTypes
  layout (Content Hint / Leaf / Whole, FSProbeArguments `-p`).
- ntfs-3g 2022.10.3 source: exit codes (`volume.h`: 11 syntax, 12 not NTFS,
  13 corrupt, 14 hibernated, 15 unclean, 16 locked, 17 RAID, 18 unknown,
  19 no privilege, 20 out of memory, 21 FUSE error, 22 insecure); default
  `recover` and the read-only fallback (`NTFS_MNT_MAY_RDONLY`); unknown
  options are forwarded to FUSE; it adds `allow_other` itself; non-root users
  cannot mount block devices with external libfuse; plain `ntfsfix` *sets*
  the dirty flag, `ntfsfix -d` clears it; `ntfslabel` prints UTF-8.

Not verified on a real Mac yet (please report results):

- Apple's ntfs.fs probe orders (1000 / 2000 / 4000) on macOS 12–15.3 —
  taken from the task brief; our 500 / 1500 / 3500 must stay below them.
- macFUSE option behaviour on macOS 12–15.3 with macFUSE 4.x/5.x
  (`local`, `volname`, `defer_permissions`, `negative_vncache`,
  `auto_cache`, `nobrowse`, and that `nodev`/`nosuid`/`noexec` are accepted);
  whether `FUSE_CAP_BIG_WRITES` exists in macFUSE's headers (if not, the
  helper retries without `big_writes`); `/usr/local/lib/libfuse.2.dylib` in
  macFUSE 5.
- That ntfs-3g has finished mounting when it exits, or within the 15 s that
  `mount_ntfs4mac` waits (`NTFS4MAC_MOUNT_WAIT`).
- That user-attached disk images carry `owner-uid` (and therefore a
  user-owned `/dev/disk*` node) while ordinary USB disks stay `root:operator`.
- `diskutil info` output line "Partition Offset: … (N 512-Byte-Device-Blocks)",
  used for mkntfs `--partition-start`.
- The arguments storagekitd passes to `newfs_ntfs4mac` on macOS 12–15.3
  (assumed `-v <name> <device>`; unknown newfs flags are ignored).
- Installer JavaScript `system.files.fileExistsAtPath` and
  `<os-version min="12.0" before="15.4"/>` (documented in Apple's
  Distribution XML / Installer JS reference; not run yet).
- Running ntfs-3g tools on `/dev/rdisk*` is avoided on purpose (raw devices
  need aligned I/O, libntfs-3g's unix device layer does not guarantee it),
  so all ntfs-3g tools get `/dev/disk*`.
