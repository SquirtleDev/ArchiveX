# ArchiveX format support matrix

Status meanings:
- **Available** — a native engine is integrated for the stated operation. The specific file is still validated at runtime.
- **Conditional** — an engine exists, but only a subset of variants or container layers is supported.
- **Inspect only** — ArchiveX can identify or describe the file but does not extract or create it.
- **Planned** — catalogued, but no engine is integrated in this build.
- **Unavailable** — ArchiveX intentionally does not offer that operation.

## Extraction

| Format | Status | Actual behavior / limitation |
|---|---|---|
| `.zip` | Available | Standard ZIP extraction. Password entries extract with the Extract-tab password: traditional ZipCrypto and WinZip AES-128/192/256 (AE-1/AE-2), 256 MiB per-entry in-memory cap. |
| ZIP family `.apk .ipa .jar .war .ear .epub .cbz .odt .ods .odp .docx .xlsx .pptx .vsix .nupkg .whl .egg .xpi .kmz .xps .oxps .maff .appx .msix .aab .3mf .usdz` | Available | ZIP containers; extract exactly like ZIP, including password entries. |
| `.cb7` | Conditional | Usually 7-Zip-backed comic archive; depends on the underlying container. |
| `.cbt` | Available | Comic-book TAR; native TAR reader. |
| `.crx` | Conditional | CRX2/CRX3 header parsed, embedded ZIP payload extracts. Signatures are not verified. |
| `.7z` | Available | LibArchive reader. Encrypted archives and unsupported methods may fail; encrypted 7z password extraction is not integrated. |
| `.tar` | Available | Native TAR reader: ustar prefixes, GNU longname, pax `path=` records; unsafe paths and link/device entries are refused/skipped. |
| `.tgz` `.tar.gz` | Available | Native TAR piped through zlib gzip. |
| `.tar.xz` | Available | Native TAR piped through Apple Compression LZMA (XZ container). |
| `.tar.zst` | Available | Native TAR piped through bundled libzstd. |
| `.tar.lz4` | Available | Native TAR piped through Apple Compression LZ4 frame. |
| `.tar.br` | Available | Native TAR piped through Apple Compression Brotli. |
| `.gz` `.xz` `.zst` `.lz4` `.br` | Available | Standalone single-file streams (zlib / Apple LZMA-XZ / libzstd / Apple LZ4 frame / Apple Brotli). |
| `.bz2` `.tbz2` | Planned | Bzip2 codec is not integrated (disabled in the bundled LibArchive artifact). |
| `.cab` | Available | Supported CAB variants via LibArchive. |
| `.cpio` | Available | Supported CPIO variants via LibArchive. |
| `.lha` `.lzh` | Available | Supported LHA/LZH variants via LibArchive. |
| `.deb` | Conditional | Outer ar container unpacks; nested `control.tar.*`/`data.tar.*` extract recursively when the codec is supported. A `.tar.bz2` member stays packed. |
| `.rpm` | Conditional | RPM container reader enabled; payload variants need real-file validation. |
| `.iso` | Conditional | ISO9660 plus dedicated Xbox XDVDFS/XISO reader. UDF-only discs may not open. |
| `.rar` | Conditional | Read-only RAR4/RAR5. Encrypted/damaged variants may fail. Split sets are detected: start from `.part1.rar` (or the first `.rar` for `.r00` continuations) with all parts in the same folder. |
| `.zar` | Available | Native ZArchive reader verifies the SHA-256 footer and extracts the file tree. |
| `.wim` `.swm` `.esd` | Inspect only | Header inspection: image count, chunk size, compression flags, spanned-set warning. |
| `.squashfs` | Inspect only | Superblock inspection: version, inodes, fragments, block size, compression. |
| `.dmg` | Inspect only | UDIF koly trailer + plist block-compression (UDZO/UDBZ/ULFO/ULMO) inspection. |
| `.vhdx` | Inspect only | Header + creator inspection. |
| `.qcow2` | Inspect only | Header inspection: version, virtual size, AES/LUKS encryption flag. |
| `.vmdk` | Inspect only | Sparse-extent header (version, capacity, grain) and text-descriptor extent listing. |
| `.chd` | Inspect only | Header inspection: version, logical size, unit size. |
| `.nsp` | Inspect only | PFS0 partition table listing (names/sizes only). No keys, no decryption. |
| `.xci` | Inspect only | HEAD header + root HFS0 partition listing. No keys, no decryption. |
| `.pkg` | Inspect only | PlayStation PKG header inspection (PS3/PS4). No decryption. |
| `.bin` `.cue` `.self` `.sprx` `.xex` | Inspect only | Signature/companion inspection only; XEX execution ID is read inside supported Xbox discs. |
| `.arj` `.uue` `.z` `.god` `.xvd` `.xvc` | Planned | No engine integrated. |

## Creation

| Format | Status | Actual behavior / limitation |
|---|---|---|
| `.zip` | Available | Streaming ZIPFoundation writer, entries added directly from source locations (no temp staging), progress + cancellation. |
| `.tar` | Available | Native ustar writer with GNU longname entries for long paths. |
| `.tgz` / `.tar.gz` | Available | TAR piped through zlib gzip. |
| `.tar.xz` | Available | TAR piped through Apple Compression LZMA (XZ container, level 6). |
| `.tar.zst` | Available | TAR piped through bundled libzstd (level 3). |
| `.tar.lz4` | Available | TAR piped through Apple Compression LZ4 frame. |
| `.tar.br` | Available | TAR piped through Apple Compression Brotli (level-2 encoder). |
| `.gz` `.xz` `.zst` `.lz4` `.br` | Available | Single-file stream compression. Multiple items/folders need a TAR variant. |
| `.zar` | Available | Native ZArchive writer, 64 KiB Zstandard blocks, SHA-256 footer; XISO-to-ZAR from the Toolbox. |
| ZIP-family names (`.jar`, `.apk`, …) | Conditional | Creation is ZIP creation renamed; format-specific packaging rules/signing are not applied. |
| `.7z` `.cab` `.cpio` `.wim` `.squashfs` `.chd` `.arj` `.uue` `.z` `.bz2` `.tbz2` | Planned | Writers not integrated. |
| `.rar` `.deb` `.iso` `.dmg` | Unavailable | Creation intentionally not offered. RAR extraction does not grant RAR creation. |

## Progress and cancellation

Extraction and creation report progress with a Cancel button. Native engines
(TAR, streams, password ZIP, ZIP creation, ZAR, XISO) report a real fraction
and stop promptly on cancel. LibArchive formats (7z, CAB, CPIO, LHA, RAR, RPM,
ISO9660) have no progress callbacks in the Swift wrapper, so they show
indeterminate progress and cancellation takes effect when the call returns.

## Engine sources

- ZIPFoundation: streaming ZIP creation and ZIP-compatible operations.
- Native ArchiveX code: TAR reader/writer, gzip via zlib, XZ/LZ4/Brotli via Apple Compression, Zstandard via bundled libzstd, ZipCrypto + WinZip AES password ZIP, CRX header parsing, nested `.deb` handling, and WIM/SquashFS/DMG/VHDX/QCOW2/VMDK/CHD/NSP/XCI/PKG header inspectors.
- `kmworks/libarchive-swift` 0.1.6: listing/extraction for 7-Zip, CAB, CPIO, ISO9660, LHA, RAR/RAR5, TAR and ZIP readers. Its Swift API has no writing, password entry, or progress callbacks; bzip2/xz/zstd/lz4 filters are disabled in its artifact, which is why those codecs are native in ArchiveX instead.

A format being present in upstream libarchive or another desktop tool does not make it available in this iOS build. The Xbox Toolbox separately supports XISO extraction (including ISO images inside ZIP files and batch input), `$SystemUpdate` filtering, disc information inspection, ZAR create/verify/extract, hashes, hex inspection, IPS/BPS/UPS patching, file split/join, ZIP extraction and a saved-files browser. STFS parsing is intentionally not included. ArchiveX provides no keys and never decrypts protected console content.
