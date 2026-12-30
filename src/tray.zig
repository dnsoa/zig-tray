//! Platform-dispatched system tray controller with stable heap-allocated identity.

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("zig_tray_options");
pub const model = @import("model.zig");

pub const WakeHook = struct {
    ctx: ?*anyopaque = null,
    wake_fn: *const fn (ctx: ?*anyopaque) void,
};

pub const Error = error{
    TrayInitFailed,
    OutOfMemory,
};

const Backend = if (build_options.zig_tray_headless)
    @import("backend/stub.zig").Backend
else switch (builtin.target.os.tag) {
    .macos => @import("backend/macos.zig").Backend,
    .windows => @import("backend/windows.zig").Backend,
    .linux => if (builtin.target.abi == .android) @import("backend/stub.zig").Backend else @import("backend/linux.zig").Backend,
    else => @import("backend/stub.zig").Backend,
};

/// Cross-platform system tray handle.
///
/// Always heap-allocated so native OS callbacks and background watcher threads
/// hold a stable pointer for the entire lifetime between `init` and `deinit`.
/// `TraySpec` slices and strings are only borrowed during `init` and `update`.
pub const Tray = struct {
    gpa: std.mem.Allocator,
    sink: model.EventSink,
    backend: Backend = undefined,
    active: bool = false,

    pub fn init(
        gpa: std.mem.Allocator,
        spec: model.TraySpec,
        sink: model.EventSink,
        wake_hook: ?WakeHook,
    ) Error!*Tray {
        const self = try gpa.create(Tray);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .sink = sink,
        };
        try self.backend.init(gpa, spec, sink);
        if (comptime @hasDecl(Backend, "setWakeHook")) {
            if (wake_hook) |wh| {
                self.backend.setWakeHook(wh.ctx, wh.wake_fn);
            }
        }
        self.active = true;
        return self;
    }

    pub fn update(self: *Tray, spec: model.TraySpec) void {
        if (!self.active) return;
        self.backend.update(spec);
    }

    /// Drain pending native tray events (used on Linux after `WakeHook` fires; no-op on macOS/Windows).
    pub fn poll(self: *Tray) void {
        if (!self.active) return;
        self.backend.pump();
    }

    pub fn showMenu(self: *Tray) void {
        if (!self.active) return;
        self.backend.showMenu();
    }

    pub fn showNotification(self: *Tray, n: model.NotificationSpec) void {
        if (!self.active) return;
        self.backend.showNotification(n);
    }

    pub fn clearNotification(self: *Tray, id: ?[:0]const u8) void {
        if (!self.active) return;
        self.backend.clearNotification(id);
    }

    /// Inject a synthetic tray event directly into the sink (for headless unit/E2E tests).
    pub fn emitForTest(self: *Tray, ev: model.TrayEvent) void {
        if (!self.active) return;
        self.sink.emit(ev);
    }

    pub fn deinit(self: *Tray) void {
        if (self.active) {
            self.backend.deinit();
            self.active = false;
        }
        self.gpa.destroy(self);
    }
};

test "Tray lifecycle, update, notification calls, and emitForTest" {
    const Recorder = struct {
        tray_clicks: usize = 0,
        last_menu_id: u32 = 0,
        last_notif_token: u32 = 0,

        fn onEvent(raw: ?*anyopaque, ev: model.TrayEvent) void {
            const r: *@This() = @ptrCast(@alignCast(raw.?));
            switch (ev) {
                .tray_click => r.tray_clicks += 1,
                .menu_click => |id| r.last_menu_id = id,
                .notification_click => |tok| r.last_notif_token = tok,
            }
        }
    };

    var rec: Recorder = .{};
    const items = [_]model.MenuItem{
        .{ .id = 1, .text = "Open" },
        .{ .is_separator = true, .text = "-" },
        .{ .id = 2, .text = "Quit" },
    };

    const t = Tray.init(
        std.testing.allocator,
        .{ .app_id = "zig-tray-test", .title = "Test", .tooltip = "Tooltip", .menu = &items },
        .{ .ctx = &rec, .on_event = Recorder.onEvent },
        null,
    ) catch |err| {
        if (!build_options.zig_tray_headless and builtin.target.os.tag == .linux and err == error.TrayInitFailed) {
            return error.SkipZigTest;
        }
        return err;
    };
    defer t.deinit();

    t.update(.{ .app_id = "zig-tray-test", .title = "Updated", .has_click_handler = true, .menu = &items });
    t.poll();
    t.showNotification(.{ .id = "msg:1", .token = 42, .title = "Hello", .text = "World" });
    t.clearNotification("msg:1");
    t.clearNotification(null);

    t.emitForTest(.tray_click);
    t.emitForTest(.{ .menu_click = 2 });
    t.emitForTest(.{ .notification_click = 42 });

    try std.testing.expectEqual(@as(usize, 1), rec.tray_clicks);
    try std.testing.expectEqual(@as(u32, 2), rec.last_menu_id);
    try std.testing.expectEqual(@as(u32, 42), rec.last_notif_token);
}

test {
    _ = Backend;
    std.testing.refAllDecls(@This());
}
