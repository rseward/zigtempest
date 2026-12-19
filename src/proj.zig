// proj.zig — 3D -> 2D perspective projection for the tube playfield.
//
// The web is a tube along the z axis: the rim (open end) sits near the
// camera at Z_NEAR, the far end recedes to Z_FAR. A point (x, y, z) in web
// space projects to design-space pixels via scale = FOCAL / z, so nearer
// things are larger (the classic "looking down the funnel" view). Lanes and
// rings are built by interpolating between the rim outline and a smaller
// scaled copy of it at the far end (see webs.zig / game.zig).

const vgame = @import("vgame");
const Vector2 = vgame.Vector2;

pub const Z_NEAR: f32 = 2.0; // rim depth (near camera)
pub const Z_FAR: f32 = 8.0; // far-end depth
pub const FAR_SCALE: f32 = 0.15; // far outline is this fraction of the rim
pub const RIM_RADIUS: f32 = 430.0; // desired projected rim radius (design px)
pub const FOCAL: f32 = RIM_RADIUS * Z_NEAR; // => projected rim radius = FOCAL/Z_NEAR
pub const CENTER_X: f32 = 512.0;
pub const CENTER_Y: f32 = 512.0;

/// Project a web-space point (x, y, z) to design-space screen pixels.
/// `ox, oy` is a per-web screen offset (open webs sit off-center, approx.).
pub fn project(x: f32, y: f32, z: f32, ox: f32, oy: f32) Vector2 {
    const s = FOCAL / z;
    return .{
        .x = CENTER_X + ox + x * s,
        .y = CENTER_Y + oy + y * s,
    };
}

/// Depth (0 = far end, 1 = rim) -> z coordinate along the tube axis.
pub fn depthToZ(t: f32) f32 {
    return Z_FAR + t * (Z_NEAR - Z_FAR);
}

/// Depth (0 = far, 1 = rim) -> outline scale factor (FAR_SCALE -> 1).
pub fn depthToScale(t: f32) f32 {
    return FAR_SCALE + t * (1.0 - FAR_SCALE);
}

/// Linear interpolation helper.
pub fn lerp(a: Vector2, b: Vector2, s: f32) Vector2 {
    return .{ .x = a.x + (b.x - a.x) * s, .y = a.y + (b.y - a.y) * s };
}
