//! A atmosfera padrão (densidade, altitude-densidade e temperatura na troposfera) e o vento 3D numa direção
//! (perfil 1/7 com a altura) e rajada 1-cos.
//!
//! Esta é a única conta da atmosfera padrão do projeto: o núcleo, o aerosim, o aeroopt e o AeroDrive chamam daqui.
const std = @import("std");
const constants = @import("../constants.zig");
const isa = constants.isa;
const fmath = @import("../math/fmath.zig");
const vec = @import("../math/vec.zig");
const types = @import("../types.zig");

/// densidade da atmosfera padrão (kg/m³) na altitude-densidade `height` (m), troposfera:
/// ρ = ρ₀ (1 − (λ/T₀) h)^(g₀/(λR) − 1) (U.S. Standard Atmosphere 1976, eq. 42 — a conferir no PDF).
/// A altitude fica dentro de [`isa.lowest`, `isa.tropopause`].
pub fn density(height: f64) f64 {
    const clamped = std.math.clamp(height, isa.lowest, isa.tropopause);
    return isa.sea_level_density * std.math.pow(f64, 1 - isa.lapse_ratio * clamped, isa.density_exponent);
}

/// altitude-densidade (m) de uma densidade `rho` (kg/m³): a conta inversa de `density`; 0 para ρ inválido
pub fn densityAltitude(rho: f64) f64 {
    if (!(rho > 0) or !std.math.isFinite(rho)) return 0;
    return (1 - std.math.pow(f64, rho / isa.sea_level_density, 1.0 / isa.density_exponent)) / isa.lapse_ratio;
}

/// temperatura da atmosfera padrão (K) na altitude `height` (m), troposfera: T = T₀ − λ h
pub fn temperature(height: f64) f64 {
    return isa.sea_level_temperature - isa.lapse_rate * height;
}

/// vento em NED no instante `time` e na altura `height`. wind_from = direção DE ONDE o vento vem, wind_elev = elevação (+ sobe).
/// tg < 0: sem rajada em andamento.
pub fn wind(env: *const types.Environment, time: f64, height: f64, tg: f64) vec.V3 {
    const height_min = if (height > 0.1) height else 0.1;
    const speed = if (env.Vw10 != 0) env.Vw10 * fmath.pow(height_min / env.h_ref, 1.0 / 7.0) else 0.0;
    const from_dir = fmath.sincos(env.wind_from);
    const elevation = fmath.sincos(env.wind_elev);
    var wind_ned = vec.V3{ -speed * elevation.c * from_dir.c, -speed * elevation.c * from_dir.s, -speed * elevation.s };
    if (env.gust_on != 0 and tg >= 0.0 and time >= tg and time <= tg + env.gust_T) {
        const gust_fraction = 0.5 * (1.0 - fmath.cos(2.0 * fmath.pi * (time - tg) / env.gust_T));
        wind_ned += vec.v3(env.gust_U) * vec.splat(gust_fraction);
    }
    return wind_ned;
}

test "atmosfera padrão: tabela da U.S. Standard Atmosphere 1976 e a volta pela altitude-densidade" {
    // tabela 4 (a conferir no PDF): ρ(1000 m) = 1,1117 kg/m³, T(1000 m) = 281,65 K
    try std.testing.expectApproxEqRel(@as(f64, 1.1117), density(1000), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 281.65), temperature(1000), 1e-9);
    try std.testing.expectEqual(@as(f64, isa.sea_level_density), density(0));
    try std.testing.expectApproxEqAbs(@as(f64, 600), densityAltitude(density(600)), 1e-6);
    try std.testing.expectEqual(@as(f64, 0), densityAltitude(-1));
}

test "vento vem de onde diz" {
    const env = types.Environment{ .Vw10 = 5, .wind_from = 0, .h_ref = 10 };
    const wind_ned = wind(&env, 0, 10, -1);
    try std.testing.expectApproxEqAbs(@as(f64, -5), wind_ned[0], 1e-9); // vento de norte sopra para sul
    try std.testing.expectApproxEqAbs(@as(f64, 0), wind_ned[1], 1e-9);
}
