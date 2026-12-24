//! A fuselagem procedural: a fuselagem sai das distâncias que o projeto já tem. Recebe onde estão a asa, o motor (de
//! Desempenho, com a hélice), a EH e o x_CG de projeto, e o tamanho da carga e da elétrica. Devolve a caixa de carga,
//! o sótão (onde a asa passa e a elétrica fica), a cauda (um tubo redondo ou uma placa), o pescoço do motor quando a
//! hélice é grande, o chão e as rodas. O aeroopt pode mudar as distâncias e as regras e ter uma fuselagem que faz
//! sentido a cada avaliação; o aerosim pode desenhar a fuselagem a partir das distâncias que já tem.
//!
//! Cada regra é um campo de `Rules`, com um valor de partida que o usuário muda. Eixos do aerosim: x para a frente,
//! z para baixo (z negativo é para cima), metros. Sem alocação: tudo cabe em arrays fixos.
const std = @import("std");

/// as distâncias que vêm do projeto
pub const Distances = struct {
    /// x do bordo de ataque da asa
    wing_le_x: f64,
    /// a corda da asa no meio
    wing_chord: f64,
    /// z da asa: ela passa pelo sótão
    wing_z: f64,
    /// x da frente do motor (o plano da hélice), de Desempenho
    motor_x: f64,
    /// z do eixo do motor, de Desempenho; acima do sótão, o motor ganha pescoço
    motor_z: f64,
    propeller_diameter: f64,
    /// x do bordo de ataque da EH
    htail_x: f64,
    htail_z: f64,
    /// x do CG de projeto
    cg_x: f64,
    /// a caixa de carga por fora: comprimento, largura, altura
    load: [3]f64,
    /// o bloco da elétrica: comprimento, largura, altura
    electric: [3]f64,
};

/// como a cauda se prende
pub const TailKind = enum {
    /// um tubo redondo do sótão até a bucha da EH
    tubo,
    /// uma placa vertical da carga até a EH
    placa,
};

/// as regras; cada uma pode mudar
pub const Rules = struct {
    /// a carga centrada no x_CG: carregar não mexe no CG
    load_at_cg: bool = true,
    /// do motor até a frente do sótão (o motor mais a bucha)
    motor_mount: f64 = 0.054,
    /// a folga da elétrica até a parede do sótão
    wall: f64 = 0.0075,
    /// quanto a carga entra no sótão por baixo
    fit: f64 = 0.040,
    /// a asa passa pelo sótão este tanto abaixo do meio dele
    wing_below_middle: f64 = 0.0098,
    /// o eixo do motor (sem pescoço) este tanto abaixo do meio do sótão
    axis_below_middle: f64 = 0.0073,
    tail: TailKind = .tubo,
    tail_tube_diameter: f64 = 0.016,
    /// quanto a cauda entra atrás da carga (o engaste)
    tail_fit: f64 = 0.060,
    /// a cauda acaba este tanto abaixo da EH: a bucha da EH a prende
    tail_below_htail: f64 = 0.020,
    /// a cauda acaba este tanto antes do bordo de ataque da EH
    tail_before_htail: f64 = 0.0086,
    /// o pé da placa, acima do fundo do sótão
    plate_above_loft_bottom: f64 = 0.0098,
    plate_width: f64 = 0.021,
    neck_diameter: f64 = 0.020,
    /// a roda do nariz à frente da carga
    nose_wheel_ahead: f64 = 0.0205,
    /// a fração do peso na roda do nariz
    nose_load: f64 = 0.16,
    /// da ponta da hélice ao chão
    propeller_clearance: f64 = 0.058,
    /// do fundo da carga ao chão, no mínimo
    leg_min: f64 = 0.03,
    /// do fundo da carga ao chão, no máximo: com hélice maior, o motor sobe num pescoço
    leg_max: f64 = 0.12,
};

pub const BoxPart = enum { carga, @"sótão", placa_da_cauda };

/// uma caixa reta, vista de lado (frente, trás, cima, baixo) e com a largura
pub const Box = struct {
    part: BoxPart,
    front: f64,
    back: f64,
    top: f64,
    bottom: f64,
    width: f64,

    pub fn length(box: Box) f64 {
        return box.front - box.back;
    }

    pub fn height(box: Box) f64 {
        return box.bottom - box.top;
    }

    /// o centro (x, z)
    pub fn center(box: Box) [2]f64 {
        return .{ (box.front + box.back) / 2, (box.top + box.bottom) / 2 };
    }
};

pub const TubePart = enum { cauda, @"pescoço" };

/// um tubo redondo de um ponto (x, z) a outro
pub const Tube = struct {
    part: TubePart,
    start: [2]f64,
    finish: [2]f64,
    diameter: f64,

    pub fn length(tube: Tube) f64 {
        return std.math.hypot(tube.finish[0] - tube.start[0], tube.finish[1] - tube.start[1]);
    }

    /// a área da seção: um círculo, não um quadrado
    pub fn sectionArea(tube: Tube) f64 {
        return std.math.pi * tube.diameter * tube.diameter / 4;
    }
};

/// o que não fecha nas distâncias
pub const Problem = enum {
    /// o motor ficou atrás da frente da carga
    motor_atras_da_carga,
    /// o x_CG fora da corda da asa
    cg_fora_da_asa,
    /// a EH na frente da carga
    eh_na_frente,
    /// a regra baixou o motor que Desempenho pôs
    motor_abaixo_do_pedido,
};

/// a fuselagem montada
pub const Fuselage = struct {
    boxes: [3]Box = undefined,
    box_count: usize = 0,
    tubes: [2]Tube = undefined,
    tube_count: usize = 0,
    /// o eixo do motor (x, z)
    motor: [2]f64,
    /// a altura do pescoço (0: sem pescoço)
    neck: f64,
    ground_z: f64,
    nose_wheel_x: f64,
    main_wheels_x: f64,
    problems: std.EnumSet(Problem) = .initEmpty(),

    pub fn box(fuselage: *const Fuselage, part: BoxPart) ?Box {
        for (fuselage.boxes[0..fuselage.box_count]) |item| if (item.part == part) return item;
        return null;
    }

    pub fn tube(fuselage: *const Fuselage, part: TubePart) ?Tube {
        for (fuselage.tubes[0..fuselage.tube_count]) |item| if (item.part == part) return item;
        return null;
    }
};

/// monta a fuselagem pelas regras, peça por peça, na ordem em que uma depende da outra
pub fn build(distances: Distances, rules: Rules) Fuselage {
    const load_length, const load_width, const load_height = distances.load;
    const electric_width, const electric_height = .{ distances.electric[1], distances.electric[2] };

    // o sótão: a asa passa por ele, a frente presa no motor, a elétrica dentro
    const loft_front = distances.motor_x - rules.motor_mount;
    const loft_height = electric_height + 2 * rules.wall;
    const loft_middle = distances.wing_z - rules.wing_below_middle;
    const loft_top = loft_middle - loft_height / 2;
    const loft_bottom = loft_middle + loft_height / 2;

    // a carga: centrada no x_CG, entrando no sótão por baixo
    const load_front = if (rules.load_at_cg) distances.cg_x + load_length / 2 else loft_front;
    const load_back = load_front - load_length;
    const load_top = loft_bottom - rules.fit;
    const load: Box = .{ .part = .carga, .front = load_front, .back = load_back, .top = load_top, .bottom = load_top + load_height, .width = load_width };
    const loft: Box = .{ .part = .@"sótão", .front = loft_front, .back = load_back, .top = loft_top, .bottom = loft_bottom, .width = @max(electric_width + 2 * rules.wall, load_width - 0.01) };

    var fuselage: Fuselage = .{ .motor = undefined, .neck = 0, .ground_z = 0, .nose_wheel_x = 0, .main_wheels_x = 0 };
    fuselage.boxes[0] = load;
    fuselage.boxes[1] = loft;
    fuselage.box_count = 2;

    // a cauda: entra atrás da carga e vai até a bucha da EH
    const tail_front = load_back + rules.tail_fit;
    const tail_back = distances.htail_x + rules.tail_before_htail;
    const tail_top = distances.htail_z + rules.tail_below_htail;
    switch (rules.tail) {
        .placa => {
            fuselage.boxes[2] = .{ .part = .placa_da_cauda, .front = tail_front, .back = tail_back, .top = tail_top, .bottom = loft_bottom - rules.plate_above_loft_bottom, .width = rules.plate_width };
            fuselage.box_count = 3;
        },
        .tubo => {
            fuselage.tubes[0] = .{ .part = .cauda, .start = .{ tail_front, loft_middle }, .finish = .{ tail_back, tail_top }, .diameter = rules.tail_tube_diameter };
            fuselage.tube_count = 1;
        },
    }

    // o motor: sem pescoço, o eixo fica no meio do sótão; se Desempenho o pôs mais alto, ou se a hélice pede perna
    // maior que a máxima, ele sobe num pescoço preso em cima do sótão
    const radius = distances.propeller_diameter / 2;
    const motor_without_neck = loft_middle + rules.axis_below_middle;
    var motor_z = @min(distances.motor_z, motor_without_neck);
    const highest_ground = load.bottom + rules.leg_max;
    if (motor_z + radius + rules.propeller_clearance > highest_ground) motor_z = highest_ground - radius - rules.propeller_clearance;
    fuselage.motor = .{ distances.motor_x, motor_z };
    fuselage.neck = motor_without_neck - motor_z;
    if (fuselage.neck > 1e-9) {
        const neck_x = loft_front + rules.neck_diameter / 2;
        fuselage.tubes[fuselage.tube_count] = .{ .part = .@"pescoço", .start = .{ neck_x, loft_top }, .finish = .{ neck_x, motor_z }, .diameter = rules.neck_diameter };
        fuselage.tube_count += 1;
    }

    // o chão: a hélice não bate e a carga tem perna
    fuselage.ground_z = @max(load.bottom + rules.leg_min, motor_z + radius + rules.propeller_clearance);

    // o trem: a roda do nariz na frente da carga; as principais onde o nariz leva a fração pedida do peso,
    // fração = (x_CG − x_principal) / (x_nariz − x_principal)
    fuselage.nose_wheel_x = load_front + rules.nose_wheel_ahead;
    fuselage.main_wheels_x = (distances.cg_x - rules.nose_load * fuselage.nose_wheel_x) / (1 - rules.nose_load);

    if (loft_front < load_front) fuselage.problems.insert(.motor_atras_da_carga);
    if (!(distances.wing_le_x - distances.wing_chord < distances.cg_x and distances.cg_x < distances.wing_le_x)) fuselage.problems.insert(.cg_fora_da_asa);
    if (distances.htail_x >= load_back) fuselage.problems.insert(.eh_na_frente);
    if (distances.motor_z < motor_z - 1e-9) fuselage.problems.insert(.motor_abaixo_do_pedido);
    return fuselage;
}

/// o texto curto de um problema
pub fn describe(problem: Problem) []const u8 {
    return switch (problem) {
        .motor_atras_da_carga => "motor atrás da carga",
        .cg_fora_da_asa => "CG fora da asa",
        .eh_na_frente => "EH na frente da carga",
        .motor_abaixo_do_pedido => "motor abaixo do pedido",
    };
}

// ------------------------------------------------------------------ testes
const testing = std.testing;
const plot = @import("../util/plot.zig");

/// um avião de exemplo: asa alta de 0,30 m de corda, hélice de 14 pol, EH a 0,9 m atrás
const example: Distances = .{
    .wing_le_x = 0.10,
    .wing_chord = 0.30,
    .wing_z = -0.08,
    .motor_x = 0.30,
    .motor_z = 0.0,
    .propeller_diameter = 14 * 0.0254,
    .htail_x = -0.80,
    .htail_z = -0.30,
    .cg_x = 0.01,
    .load = .{ 0.25, 0.12, 0.18 },
    .electric = .{ 0.15, 0.09, 0.04 },
};

test "fuselagem procedural: a carga no x_CG, o sótão preso no motor, a carga encaixada nele" {
    const fuselage = build(example, .{});
    const load = fuselage.box(.carga).?;
    const loft = fuselage.box(.@"sótão").?;
    try testing.expectApproxEqAbs(0.01, load.center()[0], 1e-12);
    try testing.expectApproxEqAbs(0.30 - 0.054, loft.front, 1e-12);
    // o sótão tem a elétrica e as paredes: 0,04 + 2·0,0075 = 0,055 m; a asa passa 9,8 mm abaixo do meio
    try testing.expectApproxEqAbs(0.055, loft.height(), 1e-12);
    try testing.expectApproxEqAbs(-0.08 - 0.0098, loft.center()[1], 1e-12);
    // a carga entra 40 mm no sótão e o sótão acaba onde a carga acaba
    try testing.expectApproxEqAbs(loft.bottom - 0.040, load.top, 1e-12);
    try testing.expectApproxEqAbs(load.back, loft.back, 1e-12);
    try testing.expect(fuselage.problems.count() == 0);
}

test "fuselagem procedural: a cauda é um tubo redondo, ou a placa se pedida" {
    const fuselage = build(example, .{});
    const tail = fuselage.tube(.cauda).?;
    // do engaste (60 mm atrás da frente... da traseira da carga) até 8,6 mm antes da EH, 20 mm abaixo dela
    try testing.expectApproxEqAbs(fuselage.box(.carga).?.back + 0.060, tail.start[0], 1e-12);
    try testing.expectApproxEqAbs(-0.80 + 0.0086, tail.finish[0], 1e-12);
    try testing.expectApproxEqAbs(-0.30 + 0.020, tail.finish[1], 1e-12);
    // a seção é um círculo: π·0,016²/4, não 0,016²
    try testing.expectApproxEqAbs(std.math.pi * 0.016 * 0.016 / 4.0, tail.sectionArea(), 1e-15);
    try testing.expectEqual(null, fuselage.box(.placa_da_cauda));
    const plated = build(example, .{ .tail = .placa });
    try testing.expectEqual(null, plated.tube(.cauda));
    try testing.expectApproxEqAbs(0.021, plated.box(.placa_da_cauda).?.width, 1e-12);
}

test "fuselagem procedural: o chão fica abaixo da hélice e as rodas dão 16 % do peso ao nariz" {
    const fuselage = build(example, .{});
    const radius: f64 = 14 * 0.0254 / 2.0;
    try testing.expectApproxEqAbs(fuselage.motor[1] + radius + 0.058, fuselage.ground_z, 1e-12);
    const nose = fuselage.nose_wheel_x;
    const main = fuselage.main_wheels_x;
    try testing.expectApproxEqAbs(0.16, (0.01 - main) / (nose - main), 1e-12);
    try testing.expectApproxEqAbs(0, fuselage.neck, 1e-12);
}

test "fuselagem procedural: hélice grande ganha pescoço, e Desempenho também pode pedir um" {
    // hélice de 22 pol: a perna passaria de 0,12 m; o motor sobe até a perna ficar em 0,12 m
    var big = example;
    big.propeller_diameter = 22 * 0.0254;
    const raised = build(big, .{});
    const load = raised.box(.carga).?;
    try testing.expectApproxEqAbs(load.bottom + 0.12, raised.ground_z, 1e-12);
    try testing.expect(raised.neck > 0.05);
    const neck = raised.tube(.@"pescoço").?;
    // o pescoço é vertical, do topo do sótão até o eixo do motor
    try testing.expectEqual(neck.start[0], neck.finish[0]);
    try testing.expectApproxEqAbs(raised.box(.@"sótão").?.top, neck.start[1], 1e-12);
    try testing.expectApproxEqAbs(raised.motor[1], neck.finish[1], 1e-12);
    try testing.expect(raised.problems.count() == 0);
    // Desempenho pôs o motor 6 cm acima do sótão: pescoço de 6 cm
    var high = example;
    high.motor_z = build(example, .{}).motor[1] - 0.06;
    try testing.expectApproxEqAbs(0.06, build(high, .{}).neck, 1e-12);
}

test "fuselagem procedural: o que não fecha vira problema" {
    var wrong = example;
    wrong.cg_x = 0.5;
    try testing.expect(build(wrong, .{}).problems.contains(.cg_fora_da_asa));
    wrong = example;
    wrong.htail_x = 0.0;
    try testing.expect(build(wrong, .{}).problems.contains(.eh_na_frente));
}

/// o contorno de uma caixa de lado, com o nariz à esquerda (x trocado de sinal) e z para cima
fn outline(box: Box, xs: *[5]f64, zs: *[5]f64) void {
    xs.* = .{ -box.front, -box.back, -box.back, -box.front, -box.front };
    zs.* = .{ -box.top, -box.top, -box.bottom, -box.bottom, -box.top };
}

test "fuselagem procedural: o desenho de lado com a hélice de 14 e de 22 pol (-Dgraficos)" {
    var big = example;
    big.propeller_diameter = 22 * 0.0254;
    inline for (.{ .{ "fuselagem_procedural_14pol", example }, .{ "fuselagem_procedural_22pol", big } }) |case| {
        const fuselage = build(case[1], .{});
        var xs: [3][5]f64 = undefined;
        var zs: [3][5]f64 = undefined;
        var series: [8]plot.Series = undefined;
        var count: usize = 0;
        for (fuselage.boxes[0..fuselage.box_count], 0..) |item, i| {
            outline(item, &xs[i], &zs[i]);
            series[count] = .{ .label = @tagName(item.part), .x = &xs[i], .y = &zs[i] };
            count += 1;
        }
        var tube_x: [2][2]f64 = undefined;
        var tube_z: [2][2]f64 = undefined;
        for (fuselage.tubes[0..fuselage.tube_count], 0..) |item, i| {
            tube_x[i] = .{ -item.start[0], -item.finish[0] };
            tube_z[i] = .{ -item.start[1], -item.finish[1] };
            series[count] = .{ .label = @tagName(item.part), .x = &tube_x[i], .y = &tube_z[i] };
            count += 1;
        }
        const radius = case[1].propeller_diameter / 2;
        const propeller_x = [_]f64{ -fuselage.motor[0], -fuselage.motor[0] };
        const propeller_z = [_]f64{ -fuselage.motor[1] - radius, -fuselage.motor[1] + radius };
        series[count] = .{ .label = "hélice", .x = &propeller_x, .y = &propeller_z };
        count += 1;
        const ground_x = [_]f64{ -0.4, 0.9 };
        const ground_z = [_]f64{ -fuselage.ground_z, -fuselage.ground_z };
        series[count] = .{ .label = "chão", .x = &ground_x, .y = &ground_z, .style = .dashed };
        count += 1;
        const wheels_x = [_]f64{ -fuselage.nose_wheel_x, -fuselage.main_wheels_x };
        const wheels_z = [_]f64{ -fuselage.ground_z, -fuselage.ground_z };
        series[count] = .{ .label = "rodas", .x = &wheels_x, .y = &wheels_z, .style = .points };
        count += 1;
        try plot.fromTest(case[0], .{ .title = "Fuselagem", .x_label = "x (m, nariz à esquerda)", .y_label = "altura (m)", .series = series[0..count] });
    }
}
