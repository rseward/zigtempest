// hiscores.zig — persistent high-score table with 3-letter initials.
// Stored as a simple text file ("INIT SCORE" per line), sorted descending.

const std = @import("std");

pub const MAX_ENTRIES: usize = 8;

pub const Entry = struct {
    initials: [3]u8 = .{ ' ', ' ', ' ' },
    score: usize = 0,
};

pub const Table = struct {
    entries: [MAX_ENTRIES]Entry = undefined,
    path: []const u8,
    allocator: std.mem.Allocator,

    /// Load from `path` (missing/short file is fine — remaining entries zero).
    pub fn load(allocator: std.mem.Allocator, path: []const u8) Table {
        var self = Table{ .path = path, .allocator = allocator };
        for (&self.entries) |*e| e.* = .{}; // blank initials, zero score
        const file = std.fs.cwd().openFile(path, .{}) catch return self;
        defer file.close();
        const data = file.readToEndAlloc(allocator, 1 << 16) catch return self;
        defer allocator.free(data);

        var lines = std.mem.splitScalar(u8, data, '\n');
        var idx: usize = 0;
        while (lines.next()) |raw| {
            if (idx >= MAX_ENTRIES) break;
            const line = std.mem.trim(u8, raw, " \r\n");
            if (line.len == 0) continue;
            var it = std.mem.tokenizeScalar(u8, line, ' ');
            const ini = it.next() orelse continue;
            const sc = it.next() orelse continue;
            var e = Entry{};
            for (0..@min(3, ini.len)) |k| e.initials[k] = ini[k];
            e.score = std.fmt.parseInt(usize, sc, 10) catch 0;
            self.entries[idx] = e;
            idx += 1;
        }
        return self;
    }

    pub fn save(self: *const Table) void {
        const file = std.fs.cwd().createFile(self.path, .{}) catch return;
        defer file.close();
        var buf: [512]u8 = undefined;
        var w = std.io.Writer.fixed(&buf);
        for (self.entries) |e| {
            if (e.score == 0 and e.initials[0] == ' ') continue;
            w.print("{c}{c}{c} {d}\n", .{ e.initials[0], e.initials[1], e.initials[2], e.score }) catch {};
        }
        file.writeAll(buf[0..w.end]) catch {};
    }

    /// True if `score` would land in the table (better than the worst entry).
    pub fn qualifies(self: *const Table, score: usize) bool {
        if (score == 0) return false;
        return score > self.entries[MAX_ENTRIES - 1].score;
    }

    /// Insert a finished game, keep the table sorted, persist it.
    pub fn submit(self: *Table, score: usize, initials: [3]u8) void {
        const e = Entry{ .initials = initials, .score = score };
        // Drop if it doesn't belong.
        if (score <= self.entries[MAX_ENTRIES - 1].score and
            self.entries[MAX_ENTRIES - 1].score != 0) return;
        // Insert sorted (shift down).
        var i: usize = 0;
        while (i < MAX_ENTRIES) : (i += 1) {
            if (score > self.entries[i].score or
                (score == self.entries[i].score and false)) break;
        }
        var j = MAX_ENTRIES - 1;
        while (j > i) : (j -= 1) {
            self.entries[j] = self.entries[j - 1];
        }
        self.entries[i] = e;
        self.save();
    }

    pub fn best(self: *const Table) usize {
        return self.entries[0].score;
    }
};
