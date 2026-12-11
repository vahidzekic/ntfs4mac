# Changelog

All notable changes to NTFS4Mac are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project
uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.0] - 2026-12-11

First stable release, with one installer per macOS generation:
`NTFS4Mac-1.0.0.pkg` (FSKit, macOS 26 and later) and
`NTFS4Mac-Legacy-1.0.0.pkg` (macFUSE + ntfs-3g, macOS 12 – 15).

### Changed
- Version 1.0.0 for both variants (app, FSKit extension, Legacy
  file-system bundle and installers). No functional changes since 0.2.0.

### Tested
- Legacy: ntfs-3g build, packaging and helper tests on an Intel Mac
  (macOS 26.6 host), and install of `NTFS4Mac-Legacy` in a macOS 13.7.8
  Ventura VM (VMware Fusion, Intel). GitHub Actions: macOS 15 (Apple
  Silicon and Intel) install / format / probe / fsck checks.
- `Tests/legacy/run-tests.sh` accepts labels in NFD (macOS nfconv) as well
  as NFC, so it passes with real ntfsprogs on macOS.

## [0.2.0] - 2026-12-11

### Added
- **NTFS4Mac Legacy for macOS 12–15** (Monterey, Ventura, Sonoma and
  Sequoia: FSKit does not exist before 15.4, and its read-write mounting does
  not work on macOS 15). A separate installer,
  `NTFS4Mac-Legacy-<version>.pkg`, installs a classic
  `/Library/Filesystems/ntfs4mac.fs` bundle (`com.vahidzekic.ntfs4mac.fs.legacy`)
  with the upstream ntfs-3g 2022.10.3 driver and mkntfs / ntfsfix / ntfslabel,
  and mounts NTFS read-write through **macFUSE**. The installer installs
  macFUSE's official, signature-checked installer when macFUSE is missing
  (`scripts/make-legacy-release.sh` bundles it from `MACFUSE_DMG`,
  `MACFUSE_VERSION`/`MACFUSE_SHA256` or Homebrew's cache;
  `--without-macfuse` builds an installer that requires it instead); the
  user still allows its kernel extension and restarts. Disk Arbitration probes it before Apple's read-only ntfs.fs;
  NTFS volumes fall back to Apple's driver when macFUSE is missing.
  Hibernated (Fast Startup) volumes mount read-only. Formatting from Disk
  Utility (Erase › NTFS) and First Aid (ntfsfix) work too. See
  `docs/LEGACY.md`.
- `scripts/make-legacy-release.sh` (packaging, Developer ID signing with
  hardened runtime, notarization), `packaging/legacy/`, and host-side tests
  for the helpers in `Tests/legacy/run-tests.sh`.

### Changed
- `scripts/uninstall.sh` also removes the Legacy variant.
- The FSKit driver (macOS 26+) is unchanged since 0.1.1.

### Build / CI
- GitHub Actions build and test the Legacy package on macOS 15 (Apple
  Silicon and Intel): helper tests, install, `diskutil eraseDisk NTFS4Mac`,
  probe, fsck and newfs (`.github/workflows/legacy.yml`); a version change
  on main builds the Legacy package and attaches it to a draft release
  (`.github/workflows/release-legacy.yml`).
- ntfs-3g 2022.10.3 turns nfconv off when `--enable-nfconv` is passed, so
  the Legacy build relies on the darwin default.
- `mount_ntfs4mac` reports a FUSE error (21) instead of success when the
  volume never shows up (macFUSE kernel extension not allowed).

## [0.1.1] - 2026-10-09

Universal build (Intel and Apple Silicon), tested on an M4 MacBook Air with
macOS 15.7.

### Fixed
- **Formatting from Disk Utility on macOS 15.** On macOS 15, formatting
  from Disk Utility or `diskutil eraseDisk|eraseVolume NTFS4Mac …` failed
  with "File system formatter failed" (-69832). Disk Utility runs the
  format helper as root, and on macOS 15 `newfs_fskit` rejects requests
  from root (EINVAL) before they reach the module. The `newfs_ntfs4mac`
  and `fsck_ntfs4mac` helpers now run the FSKit tools as the logged-in
  user on macOS 15. macOS 26 is unchanged.

### Known issues
- **macOS 15: read-write mounting does not work.** On macOS 15.7.9,
  `mount -F -t ntfs4mac` fails with "Couldn't communicate with a helper
  application": `fskitd` rejects the `mountVolume:` message sent by Apple's
  own `mount` tool (an XPC interface mismatch inside macOS; the NTFS4Mac
  volume itself activates correctly). Automount picks Apple's built-in
  read-only NTFS driver instead. Formatting works. **Use macOS 26 or later
  for read-write NTFS.**
- On macOS 15 the NTFS4Mac app can show "Not registered with FSKit" even
  when the extension is enabled and working.

## [0.1.0] - 2026-10-09

First public preview, by Vahid Zekic. Tested on an Intel Mac with
macOS 26.5.

### Added
- **FSKit file-system extension** (`com.vahidzekic.ntfs4mac.NTFSExtension`,
  short name `ntfs4mac`) that mounts NTFS volumes read-write in user space,
  without a kernel extension or macFUSE.
- **C bridge over libntfs-3g 2022.10.3**: lookup, directory listing with
  resumable cookies, read/write, create, rename with POSIX replace
  semantics, delete, hard links, symlinks (native Windows and WSL), times,
  file attributes, volume label and statistics.
- **Format as NTFS** with `mkntfs` running inside the extension:
  `newfs_fskit -t ntfs4mac`, quick or full format, label, cluster size,
  compression.
- **Disk Utility integration**: `/Library/Filesystems/ntfs4mac.fs` adds
  **NTFS** to Erase › Format and enables
  `diskutil eraseDisk|eraseVolume NTFS4Mac …`.
- **Check** (`fsck_fskit -t ntfs4mac`): reports dirty and hibernated
  volumes and resets the journal with `-y`.
- **Hibernation and Fast Startup detection**, with an automatic read-only
  fallback.
- **Mount options**: `rdonly`, `remove_hiberfile`, `recover`,
  `show_sys_files`, `ignore_case` / `case_sensitive`, `uid`, `gid`, `fmask`,
  `dmask` and `umask`.
- **Host app NTFS4Mac**: shows whether the extension is enabled and how to
  turn it on, plus an About panel and the GPL notice.
- **App icon**.
- **macOS installer** (`.pkg`) that installs the app and the file-system
  bundle, built by `scripts/make-release.sh` with optional Developer ID
  signing and notarization. `scripts/uninstall.sh` removes everything.
- **Host-side C self-test** (`Tests/bridge`) against disk images: 13064
  checks at 512- and 4096-byte sectors, clean under ASan/UBSan.
- **Documentation**: README, architecture, testing guide, FSKit notes and
  manifest reference, release guide.

### Fixed during bring-up
- **Format failing with EIO.** `newfs_fskit` reported EIO at mkntfs' final
  "Syncing device" step although the volume had been written correctly.
- **Lost log messages.** libntfs-3g and mkntfs messages were sent to
  stderr, which an app extension cannot show. They now go to the unified
  log.
- **Intel builds.** The build failed on Intel Macs; the project is now
  universal.
- **"Open System Settings" button** did nothing from the sandboxed app.
- **Missing app icon.** The asset catalog was left out of the app target.

### Known issues
- No full `chkdsk`. Repair corrupted volumes in Windows.
- Apple's built-in read-only NTFS driver can mount a disk before
  NTFS4Mac does. Unmount the disk and mount it again.
- On macOS 26 the switch in System Settings' **By App** view does not
  work. Use **By Category**.
- Remounting a device immediately after unmounting it can fail with
  EINVAL. Wait a few seconds before trying again.
- No extended attributes or alternate data streams, and no POSIX ownership
  mapping.

[Unreleased]: https://github.com/vahidzekic/ntfs4mac/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/vahidzekic/ntfs4mac/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/vahidzekic/ntfs4mac/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/vahidzekic/ntfs4mac/releases/tag/v0.1.0
