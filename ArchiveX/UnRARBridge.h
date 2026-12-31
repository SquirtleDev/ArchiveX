// ArchiveX UnRAR bridge. UnRAR source code may be used in any software to
// handle RAR archives without limitations free of charge, but cannot be
// used to develop RAR (WinRAR) compatible archiver and to re-create RAR
// compression algorithm, which is proprietary. Full license:
// ArchiveX/UnRAR/UNRAR-LICENSE.txt
#ifndef ARCHIVEX_UNRAR_BRIDGE_H
#define ARCHIVEX_UNRAR_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*AXRarEntryCallback)(void *ctx, const char *name,
                                   long long unpackedSize, int isDirectory,
                                   int isEncrypted);
typedef void (*AXRarProgressCallback)(void *ctx, const char *name,
                                      long long doneBytes, long long totalBytes);

// All return 0 on success, otherwise an ERAR_* code; errBuf gets a message.
int ax_rar_list(const char *archivePath, const char *password,
                void *ctx, AXRarEntryCallback onEntry,
                char *errBuf, int errLen);

int ax_rar_extract(const char *archivePath, const char *destDir,
                   const char *password,
                   void *ctx, AXRarProgressCallback onProgress,
                   char *errBuf, int errLen);

// Extract a single named entry to destFile (preview). Entry name must match
// the name reported by ax_rar_list.
int ax_rar_extract_entry(const char *archivePath, const char *entryName,
                         const char *destFile, const char *password,
                         char *errBuf, int errLen);

#ifdef __cplusplus
}
#endif
#endif
