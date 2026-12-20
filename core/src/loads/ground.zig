//! Cargas no solo: as reações de cada roda nos casos de pouso e de rolagem, para Cargas mandar à lista de casos e para
//! Estruturas carregar o trem (`structures/gear.zig`). O avião é rígido; cada roda é um ponto de apoio (x para a
//! frente, y para a direita, z para baixo, em m a partir do CG). Em cada caso:
//!
//!     Σ R_i = n_v W                         (o vertical do caso)
//!     Σ R_i (x_i − d_i z_i) = 0             (momento de arfagem no CG, com o arrasto D_i = d_i R_i no chão)
//!
//! As rodas que tocam se dividem em dois grupos, as da frente do CG e as de trás; dentro de um grupo a carga se reparte
//! igual. Com os dois grupos as duas equações dão R de cada grupo. Com um grupo só (pouso em dois pontos, de cauda,
//! numa roda) ele leva tudo e o momento que sobra é o que a inércia de arfagem equilibra, como a norma permite
//! (14 CFR 23.479(b), 23.481; a conferir no texto). O rolamento que sobra (pouso numa roda, 23.483) sai do mesmo jeito.
//!
//! Os casos e os números de cada um (n, frações de arrasto e de lateral, μ do freio) vêm sempre do usuário. A forma dos
//! casos segue o texto antigo da 14 CFR Part 23 (a conferir no eCFR): pouso nivelado com arrasto (23.479), pouso de
//! cauda (23.481), numa roda (23.483), carga lateral (23.485: n_v = 1,33; 0,5 W para dentro de um lado e 0,33 W para
//! fora do outro), rolagem com freio (23.493: n_v = 1,33, arrasto = μ × vertical, μ = 0,8) e táxi (o n do usuário).
//! A altura de queda é a de 23.725: h = 0,0132 √(W/S) (m, com W/S em N/m²; 3,6 √(W/S) pol com W/S em lbf/ft²), entre
//! 0,234 m e 0,475 m; o fator de pouso sai do impacto de `structures/gear.zig` (`landing`) ou do usuário.
const std = @import("std");
const constants = @import("../constants.zig");
const cases = @import("cases.zig");

pub const max_wheels = 8;
const gravity = constants.gravity;

/// uma roda: o ponto de contato a partir do CG (m, x para a frente, y para a direita, z para baixo), se é do trem
/// principal e se tem freio
pub const Wheel = extern struct {
    position: [3]f64 = .{ 0, 0, 0 },
    main: i32 = 1,
    braked: i32 = 0,
};

/// a forma do caso
pub const Kind = enum(i32) {
    level_landing,
    tail_down,
    one_wheel,
    side_load,
    braked_roll,
    taxi,

    /// o nome na tela, com o item da norma
    pub fn label(kind: Kind) []const u8 {
        return switch (kind) {
            .level_landing => "Pouso nivelado (FAR 23.479)",
            .tail_down => "Pouso de cauda (FAR 23.481)",
            .one_wheel => "Pouso numa roda (FAR 23.483)",
            .side_load => "Carga lateral (FAR 23.485)",
            .braked_roll => "Rolagem com freio (FAR 23.493)",
            .taxi => "Táxi",
        };
    }
};

/// quais rodas tocam: todas, só as principais, só as de fora do principal (bequilha ou trequilha), ou uma roda
pub const Contact = enum(i32) {
    all,
    main_only,
    auxiliary_only,
    one_main,
};

/// um caso de solo, todo com números do usuário
pub const Case = extern struct {
    kind: Kind = .level_landing,
    contact: Contact = .all,
    vertical_factor: f64 = 0, // n_v (pouso: o do impacto; rolagem e lateral: 1,33 na norma)
    drag_ratio: f64 = 0, // arrasto/vertical nas rodas que tocam (pouso nivelado: 0,25)
    brake_friction: f64 = 0, // μ nas rodas com freio (rolagem com freio: 0,8)
    side_inboard: f64 = 0, // fração de W para dentro numa perna (carga lateral: 0,5)
    side_outboard: f64 = 0, // fração de W para fora na outra (carga lateral: 0,33)
    one_wheel_index: i32 = 0, // a roda do pouso numa roda
    _pad: i32 = 0,
};

/// a força de uma roda (N, nos eixos do corpo: arrasto para trás, lateral para a direita, vertical para cima)
pub const WheelLoad = extern struct {
    vertical: f64 = 0,
    drag: f64 = 0,
    side: f64 = 0,
};

/// o resultado: as rodas, os fatores de carga do avião e os momentos que a inércia equilibra (N·m)
pub const Result = struct {
    wheels: [max_wheels]WheelLoad = [_]WheelLoad{.{}} ** max_wheels,
    load_factor: [3]f64 = .{ 0, 0, 0 }, // n_x (arrasto), n_y (lateral), n_z (vertical), sobre o peso
    pitch_moment: f64 = 0, // + cabra
    roll_moment: f64 = 0, // + asa direita para baixo
};

pub const Error = error{ NoWheels, TooManyWheels, NoContact, BadWheel };

/// a altura de queda (m) da 14 CFR 23.725(a) para a carga alar `wing_loading` (N/m²), já nos limites da norma
pub fn dropHeight(wing_loading: f64) f64 {
    const height = 0.0132 * @sqrt(@max(wing_loading, 0));
    return std.math.clamp(height, 0.234, 0.475);
}

/// a velocidade de descida no toque (m/s) que corresponde à altura de queda: v = √(2 g h)
pub fn sinkSpeed(height: f64) f64 {
    return @sqrt(2 * gravity * @max(height, 0));
}

fn touches(case: Case, wheels: []const Wheel, index: usize) bool {
    const wheel = wheels[index];
    return switch (case.contact) {
        .all => true,
        .main_only => wheel.main != 0,
        .auxiliary_only => wheel.main == 0,
        .one_main => index == @as(usize, @intCast(@max(case.one_wheel_index, 0))),
    };
}

/// arrasto/vertical da roda no caso: o do caso, ou μ do freio na rolagem com freio
fn dragRatio(case: Case, wheel: Wheel) f64 {
    if (case.kind == .braked_roll) return if (wheel.braked != 0) case.brake_friction else 0;
    return case.drag_ratio;
}

/// as reações de cada roda no caso, para a massa `mass` (kg)
pub fn solve(wheels: []const Wheel, case: Case, mass: f64) Error!Result {
    if (wheels.len == 0) return error.NoWheels;
    if (wheels.len > max_wheels) return error.TooManyWheels;
    if (case.contact == .one_main and @as(usize, @intCast(@max(case.one_wheel_index, 0))) >= wheels.len) return error.BadWheel;
    const weight = mass * gravity;
    const vertical = case.vertical_factor * weight;

    // os dois grupos (frente e trás do CG): quantas rodas e o braço médio x − d z
    var count = [2]usize{ 0, 0 };
    var arm = [2]f64{ 0, 0 };
    for (wheels, 0..) |wheel, i| {
        if (!touches(case, wheels, i)) continue;
        const group: usize = if (wheel.position[0] >= 0) 0 else 1;
        count[group] += 1;
        arm[group] += wheel.position[0] - dragRatio(case, wheel) * wheel.position[2];
    }
    if (count[0] + count[1] == 0) return error.NoContact;
    var share = [2]f64{ 0, 0 }; // a vertical de cada grupo
    if (count[0] > 0 and count[1] > 0) {
        const front = arm[0] / @as(f64, @floatFromInt(count[0]));
        const rear = arm[1] / @as(f64, @floatFromInt(count[1]));
        // R_f + R_t = V; R_f a_f + R_t a_t = 0
        share[0] = -vertical * rear / (front - rear);
        share[1] = vertical - share[0];
    } else {
        share[if (count[0] > 0) 0 else 1] = vertical;
    }

    var result: Result = .{};
    for (wheels, 0..) |wheel, i| {
        if (!touches(case, wheels, i)) continue;
        const group: usize = if (wheel.position[0] >= 0) 0 else 1;
        const load = share[group] / @as(f64, @floatFromInt(count[group]));
        result.wheels[i] = .{ .vertical = load, .drag = dragRatio(case, wheel) * load };
    }
    // carga lateral: para dentro numa perna do principal (a da esquerda) e para fora na outra
    if (case.kind == .side_load) {
        for (wheels, 0..) |wheel, i| {
            if (wheel.main == 0 or !touches(case, wheels, i)) continue;
            result.wheels[i].side = if (wheel.position[1] < 0) case.side_inboard * weight else if (wheel.position[1] > 0) case.side_outboard * weight else 0;
        }
    }
    // somas: fatores de carga e o que sobra de momento (a inércia equilibra)
    var force = [3]f64{ 0, 0, 0 };
    for (wheels, result.wheels[0..wheels.len]) |wheel, load| {
        force[0] += load.drag;
        force[1] += load.side;
        force[2] += load.vertical;
        const x = wheel.position[0];
        const y = wheel.position[1];
        const z = wheel.position[2];
        // r × F com F = (−D, S, −R) (z para baixo): M_y = z F_x − x F_z; M_x = y F_z − z F_y
        result.pitch_moment += z * -load.drag - x * -load.vertical;
        result.roll_moment += y * -load.vertical - z * load.side;
    }
    if (weight > 0) result.load_factor = .{ force[0] / weight, force[1] / weight, force[2] / weight };
    return result;
}

/// o caso de solo como caso de carga da lista (velocidade zero; os fatores de carga do resultado)
pub fn toCase(case: Case, result: Result, mass: f64, safety_factor: f64) cases.Case {
    var out: cases.Case = .{
        .source = .ground,
        .load_factor = result.load_factor[2],
        .ultimate = result.load_factor[2] * safety_factor,
        .load_factor_x = result.load_factor[0],
        .load_factor_y = result.load_factor[1],
        .alpha = 0,
        .mass = mass,
    };
    out.rename(case.kind.label());
    return out;
}

test "altura de queda da 23.725 dentro dos limites e velocidade de descida √(2gh)" {
    // 14 CFR 23.725(a): h = 3,6 (W/S)^½ pol, entre 9,2 e 18,7 pol (0,234 e 0,475 m)
    try std.testing.expectEqual(@as(f64, 0.234), dropHeight(100));
    try std.testing.expectEqual(@as(f64, 0.475), dropHeight(5000));
    try std.testing.expectApproxEqRel(0.0132 * @sqrt(600.0), dropHeight(600), 1e-12);
    try std.testing.expectApproxEqRel(@sqrt(2 * gravity * 0.3), sinkSpeed(0.3), 1e-12);
}
