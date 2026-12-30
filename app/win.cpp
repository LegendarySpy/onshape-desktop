// The parts of the app that Windows needs native code for: the window and Edge's web view, which is
// part of Windows. Choices about where pages go are made in onshape.blood.
#include <windows.h>
#include <windowsx.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shlwapi.h>
#include <shlobj.h>
#include <urlmon.h>
#include <wincred.h>
#include <WebView2.h>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <memory>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#pragma comment(lib, "user32")
#pragma comment(lib, "gdi32")
#pragma comment(lib, "advapi32")
#pragma comment(lib, "dwmapi")
#pragma comment(lib, "ole32")
#pragma comment(lib, "shell32")
#pragma comment(lib, "shlwapi")
#pragma comment(lib, "urlmon")
#pragma comment(lib, "version")
#pragma comment(lib, "WebView2LoaderStatic")
#pragma comment(linker, "/subsystem:windows /entry:mainCRTStartup")

extern "C" {
uint32_t ons_place(const uint8_t *url, size_t url_len, const uint8_t *page, size_t page_len, bool clicked, bool new_window, bool sized);
bool ons_is_cad(const uint8_t *url, size_t len);
bool ons_resumable(const uint8_t *url, size_t len);
bool ons_is_sign_in(const uint8_t *url, size_t len);
bool ons_is_stl(const uint8_t *url, size_t len);
uint64_t ons_file_name(const uint8_t *part, size_t part_len, uint8_t *out, size_t out_len);
bool ons_keeps(const uint8_t *domain, size_t len);
uint64_t ons_update(const uint8_t *answer, size_t answer_len, const uint8_t *current, size_t current_len, const uint8_t *name, size_t name_len, uint8_t *out, size_t out_len);
bool ons_has_sha256(const uint8_t *file, size_t file_len, const uint8_t *sha256, size_t sha256_len);
void ons_run(const uint8_t *home, size_t home_len, const uint8_t *repo, size_t repo_len, const uint8_t *menus, size_t menus_len, uint64_t cache_limit);
}

enum { HERE, WINDOW, BROWSER, NOWHERE };

static const char SHELL[] =
#include "shell.js"
    ;

static const char SIGN_IN[] =
#include "signin.js"
    ;

static const wchar_t CLASS[] = L"OnshapeWindow", KEY[] = L"Software\\Onshape App";

static std::wstring wide(const std::string &s) {
    std::wstring w(MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0), 0);
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), (int)w.size());
    return w;
}

static std::string narrow(const std::wstring &w) {
    std::string s(WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), nullptr, 0, nullptr, nullptr), 0);
    WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), s.data(), (int)s.size(), nullptr, nullptr);
    return s;
}

static const uint8_t *bytes(const std::string &s) { return (const uint8_t *)s.data(); }

// COM, kept small: a counted pointer and a way to pass a lambda as an event handler.
template <class T> struct Com {
    T *p = nullptr;
    Com() = default;
    Com(T *raw) : p(raw) { if (p) p->AddRef(); }
    Com(const Com &o) : Com(o.p) {}
    Com(Com &&o) : p(std::exchange(o.p, nullptr)) {}
    Com &operator=(Com o) { std::swap(p, o.p); return *this; }
    ~Com() { if (p) p->Release(); }
    T *operator->() const { return p; }
    T **out() { *this = Com(); return &p; }
    explicit operator bool() const { return p; }
    template <class U> Com<U> as() const { Com<U> u; if (p) p->QueryInterface(__uuidof(U), (void **)u.out()); return u; }
};

template <class I, class F, class... A> struct Handler final : I {
    F f;
    ULONG count = 0;
    explicit Handler(F f) : f(std::move(f)) {}
    ULONG STDMETHODCALLTYPE AddRef() override { return ++count; }
    ULONG STDMETHODCALLTYPE Release() override { ULONG n = --count; if (!n) delete this; return n; }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        bool ok = id == __uuidof(IUnknown) || id == __uuidof(I);
        *out = ok ? this : nullptr;
        if (ok) AddRef();
        return ok ? S_OK : E_NOINTERFACE;
    }
    HRESULT STDMETHODCALLTYPE Invoke(A... a) override { f(a...); return S_OK; }
};

template <class I, class F, class... A> Com<I> make(F f, HRESULT (STDMETHODCALLTYPE I::*)(A...)) { return Com<I>(new Handler<I, F, A...>(std::move(f))); }
template <class I, class F> Com<I> on(F f) { return make<I>(std::move(f), &I::Invoke); }

template <class T, class F> std::wstring string_of(T *from, F get) {
    LPWSTR s = nullptr;
    std::wstring out;
    if (SUCCEEDED((from->*get)(&s)) && s) out = s;
    CoTaskMemFree(s);
    return out;
}

static std::wstring setting(const wchar_t *name) {
    wchar_t buf[2048];
    DWORD size = sizeof buf;
    return RegGetValueW(HKEY_CURRENT_USER, KEY, name, RRF_RT_REG_SZ, nullptr, buf, &size) ? L"" : buf;
}

static void set_setting(const wchar_t *name, const std::wstring &value) {
    RegSetKeyValueW(HKEY_CURRENT_USER, KEY, name, REG_SZ, value.c_str(), (DWORD)((value.size() + 1) * sizeof(wchar_t)));
}

struct Page {
    HWND window = nullptr;
    Com<ICoreWebView2Controller> control;
    Com<ICoreWebView2> web;
    COLORREF color = RGB(255, 255, 255);
    bool main = true, closing = false;
    std::wstring typed; // An email and password, as JSON, that have not proved right yet.
    ULONGLONG tried = 0;
    std::wstring parts;   // What the page offered to send to the slicer.
    std::wstring sending; // The file name of the part being fetched for it.
};

static Com<ICoreWebView2Environment> env;
static std::string home;
static int open_windows = 0;

static std::wstring address(Page *p) { return p->web ? string_of(p->web.p, &ICoreWebView2::get_Source) : L""; }
static void open_outside(const std::wstring &url) { ShellExecuteW(nullptr, L"open", url.c_str(), nullptr, nullptr, SW_SHOWNORMAL); }
static int scaled(HWND w, int n) { return MulDiv(n, GetDpiForWindow(w), 96); }

// A strip above the page, in the page's color, that resizes the window from its top edge.
static int grip(HWND w) { return IsZoomed(w) ? 0 : scaled(w, 4); }

static void fit(Page *p) {
    if (!p->control) return;
    RECT r;
    GetClientRect(p->window, &r);
    r.top += grip(p->window);
    p->control->put_Bounds(r);
    p->control->put_IsVisible(!IsIconic(p->window));
    p->web->ExecuteScript(IsZoomed(p->window) ? L"window.onsMaximized?.(true)" : L"window.onsMaximized?.(false)", nullptr);
}

static void load(Page *p, const std::string &url) { if (p->web) p->web->Navigate(wide(url).c_str()); }

// The web view forgets a sign-in that has no end date when the app closes. This gives Onshape's
// one, so it lasts until Onshape itself ends it or the user signs out.
template <class F> static void keep_sign_in(Page *p, F done) {
    Com<ICoreWebView2CookieManager> jar;
    if (auto w = p->web.as<ICoreWebView2_2>()) w->get_CookieManager(jar.out());
    if (!jar) return done();
    HRESULT asked = jar->GetCookies(nullptr, on<ICoreWebView2GetCookiesCompletedHandler>([jar, done](HRESULT, ICoreWebView2CookieList *list) {
        UINT n = 0;
        if (list) list->get_Count(&n);
        FILETIME now;
        GetSystemTimeAsFileTime(&now);
        double seconds = (double)(((uint64_t)now.dwHighDateTime << 32 | now.dwLowDateTime) / 10000000 - 11644473600ull);
        for (UINT i = 0; i < n; i++) {
            Com<ICoreWebView2Cookie> c;
            BOOL session = FALSE;
            if (FAILED(list->GetValueAtIndex(i, c.out())) || FAILED(c->get_IsSession(&session)) || !session) continue;
            std::string domain = narrow(string_of(c.p, &ICoreWebView2Cookie::get_Domain));
            if (!ons_keeps(bytes(domain), domain.size())) continue;
            c->put_Expires(seconds + 180 * 86400);
            jar->AddOrUpdateCookie(c.p);
        }
        done();
    }).p);
    if (FAILED(asked)) done();
}

static void remember(Page *p) {
    std::wstring url = address(p);
    std::string u = narrow(url);
    if (ons_resumable(bytes(u), u.size())) set_setting(L"Last", url);
    if (!p->main) return;
    WINDOWPLACEMENT at = {};
    at.length = sizeof at;
    if (GetWindowPlacement(p->window, &at)) RegSetKeyValueW(HKEY_CURRENT_USER, KEY, L"Window", REG_BINARY, &at, sizeof at);
}

// Parts on their way to the slicer. Emptied at launch, and five minutes after the last send.
static std::filesystem::path outbox() {
    std::error_code e;
    return std::filesystem::temp_directory_path(e) / L"Onshape Parts";
}

static void empty_outbox() {
    std::error_code e;
    std::filesystem::remove_all(outbox(), e);
}

static std::wstring slicer() {
    wchar_t path[MAX_PATH];
    DWORD size = MAX_PATH;
    if (SUCCEEDED(AssocQueryStringW(ASSOCF_NONE, ASSOCSTR_EXECUTABLE, L"bambustudio", nullptr, path, &size)) && PathFileExistsW(path)) return path;
    ExpandEnvironmentStringsW(L"%ProgramFiles%\\Bambu Studio\\bambu-studio.exe", path, MAX_PATH);
    return PathFileExistsW(path) ? path : L"";
}

static void tell(HWND w, const wchar_t *text) { MessageBoxW(w, text, L"Onshape", MB_OK); }

static void send_part(Page *p) {
    std::vector<std::pair<std::wstring, std::wstring>> parts;
    for (size_t at = 0; at < p->parts.size();) {
        size_t end = std::min(p->parts.find(L'\n', at), p->parts.size()), tab = p->parts.find(L'\t', at);
        if (tab < end) parts.push_back({p->parts.substr(at, tab - at), p->parts.substr(tab + 1, end - tab - 1)});
        at = end + 1;
    }
    if (parts.empty()) return tell(p->window, L"Open a Part Studio with a part in it first.");
    size_t pick = 1;
    if (parts.size() > 1) {
        HMENU menu = CreatePopupMenu();
        for (size_t i = 0; i < parts.size(); i++) {
            std::wstring title;
            for (wchar_t c : parts[i].first) title += c == L'&' ? L"&&" : std::wstring(1, c);
            AppendMenuW(menu, MF_STRING, i + 1, title.c_str());
            if (!i) AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        }
        POINT at;
        GetCursorPos(&at);
        pick = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY, at.x, at.y, 0, p->window, nullptr);
        DestroyMenu(menu);
    }
    if (!pick || !p->web) return;
    std::string url = narrow(parts[pick - 1].second), name = narrow(parts[pick - 1].first);
    if (!ons_is_stl(bytes(url), url.size()) || url.find_first_of("'\\") != std::string::npos) return;
    uint8_t file[512];
    size_t n = ons_file_name(bytes(name), name.size(), file, sizeof file);
    p->sending = n ? wide(std::string((char *)file, n)) : L"Part.stl";
    p->web->ExecuteScript((L"Object.assign(document.createElement('a'), { href: '" + wide(url) + L"', download: '' }).click()").c_str(), nullptr);
}

static void open_in_slicer(Page *p, const std::wstring &file) {
    ShellExecuteW(nullptr, L"open", slicer().c_str(), (L"\"" + file + L"\"").c_str(), nullptr, SW_SHOWNORMAL);
    SetTimer(p->window, 2, 300000, nullptr);
}

// The saved sign-in, in the user's Credential Manager.
static std::wstring saved_sign_in() {
    PCREDENTIALW c = nullptr;
    if (!CredReadW(KEY, CRED_TYPE_GENERIC, 0, &c)) return L"";
    std::wstring pair((const wchar_t *)c->CredentialBlob, c->CredentialBlobSize / sizeof(wchar_t));
    CredFree(c);
    return pair;
}

static void save_sign_in(const std::wstring &pair) {
    CREDENTIALW c = {};
    c.Type = CRED_TYPE_GENERIC;
    c.TargetName = (LPWSTR)KEY;
    c.UserName = (LPWSTR)L"Onshape";
    c.CredentialBlob = (LPBYTE)pair.data();
    c.CredentialBlobSize = (DWORD)(pair.size() * sizeof(wchar_t));
    c.Persist = CRED_PERSIST_LOCAL_MACHINE;
    CredWriteW(&c, 0);
}

static bool offer_to_save(HWND w) {
    return MessageBoxW(w, L"Stay signed in?\n\nOnshape signs you out every few hours. Save your password in Credential Manager to sign back in automatically.", L"Onshape", MB_YESNO) == IDYES;
}

// `from` is the page that sent the message, as the web view reports it.
static void sign_in(Page *p, const std::wstring &m, const std::string &from) {
    if (!ons_is_cad(bytes(from), from.size())) return;
    bool on_form = ons_is_sign_in(bytes(from), from.size());
    if (m == L"sign-in" && on_form) {
        // Once, so that a changed password is asked for instead of tried again and again.
        if (p->tried && GetTickCount64() - p->tried < 120000) return;
        std::wstring pair = saved_sign_in();
        if (pair.empty()) return;
        p->tried = GetTickCount64();
        p->web->ExecuteScript((L"/^https:\\/\\/[^/]+\\.onshape\\.com$/.test(origin) && onsSignIn(..." + pair + L"), 0").c_str(), nullptr);
    } else if (m.starts_with(L"typed [") && on_form) {
        p->typed = m.substr(6);
    } else if (m == L"signed-in" && ons_resumable(bytes(from), from.size())) {
        if (!p->typed.empty() && p->typed != saved_sign_in()) PostMessageW(p->window, WM_APP + 1, 0, 0);
        else p->typed.clear();
    } else if (m == L"signed-out") {
        CredDeleteW(KEY, CRED_TYPE_GENERIC, 0);
    }
}

// Updates. The slow parts run on their own thread and report to a window.
struct Update { std::string version, url, sha256; };

static const UINT ABOUT = 0x10;
static Update update; // Empty when this is the latest version.
static std::string repo;
static ULONGLONG checked = 0;
static bool relaunch = false;

static std::wstring own_path() {
    wchar_t path[MAX_PATH];
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    return path;
}

static std::string version() {
    std::wstring me = own_path();
    std::vector<char> info(GetFileVersionInfoSizeW(me.c_str(), nullptr));
    VS_FIXEDFILEINFO *v;
    UINT n;
    if (info.empty() || !GetFileVersionInfoW(me.c_str(), 0, (DWORD)info.size(), info.data()) || !VerQueryValueW(info.data(), L"\\", (void **)&v, &n)) return "";
    return std::to_string(HIWORD(v->dwProductVersionMS)) + "." + std::to_string(LOWORD(v->dwProductVersionMS)) + "." + std::to_string(HIWORD(v->dwProductVersionLS));
}

static bool fetch(const std::string &url, const std::wstring &to) { return SUCCEEDED(URLDownloadToFileW(nullptr, wide(url).c_str(), to.c_str(), 0, nullptr)); }

static std::string contents(const std::wstring &path) {
    std::ifstream file(std::filesystem::path(path), std::ios::binary);
    return {std::istreambuf_iterator<char>(file), {}};
}

static void report(UINT m, WPARAM a, LPARAM b = 0) { PostMessageW(FindWindowW(CLASS, nullptr), m, a, b); }

static void check(bool asked) {
    checked = GetTickCount64();
    std::thread([asked] {
        std::error_code e;
        std::wstring file = std::filesystem::temp_directory_path(e) / L"Onshape Update.json";
        bool reached = fetch("https://api.github.com/repos/" + repo + "/releases/latest", file);
        std::string answer = reached ? contents(file) : "", current = version(), name = "Onshape.exe";
        DeleteFileW(file.c_str());
        uint8_t out[2048];
        size_t n = ons_update(bytes(answer), answer.size(), bytes(current), current.size(), bytes(name), name.size(), out, sizeof out);
        auto *found = new Update;
        if (n) {
            std::string all((char *)out, n);
            size_t a = all.find('\n'), b = all.find('\n', a + 1);
            *found = {all.substr(0, a), all.substr(a + 1, b - a - 1), all.substr(b + 1)};
        }
        report(WM_APP + 4, asked | reached << 1, (LPARAM)found);
    }).detach();
}

// A running program cannot be overwritten, but it can be renamed. The next launch deletes it.
static void install() {
    std::thread([to = update] {
        std::wstring me = own_path(), fresh = me + L".new", old = me + L".old";
        bool done = fetch(to.url, fresh);
        std::string file = done ? contents(fresh) : "";
        done = done && ons_has_sha256(bytes(file), file.size(), bytes(to.sha256), to.sha256.size()) && MoveFileExW(me.c_str(), old.c_str(), MOVEFILE_REPLACE_EXISTING);
        if (done && !MoveFileExW(fresh.c_str(), me.c_str(), 0)) {
            MoveFileExW(old.c_str(), me.c_str(), 0);
            done = false;
        }
        DeleteFileW(fresh.c_str());
        report(WM_APP + 5, done);
    }).detach();
}

// Shows or hides the page's Update button.
static void mark_update(Page *p) { if (p->web) p->web->ExecuteScript(update.version.empty() ? L"window.onsUpdate?.(false)" : L"window.onsUpdate?.(true)", nullptr); }

static BOOL CALLBACK mark_window(HWND w, LPARAM) {
    wchar_t name[32];
    if (GetClassNameW(w, name, 32) && !wcscmp(name, CLASS)) if (auto p = (Page *)GetWindowLongPtrW(w, GWLP_USERDATA)) mark_update(p);
    return TRUE;
}

static void show_version(HWND w, bool reached) {
    std::wstring mine = wide(version());
    if (update.version.empty()) {
        MessageBoxW(w, (L"Version " + mine + (reached ? L"\nUp to date" : L"\nCouldn\u2019t check for updates")).c_str(), L"Onshape Desktop", MB_OK);
    } else if (MessageBoxW(w, (L"Version " + wide(update.version) + L" is available. You have " + mine + L".\n\nUpdate now?").c_str(), L"Onshape Desktop", MB_YESNO) == IDYES) {
        install();
    }
}

static void message(Page *p, const std::wstring &m) {
    int r, g, b;
    if (m == L"minimize") ShowWindow(p->window, SW_MINIMIZE);
    if (m == L"maximize") ShowWindow(p->window, IsZoomed(p->window) ? SW_RESTORE : SW_MAXIMIZE);
    if (m == L"close") PostMessageW(p->window, WM_CLOSE, 0, 0);
    if (m == L"ready") fit(p), mark_update(p);
    if (m == L"about") check(true);
    if (m == L"update" && !update.version.empty()) install();
    if (m.starts_with(L"parts ")) {
        p->parts = m.substr(6);
        PostMessageW(p->window, WM_APP + 2, 0, 0);
    }
    if (swscanf_s(m.c_str(), L"color %d %d %d", &r, &g, &b) == 3) {
        p->color = RGB(r, g, b);
        InvalidateRect(p->window, nullptr, TRUE);
    }
}

static Page *open_page(const std::string &url, bool main, SIZE size, std::pair<Com<ICoreWebView2NewWindowRequestedEventArgs>, Com<ICoreWebView2Deferral>> asked = {});

static void open_copied_link(HWND w) {
    if (!OpenClipboard(w)) return;
    std::wstring text;
    if (HANDLE h = GetClipboardData(CF_UNICODETEXT)) {
        if (auto s = (const wchar_t *)GlobalLock(h)) text = s;
        GlobalUnlock(h);
    }
    CloseClipboard();
    text.erase(0, text.find_first_not_of(L" \r\n\t"));
    text.erase(text.find_last_not_of(L" \r\n\t") + 1);
    std::string url = narrow(text);
    if (ons_is_cad(bytes(url), url.size())) open_page(url, true, {});
}

static bool shortcut(Page *p, UINT key) {
    bool ctrl = GetKeyState(VK_CONTROL) < 0, shift = GetKeyState(VK_SHIFT) < 0;
    if (key == VK_F5 || (ctrl && !shift && key == 'R')) return p->web->Reload(), true;
    if (ctrl && !shift && key == 'W') return PostMessageW(p->window, WM_CLOSE, 0, 0), true;
    if (ctrl && shift && key == 'D') return load(p, home), true;
    if (ctrl && shift && key == 'B') return p->web->ExecuteScript(L"onsParts(), 0", nullptr), true;
    if (ctrl && shift && key == 'O') return PostMessageW(p->window, WM_APP, 0, 0), true;
    return false;
}

static void set_up(Page *p) {
    EventRegistrationToken t;
    Com<ICoreWebView2Settings> s;
    p->web->get_Settings(s.out());
    s->put_AreDevToolsEnabled(FALSE);
    s->put_IsStatusBarEnabled(FALSE);
    s->put_IsZoomControlEnabled(FALSE);
    s->put_AreDefaultContextMenusEnabled(FALSE);
    if (auto s3 = s.as<ICoreWebView2Settings3>()) s3->put_AreBrowserAcceleratorKeysEnabled(FALSE);
    if (auto s4 = s.as<ICoreWebView2Settings4>()) s4->put_IsPasswordAutosaveEnabled(FALSE);
    if (auto s6 = s.as<ICoreWebView2Settings6>()) s6->put_IsSwipeNavigationEnabled(FALSE);
    if (auto s9 = s.as<ICoreWebView2Settings9>()) s9->put_IsNonClientRegionSupportEnabled(TRUE);

    p->web->AddScriptToExecuteOnDocumentCreated(wide(SHELL).c_str(), nullptr);
    p->web->AddScriptToExecuteOnDocumentCreated(wide(SIGN_IN).c_str(), nullptr);
    p->web->add_WebMessageReceived(on<ICoreWebView2WebMessageReceivedEventHandler>([p](ICoreWebView2 *, ICoreWebView2WebMessageReceivedEventArgs *a) {
        std::wstring m = string_of(a, &ICoreWebView2WebMessageReceivedEventArgs::TryGetWebMessageAsString);
        message(p, m);
        sign_in(p, m, narrow(string_of(a, &ICoreWebView2WebMessageReceivedEventArgs::get_Source)));
    }).p, &t);
    p->web->add_DocumentTitleChanged(on<ICoreWebView2DocumentTitleChangedEventHandler>([p](ICoreWebView2 *w, IUnknown *) {
        std::wstring title = string_of(w, &ICoreWebView2::get_DocumentTitle);
        SetWindowTextW(p->window, title.empty() ? L"Onshape" : title.c_str());
    }).p, &t);
    p->web->add_NavigationStarting(on<ICoreWebView2NavigationStartingEventHandler>([p](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *a) {
        std::wstring to = string_of(a, &ICoreWebView2NavigationStartingEventArgs::get_Uri);
        std::string url = narrow(to), page = narrow(address(p));
        BOOL user = FALSE, redirected = FALSE;
        a->get_IsUserInitiated(&user);
        a->get_IsRedirected(&redirected);
        uint32_t where = ons_place(bytes(url), url.size(), bytes(page), page.size(), user && !redirected, false, false);
        if (where == BROWSER) open_outside(to);
        if (where != HERE) a->put_Cancel(TRUE);
    }).p, &t);
    p->web->add_NewWindowRequested(on<ICoreWebView2NewWindowRequestedEventHandler>([p](ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *a) {
        std::wstring to = string_of(a, &ICoreWebView2NewWindowRequestedEventArgs::get_Uri);
        std::string url = narrow(to), page = narrow(address(p));
        Com<ICoreWebView2WindowFeatures> f;
        BOOL sized = FALSE;
        UINT32 w = 0, h = 0;
        a->get_WindowFeatures(f.out());
        if (f) f->get_HasSize(&sized), f->get_Width(&w), f->get_Height(&h);
        uint32_t where = ons_place(bytes(url), url.size(), bytes(page), page.size(), false, true, sized);
        a->put_Handled(TRUE);
        if (where == BROWSER) open_outside(to);
        if (where != WINDOW) return;
        Com<ICoreWebView2Deferral> wait;
        a->GetDeferral(wait.out());
        open_page("", !sized, sized ? SIZE{std::max<LONG>(w, 400), std::max<LONG>(h, 400)} : SIZE{}, {a, wait});
    }).p, &t);
    if (auto w4 = p->web.as<ICoreWebView2_4>()) w4->add_DownloadStarting(on<ICoreWebView2DownloadStartingEventHandler>([p](ICoreWebView2 *, ICoreWebView2DownloadStartingEventArgs *a) {
        if (p->sending.empty()) return;
        std::filesystem::path file = outbox() / std::to_wstring(GetTickCount64()) / std::exchange(p->sending, L"");
        std::error_code e;
        std::filesystem::create_directories(file.parent_path(), e);
        a->put_ResultFilePath(file.c_str());
        a->put_Handled(TRUE);
        Com<ICoreWebView2DownloadOperation> download;
        a->get_DownloadOperation(download.out());
        EventRegistrationToken t;
        download->add_StateChanged(on<ICoreWebView2StateChangedEventHandler>([p, file](ICoreWebView2DownloadOperation *d, IUnknown *) {
            COREWEBVIEW2_DOWNLOAD_STATE state;
            d->get_State(&state);
            if (state == COREWEBVIEW2_DOWNLOAD_STATE_COMPLETED) open_in_slicer(p, file);
            if (state == COREWEBVIEW2_DOWNLOAD_STATE_INTERRUPTED) PostMessageW(p->window, WM_APP + 3, 0, 0);
        }).p, &t);
    }).p, &t);
    p->web->add_WindowCloseRequested(on<ICoreWebView2WindowCloseRequestedEventHandler>([p](ICoreWebView2 *, IUnknown *) { PostMessageW(p->window, WM_CLOSE, 0, 0); }).p, &t);
    p->web->add_ProcessFailed(on<ICoreWebView2ProcessFailedEventHandler>([p](ICoreWebView2 *, ICoreWebView2ProcessFailedEventArgs *a) {
        COREWEBVIEW2_PROCESS_FAILED_KIND kind;
        if (SUCCEEDED(a->get_ProcessFailedKind(&kind)) && kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED) p->web->Reload();
    }).p, &t);
    p->control->add_AcceleratorKeyPressed(on<ICoreWebView2AcceleratorKeyPressedEventHandler>([p](ICoreWebView2Controller *, ICoreWebView2AcceleratorKeyPressedEventArgs *a) {
        COREWEBVIEW2_KEY_EVENT_KIND kind;
        UINT key;
        a->get_KeyEventKind(&kind);
        a->get_VirtualKey(&key);
        if (kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN && shortcut(p, key)) a->put_Handled(TRUE);
    }).p, &t);
}

static Page *open_page(const std::string &url, bool main, SIZE size, std::pair<Com<ICoreWebView2NewWindowRequestedEventArgs>, Com<ICoreWebView2Deferral>> asked) {
    Page *p = new Page;
    p->main = main;
    UINT dpi = GetDpiForSystem();
    if (!size.cx) size = {1440, 900};
    p->window = CreateWindowExW(0, CLASS, L"Onshape", WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, MulDiv(size.cx, dpi, 96), MulDiv(size.cy, dpi, 96), nullptr, nullptr, GetModuleHandleW(nullptr), p);
    open_windows++;
    WINDOWPLACEMENT at = {};
    DWORD n = sizeof at;
    if (main && open_windows == 1 && !RegGetValueW(HKEY_CURRENT_USER, KEY, L"Window", RRF_RT_REG_BINARY, nullptr, &at, &n) && n == sizeof at) {
        if (at.showCmd != SW_SHOWMAXIMIZED) at.showCmd = SW_SHOWNORMAL;
        SetWindowPlacement(p->window, &at);
    } else {
        ShowWindow(p->window, SW_SHOW);
    }
    env->CreateCoreWebView2Controller(p->window, on<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>([p, url, asked](HRESULT, ICoreWebView2Controller *made) {
        if (!made || p->closing) {
            if (asked.second) asked.second->Complete();
            return;
        }
        p->control = Com(made);
        made->get_CoreWebView2(p->web.out());
        set_up(p);
        fit(p);
        if (asked.first) {
            asked.first->put_NewWindow(p->web.p);
            asked.second->Complete();
        } else {
            load(p, url);
        }
        made->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
    }).p);
    return p;
}

static LRESULT CALLBACK window_proc(HWND w, UINT m, WPARAM a, LPARAM b) {
    if (m == WM_NCCREATE) SetWindowLongPtrW(w, GWLP_USERDATA, (LONG_PTR)((CREATESTRUCTW *)b)->lpCreateParams);
    Page *p = (Page *)GetWindowLongPtrW(w, GWLP_USERDATA);
    if (!p) return DefWindowProcW(w, m, a, b);
    switch (m) {
    case WM_CREATE: {
        // Keeps the shadow and rounded corners after the title bar is taken away below.
        MARGINS edge = {0, 0, 1, 0};
        DwmExtendFrameIntoClientArea(w, &edge);
        SetWindowPos(w, nullptr, 0, 0, 0, 0, SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER);
        // In the menu that a right-click on the title bar opens.
        AppendMenuW(GetSystemMenu(w, FALSE), MF_STRING, ABOUT, L"About Onshape");
        return 0;
    }
    case WM_NCCALCSIZE: {
        if (!a) break;
        RECT &r = ((NCCALCSIZE_PARAMS *)b)->rgrc[0];
        LONG top = r.top;
        DefWindowProcW(w, m, a, b);
        UINT dpi = GetDpiForWindow(w);
        r.top = top + (IsZoomed(w) ? GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi) : 0);
        return 0;
    }
    case WM_NCHITTEST: {
        LRESULT hit = DefWindowProcW(w, m, a, b);
        POINT at = {GET_X_LPARAM(b), GET_Y_LPARAM(b)};
        ScreenToClient(w, &at);
        return hit == HTCLIENT && at.y < grip(w) ? HTTOP : hit;
    }
    case WM_ERASEBKGND: {
        RECT r;
        GetClientRect(w, &r);
        HBRUSH brush = CreateSolidBrush(p->color);
        FillRect((HDC)a, &r, brush);
        DeleteObject(brush);
        return 1;
    }
    case WM_GETMINMAXINFO:
        if (p->main) ((MINMAXINFO *)b)->ptMinTrackSize = {scaled(w, 800), scaled(w, 500)};
        return 0;
    case WM_DPICHANGED: {
        RECT *r = (RECT *)b;
        SetWindowPos(w, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
    }
    case WM_SIZE: fit(p); return 0;
    case WM_MOVE: if (p->control) p->control->NotifyParentWindowPositionChanged(); return 0;
    case WM_SETFOCUS: if (p->control) p->control->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC); return 0;
    case WM_ACTIVATE:
        if (LOWORD(a) == WA_INACTIVE && p->web && !p->closing) keep_sign_in(p, [] {});
        if (LOWORD(a) != WA_INACTIVE && (!checked || GetTickCount64() - checked > 86400000)) check(false);
        break;
    case WM_SYSCOMMAND:
        if ((a & 0xFFF0) != ABOUT) break;
        check(true);
        return 0;
    case WM_APP: open_copied_link(w); return 0;
    case WM_APP + 1: {
        std::wstring pair = std::exchange(p->typed, L"");
        if (!pair.empty() && offer_to_save(w)) save_sign_in(pair);
        return 0;
    }
    case WM_CLOSE:
        if (p->closing) return 0;
        p->closing = true;
        remember(p);
        ShowWindow(w, SW_HIDE);
        SetTimer(w, 1, 2000, nullptr); // In case the web view never answers.
        keep_sign_in(p, [w] { PostMessageW(w, WM_TIMER, 1, 0); });
        return 0;
    case WM_APP + 2:
        if (slicer().empty()) tell(w, L"Install Bambu Studio to send parts to it.");
        else send_part(p);
        return 0;
    case WM_APP + 3: tell(w, L"Onshape couldn\u2019t export this part."); return 0;
    case WM_APP + 4: {
        std::unique_ptr<Update> found((Update *)b);
        bool asked = a & 1, reached = a & 2;
        if (reached) update = *found;
        EnumThreadWindows(GetCurrentThreadId(), mark_window, 0);
        std::wstring offer = wide(update.version);
        // A new version is brought up once, and stays in About after that.
        if (!asked && (offer.empty() || offer == setting(L"Offered"))) return 0;
        if (!offer.empty()) set_setting(L"Offered", offer);
        show_version(w, reached);
        return 0;
    }
    case WM_APP + 5:
        if (a) {
            relaunch = true;
            EnumThreadWindows(GetCurrentThreadId(), [](HWND each, LPARAM) -> BOOL { return PostMessageW(each, WM_CLOSE, 0, 0), TRUE; }, 0);
            return 0;
        }
        EnumThreadWindows(GetCurrentThreadId(), mark_window, 0);
        if (MessageBoxW(w, L"Onshape couldn\u2019t update itself.\n\nOpen the download page?", L"Onshape Desktop", MB_YESNO) == IDYES) {
            open_outside(L"https://github.com/" + wide(repo) + L"/releases/latest");
        }
        return 0;
    case WM_TIMER:
        if (a == 1) DestroyWindow(w);
        else KillTimer(w, a), empty_outbox();
        return 0;
    case WM_ENDSESSION: if (a) remember(p); return 0;
    case WM_NCDESTROY:
        SetWindowLongPtrW(w, GWLP_USERDATA, 0);
        if (p->control) p->control->Close();
        // Late web view callbacks may still name this page, so its memory is left to the exit.
        p->web = {}, p->control = {};
        if (!--open_windows) PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(w, m, a, b);
}

void ons_run(const uint8_t *home_url, size_t home_len, const uint8_t *from, size_t from_len, const uint8_t *, size_t, uint64_t cache_limit) {
    // A second launch brings the first one forward.
    HANDLE only = CreateMutexW(nullptr, FALSE, L"OnshapeApp");
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        if (HWND w = FindWindowW(CLASS, nullptr)) {
            if (IsIconic(w)) ShowWindow(w, SW_RESTORE);
            SetForegroundWindow(w);
        }
        return;
    }
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return;
    home.assign((const char *)home_url, home_len);
    repo.assign((const char *)from, from_len);
    empty_outbox();
    // What an update left behind, once the old version has had time to exit.
    std::thread([] { Sleep(3000), DeleteFileW((own_path() + L".old").c_str()); }).detach();

    HINSTANCE me = GetModuleHandleW(nullptr);
    WNDCLASSEXW c = {};
    c.cbSize = sizeof c;
    c.lpfnWndProc = window_proc;
    c.hInstance = me;
    c.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    c.hIcon = LoadIconW(me, MAKEINTRESOURCEW(1));
    c.lpszClassName = CLASS;
    RegisterClassExW(&c);

    SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", (L"--disk-cache-size=" + std::to_wstring(cache_limit)).c_str());
    PWSTR local = nullptr;
    SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local);
    std::wstring folder = std::wstring(local ? local : L".") + L"\\Onshape App";
    CoTaskMemFree(local);
    HRESULT made = CreateCoreWebView2EnvironmentWithOptions(nullptr, folder.c_str(), nullptr, on<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>([](HRESULT, ICoreWebView2Environment *e) {
        if (!e) return PostQuitMessage(1);
        env = Com(e);
        std::string last = narrow(setting(L"Last"));
        open_page(ons_resumable(bytes(last), last.size()) ? last : home, true, {});
    }).p);
    if (FAILED(made)) {
        MessageBoxW(nullptr, L"Onshape needs Microsoft Edge WebView2, which is part of Windows 11. Install it from microsoft.com and open Onshape again.", L"Onshape", MB_ICONINFORMATION);
        return;
    }
    MSG m;
    while (GetMessageW(&m, nullptr, 0, 0) > 0) {
        TranslateMessage(&m);
        DispatchMessageW(&m);
    }
    env = {};
    if (relaunch) {
        CloseHandle(only);
        ShellExecuteW(nullptr, L"open", own_path().c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    }
    CoUninitialize();
}
