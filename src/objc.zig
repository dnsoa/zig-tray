//! Minimal Objective-C runtime bindings for the macOS status-bar backend.

const std = @import("std");

pub const id = ?*anyopaque;
pub const Class = ?*anyopaque;
pub const SEL = ?*anyopaque;
pub const Ivar = ?*anyopaque;

pub const objc_super = extern struct {
    receiver: id,
    super_class: Class,
};

pub const YES: bool = true;
pub const NO: bool = false;
pub const CGFloat = f64;

pub const Point = extern struct { x: CGFloat = 0, y: CGFloat = 0 };
pub const Size = extern struct { width: CGFloat = 0, height: CGFloat = 0 };

pub extern "c" fn objc_getClass(name: [*:0]const u8) Class;
pub extern "c" fn objc_getProtocol(name: [*:0]const u8) ?*anyopaque;
pub extern "c" fn sel_registerName(name: [*:0]const u8) SEL;
pub extern "c" fn objc_allocateClassPair(superclass: Class, name: [*:0]const u8, extra_bytes: usize) Class;
pub extern "c" fn objc_registerClassPair(cls: Class) void;
pub extern "c" fn class_addMethod(cls: Class, name: SEL, imp: *const anyopaque, types: [*:0]const u8) bool;
pub extern "c" fn class_addIvar(cls: Class, name: [*:0]const u8, size: usize, alignment: u8, types: [*:0]const u8) bool;
pub extern "c" fn class_addProtocol(cls: Class, protocol: ?*anyopaque) bool;
pub extern "c" fn class_getInstanceVariable(cls: Class, name: [*:0]const u8) Ivar;
pub extern "c" fn ivar_getOffset(ivar: Ivar) isize;
extern "c" fn objc_msgSend() void;
extern "c" fn objc_msgSendSuper() void;

inline fn msgSendPtr(comptime Fn: type) Fn {
    return @ptrCast(&objc_msgSend);
}

pub fn send(comptime Ret: type, target: id, op: SEL) Ret {
    const Fn = *const fn (id, SEL) callconv(.c) Ret;
    return msgSendPtr(Fn)(target, op);
}

pub fn send1(comptime Ret: type, comptime A0: type, target: id, op: SEL, a0: A0) Ret {
    const Fn = *const fn (id, SEL, A0) callconv(.c) Ret;
    return msgSendPtr(Fn)(target, op, a0);
}

pub fn send2(comptime Ret: type, comptime A0: type, comptime A1: type, target: id, op: SEL, a0: A0, a1: A1) Ret {
    const Fn = *const fn (id, SEL, A0, A1) callconv(.c) Ret;
    return msgSendPtr(Fn)(target, op, a0, a1);
}

pub fn send3(comptime Ret: type, comptime A0: type, comptime A1: type, comptime A2: type, target: id, op: SEL, a0: A0, a1: A1, a2: A2) Ret {
    const Fn = *const fn (id, SEL, A0, A1, A2) callconv(.c) Ret;
    return msgSendPtr(Fn)(target, op, a0, a1, a2);
}

pub fn send4(comptime Ret: type, comptime A0: type, comptime A1: type, comptime A2: type, comptime A3: type, target: id, op: SEL, a0: A0, a1: A1, a2: A2, a3: A3) Ret {
    const Fn = *const fn (id, SEL, A0, A1, A2, A3) callconv(.c) Ret;
    return msgSendPtr(Fn)(target, op, a0, a1, a2, a3);
}

pub fn sendSuper0(receiver: id, super_cls: Class, op: SEL) void {
    var sup: objc_super = .{ .receiver = receiver, .super_class = super_cls };
    const Fn = *const fn (*objc_super, SEL) callconv(.c) void;
    const f: Fn = @ptrCast(&objc_msgSendSuper);
    f(&sup, op);
}

pub fn addPointerIvar(cls: Class, name: [*:0]const u8, types: [*:0]const u8) bool {
    const log2_align: u8 = @intCast(std.math.log2_int(usize, @alignOf(?*anyopaque)));
    return class_addIvar(cls, name, @sizeOf(?*anyopaque), log2_align, types);
}

pub fn ivarSlot(comptime T: type, obj: id, ivar: Ivar) ?*T {
    const raw: [*]u8 = @ptrCast(obj orelse return null);
    if (ivar == null) return null;
    const off: usize = @intCast(ivar_getOffset(ivar));
    return @ptrCast(@alignCast(raw + off));
}

pub fn respondsTo(obj: id, op: SEL) bool {
    if (obj == null) return false;
    return send1(bool, SEL, obj, sel("respondsToSelector:"), op);
}

pub const BlockHeader = extern struct {
    isa: ?*anyopaque,
    flags: c_int,
    reserved: c_int,
    invoke: *const fn () callconv(.c) void,
    descriptor: *const anyopaque,
};

pub fn invokeBlock0(block: id) void {
    if (block == null) return;
    const hdr: *const BlockHeader = @ptrCast(@alignCast(block));
    const Fn = *const fn (*const anyopaque) callconv(.c) void;
    const f: Fn = @ptrCast(hdr.invoke);
    f(block.?);
}

pub fn invokeBlock1(comptime A0: type, block: id, a0: A0) void {
    if (block == null) return;
    const hdr: *const BlockHeader = @ptrCast(@alignCast(block));
    const Fn = *const fn (*const anyopaque, A0) callconv(.c) void;
    const f: Fn = @ptrCast(hdr.invoke);
    f(block.?, a0);
}

pub fn retain(obj: id) id {
    if (obj == null) return null;
    return send(id, obj, sel("retain"));
}

pub fn release(obj: id) void {
    if (obj == null) return;
    send(void, obj, sel("release"));
}

pub fn class(comptime name: [*:0]const u8) Class {
    return objc_getClass(name);
}

pub fn sel(comptime name: [*:0]const u8) SEL {
    return sel_registerName(name);
}

pub fn allocInit(cls: Class) id {
    const alloced = send(id, cls, sel("alloc"));
    return send(id, alloced, sel("init"));
}

pub fn nsString(text: [*:0]const u8) id {
    return send1(id, [*:0]const u8, class("NSString"), sel("stringWithUTF8String:"), text);
}
