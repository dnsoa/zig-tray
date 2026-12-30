//! macOS system tray & notification backend (`NSStatusBar` / `NSMenu` / `UNUserNotificationCenter`).
//!
//! Designed for non-intrusive embedding inside any host app: does NOT overwrite
//! `NSApp.delegate` or `NSApp.activationPolicy`, explicitly retains/releases
//! non-ARC Objective-C objects across autorelease-pool drains, and guards
//! `UNUserNotificationCenter` against unbundled CLI processes where Cocoa throws
//! `NSInternalInconsistencyException`.

const std = @import("std");
const builtin = @import("builtin");
const objc = @import("../objc.zig");
const model = @import("../model.zig");

const NSVariableStatusItemLength: objc.CGFloat = -1.0;
const NSEventTypeLeftMouseUp: u64 = 2;
const NSEventTypeRightMouseUp: u64 = 4;
const CLICK_EVENT_MASK: u64 = (@as(u64, 1) << NSEventTypeLeftMouseUp) | (@as(u64, 1) << NSEventTypeRightMouseUp);
const ICON_SIZE: objc.CGFloat = 18;

// UNAuthorizationOptionBadge (1 << 0) | Sound (1 << 1) | Alert (1 << 2)
pub const AUTH_OPTIONS: usize = (1 << 0) | (1 << 1) | (1 << 2);
// UNNotificationPresentationOptionSound (1 << 1) | List (1 << 3) | Banner (1 << 4)
pub const PRESENT_OPTIONS: usize = (1 << 1) | (1 << 3) | (1 << 4);
const DEFAULT_ACTION_ID: [*:0]const u8 = "com.apple.UNNotificationDefaultActionIdentifier";
const BLOCK_HAS_COPY_DISPOSE: c_int = 1 << 25;
const USER_INFO_TOKEN_KEY: [*:0]const u8 = "zig_tray_token";

extern "c" var _NSConcreteStackBlock: anyopaque;
extern "c" fn getpid() c_int;

const log = std.log.scoped(.zig_tray);

var target_class: objc.Class = null;
var ivar_backend: objc.Ivar = null;
var ivar_prev: objc.Ivar = null;
var attachment_seq: std.atomic.Value(u32) = .init(0);

pub const AuthBlock = extern struct {
    isa: *anyopaque,
    flags: c_int = BLOCK_HAS_COPY_DISPOSE,
    reserved: c_int = 0,
    invoke: *const fn (*AuthBlock, i8, objc.id) callconv(.c) void = invokeFn,
    descriptor: *const Descriptor = &desc,
    center: objc.id,
    req: objc.id,

    pub const Descriptor = extern struct {
        reserved: c_ulong = 0,
        size: c_ulong = @sizeOf(AuthBlock),
        copy_helper: *const fn (*AuthBlock, *const AuthBlock) callconv(.c) void = copyHelper,
        dispose_helper: *const fn (*AuthBlock) callconv(.c) void = disposeHelper,
    };

    pub const desc: Descriptor = .{};

    pub fn init(center: objc.id, req: objc.id) AuthBlock {
        return .{
            .isa = &_NSConcreteStackBlock,
            .center = center,
            .req = req,
        };
    }

    fn copyHelper(dst: *AuthBlock, src: *const AuthBlock) callconv(.c) void {
        dst.center = objc.retain(src.center);
        dst.req = objc.retain(src.req);
    }

    fn disposeHelper(blk: *AuthBlock) callconv(.c) void {
        objc.release(blk.center);
        objc.release(blk.req);
    }

    fn invokeFn(blk: *AuthBlock, granted: i8, _: objc.id) callconv(.c) void {
        if (granted == 0 or blk.center == null or blk.req == null) return;
        objc.send2(
            void,
            objc.id,
            objc.id,
            blk.center,
            objc.sel("addNotificationRequest:withCompletionHandler:"),
            blk.req,
            null,
        );
    }
};

pub fn getTargetBackend(obj: objc.id) ?*Backend {
    const slot = objc.ivarSlot(?*Backend, obj, ivar_backend) orelse return null;
    return slot.*;
}

pub fn setTargetBackend(obj: objc.id, b: ?*Backend) void {
    const slot = objc.ivarSlot(?*Backend, obj, ivar_backend) orelse return;
    slot.* = b;
}

pub fn getTargetPrev(obj: objc.id) objc.id {
    const slot = objc.ivarSlot(objc.id, obj, ivar_prev) orelse return null;
    return slot.*;
}

pub fn setTargetPrev(obj: objc.id, next_prev: objc.id) void {
    const slot = objc.ivarSlot(objc.id, obj, ivar_prev) orelse return;
    const retained = objc.retain(next_prev);
    const old = slot.*;
    slot.* = retained;
    objc.release(old);
}

fn targetDealloc(self_obj: objc.id, _: objc.SEL) callconv(.c) void {
    if (objc.ivarSlot(objc.id, self_obj, ivar_prev)) |slot| {
        const old = slot.*;
        slot.* = null;
        objc.release(old);
    }
    if (objc.ivarSlot(?*Backend, self_obj, ivar_backend)) |slot| {
        slot.* = null;
    }
    objc.sendSuper0(self_obj, objc.class("NSObject"), objc.sel("dealloc"));
}

fn targetChainedDelegate(self_obj: objc.id, _: objc.SEL) callconv(.c) objc.id {
    return getTargetPrev(self_obj);
}

fn targetIsActive(self_obj: objc.id, _: objc.SEL) callconv(.c) bool {
    return getTargetBackend(self_obj) != null;
}

fn chainedDelegateOf(obj: objc.id) objc.id {
    if (obj == null) return null;
    const sel_zig = objc.sel("zigTrayChainedDelegate");
    if (objc.respondsTo(obj, sel_zig)) return objc.send(objc.id, obj, sel_zig);
    // Compatibility with podto/zi-notify delegate chaining protocol.
    const sel_zi = objc.sel("ziNotifyChainedDelegate");
    if (objc.respondsTo(obj, sel_zi)) return objc.send(objc.id, obj, sel_zi);
    return null;
}

fn isDelegateActive(obj: objc.id) bool {
    if (obj == null) return false;
    const sel_zig = objc.sel("zigTrayDelegateIsActive");
    if (objc.respondsTo(obj, sel_zig)) return objc.send(bool, obj, sel_zig);
    // Compatibility with podto/zi-notify delegate chaining protocol.
    const sel_zi = objc.sel("ziDelegateIsActive");
    if (objc.respondsTo(obj, sel_zi)) return objc.send(bool, obj, sel_zi);
    return true;
}

fn extractNotifUserInfo(notif: objc.id) objc.id {
    if (notif == null) return null;
    const req = objc.send(objc.id, notif, objc.sel("request"));
    if (req == null) return null;
    const content = objc.send(objc.id, req, objc.sel("content"));
    if (content == null) return null;
    return objc.send(objc.id, content, objc.sel("userInfo"));
}

fn menuCallback(self_obj: objc.id, _: objc.SEL, sender: objc.id) callconv(.c) void {
    const self = getTargetBackend(self_obj) orelse return;
    const tag = objc.send(isize, sender, objc.sel("tag"));
    if (tag > 0) {
        self.sink.emit(.{ .menu_click = @intCast(tag) });
    }
}

fn statusItemClicked(self_obj: objc.id, _: objc.SEL, _: objc.id) callconv(.c) void {
    const self = getTargetBackend(self_obj) orelse return;
    const event = objc.send(objc.id, self.app, objc.sel("currentEvent"));
    const ev_type: u64 = if (event != null) objc.send(u64, event, objc.sel("type")) else 0;

    if (ev_type == NSEventTypeRightMouseUp) {
        self.popUpMenu();
        return;
    }
    if (self.has_click_handler) {
        self.sink.emit(.tray_click);
    } else {
        self.popUpMenu();
    }
}

fn willPresentNotification(self_obj: objc.id, _: objc.SEL, center: objc.id, notif: objc.id, completion: objc.id) callconv(.c) void {
    if (notif == null) {
        objc.invokeBlock1(usize, completion, PRESENT_OPTIONS);
        return;
    }
    const user_info = extractNotifUserInfo(notif);
    const num = if (user_info != null)
        objc.send1(objc.id, objc.id, user_info, objc.sel("objectForKey:"), objc.nsString(USER_INFO_TOKEN_KEY))
    else
        null;

    if (num != null) {
        objc.invokeBlock1(usize, completion, PRESENT_OPTIONS);
        return;
    }

    const prev = getTargetPrev(self_obj);
    const sel_wp = objc.sel("userNotificationCenter:willPresentNotification:withCompletionHandler:");
    if (prev != null and objc.respondsTo(prev, sel_wp)) {
        objc.send3(void, objc.id, objc.id, objc.id, prev, sel_wp, center, notif, completion);
        return;
    }
    objc.invokeBlock1(usize, completion, PRESENT_OPTIONS);
}

fn didReceiveNotificationResponse(self_obj: objc.id, _: objc.SEL, center: objc.id, response: objc.id, completion: objc.id) callconv(.c) void {
    const notif = if (response != null) objc.send(objc.id, response, objc.sel("notification")) else null;
    const user_info = extractNotifUserInfo(notif);
    const num = if (user_info != null)
        objc.send1(objc.id, objc.id, user_info, objc.sel("objectForKey:"), objc.nsString(USER_INFO_TOKEN_KEY))
    else
        null;

    if (num == null) {
        const prev = getTargetPrev(self_obj);
        const sel_dr = objc.sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:");
        if (prev != null and objc.respondsTo(prev, sel_dr)) {
            objc.send3(void, objc.id, objc.id, objc.id, prev, sel_dr, center, response, completion);
            return;
        }
        objc.invokeBlock0(completion);
        return;
    }

    defer objc.invokeBlock0(completion);
    const self = getTargetBackend(self_obj) orelse return;
    if (response == null) return;

    const action_id = objc.send(objc.id, response, objc.sel("actionIdentifier"));
    if (action_id == null) return;
    if (!objc.send1(bool, objc.id, action_id, objc.sel("isEqualToString:"), objc.nsString(DEFAULT_ACTION_ID))) return;

    const token = objc.send(u32, num, objc.sel("unsignedIntValue"));
    if (token != 0) {
        self.sink.emit(.{ .notification_click = token });
    }
}

fn ensureTargetClass() objc.Class {
    if (target_class) |cls| return cls;
    const superclass = objc.class("NSObject");
    const cls = objc.objc_allocateClassPair(superclass, "ZigTrayActionTarget", 0);
    _ = objc.addPointerIvar(cls, "zig_tray_backend_ptr", "^v");
    _ = objc.addPointerIvar(cls, "zig_tray_prev_delegate", "@");
    _ = objc.class_addMethod(cls, objc.sel("dealloc"), @ptrCast(&targetDealloc), "v@:");
    // Neutral chaining selectors.
    _ = objc.class_addMethod(cls, objc.sel("zigTrayChainedDelegate"), @ptrCast(&targetChainedDelegate), "@@:");
    _ = objc.class_addMethod(cls, objc.sel("zigTrayDelegateIsActive"), @ptrCast(&targetIsActive), "B@:");
    // Compatibility selectors for podto/zi-notify coexistence.
    _ = objc.class_addMethod(cls, objc.sel("ziNotifyChainedDelegate"), @ptrCast(&targetChainedDelegate), "@@:");
    _ = objc.class_addMethod(cls, objc.sel("ziDelegateIsActive"), @ptrCast(&targetIsActive), "B@:");
    _ = objc.class_addMethod(cls, objc.sel("menuCallback:"), @ptrCast(&menuCallback), "v@:@");
    _ = objc.class_addMethod(cls, objc.sel("statusItemClicked:"), @ptrCast(&statusItemClicked), "v@:@");
    _ = objc.class_addMethod(
        cls,
        objc.sel("userNotificationCenter:willPresentNotification:withCompletionHandler:"),
        @ptrCast(&willPresentNotification),
        "v@:@@@",
    );
    _ = objc.class_addMethod(
        cls,
        objc.sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"),
        @ptrCast(&didReceiveNotificationResponse),
        "v@:@@@",
    );
    if (objc.objc_getProtocol("UNUserNotificationCenterDelegate")) |proto| {
        _ = objc.class_addProtocol(cls, proto);
    }
    objc.objc_registerClassPair(cls);
    ivar_backend = objc.class_getInstanceVariable(cls, "zig_tray_backend_ptr");
    ivar_prev = objc.class_getInstanceVariable(cls, "zig_tray_prev_delegate");
    target_class = cls;
    return cls;
}

/// Returns `[UNUserNotificationCenter currentNotificationCenter]` only inside a valid `.app` bundle.
fn notificationCenter() objc.id {
    const center_cls = objc.class("UNUserNotificationCenter");
    if (center_cls == null) return null;
    const main_bundle = objc.send(objc.id, objc.class("NSBundle"), objc.sel("mainBundle"));
    if (main_bundle == null) return null;
    if (objc.send(objc.id, main_bundle, objc.sel("bundleIdentifier")) == null) return null;
    const bundle_path = objc.send(objc.id, main_bundle, objc.sel("bundlePath"));
    if (bundle_path == null) return null;
    if (!objc.send1(bool, objc.id, bundle_path, objc.sel("hasSuffix:"), objc.nsString(".app"))) return null;
    return objc.send(objc.id, center_cls, objc.sel("currentNotificationCenter"));
}

/// Copies `icon_path` into a temp file before creating `UNNotificationAttachment` because
/// UserNotifications moves non-bundle files out of their original path into its attachment store.
fn makeAttachment(icon_path: [:0]const u8) objc.id {
    if (icon_path.len == 0) return null;
    const att_cls = objc.class("UNNotificationAttachment");
    if (att_cls == null) return null;

    const fm = objc.send(objc.id, objc.class("NSFileManager"), objc.sel("defaultManager"));
    if (fm == null) return null;
    const src_ns = objc.nsString(icon_path.ptr);
    if (!objc.send1(bool, objc.id, fm, objc.sel("fileExistsAtPath:"), src_ns)) return null;

    const tmp_dir = objc.send(objc.id, fm, objc.sel("temporaryDirectory"));
    if (tmp_dir == null) return null;

    const ext: []const u8 = blk: {
        const slash = std.mem.findScalarLast(u8, icon_path, '/');
        const base = if (slash) |s| icon_path[s + 1 ..] else icon_path;
        if (std.mem.findScalarLast(u8, base, '.')) |dot| {
            if (dot + 1 < base.len and base.len - dot <= 8) break :blk base[dot..];
        }
        break :blk ".png";
    };

    const seq = attachment_seq.fetchAdd(1, .monotonic) +% 1;
    var name_buf: [96]u8 = undefined;
    const name_z = std.mem.printSentinel(&name_buf, "zig-tray-att-{d}-{d}{s}", .{ getpid(), seq, ext }, 0) catch return null;
    const dst_url = objc.send1(objc.id, objc.id, tmp_dir, objc.sel("URLByAppendingPathComponent:"), objc.nsString(name_z.ptr));
    if (dst_url == null) return null;

    _ = objc.send2(bool, objc.id, objc.id, fm, objc.sel("removeItemAtURL:error:"), dst_url, null);
    const src_url = objc.send1(objc.id, objc.id, objc.class("NSURL"), objc.sel("fileURLWithPath:"), src_ns);
    if (src_url == null) return null;
    if (!objc.send3(bool, objc.id, objc.id, objc.id, fm, objc.sel("copyItemAtURL:toURL:error:"), src_url, dst_url, null)) {
        return null;
    }

    const att = objc.send4(
        objc.id,
        objc.id,
        objc.id,
        objc.id,
        objc.id,
        att_cls,
        objc.sel("attachmentWithIdentifier:URL:options:error:"),
        objc.nsString("icon"),
        dst_url,
        null,
        null,
    );
    if (att == null) {
        _ = objc.send2(bool, objc.id, objc.id, fm, objc.sel("removeItemAtURL:error:"), dst_url, null);
    }
    return att;
}

/// Builds an autoreleased `UNNotificationRequest` for `n`.
pub fn buildNotificationRequest(n: model.NotificationSpec) objc.id {
    const content_cls = objc.class("UNMutableNotificationContent");
    const req_cls = objc.class("UNNotificationRequest");
    if (content_cls == null or req_cls == null) return null;

    const content = objc.allocInit(content_cls);
    if (content == null) return null;
    defer objc.release(content);

    objc.send1(void, objc.id, content, objc.sel("setTitle:"), objc.nsString(n.title.ptr));
    objc.send1(void, objc.id, content, objc.sel("setBody:"), objc.nsString(n.text.ptr));

    if (objc.class("UNNotificationSound")) |sound_cls| {
        const sound = objc.send(objc.id, sound_cls, objc.sel("defaultSound"));
        if (sound != null) objc.send1(void, objc.id, content, objc.sel("setSound:"), sound);
    }

    if (n.token != 0) {
        const num = objc.send1(objc.id, u32, objc.class("NSNumber"), objc.sel("numberWithUnsignedInt:"), n.token);
        const dict = objc.send2(
            objc.id,
            objc.id,
            objc.id,
            objc.class("NSDictionary"),
            objc.sel("dictionaryWithObject:forKey:"),
            num,
            objc.nsString(USER_INFO_TOKEN_KEY),
        );
        objc.send1(void, objc.id, content, objc.sel("setUserInfo:"), dict);
    }

    if (n.icon) |ic| {
        if (makeAttachment(ic)) |att| {
            const arr = objc.send1(objc.id, objc.id, objc.class("NSArray"), objc.sel("arrayWithObject:"), att);
            objc.send1(void, objc.id, content, objc.sel("setAttachments:"), arr);
        }
    }

    const id_ptr: [*:0]const u8 = if (n.id.len > 0) n.id.ptr else "default";
    return objc.send3(
        objc.id,
        objc.id,
        objc.id,
        objc.id,
        req_cls,
        objc.sel("requestWithIdentifier:content:trigger:"),
        objc.nsString(id_ptr),
        content,
        null,
    );
}

pub const Backend = struct {
    sink: model.EventSink,
    app: objc.id = null,
    status_bar: objc.id = null,
    status_item: objc.id = null,
    target: objc.id = null,
    menu: objc.id = null,
    has_click_handler: bool = false,
    warned_foreign_delegate: bool = false,

    pub fn init(self: *Backend, _: std.mem.Allocator, spec: model.TraySpec, sink: model.EventSink) !void {
        self.* = .{ .sink = sink };

        const cls = ensureTargetClass();
        self.target = objc.allocInit(cls);
        setTargetBackend(self.target, self);
        self.app = objc.send(objc.id, objc.class("NSApplication"), objc.sel("sharedApplication"));
        self.status_bar = objc.send(objc.id, objc.class("NSStatusBar"), objc.sel("systemStatusBar"));

        // `statusItemWithLength:` returns an autoreleased NSStatusItem. In non-ARC Objective-C,
        // `NSStatusBar` does NOT retain its status items — per-frame autorelease pool drains
        // would deallocate the item unless we retain it explicitly.
        const raw_item = objc.send1(objc.id, objc.CGFloat, self.status_bar, objc.sel("statusItemWithLength:"), NSVariableStatusItemLength);
        if (raw_item == null) {
            setTargetBackend(self.target, null);
            objc.release(self.target);
            self.target = null;
            return error.TrayInitFailed;
        }
        self.status_item = objc.retain(raw_item);

        const button = objc.send(objc.id, self.status_item, objc.sel("button"));
        if (button != null) {
            objc.send1(void, objc.id, button, objc.sel("setTarget:"), self.target);
            objc.send1(void, objc.SEL, button, objc.sel("setAction:"), objc.sel("statusItemClicked:"));
            _ = objc.send1(isize, u64, button, objc.sel("sendActionOn:"), CLICK_EVENT_MASK);
        }

        if (notificationCenter()) |center| {
            self.ensureDelegate(center);
        }

        self.update(spec);
    }

    /// Idempotently chains `self.target` onto `center`, retaining any conforming prior
    /// delegate with an 8-hop cycle guard across neutral and `podto/zi-notify` selectors.
    pub fn ensureDelegate(self: *Backend, center: objc.id) void {
        if (center == null or self.target == null) return;
        const cur = objc.send(objc.id, center, objc.sel("delegate"));
        if (cur == self.target) return;
        if (cur == null) {
            objc.send1(void, objc.id, center, objc.sel("setDelegate:"), self.target);
            return;
        }

        var walk: objc.id = cur;
        var hops: usize = 0;
        while (walk != null and hops < 8) : (hops += 1) {
            if (walk == self.target) return;
            walk = chainedDelegateOf(walk);
        }

        const sel_dr = objc.sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:");
        if (!objc.respondsTo(cur, sel_dr)) {
            if (!self.warned_foreign_delegate) {
                self.warned_foreign_delegate = true;
                log.warn("existing UNUserNotificationCenter.delegate does not implement didReceiveNotificationResponse; skipping takeover", .{});
            }
            return;
        }

        setTargetPrev(self.target, cur);
        objc.send1(void, objc.id, center, objc.sel("setDelegate:"), self.target);
    }

    pub fn update(self: *Backend, spec: model.TraySpec) void {
        if (self.status_item == null) return;
        self.has_click_handler = spec.has_click_handler;

        const button = objc.send(objc.id, self.status_item, objc.sel("button"));
        if (button != null) {
            const image = loadIcon(spec);
            defer objc.release(image);
            if (image != null) {
                objc.send1(void, objc.Size, image, objc.sel("setSize:"), .{ .width = ICON_SIZE, .height = ICON_SIZE });
                objc.send1(void, bool, image, objc.sel("setTemplate:"), if (spec.icon_is_template) objc.YES else objc.NO);
            }
            objc.send1(void, objc.id, button, objc.sel("setImage:"), image);

            const title_z: [*:0]const u8 = if (spec.title) |t| t.ptr else "";
            objc.send1(void, objc.id, button, objc.sel("setTitle:"), objc.nsString(title_z));

            const tip_z: [*:0]const u8 = if (spec.tooltip) |t| t.ptr else "";
            objc.send1(void, objc.id, button, objc.sel("setToolTip:"), objc.nsString(tip_z));
        }

        objc.release(self.menu);
        self.menu = if (spec.menu.len > 0) self.buildMenu(spec.menu) else null;
    }

    pub fn pump(_: *Backend) void {}

    pub fn showMenu(self: *Backend) void {
        self.popUpMenu();
    }

    pub fn showNotification(self: *Backend, n: model.NotificationSpec) void {
        const center = notificationCenter() orelse return;
        self.ensureDelegate(center);
        const req = buildNotificationRequest(n) orelse return;
        var blk = AuthBlock.init(center, req);
        objc.send2(
            void,
            usize,
            *AuthBlock,
            center,
            objc.sel("requestAuthorizationWithOptions:completionHandler:"),
            AUTH_OPTIONS,
            &blk,
        );
    }

    pub fn clearNotification(_: *Backend, id: ?[:0]const u8) void {
        const center = notificationCenter() orelse return;
        if (id) |some_id| {
            const arr = objc.send1(objc.id, objc.id, objc.class("NSArray"), objc.sel("arrayWithObject:"), objc.nsString(some_id.ptr));
            objc.send1(void, objc.id, center, objc.sel("removeDeliveredNotificationsWithIdentifiers:"), arr);
            objc.send1(void, objc.id, center, objc.sel("removePendingNotificationRequestsWithIdentifiers:"), arr);
        } else {
            objc.send(void, center, objc.sel("removeAllDeliveredNotifications"));
            objc.send(void, center, objc.sel("removeAllPendingNotificationRequests"));
        }
    }

    pub fn deinit(self: *Backend) void {
        if (self.target != null) {
            setTargetBackend(self.target, null);
            if (notificationCenter()) |center| {
                if (objc.send(objc.id, center, objc.sel("delegate")) == self.target) {
                    const restore = findNearestActiveDelegate(getTargetPrev(self.target));
                    objc.send1(void, objc.id, center, objc.sel("setDelegate:"), restore);
                }
            }
        }
        if (self.status_item != null) {
            objc.send1(void, objc.id, self.status_bar, objc.sel("removeStatusItem:"), self.status_item);
            objc.release(self.status_item);
            self.status_item = null;
        }
        objc.release(self.menu);
        self.menu = null;
        objc.release(self.target);
        self.target = null;
    }

    fn popUpMenu(self: *Backend) void {
        if (self.menu == null or self.status_item == null) return;
        const button = objc.send(objc.id, self.status_item, objc.sel("button"));
        if (button == null) return;
        // Temporarily attach the menu to NSStatusItem and invoke button.performClick:
        // (Apple's replacement for deprecated popUpStatusItemMenu:) so macOS positions
        // the menu natively below the menu bar and highlights the status bar button.
        objc.send1(void, objc.id, self.status_item, objc.sel("setMenu:"), self.menu);
        objc.send1(void, objc.id, button, objc.sel("performClick:"), @as(objc.id, null));
        if (self.status_item != null) {
            objc.send1(void, objc.id, self.status_item, objc.sel("setMenu:"), @as(objc.id, null));
        }
    }

    /// Returns a +1 retained `NSImage` (caller must `objc.release`), or `null`.
    fn loadIcon(spec: model.TraySpec) objc.id {
        if (spec.icon_data) |data| {
            if (data.len > 0) {
                const nsdata = objc.send2(objc.id, [*]const u8, usize, objc.class("NSData"), objc.sel("dataWithBytes:length:"), data.ptr, data.len);
                const alloced = objc.send(objc.id, objc.class("NSImage"), objc.sel("alloc"));
                return objc.send1(objc.id, objc.id, alloced, objc.sel("initWithData:"), nsdata);
            }
        }
        if (spec.icon) |path| {
            if (path.len > 0) {
                const alloced = objc.send(objc.id, objc.class("NSImage"), objc.sel("alloc"));
                return objc.send1(objc.id, objc.id, alloced, objc.sel("initWithContentsOfFile:"), objc.nsString(path.ptr));
            }
        }
        return null;
    }

    /// Returns a +1 retained `NSMenu` (caller must `objc.release`).
    fn buildMenu(self: *Backend, items: []const model.MenuItem) objc.id {
        const menu = objc.allocInit(objc.class("NSMenu"));
        objc.send1(void, bool, menu, objc.sel("setAutoenablesItems:"), objc.NO);

        for (items) |item| {
            if (item.is_separator) {
                const sep = objc.send(objc.id, objc.class("NSMenuItem"), objc.sel("separatorItem"));
                objc.send1(void, objc.id, menu, objc.sel("addItem:"), sep);
                continue;
            }

            const menu_item = objc.send3(
                objc.id,
                objc.id,
                objc.SEL,
                objc.id,
                objc.send(objc.id, objc.class("NSMenuItem"), objc.sel("alloc")),
                objc.sel("initWithTitle:action:keyEquivalent:"),
                objc.nsString(item.text.ptr),
                objc.sel("menuCallback:"),
                objc.nsString(""),
            );
            defer objc.release(menu_item);

            objc.send1(void, bool, menu_item, objc.sel("setEnabled:"), !item.disabled);
            objc.send1(void, isize, menu_item, objc.sel("setState:"), if (item.checked) @as(isize, 1) else 0);
            objc.send1(void, isize, menu_item, objc.sel("setTag:"), @intCast(item.id));
            objc.send1(void, objc.id, menu_item, objc.sel("setTarget:"), self.target);
            objc.send1(void, objc.id, menu, objc.sel("addItem:"), menu_item);

            if (item.submenu.len != 0) {
                const submenu = self.buildMenu(item.submenu);
                defer objc.release(submenu);
                objc.send2(void, objc.id, objc.id, menu, objc.sel("setSubmenu:forItem:"), submenu, menu_item);
            }
        }
        return menu;
    }
};

fn findNearestActiveDelegate(start: objc.id) objc.id {
    var cur = start;
    var hops: usize = 0;
    while (cur != null and hops < 8) : (hops += 1) {
        if (isDelegateActive(cur)) return cur;
        cur = chainedDelegateOf(cur);
    }
    return null;
}

test "macos backend: status_item and menu survive autorelease pool drain and destroy/restore cycle" {
    if (builtin.target.os.tag != .macos) return error.SkipZigTest;

    var backend: Backend = undefined;
    var active = false;
    defer if (active) backend.deinit();

    const Dummy = struct {
        fn onEvent(_: ?*anyopaque, _: model.TrayEvent) void {}
    };

    const items = [_]model.MenuItem{
        .{ .id = 1, .text = "Open" },
        .{ .is_separator = true, .text = "-" },
    };

    // Frame 1: create tray inside an autorelease pool, then drain it.
    {
        const pool = objc.allocInit(objc.class("NSAutoreleasePool"));
        defer _ = objc.send(objc.id, pool, objc.sel("drain"));
        try backend.init(
            std.testing.allocator,
            .{ .title = "● ZigTray", .tooltip = "test", .menu = &items },
            .{ .on_event = Dummy.onEvent },
        );
        active = true;
    }

    // Frame 2: status_item must remain valid after pool drain; destroy inside pool.
    {
        const pool = objc.allocInit(objc.class("NSAutoreleasePool"));
        defer _ = objc.send(objc.id, pool, objc.sel("drain"));
        const btn = objc.send(objc.id, backend.status_item, objc.sel("button"));
        try std.testing.expect(btn != null);
        backend.deinit();
        active = false;
        backend.showMenu();
    }

    // Frame 3: re-create tray after destroy and survive another pool drain.
    {
        const pool = objc.allocInit(objc.class("NSAutoreleasePool"));
        defer _ = objc.send(objc.id, pool, objc.sel("drain"));
        try backend.init(
            std.testing.allocator,
            .{ .title = "○ ZigTray", .menu = &items },
            .{ .on_event = Dummy.onEvent },
        );
        active = true;
    }
    const btn2 = objc.send(objc.id, backend.status_item, objc.sel("button"));
    try std.testing.expect(btn2 != null);
}

test "macos backend: UNUserNotificationCenter delegate, Apple Block ABI, template icon, and chaining" {
    if (builtin.target.os.tag != .macos) return error.SkipZigTest;

    const BlockRuntime = struct {
        extern "c" var _NSConcreteGlobalBlock: anyopaque;
        extern "c" fn _Block_copy(block: *const anyopaque) ?*anyopaque;
        extern "c" fn _Block_release(block: *const anyopaque) void;
        extern "c" fn getpid() c_int;
    };

    const pool = objc.allocInit(objc.class("NSAutoreleasePool"));
    defer _ = objc.send(objc.id, pool, objc.sel("drain"));

    // 1x1 valid transparent PNG so `UNNotificationAttachment` validates image UTI and moves the temp copy.
    const png_1x1 = [_]u8{
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    };
    var icon_path_buf: [160]u8 = undefined;
    const icon_path = try std.mem.printSentinel(&icon_path_buf, "/tmp/zig-tray-test-src-{d}.png", .{BlockRuntime.getpid()}, 0);
    const fm = objc.send(objc.id, objc.class("NSFileManager"), objc.sel("defaultManager"));
    const icon_ns = objc.nsString(icon_path.ptr);
    const png_data = objc.send2(objc.id, [*]const u8, usize, objc.class("NSData"), objc.sel("dataWithBytes:length:"), &png_1x1, png_1x1.len);
    try std.testing.expect(objc.send2(bool, objc.id, bool, png_data, objc.sel("writeToFile:atomically:"), icon_ns, objc.YES));
    defer _ = objc.send2(bool, objc.id, objc.id, fm, objc.sel("removeItemAtPath:error:"), icon_ns, null);

    const req = buildNotificationRequest(.{
        .id = "chat:42",
        .token = 77,
        .title = "Alice",
        .text = "Click to open",
        .icon = icon_path,
        .has_click_handler = true,
    });
    try std.testing.expect(req != null);
    // Original source icon file MUST still exist on disk (not moved away by UNNotificationAttachment).
    try std.testing.expect(objc.send1(bool, objc.id, fm, objc.sel("fileExistsAtPath:"), icon_ns));

    const content = objc.send(objc.id, req, objc.sel("content"));
    const attachments = objc.send(objc.id, content, objc.sel("attachments"));
    try std.testing.expectEqual(@as(usize, 1), objc.send(usize, attachments, objc.sel("count")));

    const MockCenter = struct {
        var added_req: objc.id = null;
        var cls: objc.Class = null;

        fn addReq(_: objc.id, _: objc.SEL, r: objc.id, _: objc.id) callconv(.c) void {
            added_req = r;
        }

        fn ensureClass() objc.Class {
            if (cls) |existing| return existing;
            const c_new = objc.objc_allocateClassPair(objc.class("NSObject"), "ZigTrayTestMockCenter", 0);
            _ = objc.class_addMethod(c_new, objc.sel("addNotificationRequest:withCompletionHandler:"), @ptrCast(&addReq), "v@:@@");
            objc.objc_registerClassPair(c_new);
            cls = c_new;
            return c_new;
        }
    };

    const mock_center = objc.allocInit(MockCenter.ensureClass());
    defer objc.release(mock_center);
    try std.testing.expectEqual(@as(usize, 1), objc.send(usize, mock_center, objc.sel("retainCount")));

    var stack_blk = AuthBlock.init(mock_center, req);
    const heap_raw = BlockRuntime._Block_copy(&stack_blk).?;
    try std.testing.expectEqual(@as(usize, 2), objc.send(usize, mock_center, objc.sel("retainCount")));

    const heap_blk: *AuthBlock = @ptrCast(@alignCast(heap_raw));
    heap_blk.invoke(heap_blk, 0, null);
    try std.testing.expect(MockCenter.added_req == null);
    heap_blk.invoke(heap_blk, 1, null);
    try std.testing.expect(MockCenter.added_req == req);

    BlockRuntime._Block_release(heap_raw);
    try std.testing.expectEqual(@as(usize, 1), objc.send(usize, mock_center, objc.sel("retainCount")));

    const Events = struct {
        var clicked_token: u32 = 0;
        var present_mask: usize = 0;
        var response_completed: usize = 0;

        fn onEvent(_: ?*anyopaque, ev: model.TrayEvent) void {
            switch (ev) {
                .notification_click => |tok| clicked_token = tok,
                else => {},
            }
        }
    };

    var backend: Backend = undefined;
    var active = false;
    defer if (active) backend.deinit();
    try backend.init(
        std.testing.allocator,
        .{ .title = "ZigTray", .icon_data = &png_1x1, .icon_is_template = true },
        .{ .on_event = Events.onEvent },
    );
    active = true;

    // Verify template icon flag was applied.
    const btn = objc.send(objc.id, backend.status_item, objc.sel("button"));
    const img = objc.send(objc.id, btn, objc.sel("image"));
    try std.testing.expect(img != null);
    try std.testing.expect(objc.send(bool, img, objc.sel("isTemplate")));

    if (objc.objc_getProtocol("UNUserNotificationCenterDelegate")) |proto| {
        try std.testing.expect(objc.send1(bool, ?*anyopaque, backend.target, objc.sel("conformsToProtocol:"), proto));
    }

    // Verify both neutral and zi-notify compatibility selectors are registered.
    try std.testing.expect(objc.respondsTo(backend.target, objc.sel("zigTrayChainedDelegate")));
    try std.testing.expect(objc.respondsTo(backend.target, objc.sel("zigTrayDelegateIsActive")));
    try std.testing.expect(objc.respondsTo(backend.target, objc.sel("ziNotifyChainedDelegate")));
    try std.testing.expect(objc.respondsTo(backend.target, objc.sel("ziDelegateIsActive")));

    const GlobalDesc = extern struct {
        reserved: c_ulong = 0,
        size: c_ulong = @sizeOf(objc.BlockHeader),
    };
    const desc: GlobalDesc = .{};

    const PresentBlock = struct {
        fn invoke(_: *const anyopaque, opts: usize) callconv(.c) void {
            Events.present_mask = opts;
        }
    };
    var present_blk = objc.BlockHeader{
        .isa = &BlockRuntime._NSConcreteGlobalBlock,
        .flags = 1 << 28,
        .reserved = 0,
        .invoke = @ptrCast(&PresentBlock.invoke),
        .descriptor = &desc,
    };
    objc.send3(
        void,
        objc.id,
        objc.id,
        objc.id,
        backend.target,
        objc.sel("userNotificationCenter:willPresentNotification:withCompletionHandler:"),
        mock_center,
        null,
        @ptrCast(&present_blk),
    );
    try std.testing.expectEqual(PRESENT_OPTIONS, Events.present_mask);

    const MockResponse = struct {
        var current_req: objc.id = null;
        var current_action: [*:0]const u8 = "com.apple.UNNotificationDefaultActionIdentifier";
        var resp_cls: objc.Class = null;

        fn actionIdentifier(_: objc.id, _: objc.SEL) callconv(.c) objc.id {
            return objc.nsString(current_action);
        }
        fn notification(self_id: objc.id, _: objc.SEL) callconv(.c) objc.id {
            return self_id;
        }
        fn request(_: objc.id, _: objc.SEL) callconv(.c) objc.id {
            return current_req;
        }
        fn ensureClass() objc.Class {
            if (resp_cls) |existing| return existing;
            const c_new = objc.objc_allocateClassPair(objc.class("NSObject"), "ZigTrayTestMockNotifResponse", 0);
            _ = objc.class_addMethod(c_new, objc.sel("actionIdentifier"), @ptrCast(&actionIdentifier), "@@:");
            _ = objc.class_addMethod(c_new, objc.sel("notification"), @ptrCast(&notification), "@@:");
            _ = objc.class_addMethod(c_new, objc.sel("request"), @ptrCast(&request), "@@:");
            objc.objc_registerClassPair(c_new);
            resp_cls = c_new;
            return c_new;
        }
    };

    const CompleteBlock = struct {
        fn invoke(_: *const anyopaque) callconv(.c) void {
            Events.response_completed += 1;
        }
    };
    var complete_blk = objc.BlockHeader{
        .isa = &BlockRuntime._NSConcreteGlobalBlock,
        .flags = 1 << 28,
        .reserved = 0,
        .invoke = @ptrCast(&CompleteBlock.invoke),
        .descriptor = &desc,
    };

    const mock_resp = objc.allocInit(MockResponse.ensureClass());
    defer objc.release(mock_resp);
    MockResponse.current_req = req;

    MockResponse.current_action = "com.apple.UNNotificationDismissActionIdentifier";
    objc.send3(
        void,
        objc.id,
        objc.id,
        objc.id,
        backend.target,
        objc.sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"),
        mock_center,
        mock_resp,
        @ptrCast(&complete_blk),
    );
    try std.testing.expectEqual(@as(u32, 0), Events.clicked_token);
    try std.testing.expectEqual(@as(usize, 1), Events.response_completed);

    MockResponse.current_action = "com.apple.UNNotificationDefaultActionIdentifier";
    objc.send3(
        void,
        objc.id,
        objc.id,
        objc.id,
        backend.target,
        objc.sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"),
        mock_center,
        mock_resp,
        @ptrCast(&complete_blk),
    );
    try std.testing.expectEqual(@as(u32, 77), Events.clicked_token);
    try std.testing.expectEqual(@as(usize, 2), Events.response_completed);

    // Verify chaining with a legacy `zi-notify`-style delegate, cycle guard, and inactive completion fallback.
    const MockNotifyDelegate = struct {
        var cls: objc.Class = null;
        var current_center_delegate: objc.id = null;
        var chained: objc.id = null;
        var active_flag: bool = true;
        var forwarded_responses: usize = 0;
        var forwarded_presents: usize = 0;

        fn getDel(_: objc.id, _: objc.SEL) callconv(.c) objc.id {
            return current_center_delegate;
        }
        fn setDel(_: objc.id, _: objc.SEL, d: objc.id) callconv(.c) void {
            current_center_delegate = d;
        }
        fn isActive(_: objc.id, _: objc.SEL) callconv(.c) bool {
            return active_flag;
        }
        fn getChained(_: objc.id, _: objc.SEL) callconv(.c) objc.id {
            return chained;
        }
        fn willPres(_: objc.id, _: objc.SEL, _: objc.id, _: objc.id, comp: objc.id) callconv(.c) void {
            forwarded_presents += 1;
            objc.invokeBlock1(usize, comp, PRESENT_OPTIONS);
        }
        fn didRecv(_: objc.id, _: objc.SEL, _: objc.id, _: objc.id, comp: objc.id) callconv(.c) void {
            forwarded_responses += 1;
            objc.invokeBlock0(comp);
        }
        fn ensureClass() objc.Class {
            if (cls) |existing| return existing;
            const c_new = objc.objc_allocateClassPair(objc.class("NSObject"), "ZigTrayTestMockNotifyDelegate", 0);
            _ = objc.class_addMethod(c_new, objc.sel("delegate"), @ptrCast(&getDel), "@@:");
            _ = objc.class_addMethod(c_new, objc.sel("setDelegate:"), @ptrCast(&setDel), "v@:@");
            _ = objc.class_addMethod(c_new, objc.sel("ziDelegateIsActive"), @ptrCast(&isActive), "B@:");
            _ = objc.class_addMethod(c_new, objc.sel("ziNotifyChainedDelegate"), @ptrCast(&getChained), "@@:");
            _ = objc.class_addMethod(c_new, objc.sel("userNotificationCenter:willPresentNotification:withCompletionHandler:"), @ptrCast(&willPres), "v@:@@@");
            _ = objc.class_addMethod(c_new, objc.sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"), @ptrCast(&didRecv), "v@:@@@");
            objc.objc_registerClassPair(c_new);
            cls = c_new;
            return c_new;
        }
    };

    const mock_notify = objc.allocInit(MockNotifyDelegate.ensureClass());
    defer objc.release(mock_notify);
    MockNotifyDelegate.current_center_delegate = mock_notify;
    MockNotifyDelegate.chained = null;
    MockNotifyDelegate.active_flag = true;
    MockNotifyDelegate.forwarded_responses = 0;
    MockNotifyDelegate.forwarded_presents = 0;

    try std.testing.expectEqual(@as(usize, 1), objc.send(usize, mock_notify, objc.sel("retainCount")));
    backend.ensureDelegate(mock_notify);
    try std.testing.expect(MockNotifyDelegate.current_center_delegate == backend.target);
    try std.testing.expectEqual(@as(usize, 2), objc.send(usize, mock_notify, objc.sel("retainCount")));

    // Cycle prevention via `ziNotifyChainedDelegate`.
    MockNotifyDelegate.chained = backend.target;
    MockNotifyDelegate.current_center_delegate = mock_notify;
    backend.ensureDelegate(mock_notify);
    try std.testing.expect(MockNotifyDelegate.current_center_delegate == mock_notify);

    MockNotifyDelegate.chained = null;
    MockNotifyDelegate.current_center_delegate = backend.target;

    // Non-`zig_tray_token` notification forwards both callbacks to `mock_notify`.
    const foreign_req = buildNotificationRequest(.{
        .id = "notify:1",
        .token = 0,
        .title = "Notify",
        .text = "Inline reply",
    });
    MockResponse.current_req = foreign_req;
    objc.send3(
        void,
        objc.id,
        objc.id,
        objc.id,
        backend.target,
        objc.sel("userNotificationCenter:willPresentNotification:withCompletionHandler:"),
        mock_notify,
        mock_resp,
        @ptrCast(&present_blk),
    );
    objc.send3(
        void,
        objc.id,
        objc.id,
        objc.id,
        backend.target,
        objc.sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"),
        mock_notify,
        mock_resp,
        @ptrCast(&complete_blk),
    );
    try std.testing.expectEqual(@as(usize, 1), MockNotifyDelegate.forwarded_presents);
    try std.testing.expectEqual(@as(usize, 1), MockNotifyDelegate.forwarded_responses);
    try std.testing.expectEqual(@as(usize, 3), Events.response_completed);

    // Inactive target must still invoke completion block for stale `zig_tray_token` notifications.
    const held_target = objc.retain(backend.target);
    backend.deinit();
    active = false;
    MockResponse.current_req = req;
    objc.send3(
        void,
        objc.id,
        objc.id,
        objc.id,
        held_target,
        objc.sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"),
        mock_notify,
        mock_resp,
        @ptrCast(&complete_blk),
    );
    try std.testing.expectEqual(@as(usize, 4), Events.response_completed);

    // Verify `findNearestActiveDelegate` skips inactive `ziDelegateIsActive` / `zigTrayDelegateIsActive` nodes.
    MockNotifyDelegate.active_flag = false;
    try std.testing.expect(findNearestActiveDelegate(mock_notify) == null);

    objc.release(held_target);
    try std.testing.expectEqual(@as(usize, 1), objc.send(usize, mock_notify, objc.sel("retainCount")));
}
