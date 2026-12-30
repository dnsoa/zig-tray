//! Platform-neutral system tray state and event descriptors.

const std = @import("std");

pub const MenuItem = struct {
    id: u32 = 0,
    text: [:0]const u8 = "",
    disabled: bool = false,
    checked: bool = false,
    checkbox: bool = false,
    is_separator: bool = false,
    submenu: []const MenuItem = &.{},
};

pub const NotificationSpec = struct {
    id: [:0]const u8 = "default",
    token: u32 = 0,
    title: [:0]const u8 = "",
    text: [:0]const u8 = "",
    icon: ?[:0]const u8 = null,
    has_click_handler: bool = false,
};

pub const TraySpec = struct {
    app_id: ?[:0]const u8 = null,
    icon: ?[:0]const u8 = null,
    icon_data: ?[]const u8 = null,
    icon_is_template: bool = false,
    title: ?[:0]const u8 = null,
    tooltip: ?[:0]const u8 = null,
    has_click_handler: bool = false,
    menu: []const MenuItem = &.{},
};

pub const TrayEvent = union(enum) {
    tray_click,
    menu_click: u32,
    notification_click: u32,
};

pub fn hashNotifId(id: []const u8) u64 {
    return std.hash.Wyhash.hash(0x4E4F5446, if (id.len > 0) id else "default");
}

/// Fixed-capacity map between notification `id` hashes, daemon-assigned IDs, and click tokens.
pub const NotifTable = struct {
    pub const cap = 16;

    pub const Slot = struct {
        key_hash: u64 = 0,
        daemon_id: u32 = 0,
        token: u32 = 0,
        seq: u64 = 0,
    };

    slots: [cap]Slot = @splat(.{}),
    clock: u64 = 0,

    pub fn daemonIdForKey(self: *const NotifTable, key_hash: u64) u32 {
        for (self.slots) |s| {
            if (s.daemon_id != 0 and s.key_hash == key_hash) return s.daemon_id;
        }
        return 0;
    }

    pub fn put(self: *NotifTable, key_hash: u64, daemon_id: u32, token: u32) void {
        if (daemon_id == 0) return;
        self.clock +%= 1;

        for (&self.slots) |*s| {
            if (s.daemon_id != 0 and (s.key_hash == key_hash or s.daemon_id == daemon_id)) {
                s.* = .{ .key_hash = key_hash, .daemon_id = daemon_id, .token = token, .seq = self.clock };
                return;
            }
        }

        var target_idx: usize = 0;
        var oldest_seq: u64 = std.math.maxInt(u64);
        for (self.slots, 0..) |s, idx| {
            if (s.daemon_id == 0) {
                target_idx = idx;
                break;
            }
            if (s.seq < oldest_seq) {
                oldest_seq = s.seq;
                target_idx = idx;
            }
        }
        self.slots[target_idx] = .{
            .key_hash = key_hash,
            .daemon_id = daemon_id,
            .token = token,
            .seq = self.clock,
        };
    }

    pub fn tokenForDaemonId(self: *const NotifTable, daemon_id: u32) ?u32 {
        if (daemon_id == 0) return null;
        for (self.slots) |s| {
            if (s.daemon_id == daemon_id) return s.token;
        }
        return null;
    }

    pub fn removeByDaemonId(self: *NotifTable, daemon_id: u32) bool {
        if (daemon_id == 0) return false;
        for (&self.slots) |*s| {
            if (s.daemon_id == daemon_id) {
                s.* = .{};
                return true;
            }
        }
        return false;
    }

    pub fn takeDaemonIdByKey(self: *NotifTable, key_hash: u64) ?u32 {
        for (&self.slots) |*s| {
            if (s.daemon_id != 0 and s.key_hash == key_hash) {
                const id = s.daemon_id;
                s.* = .{};
                return id;
            }
        }
        return null;
    }
};

pub const EventSink = struct {
    ctx: ?*anyopaque = null,
    on_event: *const fn (ctx: ?*anyopaque, ev: TrayEvent) void,

    pub fn emit(self: EventSink, ev: TrayEvent) void {
        self.on_event(self.ctx, ev);
    }
};

test "NotifTable: multi-id coexistence, in-place replacement, daemon close, and LRU eviction" {
    const t = std.testing;
    var tbl: NotifTable = .{};

    const k_alice = hashNotifId("chat:alice");
    const k_bob = hashNotifId("chat:bob");

    try t.expectEqual(@as(u32, 0), tbl.daemonIdForKey(k_alice));
    tbl.put(k_alice, 101, 1);
    tbl.put(k_bob, 102, 2);

    try t.expectEqual(@as(u32, 101), tbl.daemonIdForKey(k_alice));
    try t.expectEqual(@as(u32, 102), tbl.daemonIdForKey(k_bob));
    try t.expectEqual(@as(?u32, 1), tbl.tokenForDaemonId(101));
    try t.expectEqual(@as(?u32, 2), tbl.tokenForDaemonId(102));

    // Replacing `chat:alice` updates token and daemon_id without touching `chat:bob`.
    tbl.put(k_alice, 101, 3);
    try t.expectEqual(@as(?u32, 3), tbl.tokenForDaemonId(101));
    try t.expectEqual(@as(?u32, 2), tbl.tokenForDaemonId(102));

    // Daemon `NotificationClosed` removes only that daemon_id.
    try t.expect(tbl.removeByDaemonId(101));
    try t.expectEqual(@as(?u32, null), tbl.tokenForDaemonId(101));
    try t.expectEqual(@as(u32, 0), tbl.daemonIdForKey(k_alice));
    try t.expectEqual(@as(?u32, 2), tbl.tokenForDaemonId(102));

    // Selective key removal returns daemon_id and clears slot.
    try t.expectEqual(@as(?u32, 102), tbl.takeDaemonIdByKey(k_bob));
    try t.expectEqual(@as(?u32, null), tbl.takeDaemonIdByKey(k_bob));

    // Fill beyond capacity (16) and verify oldest entry is evicted cleanly.
    var i: u32 = 1;
    while (i <= NotifTable.cap + 4) : (i += 1) {
        var buf: [24]u8 = undefined;
        const id_str = try std.mem.print(&buf, "n-{d}", .{i});
        tbl.put(hashNotifId(id_str), 1000 + i, i);
    }
    try t.expectEqual(@as(?u32, null), tbl.tokenForDaemonId(1001));
    try t.expectEqual(@as(?u32, NotifTable.cap + 4), tbl.tokenForDaemonId(1000 + NotifTable.cap + 4));
}
