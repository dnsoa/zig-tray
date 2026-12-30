//! Fallback no-op tray backend for headless builds, unsupported, or mobile platforms.

const std = @import("std");
const model = @import("../model.zig");

pub const Backend = struct {
    pub fn init(_: *Backend, _: std.mem.Allocator, _: model.TraySpec, _: model.EventSink) !void {}
    pub fn update(_: *Backend, _: model.TraySpec) void {}
    pub fn pump(_: *Backend) void {}
    pub fn showMenu(_: *Backend) void {}
    pub fn showNotification(_: *Backend, _: model.NotificationSpec) void {}
    pub fn clearNotification(_: *Backend, _: ?[:0]const u8) void {}
    pub fn deinit(_: *Backend) void {}
};
