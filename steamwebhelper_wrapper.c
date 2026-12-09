/*
 * MacWine: steamwebhelper.exe wrapper
 * Build: x86_64-w64-mingw32-gcc -O2 -municode -mwindows -s -o steamwebhelper-wrapper.exe steamwebhelper_wrapper.c
 *
 * Steam (Windows) launches bin\cef\cef.win64\steamwebhelper.exe.  Under Wine on
 * macOS the multi-process CEF paints black windows and its out-of-process
 * NetworkService fails (WSALookupServiceBegin).  Steam no longer forwards
 * -cef-single-process, so this wrapper takes the place of steamwebhelper.exe
 * and starts the real binary (steamwebhelper_real.exe) with extra Chromium
 * switches.
 *
 * Switches come from macwine_cef_flags.txt next to this exe (one line, UTF-8),
 * so they can be tuned without rebuilding.  Child processes (--type=...) are
 * passed through untouched.
 */
#include <windows.h>
#include <wchar.h>
#include <stdlib.h>

static const wchar_t *DEFAULT_FLAGS =
    L"--no-sandbox --single-process --disable-gpu --disable-gpu-compositing --in-process-gpu";

static wchar_t *read_flags(const wchar_t *dir)
{
    wchar_t path[MAX_PATH * 2];
    _snwprintf(path, MAX_PATH * 2, L"%lsmacwine_cef_flags.txt", dir);
    HANDLE h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return _wcsdup(DEFAULT_FLAGS);
    char buf[4096];
    DWORD n = 0;
    BOOL ok = ReadFile(h, buf, sizeof(buf) - 1, &n, NULL);
    CloseHandle(h);
    if (!ok) return _wcsdup(DEFAULT_FLAGS);
    buf[n] = 0;
    for (DWORD i = 0; i < n; i++) if (buf[i] == '\r' || buf[i] == '\n') buf[i] = ' ';
    int wn = MultiByteToWideChar(CP_UTF8, 0, buf, -1, NULL, 0);
    if (wn <= 0) return _wcsdup(DEFAULT_FLAGS);
    wchar_t *w = (wchar_t *)malloc(sizeof(wchar_t) * (wn + 1));
    if (!w) return _wcsdup(DEFAULT_FLAGS);
    MultiByteToWideChar(CP_UTF8, 0, buf, -1, w, wn);
    return w;
}

int WINAPI wWinMain(HINSTANCE hInst, HINSTANCE hPrev, LPWSTR lpCmd, int nShow)
{
    (void)hInst; (void)hPrev; (void)lpCmd; (void)nShow;

    /* Guard against accidental recursive invocation if real exe was overwritten */
    if (GetEnvironmentVariableW(L"MACWINE_CEF_WRAPPED", NULL, 0) > 0) {
        /* Child --type= processes inherit env, allow only if --type= is present */
        if (wcsstr(GetCommandLineW(), L"--type=") == NULL)
            return 2;
    }
    SetEnvironmentVariableW(L"MACWINE_CEF_WRAPPED", L"1");

    wchar_t self[MAX_PATH * 2];
    DWORD slen = GetModuleFileNameW(NULL, self, MAX_PATH * 2);
    if (slen == 0 || slen >= MAX_PATH * 2) return 1;
    wchar_t *slash = wcsrchr(self, L'\\');
    wchar_t dir[MAX_PATH * 2];
    size_t dlen = slash ? (size_t)(slash - self + 1) : 0;
    wcsncpy(dir, self, dlen);
    dir[dlen] = 0;

    wchar_t real[MAX_PATH * 2];
    _snwprintf(real, MAX_PATH * 2, L"%lssteamwebhelper_real.exe", dir);
    if (GetFileAttributesW(real) == INVALID_FILE_ATTRIBUTES)
        return 1;

    /* rest of the command line after argv[0] */
    wchar_t *p = GetCommandLineW();
    if (*p == L'"') {
        p++;
        while (*p && *p != L'"') p++;
        if (*p) p++;
    } else {
        while (*p && *p != L' ' && *p != L'\t') p++;
    }

    int child = wcsstr(p, L"--type=") != NULL;
    wchar_t *flags = child ? _wcsdup(L"") : read_flags(dir);
    if (!flags) return 1;

    size_t len = wcslen(real) + wcslen(flags) + wcslen(p) + 8;
    wchar_t *cmd = (wchar_t *)malloc(sizeof(wchar_t) * len);
    if (!cmd) {
        free(flags);
        return 1;
    }
    _snwprintf(cmd, len, L"\"%ls\"%ls%ls%ls", real, flags[0] ? L" " : L"", flags, p);

    STARTUPINFOW si;
    GetStartupInfoW(&si);
    PROCESS_INFORMATION pi;
    ZeroMemory(&pi, sizeof(pi));

    HANDLE job = CreateJobObjectW(NULL, NULL);
    if (job) {
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION info;
        ZeroMemory(&info, sizeof(info));
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info, sizeof(info));
    }

    BOOL started = CreateProcessW(real, cmd, NULL, NULL, TRUE, CREATE_SUSPENDED, NULL, NULL, &si, &pi);
    free(cmd);
    free(flags);
    if (!started) {
        if (job) CloseHandle(job);
        return 1;
    }
    if (job) AssignProcessToJobObject(job, pi.hProcess);
    ResumeThread(pi.hThread);

    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD code = 0;
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    if (job) CloseHandle(job);
    return (int)code;
}
