//! Laminado de compósito pela teoria clássica de laminados (CLT): cada lâmina ortotrópica dá a matriz reduzida Q nos
//! eixos dela, que gira pelo ângulo da lâmina (Q̄), e o laminado inteiro dá as matrizes A, B e D:
//!
//!     A = Σ Q̄_k (z_k − z_{k−1}),   B = ½ Σ Q̄_k (z_k² − z_{k−1}²),   D = ⅓ Σ Q̄_k (z_k³ − z_{k−1}³)
//!     [N; M] = [A B; B D] [ε0; κ]
//!
//! Com os esforços por largura (N em N/m, M em N·m/m) saem as deformações do plano médio e as curvaturas, e daí a
//! tensão em cada lâmina (em cima e embaixo), nos eixos do material, para os critérios de `failure.zig`.
//!
//! Fonte: Jones, R. M., "Mechanics of Composite Materials", 2ª ed., cap. 2 (Q e Q̄) e cap. 4 (A, B, D); a conferir no
//! PDF. As propriedades da lâmina são sempre do usuário.
const std = @import("std");
const linalg = @import("../math/linalg.zig");
const failure = @import("failure.zig");

pub const max_plies = 32;

/// uma lâmina ortotrópica: módulos (Pa), Poisson ν12, densidade (kg/m³), espessura de uma camada (m) e resistências
pub const Ply = extern struct {
    modulus_1: f64 = 0,
    modulus_2: f64 = 0,
    shear_modulus: f64 = 0,
    poisson: f64 = 0,
    density: f64 = 0,
    thickness: f64 = 0,
    strength: failure.Strength = .{},
};

/// uma camada do laminado: a lâmina (índice) e o ângulo da fibra (rad), de baixo para cima
pub const Layer = extern struct {
    ply: i32 = 0,
    _pad: i32 = 0,
    angle: f64 = 0,
};

/// a matriz 3 × 3 simétrica de uma lâmina (Q ou Q̄), na ordem 11, 22, 66
pub const Matrix3 = [3][3]f64;

/// A, B e D (Pa·m, Pa·m², Pa·m³), a espessura (m) e a massa por área (kg/m²)
pub const Stiffness = struct {
    extension: Matrix3 = std.mem.zeroes(Matrix3),
    coupling: Matrix3 = std.mem.zeroes(Matrix3),
    bending: Matrix3 = std.mem.zeroes(Matrix3),
    thickness: f64 = 0,
    areal_mass: f64 = 0,
};

/// a tensão de uma camada em cima e embaixo, nos eixos do material, e a menor margem dela
pub const LayerStress = extern struct {
    bottom: failure.Stress = .{},
    top: failure.Stress = .{},
    margin: f64 = 0,
};

pub const Error = error{ TooManyLayers, BadPly, Singular };

/// Q da lâmina nos eixos dela
pub fn reduced(ply: Ply) Matrix3 {
    const nu21 = ply.poisson * ply.modulus_2 / ply.modulus_1;
    const denominator = 1 - ply.poisson * nu21;
    const q11 = ply.modulus_1 / denominator;
    const q22 = ply.modulus_2 / denominator;
    const q12 = ply.poisson * ply.modulus_2 / denominator;
    return .{ .{ q11, q12, 0 }, .{ q12, q22, 0 }, .{ 0, 0, ply.shear_modulus } };
}

/// Q̄: Q girado pelo ângulo da fibra (Jones, eq. 2.85; a conferir)
pub fn rotated(q: Matrix3, angle: f64) Matrix3 {
    const c = @cos(angle);
    const s = @sin(angle);
    const c2 = c * c;
    const s2 = s * s;
    const q11 = q[0][0];
    const q12 = q[0][1];
    const q22 = q[1][1];
    const q66 = q[2][2];
    const b11 = q11 * c2 * c2 + 2 * (q12 + 2 * q66) * s2 * c2 + q22 * s2 * s2;
    const b12 = (q11 + q22 - 4 * q66) * s2 * c2 + q12 * (s2 * s2 + c2 * c2);
    const b22 = q11 * s2 * s2 + 2 * (q12 + 2 * q66) * s2 * c2 + q22 * c2 * c2;
    const b16 = (q11 - q12 - 2 * q66) * s * c2 * c + (q12 - q22 + 2 * q66) * s2 * s * c;
    const b26 = (q11 - q12 - 2 * q66) * s2 * s * c + (q12 - q22 + 2 * q66) * s * c2 * c;
    const b66 = (q11 + q22 - 2 * q12 - 2 * q66) * s2 * c2 + q66 * (s2 * s2 + c2 * c2);
    return .{ .{ b11, b12, b16 }, .{ b12, b22, b26 }, .{ b16, b26, b66 } };
}

fn plyOf(plies: []const Ply, layer: Layer) Error!Ply {
    if (layer.ply < 0 or @as(usize, @intCast(layer.ply)) >= plies.len) return error.BadPly;
    const ply = plies[@intCast(layer.ply)];
    if (ply.modulus_1 <= 0 or ply.thickness <= 0) return error.BadPly;
    return ply;
}

/// A, B e D do laminado (camadas de baixo para cima, plano médio no meio da espessura)
pub fn stiffness(plies: []const Ply, layers: []const Layer) Error!Stiffness {
    if (layers.len > max_plies) return error.TooManyLayers;
    var out: Stiffness = .{};
    for (layers) |layer| out.thickness += (try plyOf(plies, layer)).thickness;
    var z = -0.5 * out.thickness;
    for (layers) |layer| {
        const ply = try plyOf(plies, layer);
        const bar = rotated(reduced(ply), layer.angle);
        const top = z + ply.thickness;
        for (0..3) |i| for (0..3) |j| {
            out.extension[i][j] += bar[i][j] * (top - z);
            out.coupling[i][j] += 0.5 * bar[i][j] * (top * top - z * z);
            out.bending[i][j] += bar[i][j] * (top * top * top - z * z * z) / 3;
        };
        out.areal_mass += ply.density * ply.thickness;
        z = top;
    }
    return out;
}

/// a deformação [ε0x, ε0y, γ0xy, κx, κy, κxy] para os esforços [Nx, Ny, Nxy, Mx, My, Mxy]
pub fn strains(laminate: Stiffness, loads: [6]f64) Error![6]f64 {
    var matrix: [6][6]f64 = undefined;
    for (0..3) |i| for (0..3) |j| {
        matrix[i][j] = laminate.extension[i][j];
        matrix[i][j + 3] = laminate.coupling[i][j];
        matrix[i + 3][j] = laminate.coupling[i][j];
        matrix[i + 3][j + 3] = laminate.bending[i][j];
    };
    var solution: [6]f64 = undefined;
    if (!linalg.solve(6, matrix, 6, loads, &solution)) return error.Singular;
    return solution;
}

/// a tensão nos eixos do material num z da camada (Jones, transformação de tensões; a conferir)
fn materialStress(ply: Ply, angle: f64, deformation: [6]f64, z: f64) failure.Stress {
    const strain = [3]f64{ deformation[0] + z * deformation[3], deformation[1] + z * deformation[4], deformation[2] + z * deformation[5] };
    const bar = rotated(reduced(ply), angle);
    var global = [3]f64{ 0, 0, 0 };
    for (0..3) |i| for (0..3) |j| {
        global[i] += bar[i][j] * strain[j];
    };
    const c = @cos(angle);
    const s = @sin(angle);
    return .{
        .normal_1 = c * c * global[0] + s * s * global[1] + 2 * s * c * global[2],
        .normal_2 = s * s * global[0] + c * c * global[1] - 2 * s * c * global[2],
        .shear = -s * c * global[0] + s * c * global[1] + (c * c - s * s) * global[2],
    };
}

/// a tensão de cada camada e a menor margem dela pelo critério escolhido
pub fn layerStresses(plies: []const Ply, layers: []const Layer, laminate: Stiffness, deformation: [6]f64, criterion: failure.Criterion, out: []LayerStress) Error!void {
    var z = -0.5 * laminate.thickness;
    for (layers, 0..) |layer, k| {
        if (k >= out.len) break;
        const ply = try plyOf(plies, layer);
        const top = z + ply.thickness;
        const bottom_stress = materialStress(ply, layer.angle, deformation, z);
        const top_stress = materialStress(ply, layer.angle, deformation, top);
        out[k] = .{
            .bottom = bottom_stress,
            .top = top_stress,
            .margin = @min(failure.margin(criterion, bottom_stress, ply.strength), failure.margin(criterion, top_stress, ply.strength)),
        };
        z = top;
    }
}
