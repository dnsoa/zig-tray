//! Windows system tray backend (`Shell_NotifyIconW` + hidden message window).
//!
//! Creates a hidden Win32 window on the caller's main thread; any Win32 message
//! pump (`GetMessageW` / `PeekMessageW` + `DispatchMessageW`) delivers tray clicks
//! and menu commands to `wndProc` without taking over the host message loop.

const std = @import("std");
const model = @import("../model.zig");

const HANDLE = ?*anyopaque;
const HWND = ?*anyopaque;
const HINSTANCE = ?*anyopaque;
const HICON = ?*anyopaque;
const HMENU = ?*anyopaque;
const HBITMAP = ?*anyopaque;
const WPARAM = usize;
const LPARAM = isize;
const LRESULT = isize;
const UINT = u32;
const DWORD = u32;
const BOOL = i32;
const WCHAR = u16;
const ATOM = u16;
const HRESULT = i32;
const LONG = i32;
const LPCWSTR = ?[*:0]const u16;
const LPWSTR = ?[*:0]u16;

const WNDPROC = *const fn (HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;

const POINT = extern struct { x: LONG = 0, y: LONG = 0 };

const GUID = extern struct {
    Data1: u32 = 0,
    Data2: u16 = 0,
    Data3: u16 = 0,
    Data4: [8]u8 = @splat(0),
};

const WNDCLASSEXW = extern struct {
    cbSize: UINT = 0,
    style: UINT = 0,
    lpfnWndProc: ?WNDPROC = null,
    cbClsExtra: c_int = 0,
    cbWndExtra: c_int = 0,
    hInstance: HINSTANCE = null,
    hIcon: HICON = null,
    hCursor: HANDLE = null,
    hbrBackground: HANDLE = null,
    lpszMenuName: LPCWSTR = null,
    lpszClassName: LPCWSTR = null,
    hIconSm: HICON = null,
};

const NOTIFYICONDATAW = extern struct {
    cbSize: DWORD = 0,
    hWnd: HWND = null,
    uID: UINT = 0,
    uFlags: UINT = 0,
    uCallbackMessage: UINT = 0,
    hIcon: HICON = null,
    szTip: [128]WCHAR = @splat(0),
    dwState: DWORD = 0,
    dwStateMask: DWORD = 0,
    szInfo: [256]WCHAR = @splat(0),
    uVersionOrTimeout: UINT = 0,
    szInfoTitle: [64]WCHAR = @splat(0),
    dwInfoFlags: DWORD = 0,
    guidItem: GUID = .{},
    hBalloonIcon: HICON = null,
};

const MENUITEMINFOW = extern struct {
    cbSize: UINT = 0,
    fMask: UINT = 0,
    fType: UINT = 0,
    fState: UINT = 0,
    wID: UINT = 0,
    hSubMenu: HMENU = null,
    hbmpChecked: HBITMAP = null,
    hbmpUnchecked: HBITMAP = null,
    dwItemData: usize = 0,
    dwTypeData: LPWSTR = null,
    cch: UINT = 0,
    hbmpItem: HBITMAP = null,
};

const WM_USER: UINT = 0x0400;
const WM_TRAY_CALLBACK_MESSAGE: UINT = WM_USER + 1;
const WM_COMMAND: UINT = 0x0111;
const WM_INITMENUPOPUP: UINT = 0x0117;
const WM_LBUTTONUP: LPARAM = 0x0202;
const WM_RBUTTONUP: LPARAM = 0x0205;
const NIN_BALLOONUSERCLICK: LPARAM = WM_USER + 5;

const NIM_ADD: DWORD = 0;
const NIM_MODIFY: DWORD = 1;
const NIM_DELETE: DWORD = 2;

const NIF_MESSAGE: UINT = 0x01;
const NIF_ICON: UINT = 0x02;
const NIF_TIP: UINT = 0x04;
const NIF_INFO: UINT = 0x10;
const NIIF_USER: DWORD = 0x04;
const NIIF_LARGE_ICON: DWORD = 0x20;

const TPM_LEFTALIGN: UINT = 0x0000;
const TPM_RIGHTBUTTON: UINT = 0x0002;
const TPM_NONOTIFY: UINT = 0x0080;
const TPM_RETURNCMD: UINT = 0x0100;

const MF_SEPARATOR: UINT = 0x0800;
const MIIM_STATE: UINT = 0x01;
const MIIM_ID: UINT = 0x02;
const MIIM_SUBMENU: UINT = 0x04;
const MIIM_TYPE: UINT = 0x10;
const MIIM_DATA: UINT = 0x20;
const MFS_DISABLED: UINT = 0x03;
const MFS_CHECKED: UINT = 0x08;

const IMAGE_ICON: UINT = 1;
const LR_LOADFROMFILE: UINT = 0x0010;
const LR_DEFAULTCOLOR: UINT = 0x0000;
const SM_CXICON: c_int = 11;
const SM_CYICON: c_int = 12;
const SM_CXSMICON: c_int = 49;
const SM_CYSMICON: c_int = 50;
const ICON_RESOURCE_VERSION: DWORD = 0x00030000;
const CP_UTF8: UINT = 65001;
const S_OK: HRESULT = 0;
const QUNS_ACCEPTS_NOTIFICATIONS: i32 = 5;
const QUNS_APP: i32 = 7;
const ID_TRAY_FIRST: UINT = 1000;

extern "kernel32" fn GetModuleHandleW(lpModuleName: LPCWSTR) callconv(.winapi) HINSTANCE;
extern "kernel32" fn MultiByteToWideChar(CodePage: UINT, dwFlags: DWORD, lpMultiByteStr: [*]const u8, cbMultiByte: c_int, lpWideCharStr: ?[*]u16, cchWideChar: c_int) callconv(.winapi) c_int;

extern "user32" fn RegisterClassExW(lpWndClass: *const WNDCLASSEXW) callconv(.winapi) ATOM;
extern "user32" fn UnregisterClassW(lpClassName: LPCWSTR, hInstance: HINSTANCE) callconv(.winapi) BOOL;
extern "user32" fn CreateWindowExW(dwExStyle: DWORD, lpClassName: LPCWSTR, lpWindowName: LPCWSTR, dwStyle: DWORD, X: c_int, Y: c_int, nWidth: c_int, nHeight: c_int, hWndParent: HWND, hMenu: HMENU, hInstance: HINSTANCE, lpParam: ?*anyopaque) callconv(.winapi) HWND;
extern "user32" fn DefWindowProcW(hWnd: HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn DestroyWindow(hWnd: HWND) callconv(.winapi) BOOL;
extern "user32" fn UpdateWindow(hWnd: HWND) callconv(.winapi) BOOL;
extern "user32" fn SendMessageW(hWnd: HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn PostMessageW(hWnd: HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) BOOL;
extern "user32" fn RegisterWindowMessageW(lpString: LPCWSTR) callconv(.winapi) UINT;
extern "user32" fn CreatePopupMenu() callconv(.winapi) HMENU;
extern "user32" fn DestroyMenu(hMenu: HMENU) callconv(.winapi) BOOL;
extern "user32" fn InsertMenuW(hMenu: HMENU, uPosition: UINT, uFlags: UINT, uIDNewItem: usize, lpNewItem: LPCWSTR) callconv(.winapi) BOOL;
extern "user32" fn InsertMenuItemW(hMenu: HMENU, item: UINT, fByPosition: BOOL, lpmii: *const MENUITEMINFOW) callconv(.winapi) BOOL;
extern "user32" fn GetMenuItemInfoW(hMenu: HMENU, item: UINT, fByPosition: BOOL, lpmii: *MENUITEMINFOW) callconv(.winapi) BOOL;
extern "user32" fn TrackPopupMenu(hMenu: HMENU, uFlags: UINT, x: c_int, y: c_int, nReserved: c_int, hWnd: HWND, prcRect: ?*anyopaque) callconv(.winapi) BOOL;
extern "user32" fn GetCursorPos(lpPoint: *POINT) callconv(.winapi) BOOL;
extern "user32" fn SetForegroundWindow(hWnd: HWND) callconv(.winapi) BOOL;
extern "user32" fn LoadImageW(hInst: HINSTANCE, name: LPCWSTR, type: UINT, cx: c_int, cy: c_int, fuLoad: UINT) callconv(.winapi) HANDLE;
extern "user32" fn DestroyIcon(hIcon: HICON) callconv(.winapi) BOOL;
extern "user32" fn GetSystemMetrics(nIndex: c_int) callconv(.winapi) c_int;
extern "user32" fn LookupIconIdFromDirectoryEx(presbits: [*]const u8, fIcon: BOOL, cxDesired: c_int, cyDesired: c_int, Flags: UINT) callconv(.winapi) c_int;
extern "user32" fn CreateIconFromResourceEx(presbits: [*]const u8, dwResSize: DWORD, fIcon: BOOL, dwVer: DWORD, cxDesired: c_int, cyDesired: c_int, Flags: UINT) callconv(.winapi) HICON;

extern "shell32" fn Shell_NotifyIconW(dwMessage: DWORD, lpData: *NOTIFYICONDATAW) callconv(.winapi) BOOL;
extern "shell32" fn ExtractIconExW(lpszFile: LPCWSTR, nIconIndex: c_int, phiconLarge: ?*HICON, phiconSmall: ?*HICON, nIcons: UINT) callconv(.winapi) UINT;
extern "shell32" fn SHQueryUserNotificationState(pquns: *i32) callconv(.winapi) HRESULT;

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("ZIG_TRAY");
const taskbar_created_name = std.unicode.utf8ToUtf16LeStringLiteral("TaskbarCreated");

var active_backend: ?*Backend = null;

fn popupMenu(self: *Backend, window: HWND) void {
    if (self.hmenu == null) return;
    var p: POINT = .{};
    _ = GetCursorPos(&p);
    _ = SetForegroundWindow(window);
    const cmd = TrackPopupMenu(self.hmenu, TPM_LEFTALIGN | TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY, p.x, p.y, 0, window, null);
    if (cmd != 0) _ = SendMessageW(window, WM_COMMAND, @intCast(cmd), 0);
}

fn wndProc(window: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    if (active_backend) |self| {
        switch (msg) {
            WM_TRAY_CALLBACK_MESSAGE => {
                if (lparam == WM_LBUTTONUP) {
                    if (self.has_click_handler) {
                        self.sink.emit(.tray_click);
                    } else {
                        popupMenu(self, window);
                    }
                    return 0;
                } else if (lparam == WM_RBUTTONUP) {
                    popupMenu(self, window);
                    return 0;
                } else if (lparam == NIN_BALLOONUSERCLICK) {
                    if (self.notif_token != 0) {
                        const tok = self.notif_token;
                        self.notif_token = 0;
                        self.notif_key_hash = 0;
                        self.sink.emit(.{ .notification_click = tok });
                    }
                    return 0;
                }
            },
            WM_COMMAND => {
                if (wparam >= ID_TRAY_FIRST and self.hmenu != null) {
                    var item: MENUITEMINFOW = .{ .cbSize = @sizeOf(MENUITEMINFOW), .fMask = MIIM_ID | MIIM_DATA };
                    if (GetMenuItemInfoW(self.hmenu, @intCast(wparam), 0, &item) != 0 and item.dwItemData > 0) {
                        self.sink.emit(.{ .menu_click = @intCast(item.dwItemData) });
                    }
                    return 0;
                }
            },
            else => {},
        }
        if (msg == self.wm_taskbarcreated and self.wm_taskbarcreated != 0) {
            _ = Shell_NotifyIconW(NIM_ADD, &self.nid);
            return 0;
        }
    }
    return DefWindowProcW(window, msg, wparam, lparam);
}

fn toWide(comptime cap: usize, utf8: [*:0]const u8, out: *[cap]WCHAR) void {
    const written = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, out, @intCast(cap));
    if (written <= 0) out[0] = 0;
}

fn buildMenu(items: []const model.MenuItem, next_wid: *UINT) HMENU {
    const menu = CreatePopupMenu();
    for (items) |item| {
        const wid = next_wid.*;
        next_wid.* += 1;
        if (item.is_separator) {
            _ = InsertMenuW(menu, wid, MF_SEPARATOR, 0, null);
            continue;
        }

        var info: MENUITEMINFOW = .{
            .cbSize = @sizeOf(MENUITEMINFOW),
            .fMask = MIIM_ID | MIIM_TYPE | MIIM_STATE | MIIM_DATA,
            .wID = wid,
            .dwItemData = item.id,
        };
        if (item.submenu.len != 0) {
            info.fMask |= MIIM_SUBMENU;
            info.hSubMenu = buildMenu(item.submenu, next_wid);
        }
        if (item.disabled) info.fState |= MFS_DISABLED;
        if (item.checked) info.fState |= MFS_CHECKED;

        var wide: [512]WCHAR = undefined;
        toWide(512, item.text.ptr, &wide);
        info.dwTypeData = @ptrCast(&wide);
        _ = InsertMenuItemW(menu, wid, 1, &info);
    }
    return menu;
}

fn iconFromData(data: []const u8, cx: c_int, cy: c_int) HICON {
    if (data.len == 0) return null;
    const offset = LookupIconIdFromDirectoryEx(data.ptr, 1, cx, cy, LR_DEFAULTCOLOR);
    if (offset <= 0) return null;
    const start: usize = @intCast(offset);
    if (start >= data.len) return null;
    return CreateIconFromResourceEx(data.ptr + start, @intCast(data.len - start), 1, ICON_RESOURCE_VERSION, cx, cy, LR_DEFAULTCOLOR);
}

fn fetchIcon(path: [*:0]const u8, large: bool) HICON {
    var wide_buf: [1024]WCHAR = undefined;
    toWide(1024, path, &wide_buf);
    const wpath: LPCWSTR = @ptrCast(&wide_buf);
    if (large) {
        const dim = GetSystemMetrics(SM_CXICON) * 2;
        return LoadImageW(null, wpath, IMAGE_ICON, dim, GetSystemMetrics(SM_CYICON) * 2, LR_LOADFROMFILE);
    }
    var icon: HICON = null;
    _ = ExtractIconExW(wpath, 0, null, &icon, 1);
    return icon;
}

pub const Backend = struct {
    sink: model.EventSink,
    wc: WNDCLASSEXW = .{},
    nid: NOTIFYICONDATAW = .{},
    hwnd: HWND = null,
    hmenu: HMENU = null,
    prev_small_icon: HICON = null,
    prev_balloon_icon: HICON = null,
    wm_taskbarcreated: UINT = 0,
    notif_token: u32 = 0,
    notif_key_hash: u64 = 0,
    has_click_handler: bool = false,

    pub fn init(self: *Backend, _: std.mem.Allocator, spec: model.TraySpec, sink: model.EventSink) !void {
        self.* = .{
            .sink = sink,
            .wm_taskbarcreated = RegisterWindowMessageW(taskbar_created_name),
        };
        active_backend = self;

        self.wc = .{
            .cbSize = @sizeOf(WNDCLASSEXW),
            .lpfnWndProc = &wndProc,
            .hInstance = GetModuleHandleW(null),
            .lpszClassName = class_name,
        };
        _ = RegisterClassExW(&self.wc);

        self.hwnd = CreateWindowExW(0, class_name, null, 0, 0, 0, 0, 0, null, null, GetModuleHandleW(null), null);
        if (self.hwnd == null) return error.TrayInitFailed;
        _ = UpdateWindow(self.hwnd);

        self.nid = .{
            .cbSize = @sizeOf(NOTIFYICONDATAW),
            .hWnd = self.hwnd,
            .uID = 0,
            .uFlags = NIF_ICON | NIF_MESSAGE,
            .uCallbackMessage = WM_TRAY_CALLBACK_MESSAGE,
        };
        _ = Shell_NotifyIconW(NIM_ADD, &self.nid);
        self.update(spec);
    }

    pub fn update(self: *Backend, spec: model.TraySpec) void {
        if (self.hwnd == null) return;
        self.has_click_handler = spec.has_click_handler;

        var next_wid: UINT = ID_TRAY_FIRST;
        const prev_menu = self.hmenu;
        self.hmenu = if (spec.menu.len > 0) buildMenu(spec.menu, &next_wid) else null;
        if (self.hmenu != null) _ = SendMessageW(self.hwnd, WM_INITMENUPOPUP, @intFromPtr(self.hmenu), 0);

        var small: HICON = null;
        if (spec.icon_data) |data| {
            small = iconFromData(data, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON));
        } else if (spec.icon) |path| {
            if (path.len > 0) small = fetchIcon(path.ptr, false);
        }
        if (small != null) {
            if (self.prev_small_icon) |old| _ = DestroyIcon(old);
            self.prev_small_icon = small;
            self.nid.hIcon = small;
        }

        const tip_text = spec.tooltip orelse spec.title;
        if (tip_text) |tip| {
            toWide(128, tip.ptr, &self.nid.szTip);
            self.nid.uFlags |= NIF_TIP;
        } else {
            self.nid.szTip[0] = 0;
        }

        _ = Shell_NotifyIconW(NIM_MODIFY, &self.nid);
        if (prev_menu != null) _ = DestroyMenu(prev_menu);
    }

    pub fn pump(_: *Backend) void {}

    pub fn showMenu(self: *Backend) void {
        if (self.hwnd != null) {
            _ = PostMessageW(self.hwnd, WM_TRAY_CALLBACK_MESSAGE, 0, WM_RBUTTONUP);
        }
    }

    pub fn showNotification(self: *Backend, n: model.NotificationSpec) void {
        if (self.hwnd == null) return;
        var quns: i32 = 0;
        if (SHQueryUserNotificationState(&quns) != S_OK or (quns != QUNS_ACCEPTS_NOTIFICATIONS and quns != QUNS_APP)) return;

        self.nid.hBalloonIcon = null;
        self.nid.dwInfoFlags = 0;
        if (n.icon) |ic| {
            if (ic.len > 0) {
                const balloon = fetchIcon(ic.ptr, true);
                if (balloon != null) {
                    if (self.prev_balloon_icon) |old| _ = DestroyIcon(old);
                    self.prev_balloon_icon = balloon;
                    self.nid.hBalloonIcon = balloon;
                    self.nid.dwInfoFlags = NIIF_USER | NIIF_LARGE_ICON;
                }
            }
        }
        self.notif_token = n.token;
        self.notif_key_hash = model.hashNotifId(n.id);
        toWide(64, n.title.ptr, &self.nid.szInfoTitle);
        toWide(256, n.text.ptr, &self.nid.szInfo);
        self.nid.uFlags |= NIF_INFO;
        _ = Shell_NotifyIconW(NIM_MODIFY, &self.nid);
        self.nid.uFlags &= ~NIF_INFO;
    }

    pub fn clearNotification(self: *Backend, id: ?[:0]const u8) void {
        if (self.hwnd == null) return;
        if (id) |some_id| {
            if (self.notif_token == 0 or self.notif_key_hash != model.hashNotifId(some_id)) return;
        }
        self.notif_token = 0;
        self.notif_key_hash = 0;
        self.nid.szInfoTitle[0] = 0;
        self.nid.szInfo[0] = 0;
        self.nid.uFlags |= NIF_INFO;
        _ = Shell_NotifyIconW(NIM_MODIFY, &self.nid);
        self.nid.uFlags &= ~NIF_INFO;
    }

    pub fn deinit(self: *Backend) void {
        if (active_backend == self) active_backend = null;
        if (self.hwnd != null) {
            _ = Shell_NotifyIconW(NIM_DELETE, &self.nid);
            _ = DestroyWindow(self.hwnd);
            self.hwnd = null;
        }
        if (self.hmenu != null) {
            _ = DestroyMenu(self.hmenu);
            self.hmenu = null;
        }
        if (self.prev_small_icon) |old| _ = DestroyIcon(old);
        if (self.prev_balloon_icon) |old| _ = DestroyIcon(old);
        self.prev_small_icon = null;
        self.prev_balloon_icon = null;
        _ = UnregisterClassW(class_name, GetModuleHandleW(null));
    }
};
