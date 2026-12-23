# ArchiveX product requirements carried forward

This document records the complete agreed direction. It is a requirements list, not a claim that every item is already implemented.

## Product and platform
- App name: ArchiveX.
- Native SwiftUI iPhone app; no website wrapper.
- Built and packaged with GitHub Actions on a hosted macOS runner.
- File extraction, compression, conversion, inspection, and analysis run on the iPhone.
- No cloud/server file processing and no upload of user files for operations.
- Core local operations should work offline.
- Use Apple's Files document picker for importing and Files/share interfaces for exporting.
- Preserve original input files.

## Navigation and appearance
- Five sections: Home, Extract, Compress, Formats, Settings.
- Liquid Glass for navigation and interactive surfaces where available, with material fallback on earlier iOS.
- Dark mode as the default design direction, with System and Light choices.
- Use glass selectively rather than placing it behind every background.
- Settings must allow interface customization:
  - System / Light / Dark appearance.
  - Liquid Glass on/off.
  - Compact layout.
  - Accent color presets.
  - Custom RGB red/green/blue sliders.
  - Haptics preference.
  - Detailed file analysis preference.
  - Reset settings.
- Default accent stays the standard blue unless changed by the user.

## File analyzer
On import, analyze the actual file rather than trusting only its extension:
- Identify file type from signatures where possible.
- Report confidence (signature verified vs extension-only).
- Display extraction, compression, conversion, and inspection capabilities as they become implemented.
- Distinguish Available, Conditional, Inspect only, Planned, and Unavailable.
- Explain why an operation is unavailable.
- Detect extension/signature mismatch, corruption, password protection, split archives, missing companion files, unsupported encryption, and low storage when the relevant detector/engine is implemented.
- Never mark an operation available solely because an extension is recognized.

## Extraction and compression
- Select one or multiple files and folders as appropriate.
- Show progress and allow cancellation for long-running operations.
- Export output through Files/share sheet.
- Support password prompts only when the selected engine can actually decrypt that format.
- Optional Keychain storage for user-provided credentials must be opt-in and only connected to supported decryption engines.
- Handle large files with streaming and avoid loading whole archives into memory.
- Keep format-specific engine implementations separate from the UI.

## Requested extraction formats
.zip, .7z, .tar, .gz, .bz2, .xz, .zst, .lz4, .br, .cab, .wim, .squashfs, .deb, .rpm, .dmg, .iso, .vhdx, .qcow2, .vmdk, .cpio, .arj, .lzh, .lha, .uue, .jar, .z, .crx, .tgz, .tbz2, .rar, .bin, .cue, .chd, .pkg, .self, .sprx, .xex, .god, .nsp, .xci, .xvd, .xvc.

## Requested compression formats
.zip, .7z, .tar, .gz, .bz2, .xz, .zst, .lz4, .br, .cab, .wim, .squashfs, .deb, .iso, .cpio, .arj, .uue, .jar, .z, .tgz, .tbz2, .chd, .rar, .dmg.

## Format-specific rules
- ZIP and 7Z passwords are requested only when encryption is detected and the engine supports it.
- DMG and virtual-disk encryption varies by image.
- Nintendo Switch NSP/XCI encryption may require legitimate user-supplied keys; the app must not claim universal decryption.
- PlayStation PKG/SELF/SPRX and Xbox XEX/GOD/XVD/XVC support depends on exact generation, variant, and protection.
- BIN/CUE is often a paired disc-track set, not a normal archive.
- ISO and disk images are not generic compressed archives.
- RAR extraction and RAR creation are separate capabilities. UnRAR extraction code cannot be used to recreate the proprietary RAR compression algorithm. Actual RAR creation requires a separately licensed compressor or a clearly limited alternative; STORE-only RAR packaging must not be advertised as compression.
- No unsupported engine may be represented as working.

## Current build scope
The initial project includes the UI shell, local file import, initial signature recognition, format catalog, and standard unencrypted ZIP extraction/creation using ZIPFoundation. Everything else remains visibly planned or conditional until an iOS-compatible engine is integrated, licensed, and tested on physical hardware.

## 15. Offline-first operation, one opt-in online feature
All archive operations must work entirely offline: no account or login, remote server, cloud processing, subscription verification or remote conversion. All engines are bundled; none are downloaded when an operation starts. No file contents, filenames, passwords or metadata are sent anywhere, and no analytics or telemetry transmit user data. The app must launch and perform every archive operation in Airplane Mode. The single labeled optional online feature is the Downloads tab (Prism-style manager), which only fetches URLs the user pastes in, directly from the origin server; cellular use and completion notifications are off by default. GitHub Actions build-time downloads are not runtime requirements. Acceptance test: install the IPA, enable Airplane Mode, verify all advertised offline features; Downloads alone requires a connection.

## App icon
1024x1024 PNG, no alpha channel, in `Assets.xcassets/AppIcon.appiconset` as a single universal iOS image.
