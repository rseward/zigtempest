// inject_key.zig — harness key injection via the XTEST extension.
//
// Usage: zigtempest inject-key <name> [hold_ms]
//
// Sends a real press/release pair to the ZigTempest window through XTEST, so
// raylib sees genuine key events (the game's InputManager reads raylib key
// state; there is no in-process injection point). Works on any X display,
// including Xvfb — no window manager needed (focus is set directly).
//
// Names: left right up down space z p enter escape, or any X keysym string
// ("a", "F1", ...). hold_ms defaults to 120 (>1 frame at 60fps, so the
// press edge is never missed between polls).

const std = @import("std");
const c = @cImport({
    @cInclude("X11/Xlib.h");
    @cInclude("X11/Xutil.h");
    @cInclude("X11/extensions/XTest.h");
});

/// Friendly name → X keysym string.
const aliases = [_][2][:0]const u8{
    .{ "left", "Left" },   .{ "right", "Right" },
    .{ "up", "Up" },       .{ "down", "Down" },
    .{ "space", "space" }, .{ "enter", "Return" },
    .{ "escape", "Escape" },
};

fn findWindow(dpy: *c.Display, parent: c.Window) ?c.Window {
    var root: c.Window = 0;
    var p: c.Window = 0;
    var children: ?[*]c.Window = null;
    var n: c_uint = 0;
    if (c.XQueryTree(dpy, parent, &root, &p, &children, &n) == 0) return null;
    defer {
        if (children != null) _ = c.XFree(children);
    }
    for (0..n) |i| {
        const w = children.?[i];
        var name: [*c]u8 = null;
        if (c.XFetchName(dpy, w, @ptrCast(&name)) != 0 and name != null) {
            defer _ = c.XFree(@ptrCast(name));
            if (std.mem.indexOf(u8, std.mem.sliceTo(name, 0), "ZigTempest") != null) return w;
        }
        if (findWindow(dpy, w)) |found| return found;
    }
    return null;
}

pub fn run(args: []const []const u8) !void {
    if (args.len < 1) {
        std.log.err("usage: inject-key <name> [hold_ms]", .{});
        return error.Usage;
    }
    var xsym_buf: [32]u8 = undefined;
    const xsym: [:0]const u8 = blk: {
        for (aliases) |a| {
            if (std.mem.eql(u8, args[0], a[0])) break :blk a[1];
        }
        break :blk std.fmt.bufPrintZ(&xsym_buf, "{s}", .{args[0]}) catch return error.NameTooLong;
    };
    const hold_ms: u64 = if (args.len > 1)
        std.fmt.parseInt(u64, args[1], 10) catch 120
    else
        120;

    const dpy = c.XOpenDisplay(null) orelse return error.NoDisplay;
    defer _ = c.XCloseDisplay(dpy);

    const win = findWindow(dpy, c.XRootWindow(dpy, c.XDefaultScreen(dpy))) orelse
        return error.WindowNotFound;
    _ = c.XSetInputFocus(dpy, win, c.RevertToPointerRoot, c.CurrentTime);
    _ = c.XSync(dpy, 0);

    const ks = c.XStringToKeysym(xsym);
    if (ks == 0 or ks == c.NoSymbol) return error.UnknownKeysym;
    const kc = c.XKeysymToKeycode(dpy, ks);
    if (kc == 0) return error.NoKeycode;

    _ = c.XTestFakeKeyEvent(dpy, kc, 1, c.CurrentTime);
    _ = c.XSync(dpy, 0);
    std.Thread.sleep(hold_ms * 1_000_000);
    _ = c.XTestFakeKeyEvent(dpy, kc, 0, c.CurrentTime);
    _ = c.XSync(dpy, 0);
}