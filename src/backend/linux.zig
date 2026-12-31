//! Linux system tray backend — StatusNotifierItem (SNI) + `com.canonical.dbusmenu` over `libdbus-1`.
//!
//! Zero `@cImport`, zero GTK/Qt dependency. Spawns a lightweight background
//! `poll()` watcher on the D-Bus unix fd so the host main thread sleeps deeply
//! when idle and wakes immediately via `WakeHook` when the desktop panel queries
//! or clicks the tray.

const std = @import("std");
const model = @import("../model.zig");

const DBusConnection = anyopaque;
const DBusMessage = anyopaque;
const dbus_bool_t = u32;
const DBusHandlerResult = c_int;

const DBUS_BUS_SESSION: c_int = 0;
const DBUS_DISPATCH_DATA_REMAINS: c_int = 0;
const DBUS_HANDLER_RESULT_HANDLED: DBusHandlerResult = 0;
const DBUS_HANDLER_RESULT_NOT_YET_HANDLED: DBusHandlerResult = 1;

const T_BOOLEAN: c_int = 'b';
const T_INT32: c_int = 'i';
const T_UINT32: c_int = 'u';
const T_STRING: c_int = 's';
const T_OBJECT_PATH: c_int = 'o';
const T_ARRAY: c_int = 'a';
const T_VARIANT: c_int = 'v';
const T_STRUCT: c_int = 'r';
const T_DICT_ENTRY: c_int = 'e';

const SNI_PATH: [*:0]const u8 = "/StatusNotifierItem";
const SNI_IFACE: [*:0]const u8 = "org.kde.StatusNotifierItem";
const MENU_PATH: [*:0]const u8 = "/MenuBar";
const MENU_IFACE: [*:0]const u8 = "com.canonical.dbusmenu";
const PROP_IFACE: [*:0]const u8 = "org.freedesktop.DBus.Properties";
const INTROSPECT_IFACE: [*:0]const u8 = "org.freedesktop.DBus.Introspectable";
const WATCHER_NAME: [*:0]const u8 = "org.kde.StatusNotifierWatcher";
const WATCHER_PATH: [*:0]const u8 = "/StatusNotifierWatcher";
const NOTIF_IFACE: [*:0]const u8 = "org.freedesktop.Notifications";
const NOTIF_PATH: [*:0]const u8 = "/org/freedesktop/Notifications";
const NOTIF_MATCH_RULE: [*:0]const u8 = "type='signal',interface='org.freedesktop.Notifications',path='/org/freedesktop/Notifications'";
const ERR_INVALID_ARGS: [*:0]const u8 = "org.freedesktop.DBus.Error.InvalidArgs";

const DBusError = extern struct {
    name: ?[*:0]const u8 = null,
    message: ?[*:0]const u8 = null,
    bits: c_uint = 0,
    padding1: ?*anyopaque = null,
};

const DBusMessageIter = extern struct {
    dummy1: ?*anyopaque = null,
    dummy2: ?*anyopaque = null,
    dummy3: u32 = 0,
    dummy4: c_int = 0,
    dummy5: c_int = 0,
    dummy6: c_int = 0,
    dummy7: c_int = 0,
    dummy8: c_int = 0,
    dummy9: c_int = 0,
    dummy10: c_int = 0,
    dummy11: c_int = 0,
    pad1: c_int = 0,
    pad2: ?*anyopaque = null,
    pad3: ?*anyopaque = null,
};

const DBusObjectPathUnregisterFunction = *const fn (?*DBusConnection, ?*anyopaque) callconv(.c) void;
const DBusObjectPathMessageFunction = *const fn (?*DBusConnection, ?*DBusMessage, ?*anyopaque) callconv(.c) DBusHandlerResult;
const DBusHandleMessageFunction = *const fn (?*DBusConnection, ?*DBusMessage, ?*anyopaque) callconv(.c) DBusHandlerResult;
const DBusFreeFunction = *const fn (?*anyopaque) callconv(.c) void;

const DBusObjectPathVTable = extern struct {
    unregister_function: ?DBusObjectPathUnregisterFunction = null,
    message_function: ?DBusObjectPathMessageFunction = null,
    dbus_internal_pad1: ?*anyopaque = null,
    dbus_internal_pad2: ?*anyopaque = null,
    dbus_internal_pad3: ?*anyopaque = null,
    dbus_internal_pad4: ?*anyopaque = null,
};

const pollfd = extern struct {
    fd: c_int,
    events: i16,
    revents: i16,
};
const POLLIN: i16 = 0x0001;

extern "c" fn poll(fds: [*]pollfd, nfds: c_ulong, timeout: c_int) c_int;
extern "c" fn getpid() c_int;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn realpath(path: [*:0]const u8, resolved_path: [*]u8) ?[*:0]u8;
extern "c" fn fopen(pathname: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn fwrite(ptr: *const anyopaque, size: usize, nmemb: usize, stream: *anyopaque) usize;
extern "c" fn fclose(stream: *anyopaque) c_int;
extern "c" fn unlink(pathname: [*:0]const u8) c_int;

extern fn dbus_error_init(err: *DBusError) void;
extern fn dbus_error_free(err: *DBusError) void;
extern fn dbus_bus_get(bus_type: c_int, err: *DBusError) ?*DBusConnection;
extern fn dbus_bus_request_name(conn: *DBusConnection, name: [*:0]const u8, flags: c_uint, err: *DBusError) c_int;
extern fn dbus_bus_add_match(conn: *DBusConnection, rule: [*:0]const u8, err: *DBusError) void;
extern fn dbus_bus_remove_match(conn: *DBusConnection, rule: [*:0]const u8, err: *DBusError) void;
extern fn dbus_connection_get_unix_fd(conn: *DBusConnection, fd: *c_int) dbus_bool_t;
extern fn dbus_connection_add_filter(conn: *DBusConnection, function: DBusHandleMessageFunction, user_data: ?*anyopaque, free_data_function: ?DBusFreeFunction) dbus_bool_t;
extern fn dbus_connection_remove_filter(conn: *DBusConnection, function: DBusHandleMessageFunction, user_data: ?*anyopaque) void;
extern fn dbus_connection_register_object_path(conn: *DBusConnection, path: [*:0]const u8, vtable: *const DBusObjectPathVTable, user_data: ?*anyopaque) dbus_bool_t;
extern fn dbus_connection_unregister_object_path(conn: *DBusConnection, path: [*:0]const u8) dbus_bool_t;
extern fn dbus_connection_read_write_dispatch(conn: *DBusConnection, timeout_milliseconds: c_int) dbus_bool_t;
extern fn dbus_connection_get_dispatch_status(conn: *DBusConnection) c_int;
extern fn dbus_connection_dispatch(conn: *DBusConnection) c_int;
extern fn dbus_connection_send(conn: *DBusConnection, message: *DBusMessage, client_serial: ?*u32) dbus_bool_t;
extern fn dbus_connection_send_with_reply_and_block(conn: *DBusConnection, message: *DBusMessage, timeout_milliseconds: c_int, err: *DBusError) ?*DBusMessage;
extern fn dbus_connection_flush(conn: *DBusConnection) void;

extern fn dbus_message_new_method_call(bus_name: ?[*:0]const u8, path: [*:0]const u8, iface: ?[*:0]const u8, method: [*:0]const u8) ?*DBusMessage;
extern fn dbus_message_new_method_return(method_call: *DBusMessage) ?*DBusMessage;
extern fn dbus_message_new_signal(path: [*:0]const u8, iface: [*:0]const u8, name: [*:0]const u8) ?*DBusMessage;
extern fn dbus_message_new_error(reply_to: *DBusMessage, error_name: [*:0]const u8, error_message: ?[*:0]const u8) ?*DBusMessage;
extern fn dbus_message_unref(message: *DBusMessage) void;
extern fn dbus_message_is_method_call(message: *DBusMessage, iface: [*:0]const u8, method: [*:0]const u8) dbus_bool_t;
extern fn dbus_message_is_signal(message: *DBusMessage, iface: [*:0]const u8, signal_name: [*:0]const u8) dbus_bool_t;

extern fn dbus_message_iter_init(message: *DBusMessage, iter: *DBusMessageIter) dbus_bool_t;
extern fn dbus_message_iter_init_append(message: *DBusMessage, iter: *DBusMessageIter) void;
extern fn dbus_message_iter_get_arg_type(iter: *DBusMessageIter) c_int;
extern fn dbus_message_iter_get_basic(iter: *DBusMessageIter, value: *anyopaque) void;
extern fn dbus_message_iter_next(iter: *DBusMessageIter) dbus_bool_t;
extern fn dbus_message_iter_recurse(iter: *DBusMessageIter, sub: *DBusMessageIter) void;
extern fn dbus_message_iter_append_basic(iter: *DBusMessageIter, value_type: c_int, value: *const anyopaque) dbus_bool_t;
extern fn dbus_message_iter_open_container(iter: *DBusMessageIter, container_type: c_int, contained_signature: ?[*:0]const u8, sub: *DBusMessageIter) dbus_bool_t;
extern fn dbus_message_iter_close_container(iter: *DBusMessageIter, sub: *DBusMessageIter) dbus_bool_t;

const MenuNode = struct {
    callback_id: u32 = 0,
    /// Owned copy duplicated with `gpa.dupeSentinel` so callers may free `TraySpec` right after `init`/`update`.
    label: ?[:0]u8 = null,
    disabled: bool = false,
    checked: bool = false,
    checkbox: bool = false,
    is_separator: bool = false,
    children: std.ArrayList(i32) = .empty,

    fn labelZ(self: MenuNode) [*:0]const u8 {
        return if (self.label) |l| l.ptr else "";
    }
};

var active_backend: ?*Backend = null;

fn appendStr(it: *DBusMessageIter, s: [*:0]const u8) void {
    var p: [*:0]const u8 = s;
    _ = dbus_message_iter_append_basic(it, T_STRING, @ptrCast(&p));
}

fn appendVariantBool(it: *DBusMessageIter, val: bool) void {
    var v: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(it, T_VARIANT, "b", &v);
    var b: dbus_bool_t = if (val) 1 else 0;
    _ = dbus_message_iter_append_basic(&v, T_BOOLEAN, @ptrCast(&b));
    _ = dbus_message_iter_close_container(it, &v);
}

fn appendVariantInt(it: *DBusMessageIter, val: i32) void {
    var v: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(it, T_VARIANT, "i", &v);
    var iv: i32 = val;
    _ = dbus_message_iter_append_basic(&v, T_INT32, @ptrCast(&iv));
    _ = dbus_message_iter_close_container(it, &v);
}

fn appendVariantStr(it: *DBusMessageIter, sig: [*:0]const u8, dtype: c_int, s: [*:0]const u8) void {
    var v: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(it, T_VARIANT, sig, &v);
    var p: [*:0]const u8 = s;
    _ = dbus_message_iter_append_basic(&v, dtype, @ptrCast(&p));
    _ = dbus_message_iter_close_container(it, &v);
}

fn dictStr(arr: *DBusMessageIter, key: [*:0]const u8, val: [*:0]const u8) void {
    var e: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(arr, T_DICT_ENTRY, null, &e);
    appendStr(&e, key);
    appendVariantStr(&e, "s", T_STRING, val);
    _ = dbus_message_iter_close_container(arr, &e);
}

fn dictObjPath(arr: *DBusMessageIter, key: [*:0]const u8, val: [*:0]const u8) void {
    var e: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(arr, T_DICT_ENTRY, null, &e);
    appendStr(&e, key);
    appendVariantStr(&e, "o", T_OBJECT_PATH, val);
    _ = dbus_message_iter_close_container(arr, &e);
}

fn dictBool(arr: *DBusMessageIter, key: [*:0]const u8, val: bool) void {
    var e: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(arr, T_DICT_ENTRY, null, &e);
    appendStr(&e, key);
    appendVariantBool(&e, val);
    _ = dbus_message_iter_close_container(arr, &e);
}

fn dictInt(arr: *DBusMessageIter, key: [*:0]const u8, val: i32) void {
    var e: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(arr, T_DICT_ENTRY, null, &e);
    appendStr(&e, key);
    appendVariantInt(&e, val);
    _ = dbus_message_iter_close_container(arr, &e);
}

fn dictUint(arr: *DBusMessageIter, key: [*:0]const u8, val: u32) void {
    var e: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(arr, T_DICT_ENTRY, null, &e);
    appendStr(&e, key);
    var v: DBusMessageIter = .{};
    _ = dbus_message_iter_open_container(&e, T_VARIANT, "u", &v);
    var uv: u32 = val;
    _ = dbus_message_iter_append_basic(&v, T_UINT32, @ptrCast(&uv));
    _ = dbus_message_iter_close_container(&e, &v);
    _ = dbus_message_iter_close_container(arr, &e);
}

fn copyZ(dst: []u8, src: []const u8) void {
    const n = @min(src.len, dst.len - 1);
    @memcpy(dst[0..n], src[0..n]);
    dst[n] = 0;
}

fn tmpDir() []const u8 {
    if (getenv("XDG_RUNTIME_DIR")) |d| return std.mem.span(d);
    if (getenv("TMPDIR")) |d| return std.mem.span(d);
    return "/tmp";
}

fn notifFilter(_: ?*DBusConnection, msg_opt: ?*DBusMessage, _: ?*anyopaque) callconv(.c) DBusHandlerResult {
    const self = active_backend orelse return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
    const msg = msg_opt orelse return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;

    if (dbus_message_is_signal(msg, NOTIF_IFACE, "ActionInvoked") != 0) {
        var it: DBusMessageIter = .{};
        if (dbus_message_iter_init(msg, &it) != 0 and dbus_message_iter_get_arg_type(&it) == T_UINT32) {
            var id: u32 = 0;
            dbus_message_iter_get_basic(&it, @ptrCast(&id));
            _ = dbus_message_iter_next(&it);
            if (id != 0 and dbus_message_iter_get_arg_type(&it) == T_STRING) {
                var act_ptr: [*:0]const u8 = undefined;
                dbus_message_iter_get_basic(&it, @ptrCast(&act_ptr));
                if (std.mem.eql(u8, std.mem.span(act_ptr), "default")) {
                    if (self.notifs.tokenForDaemonId(id)) |tok| {
                        if (tok != 0) self.sink.emit(.{ .notification_click = tok });
                    }
                }
            }
        }
        return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
    }

    if (dbus_message_is_signal(msg, NOTIF_IFACE, "NotificationClosed") != 0) {
        var it: DBusMessageIter = .{};
        if (dbus_message_iter_init(msg, &it) != 0 and dbus_message_iter_get_arg_type(&it) == T_UINT32) {
            var id: u32 = 0;
            dbus_message_iter_get_basic(&it, @ptrCast(&id));
            if (id != 0) _ = self.notifs.removeByDaemonId(id);
        }
        return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
    }

    return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
}

fn sniMessage(_: ?*DBusConnection, msg_opt: ?*DBusMessage, _: ?*anyopaque) callconv(.c) DBusHandlerResult {
    const self = active_backend orelse return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
    const msg = msg_opt orelse return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;

    if (dbus_message_is_method_call(msg, INTROSPECT_IFACE, "Introspect") != 0) {
        self.introspect(msg, "<node><interface name=\"org.kde.StatusNotifierItem\"/></node>");
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, PROP_IFACE, "GetAll") != 0) {
        self.handleGetAll(msg, true);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, PROP_IFACE, "Get") != 0) {
        self.handleSniGet(msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, SNI_IFACE, "Activate") != 0) {
        self.replyEmpty(msg);
        if (self.has_click_handler) self.sink.emit(.tray_click);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, SNI_IFACE, "SecondaryActivate") != 0 or
        dbus_message_is_method_call(msg, SNI_IFACE, "ContextMenu") != 0 or
        dbus_message_is_method_call(msg, SNI_IFACE, "Scroll") != 0)
    {
        self.replyEmpty(msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
}

fn menuMessage(_: ?*DBusConnection, msg_opt: ?*DBusMessage, _: ?*anyopaque) callconv(.c) DBusHandlerResult {
    const self = active_backend orelse return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
    const msg = msg_opt orelse return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;

    if (dbus_message_is_method_call(msg, INTROSPECT_IFACE, "Introspect") != 0) {
        self.introspect(msg, "<node><interface name=\"com.canonical.dbusmenu\"/></node>");
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, PROP_IFACE, "GetAll") != 0) {
        self.handleGetAll(msg, false);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, MENU_IFACE, "GetLayout") != 0) {
        self.handleGetLayout(msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, MENU_IFACE, "GetGroupProperties") != 0) {
        self.handleGetGroupProperties(msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, MENU_IFACE, "GetProperty") != 0) {
        self.handleGetProperty(msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, MENU_IFACE, "AboutToShow") != 0) {
        self.handleAboutToShow(msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, MENU_IFACE, "AboutToShowGroup") != 0) {
        self.handleAboutToShowGroup(msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, MENU_IFACE, "Event") != 0) {
        self.replyEmpty(msg);
        self.flush();
        self.handleEvent(msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (dbus_message_is_method_call(msg, MENU_IFACE, "EventGroup") != 0) {
        var clicked: [64]i32 = undefined;
        const n = collectClickedIds(msg, &clicked);
        self.replyEventGroup(msg);
        self.flush();
        for (clicked[0..n]) |id| self.dispatchNodeClick(id);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
}

fn collectClickedIds(msg: *DBusMessage, out: []i32) usize {
    var n: usize = 0;
    var it: DBusMessageIter = .{};
    if (dbus_message_iter_init(msg, &it) == 0) return 0;
    if (dbus_message_iter_get_arg_type(&it) != T_ARRAY) return 0;
    var arr: DBusMessageIter = .{};
    dbus_message_iter_recurse(&it, &arr);
    while (dbus_message_iter_get_arg_type(&arr) == T_STRUCT and n < out.len) : (_ = dbus_message_iter_next(&arr)) {
        var st: DBusMessageIter = .{};
        dbus_message_iter_recurse(&arr, &st);
        if (dbus_message_iter_get_arg_type(&st) != T_INT32) continue;
        var id: i32 = 0;
        dbus_message_iter_get_basic(&st, @ptrCast(&id));
        _ = dbus_message_iter_next(&st);
        if (dbus_message_iter_get_arg_type(&st) != T_STRING) continue;
        var ep: [*:0]const u8 = undefined;
        dbus_message_iter_get_basic(&st, @ptrCast(&ep));
        if (!std.mem.eql(u8, std.mem.span(ep), "clicked")) continue;
        out[n] = id;
        n += 1;
    }
    return n;
}

pub const Backend = struct {
    gpa: std.mem.Allocator,
    sink: model.EventSink,
    wake_ctx: ?*anyopaque = null,
    wake_fn: ?*const fn (?*anyopaque) void = null,

    conn: ?*DBusConnection = null,
    dbus_fd: c_int = -1,
    watcher_running: std.atomic.Value(bool) = .init(false),
    watcher_armed: std.atomic.Value(bool) = .init(true),
    watcher_thread: ?std.Thread = null,

    revision: u32 = 1,
    notifs: model.NotifTable = .{},
    filter_installed: bool = false,
    has_click_handler: bool = false,
    have_icon: bool = false,
    icon_seq: u32 = 0,
    icon_sig: u64 = 0,
    icon_sig_valid: bool = false,

    bus_name_buf: [128]u8 = @splat(0),
    app_id_buf: [128]u8 = @splat(0),
    title_buf: [256]u8 = @splat(0),
    icon_name_buf: [512]u8 = @splat(0),
    icon_theme_buf: [4096]u8 = @splat(0),
    notif_icon_buf: [4104]u8 = @splat(0),
    prev_icon_path: [4096]u8 = @splat(0),
    prev_icon_path_len: usize = 0,

    sni_vtable: DBusObjectPathVTable = .{},
    menu_vtable: DBusObjectPathVTable = .{},
    nodes: std.ArrayList(MenuNode) = .empty,

    pub fn setWakeHook(self: *Backend, ctx: ?*anyopaque, fn_: ?*const fn (?*anyopaque) void) void {
        self.wake_ctx = ctx;
        self.wake_fn = fn_;
    }

    pub fn init(self: *Backend, gpa: std.mem.Allocator, spec: model.TraySpec, sink: model.EventSink) !void {
        self.* = .{ .gpa = gpa, .sink = sink };
        active_backend = self;

        var err: DBusError = .{};
        dbus_error_init(&err);
        const co = dbus_bus_get(DBUS_BUS_SESSION, &err) orelse {
            dbus_error_free(&err);
            return error.TrayInitFailed;
        };
        self.conn = co;

        const name = std.mem.printSentinel(&self.bus_name_buf, "org.kde.StatusNotifierItem-{d}-1", .{getpid()}, 0) catch return error.TrayInitFailed;
        _ = dbus_bus_request_name(co, name.ptr, 0, &err);
        dbus_error_free(&err);

        self.sni_vtable = .{ .message_function = &sniMessage };
        self.menu_vtable = .{ .message_function = &menuMessage };
        _ = dbus_connection_register_object_path(co, SNI_PATH, &self.sni_vtable, null);
        _ = dbus_connection_register_object_path(co, MENU_PATH, &self.menu_vtable, null);
        if (dbus_connection_add_filter(co, &notifFilter, null, null) != 0) {
            self.filter_installed = true;
            var match_err: DBusError = .{};
            dbus_error_init(&match_err);
            dbus_bus_add_match(co, NOTIF_MATCH_RULE, &match_err);
            dbus_error_free(&match_err);
        }

        self.applySpec(spec, false);
        self.registerWithWatcher();
        self.flush();

        if (dbus_connection_get_unix_fd(co, &self.dbus_fd) != 0 and self.dbus_fd >= 0) {
            self.watcher_running.store(true, .release);
            self.watcher_thread = std.Thread.spawn(.{}, watchLoop, .{self}) catch null;
        }
    }

    fn watchLoop(self: *Backend) void {
        var pfds = [_]pollfd{.{ .fd = self.dbus_fd, .events = POLLIN, .revents = 0 }};
        while (self.watcher_running.load(.acquire)) {
            if (!self.watcher_armed.load(.acquire)) {
                var empty: [1]pollfd = .{.{ .fd = -1, .events = 0, .revents = 0 }};
                _ = poll(&empty, 0, 10);
                continue;
            }
            const rc = poll(&pfds, 1, 50);
            if (rc > 0 and (pfds[0].revents & POLLIN) != 0) {
                self.watcher_armed.store(false, .release);
                if (self.wake_fn) |wf| wf(self.wake_ctx);
            }
        }
    }

    pub fn pump(self: *Backend) void {
        const co = self.conn orelse return;
        _ = dbus_connection_read_write_dispatch(co, 0);
        while (self.conn) |c_live| {
            if (dbus_connection_get_dispatch_status(c_live) != DBUS_DISPATCH_DATA_REMAINS) break;
            _ = dbus_connection_dispatch(c_live);
        }
        self.watcher_armed.store(true, .release);
    }

    pub fn update(self: *Backend, spec: model.TraySpec) void {
        if (self.conn == null) return;
        self.applySpec(spec, true);
    }

    pub fn showMenu(_: *Backend) void {}

    pub fn showNotification(self: *Backend, n: model.NotificationSpec) void {
        const co = self.conn orelse return;
        const m = dbus_message_new_method_call(NOTIF_IFACE, NOTIF_PATH, NOTIF_IFACE, "Notify") orelse return;
        defer dbus_message_unref(m);

        const key_hash = model.hashNotifId(n.id);
        var it: DBusMessageIter = .{};
        dbus_message_iter_init_append(m, &it);
        appendStr(&it, self.appIdZ());
        var replaces: u32 = self.notifs.daemonIdForKey(key_hash);
        _ = dbus_message_iter_append_basic(&it, T_UINT32, @ptrCast(&replaces));
        appendStr(&it, if (n.icon) |ic| ic.ptr else self.notifIconZ());
        appendStr(&it, n.title.ptr);
        appendStr(&it, n.text.ptr);

        var actions: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&it, T_ARRAY, "s", &actions);
        if (n.has_click_handler) {
            appendStr(&actions, "default");
            appendStr(&actions, "");
        }
        _ = dbus_message_iter_close_container(&it, &actions);

        var hints: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&it, T_ARRAY, "{sv}", &hints);
        _ = dbus_message_iter_close_container(&it, &hints);

        var timeout: i32 = -1;
        _ = dbus_message_iter_append_basic(&it, T_INT32, @ptrCast(&timeout));

        var err: DBusError = .{};
        dbus_error_init(&err);
        const reply = dbus_connection_send_with_reply_and_block(co, m, 1000, &err);
        dbus_error_free(&err);
        if (reply) |r| {
            defer dbus_message_unref(r);
            var rit: DBusMessageIter = .{};
            if (dbus_message_iter_init(r, &rit) != 0 and dbus_message_iter_get_arg_type(&rit) == T_UINT32) {
                var daemon_id: u32 = 0;
                dbus_message_iter_get_basic(&rit, @ptrCast(&daemon_id));
                if (daemon_id != 0) self.notifs.put(key_hash, daemon_id, n.token);
            }
        }
    }

    fn sendCloseNotification(co: *DBusConnection, daemon_id: u32) void {
        if (daemon_id == 0) return;
        const m = dbus_message_new_method_call(NOTIF_IFACE, NOTIF_PATH, NOTIF_IFACE, "CloseNotification") orelse return;
        var it: DBusMessageIter = .{};
        dbus_message_iter_init_append(m, &it);
        var idv: u32 = daemon_id;
        _ = dbus_message_iter_append_basic(&it, T_UINT32, @ptrCast(&idv));
        _ = dbus_connection_send(co, m, null);
        dbus_message_unref(m);
    }

    pub fn clearNotification(self: *Backend, id: ?[:0]const u8) void {
        const co = self.conn orelse return;
        if (id) |some_id| {
            if (self.notifs.takeDaemonIdByKey(model.hashNotifId(some_id))) |daemon_id| {
                sendCloseNotification(co, daemon_id);
            }
            return;
        }
        for (&self.notifs.slots) |*s| {
            if (s.daemon_id != 0) {
                sendCloseNotification(co, s.daemon_id);
                s.* = .{};
            }
        }
    }

    pub fn deinit(self: *Backend) void {
        if (active_backend == self) active_backend = null;
        if (self.watcher_running.swap(false, .acq_rel)) {
            if (self.watcher_thread) |t| {
                t.join();
                self.watcher_thread = null;
            }
        }
        self.clearNotification(null);
        if (self.conn) |co| {
            if (self.filter_installed) {
                var match_err: DBusError = .{};
                dbus_error_init(&match_err);
                dbus_bus_remove_match(co, NOTIF_MATCH_RULE, &match_err);
                dbus_error_free(&match_err);
                dbus_connection_remove_filter(co, &notifFilter, null);
                self.filter_installed = false;
            }
            _ = dbus_connection_unregister_object_path(co, SNI_PATH);
            _ = dbus_connection_unregister_object_path(co, MENU_PATH);
            dbus_connection_flush(co);
            self.conn = null;
        }
        self.freeNodes();
        self.nodes.deinit(self.gpa);
        self.unlinkPrevIcon();
    }

    fn freeNodes(self: *Backend) void {
        for (self.nodes.items) |*n| {
            if (n.label) |l| self.gpa.free(l);
            n.children.deinit(self.gpa);
        }
        self.nodes.clearRetainingCapacity();
    }

    fn rebuildMenu(self: *Backend, items: []const model.MenuItem) void {
        self.freeNodes();
        self.nodes.append(self.gpa, .{}) catch return;
        self.addItems(0, items);
    }

    fn addItems(self: *Backend, parent_id: i32, items: []const model.MenuItem) void {
        for (items) |item| {
            const id: i32 = @intCast(self.nodes.items.len);
            const label_copy: ?[:0]u8 = if (item.text.len > 0)
                self.gpa.dupeSentinel(u8, item.text, 0) catch return
            else
                null;
            self.nodes.append(self.gpa, .{
                .callback_id = item.id,
                .label = label_copy,
                .disabled = item.disabled,
                .checked = item.checked,
                .checkbox = item.checkbox,
                .is_separator = item.is_separator,
            }) catch {
                if (label_copy) |l| self.gpa.free(l);
                return;
            };
            self.nodes.items[@intCast(parent_id)].children.append(self.gpa, id) catch return;
            if (item.submenu.len != 0) self.addItems(id, item.submenu);
        }
    }

    fn applySpec(self: *Backend, spec: model.TraySpec, emit: bool) void {
        self.has_click_handler = spec.has_click_handler;
        self.rebuildMenu(spec.menu);
        self.computeIcon(spec);
        const app_id = if (spec.app_id) |aid| (if (aid.len > 0) aid else "zig-tray") else "zig-tray";
        copyZ(&self.app_id_buf, app_id);
        copyZ(&self.title_buf, spec.tooltip orelse spec.title orelse app_id);
        if (emit) {
            self.signalNoArgs(SNI_PATH, SNI_IFACE, "NewIcon");
            self.signalNoArgs(SNI_PATH, SNI_IFACE, "NewTitle");
            self.signalLayoutUpdated();
            self.flush();
        }
    }

    fn unlinkPrevIcon(self: *Backend) void {
        if (self.prev_icon_path_len == 0) return;
        _ = unlink(@ptrCast(&self.prev_icon_path));
        self.prev_icon_path_len = 0;
    }

    fn computeIcon(self: *Backend, spec: model.TraySpec) void {
        const sig: ?u64 = if (spec.icon_data) |d|
            (if (d.len > 0) std.hash.Wyhash.hash(0xDA7A, d) else null)
        else if (spec.icon) |p|
            (if (p.len > 0) std.hash.Wyhash.hash(0xF11E, p) else null)
        else
            null;

        const next_sig = sig orelse {
            self.unlinkPrevIcon();
            self.have_icon = false;
            self.icon_sig_valid = false;
            self.notif_icon_buf[0] = 0;
            return;
        };
        if (self.icon_sig_valid and next_sig == self.icon_sig and self.have_icon) return;
        self.icon_sig = next_sig;
        self.icon_sig_valid = true;
        self.icon_seq +%= 1;
        self.have_icon = false;
        self.notif_icon_buf[0] = 0;

        if (spec.icon_data) |data| {
            if (data.len > 0) self.setIconFromData(data);
        } else if (spec.icon) |path| {
            if (path.len > 0) self.setIconFromFile(path);
        }
    }

    fn setIconFromFile(self: *Backend, path: [:0]const u8) void {
        self.unlinkPrevIcon();
        var resolved_buf: [4096]u8 = undefined;
        const rp = realpath(path.ptr, &resolved_buf);
        const full: []const u8 = if (rp) |p| std.mem.span(p) else path;
        const slash = std.mem.findScalarLast(u8, full, '/');
        const dir = if (slash) |s| full[0..s] else ".";
        var base = if (slash) |s| full[s + 1 ..] else full;
        if (std.mem.findScalarLast(u8, base, '.')) |dot| base = base[0..dot];
        copyZ(&self.icon_theme_buf, dir);
        copyZ(&self.icon_name_buf, base);
        if (full.len > 0 and full[0] == '/') {
            _ = std.mem.printSentinel(&self.notif_icon_buf, "file://{s}", .{full}, 0) catch {
                self.notif_icon_buf[0] = 0;
            };
        } else {
            self.notif_icon_buf[0] = 0;
        }
        self.have_icon = true;
    }

    fn setIconFromData(self: *Backend, data: []const u8) void {
        const dir = tmpDir();
        var name_buf: [80]u8 = undefined;
        var tmp_path_buf: [4096]u8 = undefined;
        const name = std.mem.printSentinel(&name_buf, "zig-tray-sni-{d}-{d}", .{ getpid(), self.icon_seq }, 0) catch return;
        const path = std.mem.printSentinel(&tmp_path_buf, "{s}/{s}.png", .{ dir, name }, 0) catch return;
        const f = fopen(path.ptr, "wb") orelse return;
        _ = fwrite(data.ptr, 1, data.len, f);
        _ = fclose(f);
        self.unlinkPrevIcon();
        @memcpy(self.prev_icon_path[0 .. path.len + 1], path[0 .. path.len + 1]);
        self.prev_icon_path_len = path.len;
        copyZ(&self.icon_theme_buf, dir);
        copyZ(&self.icon_name_buf, name);
        _ = std.mem.printSentinel(&self.notif_icon_buf, "file://{s}", .{path}, 0) catch {
            self.notif_icon_buf[0] = 0;
        };
        self.have_icon = true;
    }

    fn notifIconZ(self: *const Backend) [*:0]const u8 {
        if (!self.have_icon) return "";
        if (self.notif_icon_buf[0] != 0) return @ptrCast(&self.notif_icon_buf);
        return self.iconNameZ();
    }

    fn appIdZ(self: *const Backend) [*:0]const u8 {
        return @ptrCast(&self.app_id_buf);
    }

    fn iconNameZ(self: *const Backend) [*:0]const u8 {
        return if (self.have_icon) @ptrCast(&self.icon_name_buf) else "";
    }

    fn iconThemeZ(self: *const Backend) [*:0]const u8 {
        return if (self.have_icon) @ptrCast(&self.icon_theme_buf) else "";
    }

    fn titleZ(self: *const Backend) [*:0]const u8 {
        return @ptrCast(&self.title_buf);
    }

    fn sendAndUnref(self: *Backend, reply: ?*DBusMessage) void {
        if (reply) |r| {
            if (self.conn) |co| _ = dbus_connection_send(co, r, null);
            dbus_message_unref(r);
        }
    }

    fn flush(self: *Backend) void {
        if (self.conn) |co| dbus_connection_flush(co);
    }

    fn replyEmpty(self: *Backend, msg: *DBusMessage) void {
        self.sendAndUnref(dbus_message_new_method_return(msg));
    }

    fn replyError(self: *Backend, msg: *DBusMessage, err_name: [*:0]const u8, text: [*:0]const u8) void {
        self.sendAndUnref(dbus_message_new_error(msg, err_name, text));
    }

    fn introspect(self: *Backend, msg: *DBusMessage, xml: [*:0]const u8) void {
        const reply = dbus_message_new_method_return(msg) orelse return;
        var it: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &it);
        appendStr(&it, xml);
        self.sendAndUnref(reply);
    }

    fn appendSniProps(self: *const Backend, arr: *DBusMessageIter) void {
        dictStr(arr, "Category", "ApplicationStatus");
        dictStr(arr, "Id", self.appIdZ());
        dictStr(arr, "Title", self.titleZ());
        dictStr(arr, "Status", "Active");
        dictStr(arr, "IconName", self.iconNameZ());
        dictStr(arr, "IconThemePath", self.iconThemeZ());
        dictBool(arr, "ItemIsMenu", false);
        dictObjPath(arr, "Menu", MENU_PATH);
    }

    fn handleGetAll(self: *Backend, msg: *DBusMessage, is_sni: bool) void {
        const reply = dbus_message_new_method_return(msg) orelse return;
        var it: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &it);
        var arr: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&it, T_ARRAY, "{sv}", &arr);
        if (is_sni) {
            self.appendSniProps(&arr);
        } else {
            dictUint(&arr, "Version", 3);
            dictStr(&arr, "Status", "normal");
            dictStr(&arr, "TextDirection", "ltr");
        }
        _ = dbus_message_iter_close_container(&it, &arr);
        self.sendAndUnref(reply);
    }

    fn handleSniGet(self: *Backend, msg: *DBusMessage) void {
        var it: DBusMessageIter = .{};
        if (dbus_message_iter_init(msg, &it) == 0) return;
        if (dbus_message_iter_get_arg_type(&it) == T_STRING) _ = dbus_message_iter_next(&it);
        if (dbus_message_iter_get_arg_type(&it) != T_STRING) return;
        var pp: [*:0]const u8 = undefined;
        dbus_message_iter_get_basic(&it, @ptrCast(&pp));
        const name = std.mem.span(pp);

        const str_val: ?[*:0]const u8 =
            if (std.mem.eql(u8, name, "Category")) "ApplicationStatus" else if (std.mem.eql(u8, name, "Id")) self.appIdZ() else if (std.mem.eql(u8, name, "Title")) self.titleZ() else if (std.mem.eql(u8, name, "Status")) "Active" else if (std.mem.eql(u8, name, "IconName")) self.iconNameZ() else if (std.mem.eql(u8, name, "IconThemePath")) self.iconThemeZ() else null;

        const reply = dbus_message_new_method_return(msg) orelse return;
        var rit: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &rit);
        if (str_val) |v| {
            appendVariantStr(&rit, "s", T_STRING, v);
        } else if (std.mem.eql(u8, name, "Menu")) {
            appendVariantStr(&rit, "o", T_OBJECT_PATH, MENU_PATH);
        } else if (std.mem.eql(u8, name, "ItemIsMenu")) {
            appendVariantBool(&rit, false);
        } else {
            dbus_message_unref(reply);
            self.replyError(msg, ERR_INVALID_ARGS, "No such property");
            return;
        }
        self.sendAndUnref(reply);
    }

    fn appendItemProps(self: *const Backend, props: *DBusMessageIter, id: i32) void {
        if (id == 0) {
            dictStr(props, "children-display", "submenu");
            return;
        }
        const node = self.nodes.items[@intCast(id)];
        if (node.is_separator) {
            dictStr(props, "type", "separator");
            return;
        }
        dictStr(props, "label", node.labelZ());
        dictBool(props, "enabled", !node.disabled);
        dictBool(props, "visible", true);
        if (node.checkbox) {
            dictStr(props, "toggle-type", "checkmark");
            dictInt(props, "toggle-state", if (node.checked) 1 else 0);
        }
        if (node.children.items.len != 0) {
            dictStr(props, "children-display", "submenu");
        }
    }

    fn appendLayoutItem(self: *const Backend, parent: *DBusMessageIter, id: i32) void {
        var st: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(parent, T_STRUCT, null, &st);
        var idv: i32 = id;
        _ = dbus_message_iter_append_basic(&st, T_INT32, @ptrCast(&idv));

        var props: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&st, T_ARRAY, "{sv}", &props);
        self.appendItemProps(&props, id);
        _ = dbus_message_iter_close_container(&st, &props);

        var kids: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&st, T_ARRAY, "v", &kids);
        const node = self.nodes.items[@intCast(id)];
        for (node.children.items) |child_id| {
            var v: DBusMessageIter = .{};
            _ = dbus_message_iter_open_container(&kids, T_VARIANT, "(ia{sv}av)", &v);
            self.appendLayoutItem(&v, child_id);
            _ = dbus_message_iter_close_container(&kids, &v);
        }
        _ = dbus_message_iter_close_container(&st, &kids);
        _ = dbus_message_iter_close_container(parent, &st);
    }

    fn handleGetLayout(self: *Backend, msg: *DBusMessage) void {
        var it: DBusMessageIter = .{};
        var parent_id: i32 = 0;
        if (dbus_message_iter_init(msg, &it) != 0 and dbus_message_iter_get_arg_type(&it) == T_INT32) {
            dbus_message_iter_get_basic(&it, @ptrCast(&parent_id));
        }
        if (parent_id < 0 or @as(usize, @intCast(parent_id)) >= self.nodes.items.len) parent_id = 0;

        const reply = dbus_message_new_method_return(msg) orelse return;
        var rit: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &rit);
        var rev: u32 = self.revision;
        _ = dbus_message_iter_append_basic(&rit, T_UINT32, @ptrCast(&rev));
        self.appendLayoutItem(&rit, parent_id);
        self.sendAndUnref(reply);
    }

    fn handleGetGroupProperties(self: *Backend, msg: *DBusMessage) void {
        var ids: [256]i32 = undefined;
        var count: usize = 0;
        var it: DBusMessageIter = .{};
        if (dbus_message_iter_init(msg, &it) != 0 and dbus_message_iter_get_arg_type(&it) == T_ARRAY) {
            var arr: DBusMessageIter = .{};
            dbus_message_iter_recurse(&it, &arr);
            while (dbus_message_iter_get_arg_type(&arr) == T_INT32 and count < ids.len) {
                dbus_message_iter_get_basic(&arr, @ptrCast(&ids[count]));
                count += 1;
                _ = dbus_message_iter_next(&arr);
            }
        }

        const reply = dbus_message_new_method_return(msg) orelse return;
        var rit: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &rit);
        var outer: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&rit, T_ARRAY, "(ia{sv})", &outer);
        for (ids[0..count]) |id| {
            if (id < 0 or @as(usize, @intCast(id)) >= self.nodes.items.len) continue;
            var st: DBusMessageIter = .{};
            _ = dbus_message_iter_open_container(&outer, T_STRUCT, null, &st);
            var idv: i32 = id;
            _ = dbus_message_iter_append_basic(&st, T_INT32, @ptrCast(&idv));
            var props: DBusMessageIter = .{};
            _ = dbus_message_iter_open_container(&st, T_ARRAY, "{sv}", &props);
            self.appendItemProps(&props, id);
            _ = dbus_message_iter_close_container(&st, &props);
            _ = dbus_message_iter_close_container(&outer, &st);
        }
        _ = dbus_message_iter_close_container(&rit, &outer);
        self.sendAndUnref(reply);
    }

    fn handleGetProperty(self: *Backend, msg: *DBusMessage) void {
        var it: DBusMessageIter = .{};
        if (dbus_message_iter_init(msg, &it) == 0 or dbus_message_iter_get_arg_type(&it) != T_INT32) {
            return self.replyError(msg, ERR_INVALID_ARGS, "Expected (id, name)");
        }
        var id: i32 = 0;
        dbus_message_iter_get_basic(&it, @ptrCast(&id));
        _ = dbus_message_iter_next(&it);
        if (dbus_message_iter_get_arg_type(&it) != T_STRING) {
            return self.replyError(msg, ERR_INVALID_ARGS, "Expected (id, name)");
        }
        var pp: [*:0]const u8 = undefined;
        dbus_message_iter_get_basic(&it, @ptrCast(&pp));
        const name = std.mem.span(pp);

        if (id < 0 or @as(usize, @intCast(id)) >= self.nodes.items.len) {
            return self.replyError(msg, ERR_INVALID_ARGS, "No such item");
        }
        const node = self.nodes.items[@intCast(id)];

        const reply = dbus_message_new_method_return(msg) orelse return;
        var rit: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &rit);
        if (std.mem.eql(u8, name, "label")) {
            appendVariantStr(&rit, "s", T_STRING, if (id != 0 and !node.is_separator) node.labelZ() else "");
        } else if (std.mem.eql(u8, name, "type")) {
            appendVariantStr(&rit, "s", T_STRING, if (node.is_separator) "separator" else "standard");
        } else if (std.mem.eql(u8, name, "enabled")) {
            appendVariantBool(&rit, !node.disabled);
        } else if (std.mem.eql(u8, name, "visible")) {
            appendVariantBool(&rit, true);
        } else if (std.mem.eql(u8, name, "children-display")) {
            appendVariantStr(&rit, "s", T_STRING, if (id == 0 or node.children.items.len != 0) "submenu" else "");
        } else if (std.mem.eql(u8, name, "toggle-type")) {
            appendVariantStr(&rit, "s", T_STRING, if (node.checkbox) "checkmark" else "");
        } else if (std.mem.eql(u8, name, "toggle-state")) {
            appendVariantInt(&rit, if (node.checkbox and node.checked) 1 else 0);
        } else {
            dbus_message_unref(reply);
            return self.replyError(msg, ERR_INVALID_ARGS, "No such property");
        }
        self.sendAndUnref(reply);
    }

    fn handleAboutToShow(self: *Backend, msg: *DBusMessage) void {
        const reply = dbus_message_new_method_return(msg) orelse return;
        var rit: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &rit);
        var b: dbus_bool_t = 0;
        _ = dbus_message_iter_append_basic(&rit, T_BOOLEAN, @ptrCast(&b));
        self.sendAndUnref(reply);
    }

    fn handleAboutToShowGroup(self: *Backend, msg: *DBusMessage) void {
        const reply = dbus_message_new_method_return(msg) orelse return;
        var rit: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &rit);
        var needed: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&rit, T_ARRAY, "i", &needed);
        _ = dbus_message_iter_close_container(&rit, &needed);
        var errors: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&rit, T_ARRAY, "i", &errors);
        _ = dbus_message_iter_close_container(&rit, &errors);
        self.sendAndUnref(reply);
    }

    fn replyEventGroup(self: *Backend, msg: *DBusMessage) void {
        const reply = dbus_message_new_method_return(msg) orelse return;
        var rit: DBusMessageIter = .{};
        dbus_message_iter_init_append(reply, &rit);
        var errs: DBusMessageIter = .{};
        _ = dbus_message_iter_open_container(&rit, T_ARRAY, "i", &errs);
        _ = dbus_message_iter_close_container(&rit, &errs);
        self.sendAndUnref(reply);
    }

    fn handleEvent(self: *Backend, msg: *DBusMessage) void {
        var it: DBusMessageIter = .{};
        if (dbus_message_iter_init(msg, &it) == 0) return;
        if (dbus_message_iter_get_arg_type(&it) != T_INT32) return;
        var id: i32 = 0;
        dbus_message_iter_get_basic(&it, @ptrCast(&id));
        _ = dbus_message_iter_next(&it);
        if (dbus_message_iter_get_arg_type(&it) != T_STRING) return;
        var ep: [*:0]const u8 = undefined;
        dbus_message_iter_get_basic(&it, @ptrCast(&ep));
        if (!std.mem.eql(u8, std.mem.span(ep), "clicked")) return;
        self.dispatchNodeClick(id);
    }

    fn dispatchNodeClick(self: *Backend, id: i32) void {
        if (id <= 0 or @as(usize, @intCast(id)) >= self.nodes.items.len) return;
        const node = self.nodes.items[@intCast(id)];
        if (node.is_separator or node.disabled or node.children.items.len != 0 or node.callback_id == 0) return;
        self.sink.emit(.{ .menu_click = node.callback_id });
    }

    fn signalNoArgs(self: *Backend, path: [*:0]const u8, iface: [*:0]const u8, name: [*:0]const u8) void {
        self.sendAndUnref(dbus_message_new_signal(path, iface, name));
    }

    fn signalLayoutUpdated(self: *Backend) void {
        const s = dbus_message_new_signal(MENU_PATH, MENU_IFACE, "LayoutUpdated") orelse return;
        var it: DBusMessageIter = .{};
        dbus_message_iter_init_append(s, &it);
        self.revision +%= 1;
        var rev: u32 = self.revision;
        _ = dbus_message_iter_append_basic(&it, T_UINT32, @ptrCast(&rev));
        var parent: i32 = 0;
        _ = dbus_message_iter_append_basic(&it, T_INT32, @ptrCast(&parent));
        self.sendAndUnref(s);
    }

    fn registerWithWatcher(self: *Backend) void {
        const co = self.conn orelse return;
        const m = dbus_message_new_method_call(WATCHER_NAME, WATCHER_PATH, WATCHER_NAME, "RegisterStatusNotifierItem") orelse return;
        var it: DBusMessageIter = .{};
        dbus_message_iter_init_append(m, &it);
        appendStr(&it, @ptrCast(&self.bus_name_buf));
        _ = dbus_connection_send(co, m, null);
        dbus_message_unref(m);
    }
};

test "linux backend: setIconFromData emits file:// URI for notifications and cleans up" {
    var b: Backend = .{ .gpa = std.testing.allocator, .sink = .{ .on_event = struct {
        fn noop(_: ?*anyopaque, _: model.TrayEvent) void {}
    }.noop } };
    b.icon_seq = 1;
    b.setIconFromData("PNGTEST");
    defer b.unlinkPrevIcon();

    try std.testing.expect(b.have_icon);
    const notif_ic = std.mem.span(b.notifIconZ());
    try std.testing.expect(std.mem.startsWith(u8, notif_ic, "file:///"));
    try std.testing.expect(std.mem.endsWith(u8, notif_ic, ".png"));
    try std.testing.expect(!std.mem.eql(u8, notif_ic, std.mem.span(b.iconNameZ())));
}
