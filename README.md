# zig-tray

Zero-dependency cross-platform system tray & desktop notification library for **Zig 0.17.1+**.

- **macOS**: `NSStatusBar` / `NSStatusItem` / `NSMenu` + `UNUserNotificationCenter` via Objective-C runtime (non-intrusive: does not overwrite `NSApp.delegate` or `NSApp.activationPolicy`; supports template icons and chained notification delegates).
- **Linux**: StatusNotifierItem (SNI) + `com.canonical.dbusmenu` + `org.freedesktop.Notifications` (`ActionInvoked` / `NotificationClosed`) directly over `libdbus-1` (no GTK/Qt dependency; background `poll()` watcher triggers an optional `WakeHook`).
- **Windows**: `Shell_NotifyIconW` + hidden message window driven by the host Win32 message loop (`NIN_BALLOONUSERCLICK`).
- **Headless / mobile**: No-op stub backend via `-Dheadless=true` (zero OS library linking).

## Requirements

- **Zig 0.17.1+**
- **Linux**: `libdbus-1-dev` (`pkg-config dbus-1`)
- **macOS**: `UNUserNotificationCenter` requires running from an `.app` bundle with a `CFBundleIdentifier`; unbundled CLI binaries still get full menu bar tray & menu support without crashing.

## Usage

Add `zig-tray` to `build.zig.zon`, then import the module in `build.zig`:

```zig
const tray_dep = b.dependency("zig_tray", .{
    .target = target,
    .optimize = optimize,
    .headless = headless, // optional: true for pure-memory CI/E2E tests
});
exe_mod.addImport("zig_tray", tray_dep.module("zig_tray"));
```

Platform frameworks and system libraries are linked automatically when `headless` is `false`.

```zig
const zig_tray = @import("zig_tray");

const menu = [_]zig_tray.MenuItem{
    .{ .id = 1, .text = "Capture" },
    .{ .is_separator = true, .text = "-" },
    .{ .id = 2, .text = "Quit" },
};

const tray = try zig_tray.Tray.init(
    gpa,
    .{
        .app_id = "my-app",
        .title = "MyApp",
        .tooltip = "MyApp",
        .icon_data = icon_png_bytes,
        .icon_is_template = true,
        .menu = &menu,
    },
    .{ .ctx = &app, .on_event = onTrayEvent },
    .{ .ctx = &app, .wake_fn = onTrayWake }, // optional; used on Linux
);
defer tray.deinit();
```

`TraySpec` strings and slices are only borrowed during `init` and `update`. On Linux, menu labels are copied internally.

### Integrating with `skim`

```zig
fn onTrayWake(raw: ?*anyopaque) void {
    const app: *MyApp = @ptrCast(@alignCast(raw.?));
    skim.App.dispatchMain(app, pollTrayOnMain);
}

fn pollTrayOnMain(app: *MyApp) void {
    app.tray.poll();
}
```

## Verify

```sh
zig build
zig build test --summary all
zig build -Dheadless=true
zig build test -Dheadless=true --summary all
zig build example
```

## License

MIT
