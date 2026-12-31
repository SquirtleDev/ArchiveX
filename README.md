# ArchiveX

ArchiveX is a native SwiftUI iPhone app. Imported files are copied into the app's private on-device storage. Extraction and ZIP creation run locally; GitHub Actions is used only to compile and package the iOS app.

## Included in this project

- Seven navigation areas: Home, Extract, Compress, Library, Downloads, Formats, Settings.
- Native SwiftUI interface with Liquid Glass on supported iOS versions and a material fallback on earlier versions.
- System, Light and Dark appearance choices; compact layout; accent presets; custom RGB sliders; haptics and analysis-detail preferences.
- File import through the iOS Files document picker, including folders where the provider supports folder selection. The picker always copies selected files into the app (never opens them in place, which can leave the picker unresponsive on Open); imports land in Documents/Inbox — viewable in Files > On My iPhone > ArchiveX > Inbox — and are imported from there. Settings > About shows the app version and build.
- Signature-aware identification for common archive, package, disk-image and Xbox XDVDFS/XISO headers. A filename extension alone is never described as proof that a file is valid.
- Local extraction through ZIPFoundation, LibArchive, the dedicated Xbox XDVDFS reader, the native ZAR reader, a native TAR reader/writer, and native stream codecs (gzip, XZ, Zstandard, LZ4 frame, Brotli).
- ZIP-family containers extract like ZIP: APK, IPA, JAR/WAR/EAR, EPUB, CBZ, ODT/DOCX/XLSX/PPTX, VSIX, NuGet, wheel, XPI, KMZ, XPS and more. CRX2/CRX3 browser-extension headers are parsed and the embedded ZIP payload extracts (signatures are not verified).
- Password-protected ZIP extraction with the Extract-tab password field: traditional ZipCrypto and WinZip AES-128/192/256 (AE-1/AE-2). RAR/RAR5 extraction runs through the vendored UnRAR engine (RARLAB freeware license, ArchiveX/UnRAR/UNRAR-LICENSE.txt): encrypted headers/data with the Extract-tab password and split/multi-volume sets starting from part 1 with all parts in the same folder. Encrypted 7z is detected and reported; its password engine is not integrated.
- Debian `.deb` packages unpack the outer ar container and recursively extract nested `control.tar.*`/`data.tar.*` members.
- Header inspection for WIM, SquashFS, DMG, VHDX, QCOW2, VMDK, CHD, NSP (PFS0 listing), XCI (HEAD + root HFS0 listing) and PlayStation PKG. Inspection never decrypts protected content and ArchiveX provides no keys.
- Split RAR sets extract from part 1 with all parts present; opening a later part gives guidance.
- Preview contents inside an archive (images, text, PDF) without extracting, capped at 64 MB per entry to protect memory.
- Batch extract: queue multiple archives, sequential extraction, background completion notification, per-archive status; one failure does not stop the queue.
- Progress reporting with a Cancel button for extraction and creation.
- Streaming, bounded-memory engines: extraction/creation move through 256 KiB buffers (including password ZIP decryption, inflation, HMAC and CRC), so peak RAM stays flat on multi-GB archives. Critical iOS memory pressure cancels cleanly and removes partial output; stale temporary imports are swept automatically.
- Library tab: keep files inside ArchiveX (Documents/ArchiveX/Library, visible in Files), with storage-usage total, import, share, extract and delete. Settings control whether imports are kept in the Library or temporary (removed after extraction), and an off-by-default "Delete archive after extraction" option that deletes only ArchiveX's own copy after a verified extraction — never the original in Files.
- 7-Zip extraction through the bundled LibArchive artifact. RAR4/RAR5 (including encrypted and split) through vendored UnRAR.
- Xbox/Xbox 360 ISO/XISO extraction with recursive directory preservation, batch selections, ZIP-wrapped disc images, progress reporting and optional `$SystemUpdate` skipping.
- Xbox disc inspection for partition/layout, file and directory listing, and `default.xex` Title ID, Media ID and version fields.
- Native ZArchive (`.zar`) creation, verification and extraction. Xbox XISO images can be streamed directly into a ZAR archive.
- Local file tools: file identification, CRC32/MD5/SHA-1/SHA-256 hashes, first-4-KiB hex view, IPS/BPS/UPS patch application, file split/join, ZIP utility and saved-files library.
- Local ZIP and ZAR creation with archive verification before exposing the output.
- Recent output locations with share/export controls.
- Background processing for extraction and ZIP creation so large operations do not run synchronously on the UI thread.
- Conservative capability labels: Available, Conditional, Inspect only, Planned and Unavailable.

## Actual processing support in this build

**Extraction engines integrated:** ZIP and the ZIP-family containers above (including password ZIP), 7-Zip, TAR and TAR+gz/xz/zst/lz4/br, standalone gz/xz/zst/lz4/br streams, CAB, CPIO, ISO9660, Xbox/Xbox 360 XDVDFS/XISO, LHA/LZH, read-only RAR4/RAR5, RPM container reading, Debian `.deb` with nested tar members, CRX payloads and ZAR. The archive engine may reject encrypted (non-ZIP), damaged, unusual or unsupported variants. `.deb`, `.rpm`, `.iso`, `.crx` and `.rar` are conditional because their real-world variants or nested payloads have additional constraints.

**Creation engines integrated:** ZIP (streaming, no temp staging), TAR, TAR.GZ, TAR.XZ, TAR.ZST, TAR.LZ4, TAR.BR, single-file GZ/XZ/ZST/LZ4/BR streams and ZAR (64 KiB Zstandard blocks, SHA-256 footer). 7z/RAR/CAB/CPIO/WIM/SquashFS creation is not integrated; RAR creation is unavailable.

**Inspect-only:** WIM, SquashFS, DMG, VHDX, QCOW2, VMDK, CHD, PlayStation PKG/SELF/SPRX, Nintendo NSP/XCI partition listings and standalone XEX. **Not integrated:** bzip2 streams and TAR+bzip2, ARJ, UUEncode, UNIX compress, Xbox GOD/XVD/XVC processing, encrypted 7z/RAR extraction and 7z creation. STFS parsing is intentionally excluded. ArchiveX does not provide keys or decrypt protected content.

See [`Documentation/FORMAT_SUPPORT.md`](Documentation/FORMAT_SUPPORT.md) for the full requested format list and operation-by-operation status. See [`Documentation/BUILD_VALIDATION.md`](Documentation/BUILD_VALIDATION.md) for what has and has not been tested.

## Power Tools (new)

Home and Toolbox now open a **Power Tools** hub — all on-device, no network:

- **Text tools:** stats, sort/dedupe/reverse/trim lines, JSON pretty/minify, Base64, hex, URL encode/decode, ROT13, Morse, slugify.
- **Passwords:** secure-random generator (8–64 chars, optional symbols) + on-device strength/entropy check.
- **QR generator:** crisp QR code from text/link, shareable as an image.
- **Converters:** bytes ↔ human size, Unix time, UUID generator, hex color → RGB.
- **Checksum manifest:** streaming SHA-256 manifest creation for picked files or the whole Library, plus verify-against-Library (tamper detection).
- **Duplicate finder:** size + SHA-256 grouping over the Library with reclaimable-space total and per-file delete.
- **Storage analyzer:** Library breakdown by category and extension, largest files.
- **Batch rename:** prefix/suffix/find-replace/numbering with live preview; never overwrites.
- **Secure delete:** one random overwrite pass then delete, ArchiveX copies only (best-effort on flash storage, stated in-app).
- **ZIP safety scan:** entry count, compression ratio, path-traversal/absolute names, duplicate entries, executable payloads — scan only, nothing extracted. Also inline on the Extract card.
- **Archive compare:** diff two ZIP entry lists (only-in-A / only-in-B / common).
- **Torrent inspector:** full `.torrent` metadata — name, files, pieces, trackers, private flag, info hash, copyable magnet link. **Inspect only: ArchiveX does not join swarms or download torrent content; the peer engine is not integrated.** Magnet links in Downloads are likewise parsed/saved, not downloaded.
- **Image / PDF / media:** image dimensions/format, convert to JPEG (quality + max size, aspect preserved), PDF page count/title/text extraction, merge PDFs, audio/video duration/resolution/track info.
- **Playlist inspector:** offline M3U/HLS text inspection (segments, duration, variants, encryption flag). Encrypted HLS downloads are still refused.

Library upgrades: search, seven sort orders, category filter, favorites (persisted), rename, duplicate-copy, copy-name, and shortcuts to storage/duplicates/batch-rename. Downloads upgrades: bulk add (one link per line), queue stats with total speed, Active/Paused/Done/Failed filter, search, pause-all/resume-all/clear-done, copy link. Compress gains presets (Compatible/Smallest/Fastest/Xbox), selected-file sizes with total, clear selection, and date-stamped naming. Home gains a stats row (Library/Downloads/Formats) and Power Tools entry; recent activity now persists across launches and can be cleared in Settings, alongside temporary-import cleanup and favorites reset. Settings > Storage & cleanup centralizes those actions.

The duplicate `workflow.yml` CI workflow was removed (it double-built every push); the canonical `build.yml` and the macos-26-intel/15/15-intel fallbacks now stamp `CURRENT_PROJECT_VERSION` from the run number so AltStore/SideStore see real build increments.

## Downloads (Prism-style, opt-in)

The Downloads tab is a Prism-style download manager: paste a file link and ArchiveX fetches it with up to 32 parallel HTTP Range connections (Settings > Downloads, default 8), split into on-disk chunks so pause/resume/retry and relaunch only re-request missing chunks. Downloads run on a background URLSession and continue while the app is backgrounded; progress shows bytes, percent, speed and ETA. Finished files are assembled with bounded RAM into Documents/Inbox and copied to the Library (setting, on by default). Direct media files (.mp4/.mp3/.m4a and similar) download as files, and unencrypted HLS (.m3u8) playlists are grabbed segment by segment into a .ts file. Video page links (YouTube etc.) and encrypted HLS are refused honestly. Magnet links are parsed and saved but the torrent peer engine is not integrated yet; .torrent files download as files. Cellular downloads and completion notifications are off by default. Only download files you have the rights to.

## Offline-first operation

Every archive feature runs entirely on the iPhone, including in Airplane Mode. Downloads is the single online feature and only fetches URLs the user pastes in. There is no account, login, remote server, cloud processing, subscription check, analytics or telemetry. ZIPFoundation, LibArchive and Zstandard are compiled into the app, and no engine or plugin is downloaded at runtime. GitHub Actions downloads dependencies only at build time.

Enforcement: `scripts/offline_audit.sh` runs in CI (networking APIs confined to `DownloadManager.swift`, no analytics/web views, icon check, no App Transport Security exceptions, privacy manifest and bundled-library check), and unit tests check the privacy manifest and the download chunk planner. Acceptance test: install the IPA, enable Airplane Mode, then run each archive operation (analyze, extract supported formats, create ZIP, recent activity, settings); Downloads alone needs a connection.

Password-protected ZIP archives (ZipCrypto and WinZip AES) extract with the password entered in the Extract tab. Password-protected 7z/RAR archives are detected and reported because those engines do not expose password input.

## Important implementation boundaries

- LibArchive's Swift wrapper exposes archive listing and extraction, not archive writing, password entry, or extraction progress callbacks; those formats report indeterminate progress. ZIPFoundation remains the ZIP writer, with progress/cancellation.
- The bundled LibArchive artifact enables a defined set of archive formats and filters. Do not infer support for disabled filters from the upstream libarchive project as a whole.
- RAR reading is limited to supported RAR variants and is not RAR creation.
- ISO support is ISO9660, not a promise to read every UDF/hybrid disc image.
- `.deb` extraction unpacks the outer AR container and recursively extracts nested control/data tar members whose codec is supported; a `.tar.bz2` member stays packed because bzip2 is not integrated.
- ZIP creation streams entries directly from their source locations; no temp staging copy is made. Password ZIP extraction decrypts one entry in memory at a time (256 MiB per-entry cap).
- No cloud upload, server-side processing, or remote file conversion service is included. Downloads only fetch user-entered URLs directly from their origin server; nothing is uploaded.

## Build with GitHub Actions

1. Create or open the GitHub repository for ArchiveX.
2. Upload the project contents.
3. In GitHub, place the workflow at the exact repository path `.github/workflows/build.yml`.
   - The source ZIP stores it as `github/workflows/build.yml` so the folder is visible in iPhone Files. Rename/move that folder to `.github/workflows/` inside the repository.
4. Open **Actions** and run **ArchiveX iOS Build**, or push to `main`/`master`.
5. Download `ArchiveX-unsigned.ipa` from the repository's **Releases** page (the workflow publishes it there), or the `ArchiveX-unsigned-IPA` run artifact.

The workflow runs tests, builds the iOS app, packages an unsigned IPA, uploads it as a run artifact and publishes it to GitHub Releases. It does not configure app signing. A physical-device test is still required before calling the engines release-tested.

## Project requirements

- GitHub Actions `xcode-27` hosted runner (Xcode 27 and iOS SDK).
- XcodeGen.
- Swift Package Manager access to ZIPFoundation, LibArchive Swift and Facebook Zstandard package dependencies.
- iOS deployment target: 17.0.

## Source layout

- `ArchiveX/` — SwiftUI app and processing code.
- `Assets.xcassets/` — app asset catalogs.
- `Documentation/` — architecture, format support and third-party notices.
- `Tests/` — capability, archive, Xbox-disc and local-file tool tests.
- `github/workflows/build.yml` — iPhone-visible workflow copy; install at `.github/workflows/build.yml` in GitHub.
- `scripts/offline_audit.sh` — offline-first and app-icon audit used by CI.
- `project.yml` — XcodeGen project definition (ZIPFoundation, LibArchive and Zstandard dependencies).
