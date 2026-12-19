// webs.zig — the 16 arcade web (tube cross-section) shapes, their colors,
// and the resampler that normalizes every shape to exactly 16 lanes.
//
// A web is a closed or open polygon in normalized web space (roughly
// [-1,1]). Closed webs have 16 vertices (16 rim edges = 16 lanes, the Claw
// wraps); open webs have 17 vertices (16 rim edges, the Claw stops at the
// ends). Shapes are authored with their natural vertex counts and resampled
// (corners preserved) to the lane count. Level order and color bands follow
// tempest-design.md §3.

const std = @import("std");
const vgame = @import("vgame");
const Vector2 = vgame.Vector2;

pub const LANES: usize = 16;
pub const N_WEBS: usize = 16;

pub const Web = struct {
    verts: []const Vector2, // LANES (closed) or LANES+1 (open) vertices
    closed: bool,
    offset: Vector2, // per-web screen offset (open webs sit off-center)
};

pub fn laneCount(w: Web) usize {
    return if (w.closed) w.verts.len else w.verts.len - 1;
}

/// Small helper so shape tables read like coordinate pairs.
fn v(x: f32, y: f32) Vector2 {
    return .{ .x = x, .y = y };
}

// ── Hand-authored natural shapes (resampled to the lane count) ──────
const PLUS = [_]Vector2{ // 12 corners + 4 arm-tip midpoints = 16
    v(-0.33, -1), v(0, -1), v(0.33, -1), v(0.33, -0.33),
    v(1, -0.33), v(1, 0), v(1, 0.33), v(0.33, 0.33),
    v(0.33, 1), v(0, 1), v(-0.33, 1), v(-0.33, 0.33),
    v(-1, 0.33), v(-1, 0), v(-1, -0.33), v(-0.33, -0.33),
};
const PEANUT = [_]Vector2{ // two lobes, waisted top/bottom center = 16
    v(-1, 0), v(-0.75, -0.5), v(-0.4, -0.62), v(-0.15, -0.5),
    v(0, -0.42), v(0.15, -0.5), v(0.4, -0.62), v(0.75, -0.5),
    v(1, 0), v(0.75, 0.5), v(0.4, 0.62), v(0.15, 0.5),
    v(0, 0.42), v(-0.15, 0.5), v(-0.4, 0.62), v(-0.75, 0.5),
};
const SQUARE = [_]Vector2{ v(-1, -1), v(1, -1), v(1, 1), v(-1, 1) };
const TRIANGLE = [_]Vector2{ v(0, -1), v(-0.87, 0.5), v(0.87, 0.5) };
const BOWTIE = [_]Vector2{ // hourglass/bowtie: narrow vertical waist
    v(0, -0.1), v(1, -0.6), v(1, 0.6), v(0, 0.1), v(-1, 0.6), v(-1, -0.6),
};
const HEART = [_]Vector2{
    v(0, -0.3), v(0.3, -0.7), v(0.55, -0.75), v(0.8, -0.45),
    v(0.75, -0.05), v(0.5, 0.3), v(0.2, 0.65), v(0, 0.9),
    v(-0.2, 0.65), v(-0.5, 0.3), v(-0.75, -0.05), v(-0.8, -0.45),
    v(-0.55, -0.75), v(-0.3, -0.7),
};
const FLAT = [_]Vector2{ v(-1, 0), v(1, 0) };
const VEE = [_]Vector2{ v(-1, -0.8), v(0, 0.8), v(1, -0.8) };
const STEPS = [_]Vector2{
    v(-1, 0.9), v(-0.55, 0.9), v(-0.55, 0.45), v(-0.1, 0.45),
    v(-0.1, 0), v(0.35, 0), v(0.35, -0.45), v(0.8, -0.45),
};
const UEE = [_]Vector2{ v(-0.8, -0.8), v(-0.8, 0.3), v(-0.4, 0.8), v(0.4, 0.8), v(0.8, 0.3), v(0.8, -0.8) };
const WEE = [_]Vector2{ v(-1, -0.8), v(-0.5, 0.8), v(0, -0.3), v(0.5, 0.8), v(1, -0.8) };
const INFINITY = [_]Vector2{ v(-1, 0), v(-0.6, -0.5), v(-0.2, 0.4), v(0.2, -0.4), v(0.6, 0.5), v(1, 0) };

// ── Runtime-generated natural shapes ────────────────────────────────
fn genCircle(buf: *[LANES]Vector2) void {
    for (0..LANES) |i| {
        const a: f32 = -std.math.pi * 0.5 + @as(f32, @floatFromInt(i)) * (std.math.tau / @as(f32, @floatFromInt(LANES)));
        buf[i] = .{ .x = @cos(a), .y = @sin(a) };
    }
}

fn genClover(buf: *[LANES]Vector2) void {
    // 4-lobed clover: r(θ) = 0.65 + 0.35·cos(4θ)
    for (0..LANES) |i| {
        const th: f32 = @as(f32, @floatFromInt(i)) * (std.math.tau / @as(f32, @floatFromInt(LANES)));
        const r: f32 = 0.65 + 0.35 * @cos(4 * th);
        buf[i] = .{ .x = r * @cos(th), .y = r * @sin(th) };
    }
}

fn genStar(buf: *[10]Vector2) void {
    // 5-point star: outer radius 1.0, inner 0.45, one point up.
    for (0..10) |k| {
        const outer = (k % 2 == 0);
        const r: f32 = if (outer) 1.0 else 0.45;
        const deg: f32 = -90 + @as(f32, @floatFromInt(k)) * 36;
        const a = deg * std.math.pi / 180;
        buf[k] = .{ .x = r * @cos(a), .y = r * @sin(a) };
    }
}

fn genBrokenCircle(buf: *[12]Vector2) void {
    // Arc with a gap on the right (open web): 20°..340°.
    for (0..12) |i| {
        const deg: f32 = 20 + @as(f32, @floatFromInt(i)) * (320.0 / 11.0);
        const a = deg * std.math.pi / 180;
        buf[i] = .{ .x = @cos(a), .y = @sin(a) };
    }
}

// ── Corner-preserving resampler ─────────────────────────────────────
/// Resample a polygon/polyline to exactly `target` vertices, preserving the
/// original corners and distributing the remaining points along edges in
/// proportion to edge length (largest-remainder method).
pub fn resamplePolygon(
    alloc: std.mem.Allocator,
    pts: []const Vector2,
    target: usize,
    closed: bool,
) ![]Vector2 {
    const M = pts.len;
    const edge_count = if (closed) M else M - 1;
    if (target <= M) {
        // Already enough (or too many) vertices — return the first `target`.
        const out = try alloc.alloc(Vector2, target);
        @memcpy(out, pts[0..target]);
        return out;
    }

    var lens = try alloc.alloc(f32, edge_count);
    defer alloc.free(lens);
    var total: f32 = 0;
    for (0..edge_count) |j| {
        const a = pts[j];
        const b = pts[(j + 1) % M];
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        lens[j] = @sqrt(dx * dx + dy * dy);
        total += lens[j];
    }

    const extra_total = target - M;
    var extras = try alloc.alloc(usize, edge_count);
    defer alloc.free(extras);
    @memset(extras, 0);
    var rems = try alloc.alloc(f32, edge_count);
    defer alloc.free(rems);

    var assigned: usize = 0;
    for (0..edge_count) |j| {
        const exact = @as(f32, @floatFromInt(extra_total)) * lens[j] / total;
        const fl: usize = @intFromFloat(@floor(exact));
        extras[j] = fl;
        assigned += fl;
        rems[j] = exact - @as(f32, @floatFromInt(fl));
    }
    // Hand out the remainder to the edges with the largest fractions.
    var leftover = extra_total - assigned;
    while (leftover > 0) {
        var best: usize = 0;
        for (1..edge_count) |k| {
            if (rems[k] > rems[best]) best = k;
        }
        if (extras[best] == 0 and rems[best] <= 0) break; // safety
        extras[best] += 1;
        rems[best] = -1.0;
        leftover -= 1;
    }

    var out = try alloc.alloc(Vector2, target);
    var oi: usize = 0;
    out[oi] = pts[0];
    oi += 1;
    for (0..edge_count) |j| {
        const a = pts[j];
        const b = pts[(j + 1) % M];
        const e = extras[j];
        for (1..e + 1) |k| {
            const frac = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(e + 1));
            out[oi] = .{ .x = a.x + (b.x - a.x) * frac, .y = a.y + (b.y - a.y) * frac };
            oi += 1;
        }
        const is_last_edge = (j == edge_count - 1);
        if (!(closed and is_last_edge)) {
            out[oi] = b;
            oi += 1;
        }
    }
    return out;
}

// ── Build all 16 webs ───────────────────────────────────────────────
pub fn initWebs(alloc: std.mem.Allocator) ![N_WEBS]Web {
    var ws: [N_WEBS]Web = undefined;
    var circle: [LANES]Vector2 = undefined;
    var clover: [LANES]Vector2 = undefined;
    var star: [10]Vector2 = undefined;
    var broken: [12]Vector2 = undefined;
    genCircle(&circle);
    genClover(&clover);
    genStar(&star);
    genBrokenCircle(&broken);

    // (natural verts, closed, offset) per level index.
    const open_off = Vector2{ .x = 0, .y = 26 };
    const none = Vector2{ .x = 0, .y = 0 };
    inline for (0..N_WEBS) |i| {
        const nat: []const Vector2 = switch (i) {
            0 => &circle,
            1 => &PLUS,
            2 => &PEANUT,
            3 => &SQUARE,
            4 => &TRIANGLE,
            5 => &clover,
            6 => &BOWTIE,
            7 => &FLAT,
            8 => &VEE,
            9 => &STEPS,
            10 => &UEE,
            11 => &HEART,
            12 => &star,
            13 => &WEE,
            14 => &broken,
            else => &INFINITY,
        };
        const closed = switch (i) {
            7, 8, 9, 10, 13, 14, 15 => false, // Flat, V, Steps, U, W, Broken-circle, Infinity
            else => true,
        };
        const off = if (closed) none else open_off;
        const target = if (closed) LANES else LANES + 1;
        ws[i] = .{
            .verts = try resamplePolygon(alloc, nat, target, closed),
            .closed = closed,
            .offset = off,
        };
    }
    return ws;
}

pub fn freeWebs(alloc: std.mem.Allocator, ws: *[N_WEBS]Web) void {
    for (ws) |*w| alloc.free(w.verts);
}

// ── Level color bands (§3): 4 levels per scheme, cycling schemes ────
pub fn webColor(level: usize) vgame.Color {
    const schemes = [_]vgame.Color{
        vgame.Color.blue,
        vgame.Color.red,
        vgame.Color.yellow,
        vgame.Color.sky_blue,
        vgame.Color.green,
        vgame.Color.purple,
        vgame.Color.white,
    };
    const band = ((level - 1) / 4) % schemes.len;
    return schemes[band];
}
