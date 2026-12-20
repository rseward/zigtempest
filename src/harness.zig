// harness.zig — agentic playtest control for zigtempest.
//
// With --harness (or ZIGTEMPEST_HARNESS=1) the game loop is driven by
// commands written one-per-line to $ZIGTEMPEST_HARNESS_DIR/cmd (default
// /tmp/zigtempest-harness). After processing, the cmd file is deleted (that
// deletion is the ack) and "ok <line>" is appended to $DIR/log. Keys are
// injected out-of-band via `zigtempest inject-key` (XTEST), not commands.
//
// Commands:
//   step [N]        advance N frames at fixed STEP_DT (default 1)
//   scale <f>       realtime time scale (<1 slow-mo, >1 fast-forward)
//   realtime        live loop: dt = frame time * scale
//   stepmode        frozen loop: frames advance only via `step` (default)
//   snapshot <path> write a PNG of the next fully-rendered frame
//   quit            exit the game

const std = @import("std");

pub const STEP_DT: f32 = 1.0 / 60.0;

const Mode = enum { step, realtime };

pub const Harness = struct {
    dir: []const u8,
    cmd_path: [std.fs.max_path_bytes]u8 = undefined,
    log_path: [std.fs.max_path_bytes]u8 = undefined,
    cmd_len: usize = 0,
    log_len: usize = 0,

    mode: Mode = .step,
    scale: f32 = 1.0,
    pending_steps: usize = 0,
    pending_snapshot: [std.fs.max_path_bytes]u8 = undefined,
    pending_snapshot_len: usize = 0,
    quit: bool = false,

    pub fn init(dir: []const u8) !Harness {
        std.fs.makeDirAbsolute(dir) catch |err| {
            if (err != error.PathAlreadyExists) return err;
        };
        var self = Harness{ .dir = dir };
        self.cmd_len = (std.fmt.bufPrint(&self.cmd_path, "{s}/cmd", .{dir}) catch return error.DirTooLong).len;
        self.log_len = (std.fmt.bufPrint(&self.log_path, "{s}/log", .{dir}) catch return error.DirTooLong).len;
        return self;
    }

    /// Signal drivers (tools/harness.sh start) that the window is up and the
    /// loop is about to run.
    pub fn ready(self: *Harness) void {
        self.appendLog("ready");
    }

    /// Poll the cmd file once per frame. Safe to call when no command exists.
    pub fn poll(self: *Harness) void {
        const file = std.fs.openFileAbsolute(self.cmd_path[0..self.cmd_len], .{}) catch return;
        defer file.close();
        var buf: [4096]u8 = undefined;
        const n = file.readAll(&buf) catch return;
        var lines = std.mem.splitScalar(u8, buf[0..n], '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len != 0) self.exec(line);
        }
        // Ack: removing the file is how drivers know the command landed.
        std.fs.deleteFileAbsolute(self.cmd_path[0..self.cmd_len]) catch {};
    }

    /// Time for this loop iteration.
    pub fn delta(self: *Harness, real_dt: f32) f32 {
        if (self.mode == .realtime) return real_dt * self.scale;
        if (self.pending_steps == 0) return 0;
        self.pending_steps -= 1;
        return STEP_DT;
    }

    /// Returns the pending snapshot path (clearing it) once per request.
    pub fn takePendingSnapshot(self: *Harness) ?[]const u8 {
        if (self.pending_snapshot_len == 0) return null;
        return self.pending_snapshot[0..self.pending_snapshot_len];
    }

    fn exec(self: *Harness, line: []const u8) void {
        defer self.appendLog(line);
        const sp = std.mem.indexOfScalar(u8, line, ' ');
        const word = line[0 .. sp orelse line.len];
        const rest = if (sp) |s| std.mem.trim(u8, line[s + 1 ..], " \t") else "";
        if (std.mem.eql(u8, word, "step")) {
            self.pending_steps += std.fmt.parseInt(usize, rest, 10) catch 1;
        } else if (std.mem.eql(u8, word, "scale")) {
            self.scale = std.fmt.parseFloat(f32, rest) catch self.scale;
        } else if (std.mem.eql(u8, word, "realtime")) {
            self.mode = .realtime;
        } else if (std.mem.eql(u8, word, "stepmode")) {
            self.mode = .step;
        } else if (std.mem.eql(u8, word, "snapshot")) {
            if (rest.len <= self.pending_snapshot.len) {
                @memcpy(self.pending_snapshot[0..rest.len], rest);
                self.pending_snapshot_len = rest.len;
            }
        } else if (std.mem.eql(u8, word, "quit")) {
            self.quit = true;
        }
    }

    fn appendLog(self: *const Harness, line: []const u8) void {
        const f = std.fs.createFileAbsolute(self.log_path[0..self.log_len], .{ .truncate = false }) catch return;
        defer f.close();
        f.seekFromEnd(0) catch {};
        var buf: [4200]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "ok {s}\n", .{line}) catch return;
        f.writeAll(msg) catch {};
    }
};