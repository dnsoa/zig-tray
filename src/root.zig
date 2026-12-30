//! zig-tray — zero-dependency cross-platform system tray and desktop notification library for Zig.

pub const model = @import("model.zig");
pub const tray = @import("tray.zig");

pub const Tray = tray.Tray;
pub const WakeHook = tray.WakeHook;
pub const Error = tray.Error;
pub const TraySpec = model.TraySpec;
pub const MenuItem = model.MenuItem;
pub const NotificationSpec = model.NotificationSpec;
pub const TrayEvent = model.TrayEvent;
pub const EventSink = model.EventSink;
pub const NotifTable = model.NotifTable;
pub const hashNotifId = model.hashNotifId;

test {
    _ = model;
    _ = tray;
}
