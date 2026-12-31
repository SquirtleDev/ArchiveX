// ArchiveX UnRAR bridge implementation (see UnRARBridge.h for license note).
#include "UnRARBridge.h"
#include "UnRAR/rar.hpp"

#include <cstdio>
#include <cstring>
#include <string>
#include <sys/stat.h>
#include <vector>

namespace {

struct Context {
    std::string password;
    std::string destDir;
    std::string onlyEntry;   // empty = extract all
    std::string onlyDest;    // dest file for onlyEntry
    void *userCtx = nullptr;
    AXRarEntryCallback onEntry = nullptr;
    AXRarProgressCallback onProgress = nullptr;
    long long totalBytes = 0;
    long long doneBytes = 0;
    bool foundEntry = false;
};

void setErr(char *buf, int len, const std::string &msg) {
    if (buf && len > 0) std::snprintf(buf, (size_t)len, "%s", msg.c_str());
}

std::string errText(int code) {
    switch (code) {
        case ERAR_NO_MEMORY: return "Out of memory while reading the RAR archive.";
        case ERAR_BAD_DATA: return "RAR data is damaged, or the password is wrong.";
        case ERAR_BAD_ARCHIVE: return "Not a valid RAR archive.";
        case ERAR_UNKNOWN_FORMAT: return "Unknown RAR format version.";
        case ERAR_EOPEN: return "Could not open the RAR archive (a split part may be missing).";
        case ERAR_ECREATE: return "Could not create an extracted file.";
        case ERAR_EREAD: return "Could not read the RAR archive (a split part may be missing).";
        case ERAR_EWRITE: return "Could not write an extracted file (storage full?).";
        case ERAR_MISSING_PASSWORD: return "This RAR archive is encrypted. Enter its password and try again.";
        case ERAR_BAD_PASSWORD: return "Wrong password for this RAR archive.";
        case ERAR_LARGE_DICT: return "This RAR archive needs a larger dictionary than this device allows.";
        default: return "RAR extraction failed (code " + std::to_string(code) + ").";
    }
}

// Convert wide header name to UTF-8, normalizing backslashes.
std::string utf8Name(const wchar_t *w) {
    std::string out;
    for (const wchar_t *p = w; *p; ++p) {
        unsigned int c = (unsigned int)*p;
        if (c == '\\') c = '/';
        if (c < 0x80) out += (char)c;
        else if (c < 0x800) {
            out += (char)(0xC0 | (c >> 6));
            out += (char)(0x80 | (c & 0x3F));
        } else if (c < 0x10000) {
            out += (char)(0xE0 | (c >> 12));
            out += (char)(0x80 | ((c >> 6) & 0x3F));
            out += (char)(0x80 | (c & 0x3F));
        } else {
            out += (char)(0xF0 | (c >> 18));
            out += (char)(0x80 | ((c >> 12) & 0x3F));
            out += (char)(0x80 | ((c >> 6) & 0x3F));
            out += (char)(0x80 | (c & 0x3F));
        }
    }
    return out;
}

// Reject absolute paths and ".." traversal; return safe relative path or "".
std::string safeRelative(const std::string &name) {
    std::vector<std::string> parts;
    size_t start = 0;
    while (start <= name.size()) {
        size_t slash = name.find('/', start);
        std::string part = name.substr(start, slash == std::string::npos ? slash : slash - start);
        if (part == "..") return "";
        if (!part.empty() && part != ".") parts.push_back(part);
        if (slash == std::string::npos) break;
        start = slash + 1;
    }
    if (parts.empty()) return "";
    // Strip a leading drive-like component ("C:").
    if (parts[0].size() == 2 && parts[0][1] == ':') parts.erase(parts.begin());
    if (parts.empty()) return "";
    std::string out = parts[0];
    for (size_t i = 1; i < parts.size(); ++i) out += "/" + parts[i];
    return out;
}

void makeDirs(const std::string &filePath) {
    std::string dir = filePath;
    size_t slash = dir.rfind('/');
    if (slash == std::string::npos) return;
    dir.resize(slash);
    for (size_t i = 1; i <= dir.size(); ++i) {
        if (i == dir.size() || dir[i] == '/') {
            std::string sub = dir.substr(0, i);
            mkdir(sub.c_str(), 0755);
        }
    }
}

int CALLBACK callback(UINT msg, LPARAM userData, LPARAM p1, LPARAM p2) {
    Context *ctx = (Context *)(uintptr_t)userData;
    switch (msg) {
        case UCM_NEEDPASSWORD: {
            if (ctx->password.empty()) return -1;
            char *buf = (char *)(uintptr_t)p1;
            std::snprintf(buf, (size_t)p2, "%s", ctx->password.c_str());
            return 1;
        }
        case UCM_CHANGEVOLUME: {
            // p2: RAR_VOL_ASK (0) or RAR_VOL_NOTIFY (1). Split parts live in
            // the same folder; UnRAR derives the next name itself. Accept
            // notify; on ask, fail so a missing part errors cleanly.
            return p2 == 1 ? 1 : -1;
        }
        case UCM_PROCESSDATA: {
            ctx->doneBytes += (long long)p2;
            if (ctx->onProgress)
                ctx->onProgress(ctx->userCtx, "", ctx->doneBytes, ctx->totalBytes);
            return 1;
        }
        default:
            return 1;
    }
}

int run(const char *archivePath, Context &ctx, bool listOnly,
        char *errBuf, int errLen) {
    RAROpenArchiveDataEx data;
    std::memset(&data, 0, sizeof(data));
    data.ArcName = (char *)archivePath;
    data.OpenMode = listOnly ? RAR_OM_LIST : RAR_OM_EXTRACT;
    HANDLE handle = RAROpenArchiveEx(&data);
    if (!handle || data.OpenResult != ERAR_SUCCESS) {
        int code = data.OpenResult ? (int)data.OpenResult : ERAR_EOPEN;
        if (handle) RARCloseArchive(handle);
        setErr(errBuf, errLen, errText(code));
        return code;
    }
    RARSetCallback(handle, callback, (LPARAM)(uintptr_t)&ctx);
    if (!ctx.password.empty()) RARSetPassword(handle, (char *)ctx.password.c_str());

    int result = ERAR_SUCCESS;
    while (true) {
        RARHeaderDataEx header;
        std::memset(&header, 0, sizeof(header));
        int read = RARReadHeaderEx(handle, &header);
        if (read == ERAR_END_ARCHIVE) break;
        if (read != ERAR_SUCCESS) { result = read; break; }

        std::string name = utf8Name(header.FileNameW);
        long long unpacked = ((long long)header.UnpSizeHigh << 32) | header.UnpSize;
        bool isDir = (header.Flags & RHDF_DIRECTORY) != 0;
        bool encrypted = (header.Flags & RHDF_ENCRYPTED) != 0;

        if (listOnly) {
            if (ctx.onEntry)
                ctx.onEntry(ctx.userCtx, name.c_str(), unpacked, isDir ? 1 : 0,
                            encrypted ? 1 : 0);
            int proc = RARProcessFile(handle, RAR_SKIP, nullptr, nullptr);
            if (proc != ERAR_SUCCESS) { result = proc; break; }
            continue;
        }

        bool wanted = ctx.onlyEntry.empty() || ctx.onlyEntry == name;
        if (!wanted || isDir) {
            if (wanted && !ctx.onlyEntry.empty()) ctx.foundEntry = true;
            int proc = RARProcessFile(handle, RAR_SKIP, nullptr, nullptr);
            if (proc != ERAR_SUCCESS) { result = proc; break; }
            continue;
        }
        std::string dest;
        if (!ctx.onlyEntry.empty()) {
            dest = ctx.onlyDest;
            ctx.foundEntry = true;
        } else {
            std::string rel = safeRelative(name);
            if (rel.empty()) {
                int proc = RARProcessFile(handle, RAR_SKIP, nullptr, nullptr);
                if (proc != ERAR_SUCCESS) { result = proc; break; }
                continue;
            }
            dest = ctx.destDir + "/" + rel;
        }
        makeDirs(dest);
        ctx.totalBytes += unpacked;
        if (ctx.onProgress)
            ctx.onProgress(ctx.userCtx, name.c_str(), ctx.doneBytes, ctx.totalBytes);
        int proc = RARProcessFile(handle, RAR_EXTRACT, nullptr, (char *)dest.c_str());
        if (proc != ERAR_SUCCESS) { result = proc; break; }
        if (!ctx.onlyEntry.empty()) break;
    }
    RARCloseArchive(handle);
    if (result == ERAR_SUCCESS && !ctx.onlyEntry.empty() && !ctx.foundEntry) {
        setErr(errBuf, errLen, "That entry was not found in the archive.");
        return ERAR_BAD_ARCHIVE;
    }
    if (result != ERAR_SUCCESS) setErr(errBuf, errLen, errText(result));
    return result;
}

}  // namespace

extern "C" {

int ax_rar_list(const char *archivePath, const char *password,
                void *ctx, AXRarEntryCallback onEntry,
                char *errBuf, int errLen) {
    Context c;
    c.password = password ? password : "";
    c.userCtx = ctx;
    c.onEntry = onEntry;
    return run(archivePath, c, true, errBuf, errLen);
}

int ax_rar_extract(const char *archivePath, const char *destDir,
                   const char *password,
                   void *ctx, AXRarProgressCallback onProgress,
                   char *errBuf, int errLen) {
    Context c;
    c.password = password ? password : "";
    c.destDir = destDir ? destDir : "";
    c.userCtx = ctx;
    c.onProgress = onProgress;
    return run(archivePath, c, false, errBuf, errLen);
}

int ax_rar_extract_entry(const char *archivePath, const char *entryName,
                         const char *destFile, const char *password,
                         char *errBuf, int errLen) {
    Context c;
    c.password = password ? password : "";
    c.onlyEntry = entryName ? entryName : "";
    c.onlyDest = destFile ? destFile : "";
    return run(archivePath, c, false, errBuf, errLen);
}

}  // extern "C"
