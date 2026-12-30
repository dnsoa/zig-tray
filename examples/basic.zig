const std = @import("std");
const zig_tray = @import("zig_tray");

const AppState = struct {
    io: std.Io,
    clicks: usize = 0,
    quit_requested: bool = false,

    fn onEvent(raw: ?*anyopaque, ev: zig_tray.TrayEvent) void {
        const self: *AppState = @ptrCast(@alignCast(raw.?));
        var buf: [256]u8 = undefined;
        var stdout = std.Io.File.stdout().writerStreaming(self.io, &buf);
        const out = &stdout.interface;
        switch (ev) {
            .tray_click => {
                self.clicks += 1;
                out.print("tray clicked ({d})\n", .{self.clicks}) catch {};
            },
            .menu_click => |id| {
                out.print("menu item clicked: {d}\n", .{id}) catch {};
                if (id == 2) self.quit_requested = true;
            },
            .notification_click => |tok| {
                out.print("notification clicked: {d}\n", .{tok}) catch {};
            },
        }
        out.flush() catch {};
    }
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    var state: AppState = .{ .io = io };
    const menu = [_]zig_tray.MenuItem{
        .{ .id = 1, .text = "Ping" },
        .{ .is_separator = true, .text = "-" },
        .{ .id = 2, .text = "Quit" },
    };

    const tray = try zig_tray.Tray.init(
        gpa,
        .{
            .app_id = "zig-tray-example",
            .title = "ZigTray",
            .tooltip = "zig-tray basic example",
            .has_click_handler = true,
            .menu = &menu,
        },
        .{ .ctx = &state, .on_event = AppState.onEvent },
        null,
    );
    defer tray.deinit();

    var buf: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &buf);
    const out = &stdout.interface;
    try out.writeAll("zig-tray initialized. Run inside a GUI event loop (Cocoa / GTK / Win32) to handle clicks.\n");
    try out.flush();

    tray.emitForTest(.{ .menu_click = 1 });
}
