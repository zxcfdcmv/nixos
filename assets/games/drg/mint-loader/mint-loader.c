#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stddef.h>
#include <stdint.h>

#include "mint_native_mod.h"

typedef struct {
    const wchar_t *directory;
    size_t length;
} Ue4sslModContext;

typedef void *(*Ue4sslStartFn)(const Ue4sslModContext *);
typedef void (*Ue4sslInitFn)(void *);
typedef void (*Ue4sslUninstallFn)(void *);

typedef struct {
    void *state;
    Ue4sslUninstallFn uninstall;
} LoadedMod;

#define MAX_LOADED_MODS 64

static MintApi g_api;
static MintMod *g_mod;
static LoadedMod g_loaded[MAX_LOADED_MODS];
static size_t g_loaded_count;

static void log_msg(int level, const char *message) {
    if (g_api.log && g_mod) g_api.log(g_mod, level, message);
}

static void log_wide(int level, const char *prefix, const wchar_t *name) {
    char buf[512];
    char narrow[384];
    int n = WideCharToMultiByte(CP_UTF8, 0, name, -1, narrow, sizeof(narrow), NULL, NULL);
    if (n <= 0) narrow[0] = 0;
    int p = 0;
    while (prefix[p] && p < (int)sizeof(buf) - 1) {
        buf[p] = prefix[p];
        p++;
    }
    int i = 0;
    while (narrow[i] && p < (int)sizeof(buf) - 1) {
        buf[p++] = narrow[i++];
    }
    buf[p] = 0;
    log_msg(level, buf);
}

static int append_w(wchar_t *dst, size_t cap, size_t *len, const wchar_t *src) {
    while (*src) {
        if (*len + 1 >= cap) return 0;
        dst[(*len)++] = *src++;
    }
    dst[*len] = 0;
    return 1;
}

static wchar_t *utf8_to_dos_path(const char *utf8) {
    int wlen = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
    if (wlen <= 0) return NULL;
    wchar_t *w = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, (size_t)wlen * sizeof(wchar_t));
    if (!w) return NULL;
    MultiByteToWideChar(CP_UTF8, 0, utf8, -1, w, wlen);

    if (w[0] == L'/') {
        typedef wchar_t *(*DosNameFn)(const char *);
        HMODULE k32 = GetModuleHandleW(L"kernel32.dll");
        DosNameFn fn = k32 ? (DosNameFn)(void *)GetProcAddress(k32, "wine_get_dos_file_name") : NULL;
        if (fn) {
            wchar_t *dos = fn(utf8);
            if (dos && dos[0]) {
                size_t n = 0;
                while (dos[n]) n++;
                wchar_t *copy = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, (n + 1) * sizeof(wchar_t));
                if (copy) {
                    for (size_t i = 0; i <= n; ++i) copy[i] = dos[i];
                    HeapFree(GetProcessHeap(), 0, w);
                    return copy;
                }
            }
        }
    }
    return w;
}

static int load_one(const wchar_t *mod_dir, const wchar_t *dll_path) {
    if (g_loaded_count >= MAX_LOADED_MODS) {
        log_msg(MINT_LOG_WARN, "UE4SSL loader: too many mods, skipping");
        return 0;
    }

    HMODULE lib = LoadLibraryExW(dll_path, NULL,
        LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (!lib) lib = LoadLibraryW(dll_path);
    if (!lib) {
        log_wide(MINT_LOG_WARN, "UE4SSL loader: failed to load ", mod_dir);
        return 0;
    }

    Ue4sslStartFn start = (Ue4sslStartFn)(void *)GetProcAddress(lib, "ue4ssl_mod_start_v1");
    Ue4sslInitFn on_unreal_init = (Ue4sslInitFn)(void *)GetProcAddress(lib, "ue4ssl_mod_on_unreal_init_v1");
    Ue4sslUninstallFn uninstall = (Ue4sslUninstallFn)(void *)GetProcAddress(lib, "ue4ssl_mod_uninstall_v1");
    if (!start || !uninstall) {
        log_wide(MINT_LOG_WARN, "UE4SSL loader: no lifecycle exports in ", dll_path);
        return 0;
    }

    size_t dlen = 0;
    while (mod_dir[dlen]) dlen++;
    Ue4sslModContext ctx = { mod_dir, dlen };
    void *state = start(&ctx);
    if (!state) {
        log_wide(MINT_LOG_WARN, "UE4SSL loader: start failed for ", mod_dir);
        return 0;
    }
    if (on_unreal_init) on_unreal_init(state);

    g_loaded[g_loaded_count].state = state;
    g_loaded[g_loaded_count].uninstall = uninstall;
    g_loaded_count++;
    log_wide(MINT_LOG_INFO, "UE4SSL loader: loaded ", mod_dir);
    return 1;
}

MINT_EXPORT uint32_t mint_mod_api_version(void) {
    return MINT_NATIVE_API_VERSION;
}

MINT_EXPORT int32_t mint_mod_load(const MintApi *api, MintMod *mod) {
    if (!api || !api->data_dir || !mod) return 1;
    g_api = *api;
    g_mod = mod;

    const char *utf8 = api->data_dir(mod);
    if (!utf8 || !utf8[0]) {
        log_msg(MINT_LOG_ERROR, "UE4SSL loader: data_dir unavailable");
        return 1;
    }
    wchar_t *base = utf8_to_dos_path(utf8);
    if (!base) {
        log_msg(MINT_LOG_ERROR, "UE4SSL loader: cannot convert data_dir");
        return 1;
    }

    wchar_t mods_dir[2048];
    size_t mods_len = 0;
    mods_dir[0] = 0;
    if (!append_w(mods_dir, 2048, &mods_len, base) ||
        !append_w(mods_dir, 2048, &mods_len, L"\\mods")) {
        HeapFree(GetProcessHeap(), 0, base);
        log_msg(MINT_LOG_ERROR, "UE4SSL loader: path too long");
        return 1;
    }

    wchar_t pattern[2048];
    size_t pattern_len = 0;
    pattern[0] = 0;
    if (!append_w(pattern, 2048, &pattern_len, mods_dir) ||
        !append_w(pattern, 2048, &pattern_len, L"\\*")) {
        HeapFree(GetProcessHeap(), 0, base);
        return 1;
    }

    WIN32_FIND_DATAW fd;
    HANDLE find = FindFirstFileW(pattern, &fd);
    if (find != INVALID_HANDLE_VALUE) {
        do {
            if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
            if (fd.cFileName[0] == L'.' &&
                (fd.cFileName[1] == 0 || (fd.cFileName[1] == L'.' && fd.cFileName[2] == 0))) {
                continue;
            }
            wchar_t mod_dir[2048];
            size_t mod_len = 0;
            mod_dir[0] = 0;
            if (!append_w(mod_dir, 2048, &mod_len, mods_dir) ||
                !append_w(mod_dir, 2048, &mod_len, L"\\") ||
                !append_w(mod_dir, 2048, &mod_len, fd.cFileName)) {
                continue;
            }
            wchar_t dll_path[2048];
            size_t dll_len = 0;
            dll_path[0] = 0;
            int ok = append_w(dll_path, 2048, &dll_len, mod_dir) &&
                     append_w(dll_path, 2048, &dll_len, L"\\dll\\main.dll");
            if (!ok || GetFileAttributesW(dll_path) == INVALID_FILE_ATTRIBUTES) {
                dll_len = 0;
                dll_path[0] = 0;
                ok = append_w(dll_path, 2048, &dll_len, mod_dir) &&
                     append_w(dll_path, 2048, &dll_len, L"\\main.dll");
                if (!ok || GetFileAttributesW(dll_path) == INVALID_FILE_ATTRIBUTES) continue;
            }
            load_one(mod_dir, dll_path);
        } while (FindNextFileW(find, &fd));
        FindClose(find);
    }

    if (g_loaded_count == 0) {
        log_msg(MINT_LOG_WARN, "UE4SSL loader: no mods found under mods directory");
    }
    HeapFree(GetProcessHeap(), 0, base);
    return 0;
}

MINT_EXPORT void mint_mod_unload(void) {
    while (g_loaded_count > 0) {
        g_loaded_count--;
        LoadedMod *m = &g_loaded[g_loaded_count];
        if (m->uninstall && m->state) m->uninstall(m->state);
        m->uninstall = NULL;
        m->state = NULL;
    }
}
