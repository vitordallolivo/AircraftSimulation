//! Atitude em quatérnio: dos ângulos de Euler (rolagem φ, arfagem θ, guinada ψ, na ordem ψ-θ-φ do corpo para a
//! terra) para o quatérnio unitário e de volta, e a interpolação esférica entre duas atitudes (slerp). O AeroDrive usa
//! para desenhar o avião entre dois tiques da física sem o salto que a média dos ângulos dá perto de ±180°.
//!
//! Fontes: Stevens, Lewis e Johnson, "Aircraft Control and Simulation", 3ª ed., seção 1.8 (quatérnio a partir de
//! φ, θ, ψ e ângulos a partir do quatérnio; a conferir no PDF); Shoemake, "Animating Rotation with Quaternion
//! Curves", SIGGRAPH 1985, seção 3 (slerp).
const std = @import("std");

/// quatérnio unitário (w + x i + y j + z k)
pub const Quaternion = struct { w: f64, x: f64, y: f64, z: f64 };

/// os ângulos de Euler (rad)
pub const Euler = struct { roll: f64, pitch: f64, yaw: f64 };

/// o quatérnio da atitude (φ, θ, ψ), sequência ψ-θ-φ
pub fn fromEuler(angles: Euler) Quaternion {
    const half_roll = angles.roll / 2;
    const half_pitch = angles.pitch / 2;
    const half_yaw = angles.yaw / 2;
    const cr = @cos(half_roll);
    const sr = @sin(half_roll);
    const cp = @cos(half_pitch);
    const sp = @sin(half_pitch);
    const cy = @cos(half_yaw);
    const sy = @sin(half_yaw);
    return .{
        .w = cr * cp * cy + sr * sp * sy,
        .x = sr * cp * cy - cr * sp * sy,
        .y = cr * sp * cy + sr * cp * sy,
        .z = cr * cp * sy - sr * sp * cy,
    };
}

/// os ângulos (φ, θ, ψ) do quatérnio unitário `q`; θ fica em [−π/2, π/2]
pub fn toEuler(q: Quaternion) Euler {
    const sin_pitch = std.math.clamp(2 * (q.w * q.y - q.x * q.z), -1, 1);
    return .{
        .roll = std.math.atan2(2 * (q.w * q.x + q.y * q.z), 1 - 2 * (q.x * q.x + q.y * q.y)),
        .pitch = std.math.asin(sin_pitch),
        .yaw = std.math.atan2(2 * (q.w * q.z + q.x * q.y), 1 - 2 * (q.y * q.y + q.z * q.z)),
    };
}

/// a atitude a uma fração `fraction` (0 = `from`, 1 = `to`) do caminho mais curto entre as duas (slerp)
pub fn slerp(from: Quaternion, to_in: Quaternion, fraction: f64) Quaternion {
    var to = to_in;
    var cosine = from.w * to.w + from.x * to.x + from.y * to.y + from.z * to.z;
    if (cosine < 0) { // q e −q são a mesma atitude: o caminho curto
        to = .{ .w = -to.w, .x = -to.x, .y = -to.y, .z = -to.z };
        cosine = -cosine;
    }
    var weight_from = 1 - fraction;
    var weight_to = fraction;
    // quase iguais: sin θ → 0, e a reta entre os dois (normalizada) é o mesmo arco até o arredondamento
    if (cosine < 1 - std.math.floatEps(f64)) {
        const angle = std.math.acos(cosine);
        const sine = @sin(angle);
        weight_from = @sin((1 - fraction) * angle) / sine;
        weight_to = @sin(fraction * angle) / sine;
    }
    const mixed: Quaternion = .{
        .w = weight_from * from.w + weight_to * to.w,
        .x = weight_from * from.x + weight_to * to.x,
        .y = weight_from * from.y + weight_to * to.y,
        .z = weight_from * from.z + weight_to * to.z,
    };
    const size = @sqrt(mixed.w * mixed.w + mixed.x * mixed.x + mixed.y * mixed.y + mixed.z * mixed.z);
    return .{ .w = mixed.w / size, .x = mixed.x / size, .y = mixed.y / size, .z = mixed.z / size };
}

/// a atitude entre `from` e `to` a uma fração `fraction`, em ângulos de Euler
pub fn blendEuler(from: Euler, to: Euler, fraction: f64) Euler {
    return toEuler(slerp(fromEuler(from), fromEuler(to), fraction));
}

const testing = std.testing;

test "Euler → quatérnio → Euler volta igual" {
    const angles: Euler = .{ .roll = 0.4, .pitch = -0.3, .yaw = 2.9 };
    const back = toEuler(fromEuler(angles));
    try testing.expectApproxEqAbs(angles.roll, back.roll, 1e-12);
    try testing.expectApproxEqAbs(angles.pitch, back.pitch, 1e-12);
    try testing.expectApproxEqAbs(angles.yaw, back.yaw, 1e-12);
}

test "slerp: a guinada passa por ±180° pelo caminho curto" {
    const from: Euler = .{ .roll = 0, .pitch = 0, .yaw = std.math.degreesToRadians(170) };
    const to: Euler = .{ .roll = 0, .pitch = 0, .yaw = std.math.degreesToRadians(-170) };
    const middle = blendEuler(from, to, 0.5);
    try testing.expectApproxEqAbs(std.math.pi, @abs(middle.yaw), 1e-9);
}

test "slerp: as pontas são as atitudes dadas" {
    const from: Euler = .{ .roll = 0.1, .pitch = 0.2, .yaw = 0.3 };
    const to: Euler = .{ .roll = -0.5, .pitch = 0.1, .yaw = 1.2 };
    const start = blendEuler(from, to, 0);
    const end = blendEuler(from, to, 1);
    try testing.expectApproxEqAbs(from.yaw, start.yaw, 1e-12);
    try testing.expectApproxEqAbs(to.roll, end.roll, 1e-12);
}
