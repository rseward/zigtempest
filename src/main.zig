// ZigTempest — a colored, arcade-faithful Tempest-like vector game built on
// the zigvectorgames (vgame) platform. See tempest-design.md for the design.
//
// The playfield is a "web": a tube seen in true perspective, drawn as a
// wireframe of concentric cross-section outlines ("rings") connected by
// radial "lanes". The player controls a yellow Claw that travels lane-to-
// lane around the rim and fires down its lane. Enemies emerge from the far
// end and travel toward the Claw. Clear the wave, then dive down the tube
// (the "warp") to the next level's web.
//
// Everything is defined in 3D and projected to vgame's 2D design space each
// frame (proj.zig). Webs (shapes/colors) live in webs.zig; high-score
// persistence in hiscores.zig.
//
// Controls:
//   LEFT / RIGHT       step Claw lane (snappy auto-repeat)
//   SPACE              fire (hold to autofire)
//   Z                  Superzapper
//   P                  pause / help
//   ENTER              start / confirm
//   MOUSE X            spinner (rotate Claw); L-click fire, R-click Superzapper
//   F / ESC            fullscreen / quit (vgame platform bindings)
//
// Gamepad:
//   left stick / D-PAD   rotate Claw
//   A                    fire
//   B                    Superzapper
//   BACK                 pause / help
//   START                start / confirm

const std = @import("std");
const vgame = @import("vgame");
const rl = vgame.rl;
const Vector2 = vgame.Vector2;
const rlm = rl.math;

const webs_mod = @import("webs.zig");
const hiscores_mod = @import("hiscores.zig");
const proj = @import("proj.zig");
const testing = std.testing;
const harness_mod = @import("harness.zig");
const inject_key_mod = @import("inject_key.zig");

// ── Actions (keyboard + gamepad) ────────────────────────────────────
const Action = enum { rotate_left, rotate_right, fire, superzapper, pause, start, help };
const action_count = @typeInfo(Action).@"enum".fields.len;

const BINDINGS = vgame.InputBindings{
    .keyboard = &.{
        .{ .key = .left },
        .{ .key = .right },
        .{ .key = .space },
        .{ .key = .z },
        .{ .key = .p },
        .{ .key = .enter },
        .{ .key = .h },
    },
    .gamepad = &.{
        .{ .button = .left_face_left },
        .{ .button = .left_face_right },
        .{ .button = .right_face_down },
        .{ .button = .right_face_right },
        .{ .button = .middle_left },
        .{ .button = .middle_right },
        null,
    },
};

// ── Audio clip indices (must match resources/ generation order) ─────
const Sfx = enum(u8) {
    player_shot,
    enemy_shot,
    enemy_death,
    claw_death,
    superzapper,
    superzapper_half,
    flipper_flip,
    spiker,
    fuseball,
    pulsar_charge,
    pulsar_zap,
    warp,
    level_clear,
    extra_life,
    spin,
};
const CLIPS = [_][]const u8{
    "player_shot.wav",   "enemy_shot.wav",      "enemy_death.wav",
    "claw_death.wav",    "superzapper.wav",     "superzapper_half.wav",
    "flipper_flip.wav",  "spiker.wav",          "fuseball.wav",
    "pulsar_charge.wav", "pulsar_zap.wav",      "warp.wav",
    "level_clear.wav",   "extra_life.wav",      "spin.wav",
};

// ── Gameplay tuning constants (tempest-design.md) ───────────────────
const DESIGN_W: f32 = 1024;
const DESIGN_H: f32 = 1024;
const BASE_SCALE: f32 = 38.0;

const START_LIVES: usize = 3;
const EXTRA_LIFE_POINTS: usize = 20_000;
const MAX_SHOTS_IN_FLIGHT: usize = 8;
const FIRE_COOLDOWN: f32 = 0.16; // hold-to-autofire cap (seconds)
const SHOT_SPEED: f32 = 1.35; // lane-progress per second (t: 1 -> 0)
const ENEMY_SHOT_SPEED: f32 = 0.55;
const SPIKE_ERODE: f32 = 0.34; // lane-length removed per shot hitting a spike
const MAX_ENEMIES_ON_WEB: usize = 12;
const WARP_DURATION: f32 = 3.0;
const WARP_BONUS_BASE: usize = 500;
const LEVEL_SELECT_CAP: usize = 16;
const RESPAWN_PAUSE: f32 = 1.4;

const ENEMY_CLIMB_SPEED: f32 = 0.16; // base lane-progress/sec; scaled by level
const FLIPPER_FLIP_INTERVAL: f32 = 1.4;
const PULSAR_FLIP_INTERVAL: f32 = 0.7;
const PULSAR_PULSE_INTERVAL: f32 = 2.6;
const PULSAR_PULSE_DURATION: f32 = 1.0;
const ENEMY_FIRE_BASE_INTERVAL: f32 = 2.5; // level 1 ≈ one shot / 2.5 s
const MOUSE_SPIN: f32 = 0.020; // lanes per pixel of mouse X (spinner)
const STICK_SPIN: f32 = 9.0; // lanes/sec at full stick deflection
const KEY_REPEAT: f32 = 0.11; // keyboard lane-step auto-repeat (seconds)

// ── Enemy types ─────────────────────────────────────────────────────
const EnemyType = enum { flipper, tanker, spiker, fuseball, pulsar };

fn enemyColor(t: EnemyType, time: f32) vgame.Color {
    return switch (t) {
        .flipper => vgame.Color.red,
        .tanker => vgame.Color.purple,
        .spiker => vgame.Color.green,
        .fuseball => blk: {
            const phase: usize = @intFromFloat(@mod(time * 12, 6));
            const palette = [6]vgame.Color{
                vgame.Color.red,   vgame.Color.orange, vgame.Color.yellow,
                vgame.Color.green, vgame.Color.sky_blue,   vgame.Color.magenta,
            };
            break :blk palette[phase];
        },
        .pulsar => vgame.Color.white,
    };
}

fn enemyScore(t: EnemyType, lane_t: f32) usize {
    return switch (t) {
        .flipper => 150,
        .tanker => 100,
        .spiker => 50,
        .fuseball => blk: {
            const band: usize = @intFromFloat(@min(2, @max(0, lane_t * 3)));
            break :blk 250 + band * 250; // 250 far / 500 mid / 750 near rim
        },
        .pulsar => 200,
    };
}

/// Can this enemy type fire down the lane at the Claw?
fn enemyCanFire(t: EnemyType) bool {
    return switch (t) {
        .flipper, .tanker, .pulsar => true,
        .spiker, .fuseball => false,
    };
}

// ── Entities ────────────────────────────────────────────────────────
const Enemy = struct {
    kind: EnemyType,
    lane: usize, // current lane index
    t: f32, // depth progress: 0 = far end, 1 = rim
    s: f32 = 0.5, // lateral position within the lane corridor [0,1]
    alive: bool = true,
    state: u8 = 0, // per-type state machine (climb / retreat / rim-hop …)
    timer: f32 = 0, // countdown for the next type-specific action
    dir: i8 = 1, // flip / rim-hop direction
    t_max: f32 = 0.7, // spiker: how far up the lane it climbs
    has_cargo: bool = false, // tanker: carries a Fuseball/Pulsar
    cargo: EnemyType = .fuseball,
    on_edge: bool = false, // fuseball: between lanes => unshootable
    charged: bool = false, // pulsar: lane electrified right now
    spike_id: usize = 0, // spiker: id of the spike it is laying (0 = none)
    pulse_timer: f32 = 0, // pulsar: countdown to the next pulse
};

const PlayerShot = struct {
    lane: usize,
    t: f32, // 1 = rim, travels toward 0 (far end)
    alive: bool = true,
};

const EnemyShot = struct {
    lane: usize,
    t: f32, // travels toward 1 (rim)
    alive: bool = true,
};

const Spike = struct {
    id: usize,
    lane: usize,
    len: f32, // occupies lane t ∈ [0, len]; eroded from the rim end (len)
    alive: bool = true,
};

/// Deferred enemy spawn (tanker splits / cargo release) so we never mutate
/// an ArrayList while iterating it.
const PendingSpawn = struct { kind: EnemyType, lane: usize, t: f32 };

const SuperState = enum { charged, half, empty };

// ── Wave tables (tempest-design.md §5, approx. arcade curve) ───────
const WAVE_TABLE = [16][]const EnemyType{
    &.{ .flipper, .flipper, .flipper, .flipper, .flipper, .flipper },
    &.{ .flipper, .flipper, .tanker, .flipper, .tanker, .flipper, .flipper },
    &.{ .flipper, .tanker, .spiker, .flipper, .spiker, .tanker, .flipper, .spiker },
    &.{ .flipper, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .flipper },
    &.{ .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper },
    &.{ .flipper, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper },
    &.{ .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker },
    &.{ .flipper, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper },
    &.{ .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker },
    &.{ .flipper, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker },
    &.{ .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker },
    &.{ .flipper, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper },
    &.{ .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker },
    &.{ .flipper, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker },
    &.{ .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper },
    &.{ .flipper, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker, .spiker, .flipper, .tanker },
};

/// Build the spawn queue for a level: base wave for its web slot, plus
/// Fuseballs from ~level 11 and Pulsars from ~level 17, extra bulk on deep
/// loops. Approximate — tuned by feel.
fn buildWave(alloc: std.mem.Allocator, level: usize, rand: *std.Random) !std.ArrayList(EnemyType) {
    var list = std.ArrayList(EnemyType).empty;
    errdefer list.deinit(alloc);
    const base = WAVE_TABLE[(level - 1) % WAVE_TABLE.len];
    for (base) |e| try list.append(alloc, e);
    if (level >= 11) {
        const n = @min(5, (level - 11) / 2 + 1);
        for (0..n) |_| try list.append(alloc, .fuseball);
    }
    if (level >= 17) {
        const n = @min(6, (level - 17) / 3 + 1);
        for (0..n) |_| try list.append(alloc, .pulsar);
    }
    if (level > 32) {
        const extra = @min(10, (level - 32) / 6);
        for (0..extra) |_| try list.append(alloc, if (rand.boolean()) .flipper else .tanker);
    }
    return list;
}

// ── Game state ──────────────────────────────────────────────────────
const GameState = enum { attract, level_select, playing, warp, paused, game_over, name_entry };

const Game = struct {
    state: GameState = .attract,
    paused_from: GameState = .playing, // state to resume to when unpausing
    level: usize = 1,
    score: usize = 0,
    next_extra_life: usize = EXTRA_LIFE_POINTS,
    lives: usize = START_LIVES,
    super_state: SuperState = .charged,

    // Claw
    claw_lane_f: f32 = 0,
    claw_lane: usize = 0,
    prev_claw_lane: usize = 0,
    claw_alive: bool = true,
    respawn_timer: f32 = 0,
    fire_timer: f32 = 0,

    // Input repeat helpers
    left_rep: f32 = 0,
    right_rep: f32 = 0,

    // Web for the current level (resampled verts; owned by webs array)
    web: webs_mod.Web = undefined,
    web_index: usize = 0,
    lane_count: usize = webs_mod.LANES,

    // Level intro ("web zoom") and warp timers
    intro_timer: f32 = 0,
    warp_timer: f32 = 0,
    warp_claw_t: f32 = 1,
    flash_timer: f32 = 0, // superzapper / death screen flash
    recharge_timer: f32 = 0, // "SUPERZAPPER RECHARGE" banner

    // Spawn / fire scheduling
    wave: std.ArrayList(EnemyType) = .empty,
    wave_index: usize = 0,
    spawn_timer: f32 = 0,
    fire_timer_global: f32 = 0,

    enemies: std.ArrayList(Enemy) = .empty,
    shots: std.ArrayList(PlayerShot) = .empty,
    enemy_shots: std.ArrayList(EnemyShot) = .empty,
    spikes: std.ArrayList(Spike) = .empty,
    pending: std.ArrayList(PendingSpawn) = .empty,

    // Webs (all 16, resampled once) + per-level zoom for the intro "web fly-in"
    webs: [webs_mod.N_WEBS]webs_mod.Web = undefined,
    web_zoom: f32 = 1.0,
    next_spike_id: usize = 1,

    // Level-select
    select_level: usize = 1,

    // Name entry (high-score initials)
    name_idx: usize = 0,
    name_letters: [3]u8 = .{ 'A', 'A', 'A' },
    pending_score: usize = 0,

    allocator: std.mem.Allocator,
    rand: std.Random,
    particles: vgame.Particles,
    hs: *hiscores_mod.Table,
    audio: ?*vgame.AudioManager = null,
    time: f32 = 0,

    fn play(self: *Game, sfx: Sfx) void {
        if (self.audio) |a| a.play(@intFromEnum(sfx));
    }

    fn deinit(self: *Game) void {
        self.wave.deinit(self.allocator);
        self.enemies.deinit(self.allocator);
        self.shots.deinit(self.allocator);
        self.enemy_shots.deinit(self.allocator);
        self.spikes.deinit(self.allocator);
        self.pending.deinit(self.allocator);
    }

    fn laneVerts(self: *const Game) []const Vector2 {
        return self.web.verts;
    }

    /// Rim vertex i (web-space, before scale/depth).
    fn rimVert(self: *const Game, i: usize) Vector2 {
        const verts = self.laneVerts();
        return verts[i % verts.len];
    }

    /// Far-end vertex i.
    fn farVert(self: *const Game, i: usize) Vector2 {
        const r = self.rimVert(i);
        return .{ .x = r.x * proj.FAR_SCALE, .y = r.y * proj.FAR_SCALE };
    }

    /// 3D web-space position of a point in lane `lane` at depth t, lateral s.
    fn lanePoint(self: *const Game, lane: usize, t: f32, s: f32) Vector2 {
        const verts = self.laneVerts();
        const a = self.rimVert(lane);
        const b = self.rimVert((lane + 1) % verts.len);
        const edge = proj.lerp(a, b, s);
        const sc = proj.depthToScale(t) * self.web_zoom;
        return .{ .x = edge.x * sc, .y = edge.y * sc };
    }

    /// Project a web-space point (with the intro zoom + web offset) to screen.
    fn projWeb(self: *const Game, x: f32, y: f32, z: f32) Vector2 {
        return proj.project(x * self.web_zoom, y * self.web_zoom, z, self.web.offset.x, self.web.offset.y);
    }

    /// Project a lane-space point to design-space screen pixels.
    fn lanePointScreen(self: *const Game, lane: usize, t: f32, s: f32) Vector2 {
        const p = self.lanePoint(lane, t, s);
        const z = proj.depthToZ(t);
        return proj.project(p.x, p.y, z, self.web.offset.x, self.web.offset.y);
    }
};

// ── Lane helpers ────────────────────────────────────────────────────
fn normalizeLaneF(g: *const Game, f_in: f32) f32 {
    const n: f32 = @floatFromInt(g.lane_count);
    if (g.web.closed) return @mod(f_in, n);
    return @max(0, @min(n - 1, f_in));
}

fn laneIndex(g: *const Game, f_in: f32) usize {
    const f = normalizeLaneF(g, f_in);
    // Closed ring: lane n is lane 0, and @round can reach n from f < n.
    return @as(usize, @intFromFloat(@round(f))) % g.lane_count;
}

test "laneIndex wraps closed-ring lane n to 0" {
    // laneIndex only reads lane_count and web.closed; the rest stays undefined.
    var g: Game = .{
        .allocator = undefined,
        .rand = undefined,
        .particles = undefined,
        .hs = undefined,
    };
    g.web.closed = true;
    g.lane_count = 16;
    // Pre-fix, @round(15.7) = 16 indexed verts[16] out of bounds.
    try testing.expectEqual(@as(usize, 0), laneIndex(&g, 15.7));
    try testing.expectEqual(@as(usize, 0), laneIndex(&g, -0.3)); // @mod keeps f in [0, n)
    try testing.expectEqual(@as(usize, 15), laneIndex(&g, 15.4));
    try testing.expectEqual(@as(usize, 3), laneIndex(&g, 3.2));
}

/// Shortest signed step from `from` toward `to` on the lane ring (+1/-1/0).
fn stepToward(g: *const Game, from: usize, to: usize) i8 {
    const n = g.lane_count;
    if (from == to) return 0;
    if (!g.web.closed) {
        return if (to > from) 1 else -1;
    }
    const fwd = @as(i64, @intCast((to + n - from) % n));
    const bwd = @as(i64, @intCast((from + n - to) % n));
    return if (fwd <= bwd) 1 else -1;
}

fn moveLane(g: *Game, lane: usize, dir: i8) usize {
    const n = g.lane_count;
    if (!g.web.closed) {
        const t: i64 = @as(i64, @intCast(lane)) + dir;
        if (t < 0) return 0;
        if (t >= n) return n - 1;
        return @intCast(t);
    }
    const t = @as(i64, @intCast(lane)) + dir;
    const wrapped: usize = @intCast(@mod(t, @as(i64, @intCast(n))));
    return wrapped;
}

// ── Difficulty scaling ──────────────────────────────────────────────
fn climbSpeed(g: *const Game) f32 {
    const scale = 1.0 + 0.08 * @as(f32, @floatFromInt(g.level - 1));
    return ENEMY_CLIMB_SPEED * @min(2.6, scale);
}

fn spawnInterval(level: usize) f32 {
    return @max(0.5, 1.4 * std.math.pow(f32, 0.9, @floatFromInt(level - 1)));
}

fn enemyFireInterval(level: usize) f32 {
    return @max(0.6, ENEMY_FIRE_BASE_INTERVAL * std.math.pow(f32, 0.85, @floatFromInt(level - 1)));
}

// ── Level setup ─────────────────────────────────────────────────────
fn startLevel(g: *Game, level: usize) !void {
    g.level = level;
    g.web_index = (level - 1) % webs_mod.N_WEBS;
    g.web = g.webs[g.web_index];
    g.lane_count = webs_mod.laneCount(g.web);

    g.enemies.clearRetainingCapacity();
    g.shots.clearRetainingCapacity();
    g.enemy_shots.clearRetainingCapacity();
    g.spikes.clearRetainingCapacity();

    g.wave.deinit(g.allocator);
    g.wave = try buildWave(g.allocator, level, &g.rand);
    g.wave_index = 0;
    g.spawn_timer = 0.8;
    g.fire_timer_global = enemyFireInterval(level);

    g.claw_lane_f = 0;
    g.claw_lane = 0;
    g.prev_claw_lane = 0;
    g.claw_alive = true;
    g.respawn_timer = 0;
    g.fire_timer = 0;

    g.super_state = .charged;
    g.intro_timer = 1.8;
    g.web_zoom = 0.2;
    g.recharge_timer = 0;
}

fn spawnEnemy(g: *Game, kind: EnemyType, lane: usize, t: f32) !void {
    var e = Enemy{ .kind = kind, .lane = lane, .t = t };
    switch (kind) {
        .flipper => {
            e.timer = FLIPPER_FLIP_INTERVAL * (0.7 + 0.6 * g.rand.float(f32));
            e.dir = stepToward(g, lane, g.claw_lane);
        },
        .tanker => {
            if (g.level >= 8 and g.rand.float(f32) < 0.4) {
                e.has_cargo = true;
                e.cargo = if (g.level >= 17) .pulsar else .fuseball;
            }
        },
        .spiker => {
            e.t_max = 0.5 + 0.35 * g.rand.float(f32);
            e.state = 0;
            // Create its spike up front so it can be laid/eroded while climbing.
            const id = g.next_spike_id;
            g.next_spike_id += 1;
            try g.spikes.append(g.allocator, .{ .id = id, .lane = lane, .len = 0 });
            e.spike_id = id;
        },
        .fuseball => {
            e.on_edge = false;
            e.timer = 0.8 + 0.8 * g.rand.float(f32);
        },
        .pulsar => {
            e.timer = PULSAR_FLIP_INTERVAL;
            e.dir = stepToward(g, lane, g.claw_lane);
            e.pulse_timer = PULSAR_PULSE_INTERVAL * (0.6 + 0.8 * g.rand.float(f32));
        },
    }
    try g.enemies.append(g.allocator, e);
}

fn findSpike(g: *Game, id: usize) ?*Spike {
    for (g.spikes.items) |*sp| {
        if (sp.id == id and sp.alive) return sp;
    }
    return null;
}

// ── Claw movement (lane-to-lane; mouse spinner + stick + keyboard) ──
fn updateClaw(g: *Game, dt: f32, input: *vgame.InputManager) void {
    if (!g.claw_alive) return;
    var f = g.claw_lane_f;

    // Mouse = spinner (primary): relative X motion, no acceleration cap.
    f += rl.getMouseDelta().x * MOUSE_SPIN;

    // Gamepad left stick analog.
    const stick = input.analogAxis(
        @intFromEnum(Action.rotate_left),
        @intFromEnum(Action.rotate_right),
        .left_x,
    );
    f += stick * STICK_SPIN * dt;

    // Keyboard: one lane per repeat tick, snappy auto-repeat.
    const left = input.isDown(@intFromEnum(Action.rotate_left));
    const right = input.isDown(@intFromEnum(Action.rotate_right));
    if (input.isPressed(@intFromEnum(Action.rotate_left)) or (left and g.left_rep <= 0)) {
        f = @round(f) - 1;
        g.left_rep = KEY_REPEAT;
    } else if (left) {
        g.left_rep -= dt;
    } else g.left_rep = 0;
    if (input.isPressed(@intFromEnum(Action.rotate_right)) or (right and g.right_rep <= 0)) {
        f = @round(f) + 1;
        g.right_rep = KEY_REPEAT;
    } else if (right) {
        g.right_rep -= dt;
    } else g.right_rep = 0;

    g.claw_lane_f = normalizeLaneF(g, f);
    const nl = laneIndex(g, g.claw_lane_f);
    if (nl != g.prev_claw_lane) {
        g.play(Sfx.spin); // tactile dial tick
        g.prev_claw_lane = nl;
    }
    g.claw_lane = nl;
}

// ── Firing (up to 8 in flight, hold-to-autofire at a capped rate) ───
fn updateFire(g: *Game, dt: f32, input: *vgame.InputManager) void {
    if (!g.claw_alive) return;
    g.fire_timer -= dt;
    const firing = input.isDown(@intFromEnum(Action.fire)) or rl.isMouseButtonDown(.left);
    if (firing and g.fire_timer <= 0 and g.shots.items.len < MAX_SHOTS_IN_FLIGHT) {
        g.shots.append(g.allocator, .{ .lane = g.claw_lane, .t = 1.0 }) catch {};
        g.fire_timer = FIRE_COOLDOWN;
        g.play(Sfx.player_shot);
    }
}

// ── Spawning from the level's wave queue (capped on-web count) ──────
fn updateSpawning(g: *Game, dt: f32) void {
    if (g.intro_timer > 0) return; // no spawns during the web fly-in
    if (g.wave_index >= g.wave.items.len) return;
    g.spawn_timer -= dt;
    if (g.spawn_timer > 0) return;
    var alive: usize = 0;
    for (g.enemies.items) |e| {
        if (e.alive) alive += 1;
    }
    if (alive >= MAX_ENEMIES_ON_WEB) return; // queue behind the cap
    const kind = g.wave.items[g.wave_index];
    g.wave_index += 1;
    const lane = g.rand.uintLessThan(usize, g.lane_count);
    spawnEnemy(g, kind, lane, 0.0) catch {};
    g.spawn_timer = spawnInterval(g.level);
}

// ── Per-enemy behaviors ─────────────────────────────────────────────
fn updateFlipper(g: *Game, e: *Enemy, dt: f32, spd: f32) void {
    if (e.t < 1.0) {
        e.t = @min(1.0, e.t + spd * dt);
        e.timer -= dt;
        if (e.timer <= 0) {
            // Flip over the lane edge into an adjacent lane, drifting toward the Claw.
            e.dir = stepToward(g, e.lane, g.claw_lane);
            if (e.dir != 0) e.lane = moveLane(g, e.lane, e.dir);
            e.timer = FLIPPER_FLIP_INTERVAL * (0.7 + 0.6 * g.rand.float(f32));
            g.play(Sfx.flipper_flip);
        }
    } else {
        // At the rim: flip along the rim toward the Claw (contact handled below).
        e.timer -= dt;
        if (e.timer <= 0) {
            const dir = stepToward(g, e.lane, g.claw_lane);
            if (dir != 0) e.lane = moveLane(g, e.lane, dir);
            e.timer = 0.45;
            g.play(Sfx.flipper_flip);
        }
    }
}

fn updateTanker(_: *Game, e: *Enemy, dt: f32, spd: f32) void {
    e.t = @min(1.0, e.t + spd * 0.6 * dt); // slow cargo climber
}

fn updateSpiker(g: *Game, e: *Enemy, dt: f32, spd: f32) void {
    if (e.state == 0) {
        const d = spd * dt;
        e.t = @min(e.t_max, e.t + d);
        // Lay the spike behind it (accumulates, so shots can erode it mid-climb).
        if (e.spike_id != 0) {
            if (findSpike(g, e.spike_id)) |sp| sp.len = @min(e.t_max, sp.len + d);
        }
        if (e.t >= e.t_max) {
            e.state = 1; // retreat; the spike stays behind at its full length
            g.play(Sfx.spiker);
        }
    } else {
        e.t -= spd * dt;
        if (e.t <= 0) e.alive = false;
    }
}

fn updateFuseball(g: *Game, e: *Enemy, dt: f32, spd: f32) void {
    e.t = @min(1.0, e.t + spd * 0.3 * dt); // erratic drift toward the rim
    e.timer -= dt;
    if (e.timer <= 0) {
        const dir: i8 = if (g.rand.boolean()) 1 else -1;
        const steps: usize = g.rand.uintLessThan(usize, 2) + 1;
        var lane = e.lane;
        for (0..steps) |_| lane = moveLane(g, lane, dir);
        e.lane = lane;
        if (g.rand.float(f32) < 0.5) e.t = @min(1.0, e.t + 0.08 + 0.1 * g.rand.float(f32));
        e.on_edge = !e.on_edge; // between lanes => unshootable
        e.timer = 0.8 + 0.8 * g.rand.float(f32);
        g.play(Sfx.fuseball);
    }
}

fn updatePulsar(g: *Game, e: *Enemy, dt: f32, spd: f32) void {
    if (e.t < 1.0) {
        e.t = @min(1.0, e.t + spd * dt);
        e.timer -= dt;
        if (e.timer <= 0) {
            e.dir = stepToward(g, e.lane, g.claw_lane);
            if (e.dir != 0) e.lane = moveLane(g, e.lane, e.dir);
            e.timer = PULSAR_FLIP_INTERVAL;
        }
    }
    e.pulse_timer -= dt;
    if (e.pulse_timer <= 0) {
        e.charged = !e.charged;
        e.pulse_timer = if (e.charged) PULSAR_PULSE_DURATION else PULSAR_PULSE_INTERVAL;
        g.play(if (e.charged) Sfx.pulsar_charge else Sfx.pulsar_zap);
    }
    // While charged, its lane is electrified — kills the Claw if it stands there.
    if (e.charged and g.claw_alive and e.lane == g.claw_lane) clawDies(g);
}

fn updateEnemies(g: *Game, dt: f32) void {
    const spd = climbSpeed(g);
    var i: usize = 0;
    while (i < g.enemies.items.len) {
        const e = &g.enemies.items[i];
        if (!e.alive) {
            _ = g.enemies.swapRemove(i);
            continue;
        }
        switch (e.kind) {
            .flipper => updateFlipper(g, e, dt, spd),
            .tanker => updateTanker(g, e, dt, spd),
            .spiker => updateSpiker(g, e, dt, spd),
            .fuseball => updateFuseball(g, e, dt, spd),
            .pulsar => updatePulsar(g, e, dt, spd),
        }
        // Contact: an enemy that reached the rim in the Claw's lane kills it.
        if (e.alive and e.t >= 1.0 and g.claw_alive and e.lane == g.claw_lane) {
            clawDies(g);
        }
        i += 1;
    }
}

// ── Global enemy fire scheduler (rate rises with level) ─────────────
fn updateEnemyFire(g: *Game, dt: f32) void {
    g.fire_timer_global -= dt;
    if (g.fire_timer_global > 0) return;
    g.fire_timer_global = enemyFireInterval(g.level);
    // Pick a random alive, fire-capable enemy to shoot down its lane.
    var candidates: [64]usize = undefined;
    var n: usize = 0;
    for (g.enemies.items, 0..) |e, idx| {
        if (e.alive and e.t > 0.05 and enemyCanFire(e.kind) and n < candidates.len) {
            candidates[n] = idx;
            n += 1;
        }
    }
    if (n == 0) return;
    const pick = candidates[g.rand.uintLessThan(usize, n)];
    const e = &g.enemies.items[pick];
    g.enemy_shots.append(g.allocator, .{ .lane = e.lane, .t = e.t }) catch {};
    g.play(Sfx.enemy_shot);
}

// ── Scoring, deaths, superzapper ────────────────────────────────────
fn easeOut(x: f32) f32 {
    const c = 1.0 - @min(1.0, @max(0.0, x));
    return 1.0 - c * c;
}

fn addScore(g: *Game, pts: usize) void {
    g.score += pts;
    while (g.score >= g.next_extra_life) {
        g.lives += 1;
        g.next_extra_life += EXTRA_LIFE_POINTS;
        g.play(Sfx.extra_life);
    }
}

fn spawnDebris(g: *Game, pos: Vector2, col: vgame.Color) void {
    const cfg = vgame.ParticleConfig{
        .color = col,
        .speed = 2.5,
        .ttl = 0.8,
        .scale = BASE_SCALE,
    };
    g.particles.spawnLines(pos, 8, cfg, &g.rand) catch {};
    g.particles.spawnDots(pos, 6, cfg, &g.rand) catch {};
}

fn killEnemy(g: *Game, e: *Enemy) void {
    if (!e.alive) return;
    e.alive = false;
    addScore(g, enemyScore(e.kind, e.t));
    g.play(Sfx.enemy_death);
    spawnDebris(g, g.lanePointScreen(e.lane, e.t, e.s), enemyColor(e.kind, g.time));
    // Tanker: release its cargo, else split into two Flippers in neighboring lanes.
    if (e.kind == .tanker) {
        if (e.has_cargo) {
            g.pending.append(g.allocator, .{ .kind = e.cargo, .lane = e.lane, .t = e.t }) catch {};
        } else {
            g.pending.append(g.allocator, .{ .kind = .flipper, .lane = moveLane(g, e.lane, -1), .t = e.t }) catch {};
            g.pending.append(g.allocator, .{ .kind = .flipper, .lane = moveLane(g, e.lane, 1), .t = e.t }) catch {};
        }
    }
    // A Spiker's spike persists on the web — nothing to clean up here.
}

fn processPending(g: *Game) void {
    for (g.pending.items) |ps| {
        spawnEnemy(g, ps.kind, ps.lane, ps.t) catch {};
    }
    g.pending.clearRetainingCapacity();
}

/// On death (lives remain): the wave resets — enemies retreat to the far
/// end, shots clear, spikes persist, and the Superzapper is NOT recharged.
fn resetWaveOnDeath(g: *Game) void {
    for (g.enemies.items) |*e| {
        e.t = 0;
        e.state = 0;
        e.charged = false;
        e.on_edge = false;
        e.spike_id = 0;
        switch (e.kind) {
            .flipper, .pulsar => e.timer = 0.5 + 0.5 * g.rand.float(f32),
            .fuseball => e.timer = 0.8 + 0.8 * g.rand.float(f32),
            .spiker => e.t_max = 0.5 + 0.35 * g.rand.float(f32),
            .tanker => {},
        }
    }
    g.shots.clearRetainingCapacity();
    g.enemy_shots.clearRetainingCapacity();
    g.pending.clearRetainingCapacity();
}

/// End the game: a qualifying score goes to name entry, else game over.
fn endGame(g: *Game) void {
    g.pending_score = g.score;
    if (g.hs.qualifies(g.score)) {
        g.name_letters = .{ 'A', 'A', 'A' };
        g.name_idx = 0;
        g.state = .name_entry;
    } else {
        g.state = .game_over;
    }
}

fn clawDies(g: *Game) void {
    if (!g.claw_alive) return;
    g.claw_alive = false;
    g.lives -= 1;
    g.play(Sfx.claw_death);
    g.flash_timer = 0.35;
    spawnDebris(g, g.lanePointScreen(g.claw_lane, 1.0, 0.5), vgame.Color.yellow);
    if (g.lives == 0) {
        endGame(g);
    } else {
        g.respawn_timer = RESPAWN_PAUSE;
        resetWaveOnDeath(g);
    }
}

fn useSuperzapper(g: *Game) void {
    switch (g.super_state) {
        .charged => {
            // Full zap: destroy every enemy currently on the web.
            g.play(Sfx.superzapper);
            g.flash_timer = 0.4;
            for (g.enemies.items) |*e| {
                if (e.alive) killEnemy(g, e);
            }
            g.super_state = .half;
        },
        .half => {
            // Half zap: destroy the one enemy nearest the rim.
            g.play(Sfx.superzapper_half);
            var best: ?*Enemy = null;
            for (g.enemies.items) |*e| {
                if (e.alive and (best == null or e.t > best.?.t)) best = e;
            }
            if (best) |e| killEnemy(g, e);
            g.super_state = .empty;
        },
        .empty => {}, // spent until the next level
    }
}

// ── Shots: player bolts down the lane, enemy fire toward the rim ────
fn updateShots(g: *Game, dt: f32) void {
    var i: usize = 0;
    while (i < g.shots.items.len) {
        const sh = &g.shots.items[i];
        if (!sh.alive) {
            _ = g.shots.swapRemove(i);
            continue;
        }
        sh.t -= SHOT_SPEED * dt;
        var hit = sh.t <= 0.0; // reached the far end
        if (!hit) {
            // 1) enemy in this lane (Fuseballs between lanes are unshootable)
            for (g.enemies.items) |*e| {
                if (!e.alive or e.lane != sh.lane) continue;
                if (e.kind == .fuseball and e.on_edge) continue;
                if (@abs(sh.t - e.t) < 0.07) {
                    killEnemy(g, e);
                    hit = true;
                    break;
                }
            }
        }
        if (!hit) {
            // 2) enemy shot in this lane — player fire destroys it
            for (g.enemy_shots.items) |*es| {
                if (!es.alive or es.lane != sh.lane) continue;
                if (@abs(sh.t - es.t) < 0.07) {
                    es.alive = false;
                    hit = true;
                    break;
                }
            }
        }
        if (!hit) {
            // 3) spike erosion — the shot eats into the rim-most spike it meets
            var best: ?*Spike = null;
            for (g.spikes.items) |*sp| {
                if (sp.alive and sp.lane == sh.lane and (best == null or sp.len > best.?.len)) best = sp;
            }
            if (best) |sp| {
                if (sh.t <= sp.len) {
                    sp.len -= SPIKE_ERODE;
                    if (sp.len <= 0.0) sp.alive = false;
                    hit = true;
                }
            }
        }
        if (hit) sh.alive = false;
        i += 1;
    }

    i = 0;
    while (i < g.enemy_shots.items.len) {
        const es = &g.enemy_shots.items[i];
        if (!es.alive) {
            _ = g.enemy_shots.swapRemove(i);
            continue;
        }
        es.t += ENEMY_SHOT_SPEED * dt;
        if (es.t >= 1.0) {
            // Kills the Claw only when it reaches the rim in the Claw's lane.
            if (g.claw_alive and es.lane == g.claw_lane) clawDies(g);
            es.alive = false;
        }
        i += 1;
    }

    i = 0;
    while (i < g.spikes.items.len) {
        if (!g.spikes.items[i].alive) _ = g.spikes.swapRemove(i) else i += 1;
    }
}

// ── Level flow: clear -> warp dive -> bonus -> next level ───────────
fn checkLevelClear(g: *Game) void {
    if (g.intro_timer > 0) return;
    if (g.wave_index < g.wave.items.len) return; // still spawning
    for (g.enemies.items) |e| {
        if (e.alive) return;
    }
    startWarp(g);
}

fn startWarp(g: *Game) void {
    g.state = .warp;
    g.warp_timer = WARP_DURATION;
    g.warp_claw_t = 1.0;
    g.play(Sfx.warp);
}

fn levelComplete(g: *Game) void {
    addScore(g, WARP_BONUS_BASE * g.level); // clean-warp bonus
    g.play(Sfx.level_clear);
    g.super_state = .charged; // SUPERZAPPER RECHARGE
    const next = g.level + 1;
    startLevel(g, next) catch {};
    g.state = .playing; // exit the warp dive into the fresh level
    g.recharge_timer = 1.6; // banner over the new level's fly-in
}

fn updateWarp(g: *Game, dt: f32, input: *vgame.InputManager) void {
    updateClaw(g, dt, input); // lane-switching is allowed during the dive
    g.warp_timer -= dt;
    g.warp_claw_t = @max(0, g.warp_timer / WARP_DURATION);

    // Signature mechanic: a spike in the Claw's lane hits it during the dive.
    for (g.spikes.items) |sp| {
        if (sp.alive and sp.lane == g.claw_lane and g.warp_claw_t <= sp.len) {
            g.lives -= 1;
            g.play(Sfx.claw_death);
            g.flash_timer = 0.35;
            spawnDebris(g, g.lanePointScreen(g.claw_lane, g.warp_claw_t, 0.5), vgame.Color.green);
            if (g.lives == 0) {
                endGame(g);
            } else {
                g.warp_timer = WARP_DURATION; // retry the dive
                g.warp_claw_t = 1.0;
            }
            return;
        }
    }

    if (g.warp_timer <= 0) levelComplete(g); // clean landing
}

// ── Playing-state update ────────────────────────────────────────────
fn updatePlaying(g: *Game, dt: f32, input: *vgame.InputManager) void {
    if (g.intro_timer > 0) {
        g.intro_timer -= dt;
        const prog = 1.0 - @max(0, g.intro_timer) / 1.8;
        g.web_zoom = 0.2 + 0.8 * easeOut(prog); // web flies in from the far distance
        if (g.intro_timer <= 0) g.web_zoom = 1.0;
    }
    if (g.flash_timer > 0) g.flash_timer -= dt;
    if (g.recharge_timer > 0) g.recharge_timer -= dt;

    if (!g.claw_alive) {
        // respawn pause: enemies keep retreating, the Claw is gone
        g.respawn_timer -= dt;
        if (g.respawn_timer <= 0 and g.lives > 0) g.claw_alive = true;
        updateEnemies(g, dt);
        updateShots(g, dt);
        processPending(g);
        return;
    }

    updateClaw(g, dt, input);
    updateFire(g, dt, input);
    if (input.isPressed(@intFromEnum(Action.superzapper)) or rl.isMouseButtonPressed(.right)) {
        useSuperzapper(g);
    }
    updateSpawning(g, dt);
    updateEnemies(g, dt);
    updateEnemyFire(g, dt);
    updateShots(g, dt);
    processPending(g);
    checkLevelClear(g);
}

// ── Render helpers ──────────────────────────────────────────────────
/// Perspective scale at depth t (near rim => large, far => small).
fn pscale(g: *const Game, t: f32) f32 {
    return proj.FOCAL / proj.depthToZ(t) * g.web_zoom;
}

/// Scale a color's brightness by f (0..1), for depth falloff.
fn dim(col: vgame.Color, f: f32) vgame.Color {
    const c = @max(0.0, @min(1.0, f));
    return .{
        .r = @intFromFloat(@as(f32, @floatFromInt(col.r)) * c),
        .g = @intFromFloat(@as(f32, @floatFromInt(col.g)) * c),
        .b = @intFromFloat(@as(f32, @floatFromInt(col.b)) * c),
        .a = col.a,
    };
}

const RING_T = [_]f32{ 0.0, 0.2, 0.4, 0.6, 0.8, 1.0 };

// ── The web: rings, lanes (spokes), rim, far outline, active lane ───
fn drawWeb(g: *const Game, ctx: *const vgame.RenderContext) void {
    const col = webs_mod.webColor(g.level);
    const verts = g.web.verts;
    const n = verts.len;

    // Concentric rings (cross-section outlines) receding to the far end.
    for (RING_T) |t| {
        const z = proj.depthToZ(t);
        const sc = proj.depthToScale(t);
        var pts: [17]Vector2 = undefined;
        for (0..n) |i| {
            const rv = verts[i];
            pts[i] = g.projWeb(rv.x * sc, rv.y * sc, z);
        }
        // close the loop
        const bright = 0.35 + 0.65 * t; // dimmer toward the far end
        if (g.web.closed) {
            pts[n] = pts[0];
            ctx.drawPolyline(pts[0 .. n + 1], 1.6, dim(col, bright));
        } else {
            ctx.drawPolyline(pts[0..n], 1.6, dim(col, bright));
        }
    }

    // Lanes (spokes): rim vertex -> far vertex, converging on the center.
    for (0..n) |i| {
        const rv = verts[i];
        const a = g.projWeb(rv.x, rv.y, proj.Z_NEAR);
        const b = g.projWeb(rv.x * proj.FAR_SCALE, rv.y * proj.FAR_SCALE, proj.Z_FAR);
        ctx.drawLine(a, b, 1.4, dim(col, 0.7));
    }

    // Active-lane highlight: the Claw's lane in bright yellow, full length.
    const cl = g.claw_lane;
    const va = verts[cl];
    const vb = verts[(cl + 1) % n];
    const yellow = vgame.Color.yellow;
    // rim segment of the lane
    ctx.drawLine(
        g.projWeb(va.x, va.y, proj.Z_NEAR),
        g.projWeb(vb.x, vb.y, proj.Z_NEAR),
        3.0,
        yellow,
    );
    // the lane's two bounding spokes, far -> rim
    ctx.drawLine(
        g.projWeb(va.x * proj.FAR_SCALE, va.y * proj.FAR_SCALE, proj.Z_FAR),
        g.projWeb(va.x, va.y, proj.Z_NEAR),
        2.2,
        yellow,
    );
    ctx.drawLine(
        g.projWeb(vb.x * proj.FAR_SCALE, vb.y * proj.FAR_SCALE, proj.Z_FAR),
        g.projWeb(vb.x, vb.y, proj.Z_NEAR),
        2.2,
        yellow,
    );
}

// ── The Claw: a yellow pincer spanning the rim segment of its lane ──
const CLAW_SHAPE = [_]Vector2{
    .{ .x = -0.5, .y = 0.0 }, .{ .x = -0.3, .y = 0.35 }, .{ .x = -0.12, .y = 0.12 },
    .{ .x = 0.12, .y = 0.12 }, .{ .x = 0.3, .y = 0.35 }, .{ .x = 0.5, .y = 0.0 },
};

fn drawClaw(g: *const Game, ctx: *const vgame.RenderContext, t: f32) void {
    if (!g.claw_alive and t >= 1.0) return;
    const n = g.web.verts.len;
    const va = g.rimVert(g.claw_lane);
    const vb = g.rimVert((g.claw_lane + 1) % n);
    const z = proj.depthToZ(t);
    const sa = g.projWeb(va.x * proj.depthToScale(t), va.y * proj.depthToScale(t), z);
    const sb = g.projWeb(vb.x * proj.depthToScale(t), vb.y * proj.depthToScale(t), z);
    const mid = proj.lerp(sa, sb, 0.5);
    const ev = vgame.sub(sb, sa);
    const elen = vgame.distance(sb, sa);
    if (elen < 0.001) return;
    const edir = vgame.scale(ev, 1.0 / elen);
    const center = g.projWeb(0, 0, z);
    const inward = vgame.normalize(vgame.sub(center, mid));

    var pts: [CLAW_SHAPE.len]Vector2 = undefined;
    for (0..CLAW_SHAPE.len) |i| {
        const lp = CLAW_SHAPE[i];
        const along = vgame.scale(edir, lp.x * elen);
        const into = vgame.scale(inward, lp.y * elen);
        pts[i] = vgame.add(mid, vgame.add(along, into));
    }
    ctx.drawPolyline(&pts, 2.6, vgame.Color.yellow);
}

// ── Spikes: persistent green lines laid by Spikers ──────────────────
fn drawSpikes(g: *const Game, ctx: *const vgame.RenderContext) void {
    for (g.spikes.items) |sp| {
        if (!sp.alive or sp.len <= 0) continue;
        const a = g.lanePointScreen(sp.lane, 0.0, 0.5);
        const b = g.lanePointScreen(sp.lane, sp.len, 0.5);
        ctx.drawLine(a, b, 2.4, vgame.Color.green);
    }
}

// ── Shots: player bolts (rods) and enemy fire (dots) ────────────────
fn drawShots(g: *const Game, ctx: *const vgame.RenderContext) void {
    for (g.shots.items) |sh| {
        if (!sh.alive) continue;
        const a = g.lanePointScreen(sh.lane, @min(1.0, sh.t + 0.05), 0.5);
        const b = g.lanePointScreen(sh.lane, @max(0.0, sh.t - 0.05), 0.5);
        ctx.drawLine(a, b, 2.6, vgame.Color.white);
    }
    for (g.enemy_shots.items) |es| {
        if (!es.alive) continue;
        const p = g.lanePointScreen(es.lane, es.t, 0.5);
        const r = @max(1.5, 0.011 * pscale(g, es.t));
        ctx.drawCircle(p, r, vgame.Color.white);
    }
}

// ── Lane highlight (active lane / electrified Pulsar lane) ──────────
fn highlightLane(g: *const Game, ctx: *const vgame.RenderContext, lane: usize, color: vgame.Color) void {
    const n = g.web.verts.len;
    const va = g.rimVert(lane);
    const vb = g.rimVert((lane + 1) % n);
    ctx.drawLine(g.projWeb(va.x, va.y, proj.Z_NEAR), g.projWeb(vb.x, vb.y, proj.Z_NEAR), 3.0, color);
    ctx.drawLine(
        g.projWeb(va.x * proj.FAR_SCALE, va.y * proj.FAR_SCALE, proj.Z_FAR),
        g.projWeb(va.x, va.y, proj.Z_NEAR), 2.2, color,
    );
    ctx.drawLine(
        g.projWeb(vb.x * proj.FAR_SCALE, vb.y * proj.FAR_SCALE, proj.Z_FAR),
        g.projWeb(vb.x, vb.y, proj.Z_NEAR), 2.2, color,
    );
}

// ── Enemies: distinct wireframe silhouettes, fixed color per type ───
fn drawEnemies(g: *const Game, ctx: *const vgame.RenderContext) void {
    for (g.enemies.items) |e| {
        if (!e.alive) continue;
        const pos = g.lanePointScreen(e.lane, e.t, e.s);
        const sc = 0.12 * pscale(g, e.t);
        const col = enemyColor(e.kind, g.time);
        switch (e.kind) {
            .flipper => {
                // red bowtie: two triangles meeting at the center
                const L = [_]Vector2{ .{ .x = -0.45, .y = -0.3 }, .{ .x = 0, .y = 0 }, .{ .x = -0.45, .y = 0.3 } };
                const R = [_]Vector2{ .{ .x = 0.45, .y = -0.3 }, .{ .x = 0, .y = 0 }, .{ .x = 0.45, .y = 0.3 } };
                ctx.drawLines(pos, sc, 0, &L, false, col);
                ctx.drawLines(pos, sc, 0, &R, false, col);
            },
            .tanker => {
                // purple/magenta diamond with a cross; cargo dot if carrying
                const D = [_]Vector2{ .{ .x = 0, .y = -0.4 }, .{ .x = 0.4, .y = 0 }, .{ .x = 0, .y = 0.4 }, .{ .x = -0.4, .y = 0 } };
                ctx.drawLines(pos, sc, 0, &D, true, col);
                const h = vgame.scale(.{ .x = 0.4, .y = 0 }, sc);
                const vv = vgame.scale(.{ .x = 0, .y = 0.4 }, sc);
                ctx.drawLine(vgame.sub(pos, h), vgame.add(pos, h), 1.4, col);
                ctx.drawLine(vgame.sub(pos, vv), vgame.add(pos, vv), 1.4, col);
                if (e.has_cargo) {
                    ctx.drawCircle(pos, sc * 0.12, enemyColor(e.cargo, g.time));
                }
            },
            .spiker => {
                // green coil (zigzag spring)
                const C = [_]Vector2{
                    .{ .x = -0.4, .y = 0 }, .{ .x = -0.2, .y = 0.3 }, .{ .x = 0, .y = -0.3 },
                    .{ .x = 0.2, .y = 0.3 }, .{ .x = 0.4, .y = 0 },
                };
                ctx.drawLines(pos, sc, 0, &C, false, col);
            },
            .fuseball => {
                // multicolor flashing spark (4-point star)
                const S = [_]Vector2{
                    .{ .x = 0, .y = -0.4 }, .{ .x = 0.1, .y = -0.1 }, .{ .x = 0.4, .y = 0 }, .{ .x = 0.1, .y = 0.1 },
                    .{ .x = 0, .y = 0.4 }, .{ .x = -0.1, .y = 0.1 }, .{ .x = -0.4, .y = 0 }, .{ .x = -0.1, .y = -0.1 },
                };
                ctx.drawLines(pos, sc, 0, &S, true, col);
            },
            .pulsar => {
                // white/pink zigzag; electrifies its lane while charged
                const Zp = [_]Vector2{ .{ .x = -0.3, .y = -0.4 }, .{ .x = 0.1, .y = -0.1 }, .{ .x = -0.1, .y = 0.1 }, .{ .x = 0.3, .y = 0.4 } };
                const flash = ((@as(usize, @intFromFloat(g.time * 14)) % 2) == 0);
                const pink = vgame.Color{ .r = 255, .g = 105, .b = 180, .a = 255 };
                const pc: vgame.Color = if (e.charged) (if (flash) vgame.Color.white else pink) else col;
                if (e.charged) highlightLane(g, ctx, e.lane, if (flash) vgame.Color.white else pink);
                ctx.drawLines(pos, sc, 0, &Zp, false, pc);
            },
        }
    }
}

// ── HUD ─────────────────────────────────────────────────────────────
fn numDigits(n: usize) usize {
    var d: usize = 1;
    var v = n;
    while (v >= 10) : (v /= 10) d += 1;
    return d;
}

/// Draw a number left-aligned at x (ctx.drawNumber extends left from pos).
fn drawNumberLeft(ctx: *const vgame.RenderContext, n: usize, x: f32, y: f32) void {
    const pos = Vector2{
        .x = x + @as(f32, @floatFromInt(numDigits(n) - 1)) * BASE_SCALE,
        .y = y,
    };
    ctx.drawNumber(n, pos);
}

fn drawHud(g: *const Game, ctx: *const vgame.RenderContext) void {
    const W = DESIGN_W;
    // Score — top-left
    drawNumberLeft(ctx, g.score, 40, 46);
    // High score — top-center
    vgame.centeredText("HIGH SCORE", W / 2, 20, 20, vgame.Color.gray);
    drawNumberLeft(ctx, g.hs.best(), W / 2 - 60, 66);
    // Level — top-right
    ctx.drawText("LEVEL", @intFromFloat(W - 150), 20, 20, vgame.Color.gray);
    drawNumberLeft(ctx, g.level, W - 150, 66);

    // Lives — small Claw icons beneath the score
    for (0..g.lives) |i| {
        const pos = Vector2{ .x = 52 + @as(f32, @floatFromInt(i)) * 34, .y = 96 };
        ctx.drawLines(pos, 15, 0, &CLAW_SHAPE, true, vgame.Color.yellow);
    }

    // Superzapper state indicator — top-right, beneath the level
    const zap_label: [:0]const u8 = switch (g.super_state) {
        .charged => "ZAP READY",
        .half => "ZAP HALF",
        .empty => "ZAP SPENT",
    };
    const zap_col: vgame.Color = switch (g.super_state) {
        .charged => vgame.Color.yellow,
        .half => vgame.Color.orange,
        .empty => vgame.Color.gray,
    };
    ctx.drawText(zap_label, @intFromFloat(W - 150), 96, 18, zap_col);

    // "AVOID SPIKES" hint while any spike is on the web
    if (g.spikes.items.len > 0) {
        vgame.centeredText("AVOID SPIKES", W / 2, DESIGN_H - 40, 18, vgame.Color.green);
    }
    // SUPERZAPPER RECHARGE banner after a clean warp
    if (g.recharge_timer > 0) {
        vgame.centeredText("SUPERZAPPER RECHARGE", W / 2, DESIGN_H / 2, 28, vgame.Color.yellow);
    }
}

// ── Screen flash (Superzapper / death) ──────────────────────────────
fn drawFlash(g: *const Game, ctx: *const vgame.RenderContext) void {
    if (g.flash_timer <= 0) return;
    const a: u8 = @intFromFloat(@min(200, g.flash_timer * 500));
    ctx.drawRect(
        .{ .x = 0, .y = 0, .width = DESIGN_W, .height = DESIGN_H },
        vgame.rgba(255, 255, 200, a),
    );
}

// ── Warp dive speed streaks (flavor) ────────────────────────────────
fn drawWarpStreaks(g: *const Game, ctx: *const vgame.RenderContext) void {
    const cx = DESIGN_W / 2 + g.web.offset.x;
    const cy = DESIGN_H / 2 + g.web.offset.y;
    var k: usize = 0;
    while (k < 14) : (k += 1) {
        const a = @as(f32, @floatFromInt(k)) * (std.math.tau / 14.0) + g.time * 0.5;
        const phase = @mod(g.time * 3.0 + @as(f32, @floatFromInt(k)) * 0.7, 1.0);
        const r1 = 40 + phase * 380;
        const r2 = r1 + 30;
        ctx.drawLine(
            .{ .x = cx + r1 * @cos(a), .y = cy + r1 * @sin(a) },
            .{ .x = cx + r2 * @cos(a), .y = cy + r2 * @sin(a) },
            1.5,
            vgame.rgba(200, 220, 255, 90),
        );
    }
}

// ── Attract / level-select background: a faint demo web ─────────────
fn drawAttractBackground(g: *const Game, ctx: *const vgame.RenderContext) void {
    _ = g;
    const cx = DESIGN_W / 2;
    const cy = DESIGN_H / 2;
    const col = vgame.Color.blue;
    var i: usize = 0;
    while (i < 6) : (i += 1) {
        const r: f32 = 40 + @as(f32, @floatFromInt(i)) * 72;
        ctx.drawCircleLines(.{ .x = cx, .y = cy }, r, dim(col, 0.45));
    }
    var k: usize = 0;
    while (k < 16) : (k += 1) {
        const a = @as(f32, @floatFromInt(k)) * (std.math.tau / 16.0);
        ctx.drawLine(
            .{ .x = cx, .y = cy },
            .{ .x = cx + 400 * @cos(a), .y = cy + 400 * @sin(a) },
            1.0,
            dim(col, 0.3),
        );
    }
}

// ── Overlays for the non-playing states ─────────────────────────────
fn drawOverlays(g: *const Game, ctx: *const vgame.RenderContext) void {
    const fs = Vector2{ .x = DESIGN_W, .y = DESIGN_H };
    switch (g.state) {
        .attract => {
            vgame.centeredText("T E M P E S T", DESIGN_W / 2, 110, 58, vgame.Color.sky_blue);
            vgame.centeredText("HIGH SCORES", DESIGN_W / 2, 250, 26, vgame.Color.white);
            var y: i32 = 292;
            for (g.hs.entries, 0..) |e, i| {
                if (e.score == 0 and e.initials[0] == ' ') continue;
                var buf: [32:0]u8 = undefined;
                const s = std.fmt.bufPrintZ(&buf, "{c}{c}{c}  {d}", .{ e.initials[0], e.initials[1], e.initials[2], e.score }) catch "?";
                vgame.centeredText(s, DESIGN_W / 2, y, 22, if (i == 0) vgame.Color.yellow else vgame.Color.white);
                y += 30;
            }
            vgame.centeredText("MOUSE = SPINNER   STICK/ARROWS MOVE", DESIGN_W / 2, 640, 18, vgame.Color.gray);
            vgame.centeredText("SPACE FIRE   Z SUPERZAPPER   P PAUSE", DESIGN_W / 2, 668, 18, vgame.Color.gray);
            vgame.centeredText("PRESS ENTER OR START", DESIGN_W / 2, 760, 26, vgame.Color.yellow);
        },
        .level_select => {
            vgame.centeredText("SELECT LEVEL", DESIGN_W / 2, 280, 40, vgame.Color.sky_blue);
            var buf: [16:0]u8 = undefined;
            const lv = std.fmt.bufPrintZ(&buf, "{d}", .{g.select_level}) catch "?";
            vgame.centeredText(lv, DESIGN_W / 2, 360, 64, vgame.Color.yellow);
            const bonus = (g.select_level - 1) * 1000;
            const bs = std.fmt.bufPrintZ(&buf, "START BONUS {d}", .{bonus}) catch "?";
            vgame.centeredText(bs, DESIGN_W / 2, 470, 22, vgame.Color.white);
            vgame.centeredText("LEFT/RIGHT CHANGE    ENTER START", DESIGN_W / 2, 560, 20, vgame.Color.gray);
        },
        .paused => {
            vgame.drawOverlay(fs, .{
                .title = "PAUSED",
                .font_size = 24,
                .line_spacing = 8,
                .padding = 30,
                .panel_width = 600,
                .lines = &.{
                    "",
                    "KEYBOARD",
                    "LEFT / RIGHT     rotate Claw",
                    "SPACE            fire",
                    "Z                Superzapper",
                    "P                pause / resume",
                    "ENTER            start / confirm",
                    "",
                    "MOUSE",
                    "move             spinner (rotate)",
                    "left click       fire",
                    "right click      Superzapper",
                    "",
                    "GAMEPAD",
                    "stick / D-pad    rotate Claw",
                    "A                fire",
                    "B                Superzapper",
                    "BACK             pause / resume",
                    "START            start / confirm",
                    "",
                    "F  fullscreen     ESC  quit",
                },
            });
        },
        .game_over => {
            var buf: [48:0]u8 = undefined;
            const sc = std.fmt.bufPrintZ(&buf, "SCORE  {d}", .{g.score}) catch "?";
            vgame.drawOverlay(fs, .{
                .title = "GAME OVER",
                .title_color = vgame.Color.red,
                .lines = &.{ sc, "", "ENTER TO CONTINUE" },
                .bg_color = .{ .r = 80, .g = 16, .b = 16, .a = 210 },
                .border_color = .{ .r = 220, .g = 80, .b = 80, .a = 220 },
                .fullscreen_dim = true,
            });
        },
        .name_entry => {
            vgame.centeredText("NEW HIGH SCORE!", DESIGN_W / 2, 300, 40, vgame.Color.yellow);
            var x = DESIGN_W / 2 - 70;
            for (0..3) |i| {
                var lb: [2:0]u8 = .{ g.name_letters[i], 0 };
                const col: vgame.Color = if (i == g.name_idx) vgame.Color.yellow else vgame.Color.white;
                ctx.drawText(&lb, @intFromFloat(x), 400, 60, col);
                x += 70;
            }
            vgame.centeredText("LEFT/RIGHT CURSOR   SPACE NEXT LETTER   ENTER CONFIRM", DESIGN_W / 2, 520, 18, vgame.Color.gray);
        },
        .playing, .warp => {},
    }
}

// ── Scene dispatcher ────────────────────────────────────────────────
fn renderScene(g: *Game, ctx: *vgame.RenderContext) void {
    switch (g.state) {
        .attract, .level_select => drawAttractBackground(g, ctx),
        .game_over, .name_entry => {},
        .playing, .warp, .paused => {
            drawWeb(g, ctx);
            drawSpikes(g, ctx);
            if (g.state != .warp) drawEnemies(g, ctx);
            drawShots(g, ctx);
            const claw_t = if (g.state == .warp) g.warp_claw_t else 1.0;
            drawClaw(g, ctx, claw_t);
            g.particles.render();
            if (g.state == .warp) drawWarpStreaks(g, ctx);
            drawHud(g, ctx);
        },
    }
    drawFlash(g, ctx);
    drawOverlays(g, ctx);
}

// ── Entry point ─────────────────────────────────────────────────────
/// Particle field size: large enough that explosion debris never wraps.
const HUGE_FIELD = Vector2{ .x = 1_000_000, .y = 1_000_000 };

pub fn main() void {
    const args = std.process.argsAlloc(std.heap.page_allocator) catch &[_][:0]const u8{};
    defer std.heap.page_allocator.free(args);
    if (args.len > 1 and std.mem.eql(u8, args[1], "inject-key")) {
        inject_key_mod.run(args[2..]) catch |err| {
            std.log.err("inject-key: {}", .{err});
            std.process.exit(1);
        };
        return;
    }
    var use_harness = std.posix.getenv("ZIGTEMPEST_HARNESS") != null;
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--harness")) use_harness = true;
    }
    mainImpl(use_harness) catch |err| {
        std.log.err("game error: {}", .{err});
    };
}

fn mainImpl(use_harness: bool) !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();
    defer _ = gpa.deinit();

    var harness: ?harness_mod.Harness = null;
    if (use_harness) {
        harness = try harness_mod.Harness.init(
            std.posix.getenv("ZIGTEMPEST_HARNESS_DIR") orelse "/tmp/zigtempest-harness",
        );
    }

    var app = try vgame.App.init(allocator, .{
        .title = "ZigTempest",
        .design_size = .{ .x = DESIGN_W, .y = DESIGN_H },
        .base_scale = BASE_SCALE,
        .glow = true,
        .msaa = true,
    });
    defer app.deinit();

    var input = vgame.InputManager.init(allocator, &BINDINGS, action_count, 0);
    defer input.deinit();

    app.initAudio(.{ .clips = &CLIPS, .resource_dir = "resources" }) catch |err| {
        std.log.warn("Audio init failed (game will be silent): {}", .{err});
    };

    // Harness runs are deterministic by default (reproducible playtests).
    const seed: u64 = if (harness != null)
        std.fmt.parseInt(u64, std.posix.getenv("ZIGTEMPEST_SEED") orelse "7E4D15", 16) catch 0x7E4D15
    else
        @bitCast(std.time.timestamp());
    var prng = std.Random.Xoshiro256.init(seed);

    var hs = hiscores_mod.Table.load(allocator, "hiscores.txt");

    var g = Game{
        .allocator = allocator,
        .rand = prng.random(),
        .particles = vgame.Particles.init(allocator),
        .hs = &hs,
        .audio = if (app.audio) |*a| a else null,
    };
    defer g.particles.deinit();
    g.webs = try webs_mod.initWebs(allocator);
    defer webs_mod.freeWebs(allocator, &g.webs);
    defer g.deinit(); // free the per-level ArrayLists (wave/enemies/shots/...) that outlive the loop

    // Headless/test hooks: auto-start a level (skip menus) and optionally save
    // a screenshot of the rendered scene, then exit. For visual verification on
    // a headless display (e.g. Xvfb) without synthetic input.
    const shot_path = std.posix.getenv("ZIGTEMPEST_SHOT");
    var start_level = std.posix.getenv("ZIGTEMPEST_START_LEVEL");
    if (start_level == null and harness != null) start_level = "1";
    if (start_level) |lv_str| {
        const lv = std.fmt.parseInt(usize, lv_str, 10) catch 1;
        g.score = (lv - 1) * 1000;
        g.lives = START_LIVES;
        g.next_extra_life = EXTRA_LIFE_POINTS;
        try startLevel(&g, lv);
        g.state = .playing;
    }
    var shot_done = false;

    if (harness) |*h| h.ready();

    while (app.frame()) {
        if (harness) |*h| {
            h.poll();
            if (h.quit) break;
        }
        const dt = if (harness) |*h| h.delta(app.delta) else app.delta;
        g.time += dt;
        if (shot_path != null and g.time >= 2.5 and !shot_done) {
            rl.takeScreenshot(shot_path.?);
            shot_done = true;
            break;
        }
        input.update();

        switch (g.state) {
            .attract => {
                if (input.isPressed(@intFromEnum(Action.start))) g.state = .level_select;
            },
            .level_select => {
                if (input.isPressed(@intFromEnum(Action.rotate_left))) {
                    g.select_level = if (g.select_level > 1) g.select_level - 1 else webs_mod.N_WEBS;
                }
                if (input.isPressed(@intFromEnum(Action.rotate_right))) {
                    g.select_level = if (g.select_level < webs_mod.N_WEBS) g.select_level + 1 else 1;
                }
                if (input.isPressed(@intFromEnum(Action.start))) {
                    // "rate yourself" starting bonus, scaled to the chosen level
                    g.score = (g.select_level - 1) * 1000;
                    g.lives = START_LIVES;
                    g.next_extra_life = EXTRA_LIFE_POINTS;
                    try startLevel(&g, g.select_level);
                    g.state = .playing;
                }
            },
            .playing, .warp => {
                if (input.isPressed(@intFromEnum(Action.pause)) or input.isPressed(@intFromEnum(Action.help))) {
                    g.paused_from = g.state;
                    g.state = .paused;
                } else if (g.state == .warp) {
                    updateWarp(&g, dt, &input);
                } else {
                    updatePlaying(&g, dt, &input);
                }
                g.particles.update(dt, HUGE_FIELD);
            },
            .paused => {
                if (input.isPressed(@intFromEnum(Action.pause)) or input.isPressed(@intFromEnum(Action.help))) g.state = g.paused_from;
            },
            .game_over => {
                if (input.isPressed(@intFromEnum(Action.start))) g.state = .attract;
            },
            .name_entry => {
                if (input.isPressed(@intFromEnum(Action.rotate_left))) {
                    g.name_idx = if (g.name_idx > 0) g.name_idx - 1 else 2;
                }
                if (input.isPressed(@intFromEnum(Action.rotate_right))) {
                    g.name_idx = if (g.name_idx < 2) g.name_idx + 1 else 0;
                }
                if (input.isPressed(@intFromEnum(Action.fire))) {
                    const cur = g.name_letters[g.name_idx];
                    g.name_letters[g.name_idx] = if (cur == 'Z') 'A' else cur + 1;
                }
                if (input.isPressed(@intFromEnum(Action.start))) {
                    g.hs.submit(g.pending_score, g.name_letters);
                    g.state = .attract;
                }
            },
        }

        {
            var ctx = app.beginRender();
            defer ctx.end();
            renderScene(&g, &ctx);
        }
        // Snapshot after ctx.end() so the glow composite is on the framebuffer.
        // exportImage (not takeScreenshot): raylib joins its cwd onto the
        // filename, which breaks absolute paths from the harness.
        if (harness) |*h| {
            if (h.takePendingSnapshot()) |p| {
                var zbuf: [std.fs.max_path_bytes:0]u8 = undefined;
                const z = std.fmt.bufPrintZ(&zbuf, "{s}", .{p}) catch continue;
                if (rl.loadImageFromScreen()) |img| {
                    defer img.unload();
                    _ = rl.exportImage(img, z);
                } else |_| {}
            }
        }
    }
}
