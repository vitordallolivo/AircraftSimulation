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
    /// se tem sótão: `auto` põe um só quando o motor fica longe da frente da carga (mais que `loft_gap`)
    loft: Presence = .auto,
    loft_gap: f64 = 0.02,
    /// sem fuselagem, a cauda se prende na asa este tanto da corda atrás do bordo de ataque
    tail_on_wing: f64 = 0.5,
};

/// se uma peça existe
pub const Presence = enum { auto, sempre, nunca };

/// o que a fuselagem acabou tendo: avião pequeno vai sem sótão; sem carga e sem sótão não há fuselagem, e o motor e
/// a cauda se prendem na asa
pub const Shape = enum { carga_e_sotao, so_carga, so_sotao, sem_fuselagem };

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

pub const TubePart = enum { cauda, @"pescoço", suporte };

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
    /// sem sótão, o motor foi para a frente da carga, longe de onde Desempenho o pôs
    motor_fora_do_lugar,
};

/// a fuselagem montada
pub const Fuselage = struct {
    shape: Shape = .carga_e_sotao,
    boxes: [3]Box = undefined,
    box_count: usize = 0,
    tubes: [3]Tube = undefined,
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

/// monta a fuselagem pelas regras, peça por peça, na ordem em que uma depende da outra. Carga zerada é avião sem
/// caixa de carga; sem carga e sem sótão, não há fuselagem
pub fn build(distances: Distances, rules: Rules) Fuselage {
    const load_length, const load_width, const load_height = distances.load;
    const electric_width, const electric_height = .{ distances.electric[1], distances.electric[2] };
    const has_load = load_length > 0 and load_width > 0 and load_height > 0;
    const has_electric = distances.electric[0] > 0 and electric_width > 0 and electric_height > 0;
    var fuselage: Fuselage = .{ .motor = undefined, .neck = 0, .ground_z = 0, .nose_wheel_x = 0, .main_wheels_x = 0 };

    // a carga: centrada no x_CG
    const mount_front = distances.motor_x - rules.motor_mount;
    const load_front = if (rules.load_at_cg) distances.cg_x + load_length / 2 else mount_front;
    const load_back = load_front - load_length;
    // o sótão só existe se pedido, ou (auto) se o motor fica longe da frente da carga; sem carga, ele leva a
    // elétrica até a asa
    const has_loft = switch (rules.loft) {
        .sempre => true,
        .nunca => false,
        .auto => if (has_load) mount_front - load_front > rules.loft_gap else has_electric,
    };
    fuselage.shape = if (has_load and has_loft) .carga_e_sotao else if (has_load) .so_carga else if (has_loft) .so_sotao else .sem_fuselagem;

    // o sótão: a asa passa por ele, a frente presa no motor, a elétrica dentro; sem carga, vai até o fim da asa
    const loft_height = electric_height + 2 * rules.wall;
    const loft_middle = distances.wing_z - rules.wing_below_middle;
    const loft_back = if (has_load) load_back else distances.wing_le_x - distances.wing_chord;
    const loft: Box = .{ .part = .@"sótão", .front = mount_front, .back = loft_back, .top = loft_middle - loft_height / 2, .bottom = loft_middle + loft_height / 2, .width = @max(electric_width + 2 * rules.wall, load_width - 0.01) };
    // a carga entra no sótão por baixo; sem sótão, a asa passa pelo topo dela
    const load_top = if (has_loft) loft.bottom - rules.fit else distances.wing_z - rules.wing_below_middle;
    const load: Box = .{ .part = .carga, .front = load_front, .back = load_back, .top = load_top, .bottom = load_top + load_height, .width = load_width };
    if (has_load) {
        fuselage.boxes[fuselage.box_count] = load;
        fuselage.box_count += 1;
    }
    if (has_loft) {
        fuselage.boxes[fuselage.box_count] = loft;
        fuselage.box_count += 1;
    }

    // onde o motor e a cauda se prendem: no sótão, na frente da carga, ou na asa
    const mount_middle = if (has_loft) loft_middle else if (has_load) load.center()[1] else distances.wing_z;
    const mount_top = if (has_loft) loft.top else if (has_load) load.top else distances.wing_z;
    const motor_x = if (has_loft or !has_load) distances.motor_x else load_front + rules.motor_mount;
    const bottom = if (has_load) load.bottom else if (has_loft) loft.bottom else distances.wing_z;

    // a cauda: entra atrás da carga (ou do sótão, ou na asa) e vai até a bucha da EH
    const tail_front = if (has_load or has_loft) (if (has_load) load_back else loft_back) + rules.tail_fit else distances.wing_le_x - rules.tail_on_wing * distances.wing_chord;
    const tail_back = distances.htail_x + rules.tail_before_htail;
    const tail_top = distances.htail_z + rules.tail_below_htail;
    if (rules.tail == .placa and has_load) {
        const plate_bottom = if (has_loft) loft.bottom - rules.plate_above_loft_bottom else load.top + rules.plate_above_loft_bottom;
        fuselage.boxes[fuselage.box_count] = .{ .part = .placa_da_cauda, .front = tail_front, .back = tail_back, .top = tail_top, .bottom = plate_bottom, .width = rules.plate_width };
        fuselage.box_count += 1;
    } else {
        fuselage.tubes[0] = .{ .part = .cauda, .start = .{ tail_front, mount_middle }, .finish = .{ tail_back, tail_top }, .diameter = rules.tail_tube_diameter };
        fuselage.tube_count = 1;
    }

    // o motor: sem pescoço, o eixo fica no meio de onde se prende; se Desempenho o pôs mais alto, ou se a hélice
    // pede perna maior que a máxima, ele sobe num pescoço
    const radius = distances.propeller_diameter / 2;
    const motor_without_neck = mount_middle + (if (has_loft) rules.axis_below_middle else 0);
    var motor_z = @min(distances.motor_z, motor_without_neck);
    const highest_ground = bottom + rules.leg_max;
    if (motor_z + radius + rules.propeller_clearance > highest_ground) motor_z = highest_ground - radius - rules.propeller_clearance;
    fuselage.motor = .{ motor_x, motor_z };
    fuselage.neck = motor_without_neck - motor_z;
    if (fuselage.neck > 1e-9) {
        const neck_x = (if (has_loft or has_load) motor_x - rules.motor_mount else distances.wing_le_x) + rules.neck_diameter / 2;
        fuselage.tubes[fuselage.tube_count] = .{ .part = .@"pescoço", .start = .{ neck_x, mount_top }, .finish = .{ neck_x, motor_z }, .diameter = rules.neck_diameter };
        fuselage.tube_count += 1;
    }
    // sem fuselagem, o motor fica num suporte que sai do bordo de ataque da asa (ou do pescoço) até a bucha dele
    if (fuselage.shape == .sem_fuselagem and motor_x - rules.motor_mount > distances.wing_le_x) {
        const root_x = distances.wing_le_x + (if (fuselage.neck > 1e-9) rules.neck_diameter / 2 else 0);
        fuselage.tubes[fuselage.tube_count] = .{ .part = .suporte, .start = .{ root_x, motor_z }, .finish = .{ motor_x - rules.motor_mount, motor_z }, .diameter = rules.neck_diameter };
        fuselage.tube_count += 1;
    }

    // o chão: a hélice não bate e há perna embaixo
    fuselage.ground_z = @max(bottom + rules.leg_min, motor_z + radius + rules.propeller_clearance);

    // o trem: a roda do nariz na frente (da carga, do sótão ou da asa); as principais onde o nariz leva a fração
    // pedida do peso, fração = (x_CG − x_principal) / (x_nariz − x_principal)
    const nose_front = if (has_load) load_front else if (has_loft) loft.front else distances.wing_le_x;
    fuselage.nose_wheel_x = nose_front + rules.nose_wheel_ahead;
    fuselage.main_wheels_x = (distances.cg_x - rules.nose_load * fuselage.nose_wheel_x) / (1 - rules.nose_load);

    if (has_load and has_loft and loft.front < load_front) fuselage.problems.insert(.motor_atras_da_carga);
    if (@abs(motor_x - distances.motor_x) > rules.loft_gap) fuselage.problems.insert(.motor_fora_do_lugar);
    if (!(distances.wing_le_x - distances.wing_chord < distances.cg_x and distances.cg_x < distances.wing_le_x)) fuselage.problems.insert(.cg_fora_da_asa);
    if (has_load and distances.htail_x >= load_back) fuselage.problems.insert(.eh_na_frente);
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
        .motor_fora_do_lugar => "motor fora do lugar",
    };
}

/// o que o desenho precisa além da fuselagem: a planta da asa, da EH e da EV e o tamanho do motor. Com `vtail_chord`
/// em 0, a EV fica em cima da EH, com a corda dela
pub const Drawing = struct {
    wing_span: f64 = 1.8,
    wing_tip_chord: f64 = 0,
    htail_span: f64 = 0.5,
    htail_chord: f64 = 0.12,
    vtail_x: f64 = 0,
    vtail_chord: f64 = 0,
    vtail_tip_chord: f64 = 0,
    vtail_height: f64 = 0.25,
    motor_length: f64 = 0.045,
    motor_diameter: f64 = 0.05,
};

const colors = .{ .carga = "#2b6cb0", .loft = "#dd8a1e", .plate = "#4a5568", .tube = "#1a202c", .wing = "#2f855a", .htail = "#68d391", .vtail = "#805ad5", .motor = "#c53030", .ground = "#718096" };

/// uma vista: a origem na tela e a escala; `horizontal` e `vertical` são os eixos do avião (0 x, 1 y, 2 z) e o sinal
/// de cada um na tela (o nariz à esquerda, o z para baixo)
const View = struct {
    origin: [2]f64,
    scale: f64,
    horizontal: usize,
    vertical: usize,
    flip: f64, // −1: x do avião para a frente vira para a esquerda

    fn at(view: View, point: [3]f64) [2]f64 {
        const sign: f64 = if (view.horizontal == 0) -1 else 1;
        return .{ view.origin[0] + sign * point[view.horizontal] * view.scale, view.origin[1] + point[view.vertical] * view.scale };
    }

    /// um retângulo do avião entre `low` e `high` (as duas pontas, em 3D)
    fn rect(view: View, writer: *std.Io.Writer, low: [3]f64, high: [3]f64, fill: []const u8, opacity: f64) !void {
        const a = view.at(low);
        const b = view.at(high);
        try writer.print("<rect x=\"{d:.1}\" y=\"{d:.1}\" width=\"{d:.1}\" height=\"{d:.1}\" fill=\"{s}\" fill-opacity=\"{d:.2}\"/>\n", .{ @min(a[0], b[0]), @min(a[1], b[1]), @abs(a[0] - b[0]), @abs(a[1] - b[1]), fill, opacity });
    }

    fn line(view: View, writer: *std.Io.Writer, from: [3]f64, to: [3]f64, stroke: []const u8, thickness: f64) !void {
        const a = view.at(from);
        const b = view.at(to);
        try writer.print("<line x1=\"{d:.1}\" y1=\"{d:.1}\" x2=\"{d:.1}\" y2=\"{d:.1}\" stroke=\"{s}\" stroke-width=\"{d:.1}\" stroke-linecap=\"round\"/>\n", .{ a[0], a[1], b[0], b[1], stroke, thickness });
    }

    fn polygon(view: View, writer: *std.Io.Writer, points: []const [3]f64, fill: []const u8, opacity: f64) !void {
        try writer.writeAll("<polygon points=\"");
        for (points) |point| {
            const at_screen = view.at(point);
            try writer.print("{d:.1},{d:.1} ", .{ at_screen[0], at_screen[1] });
        }
        try writer.print("\" fill=\"{s}\" fill-opacity=\"{d:.2}\"/>\n", .{ fill, opacity });
    }

    fn circle(view: View, writer: *std.Io.Writer, center: [3]f64, radius: f64, fill: []const u8, opacity: f64) !void {
        const at_screen = view.at(center);
        try writer.print("<circle cx=\"{d:.1}\" cy=\"{d:.1}\" r=\"{d:.1}\" fill=\"{s}\" fill-opacity=\"{d:.2}\"/>\n", .{ at_screen[0], at_screen[1], radius * view.scale, fill, opacity });
    }
};

/// as peças de um avião desenhadas numa vista: fuselagem, asa, EH, EV, motor, hélice, chão e rodas
fn drawView(writer: *std.Io.Writer, view: View, fuselage: Fuselage, distances: Distances, drawing: Drawing) !void {
    const radius = distances.propeller_diameter / 2;
    const half_wing = drawing.wing_span / 2;
    const tip_chord = if (drawing.wing_tip_chord > 0) drawing.wing_tip_chord else distances.wing_chord;
    const wing_le = distances.wing_le_x;
    const wing_z = distances.wing_z;
    const tail_le = distances.htail_x;
    const tail_z = distances.htail_z;
    const half_tail = drawing.htail_span / 2;
    const fin_chord = if (drawing.vtail_chord > 0) drawing.vtail_chord else drawing.htail_chord;
    const fin_tip = if (drawing.vtail_tip_chord > 0) drawing.vtail_tip_chord else fin_chord * 0.6;
    const fin_le = if (drawing.vtail_chord > 0) drawing.vtail_x else tail_le;
    const fin_root_z = tail_z;
    const fin_top_z = tail_z - drawing.vtail_height;
    // o chão (só de lado e de frente)
    if (view.vertical == 2) try view.line(writer, .{ 0.9, -1.0, fuselage.ground_z }, .{ -1.2, 1.0, fuselage.ground_z }, colors.ground, 1.5);
    // a fuselagem
    for (fuselage.boxes[0..fuselage.box_count]) |item| {
        const fill = switch (item.part) {
            .carga => colors.carga,
            .@"sótão" => colors.loft,
            .placa_da_cauda => colors.plate,
        };
        try view.rect(writer, .{ item.front, -item.width / 2, item.top }, .{ item.back, item.width / 2, item.bottom }, fill, 0.85);
    }
    for (fuselage.tubes[0..fuselage.tube_count]) |item| {
        const from = [3]f64{ item.start[0], 0, item.start[1] };
        const to = [3]f64{ item.finish[0], 0, item.finish[1] };
        if (view.horizontal == 1) {
            try view.circle(writer, to, item.diameter / 2, colors.tube, 1); // de frente, o tubo é um círculo
        } else try view.line(writer, from, to, colors.tube, item.diameter * view.scale);
    }
    // a asa: a planta de cima, a corda de lado, a envergadura de frente
    switch (view.vertical) {
        1 => {
            try view.polygon(writer, &.{ .{ wing_le, -half_wing, 0 }, .{ wing_le, half_wing, 0 }, .{ wing_le - tip_chord, half_wing, 0 }, .{ wing_le - distances.wing_chord, 0, 0 }, .{ wing_le - tip_chord, -half_wing, 0 } }, colors.wing, 0.35);
            try view.rect(writer, .{ tail_le, -half_tail, 0 }, .{ tail_le - drawing.htail_chord, half_tail, 0 }, colors.htail, 0.7);
            try view.line(writer, .{ fin_le, 0, 0 }, .{ fin_le - fin_chord, 0, 0 }, colors.vtail, 4);
        },
        else => {
            if (view.horizontal == 0) {
                try view.line(writer, .{ wing_le, 0, wing_z }, .{ wing_le - distances.wing_chord, 0, wing_z }, colors.wing, 7);
                try view.line(writer, .{ tail_le, 0, tail_z }, .{ tail_le - drawing.htail_chord, 0, tail_z }, colors.htail, 5);
                try view.polygon(writer, &.{ .{ fin_le, 0, fin_root_z }, .{ fin_le - fin_chord, 0, fin_root_z }, .{ fin_le - fin_chord, 0, fin_top_z }, .{ fin_le - fin_chord + fin_tip, 0, fin_top_z } }, colors.vtail, 0.8);
            } else {
                try view.line(writer, .{ 0, -half_wing, wing_z }, .{ 0, half_wing, wing_z }, colors.wing, 6);
                try view.line(writer, .{ 0, -half_tail, tail_z }, .{ 0, half_tail, tail_z }, colors.htail, 4);
                try view.line(writer, .{ 0, 0, fin_root_z }, .{ 0, 0, fin_top_z }, colors.vtail, 4);
            }
        },
    }
    // o motor e a hélice: de frente, a hélice é o disco
    const motor = [3]f64{ fuselage.motor[0], 0, fuselage.motor[1] };
    if (view.horizontal == 1) {
        try view.circle(writer, motor, radius, colors.motor, 0.15);
        try view.circle(writer, motor, drawing.motor_diameter / 2, colors.motor, 1);
    } else {
        try view.rect(writer, .{ motor[0], -drawing.motor_diameter / 2, motor[2] - drawing.motor_diameter / 2 }, .{ motor[0] - drawing.motor_length, drawing.motor_diameter / 2, motor[2] + drawing.motor_diameter / 2 }, colors.motor, 1);
        const low: [3]f64 = if (view.vertical == 2) .{ motor[0] + 0.004, 0, motor[2] - radius } else .{ motor[0] + 0.004, -radius, 0 };
        const high: [3]f64 = if (view.vertical == 2) .{ motor[0] + 0.004, 0, motor[2] + radius } else .{ motor[0] + 0.004, radius, 0 };
        try view.line(writer, low, high, colors.motor, 3);
    }
    // as rodas (de lado e de frente)
    if (view.vertical == 2) {
        const wheel = 0.03;
        if (view.horizontal == 0) {
            for ([_]f64{ fuselage.nose_wheel_x, fuselage.main_wheels_x }) |x| try view.circle(writer, .{ x, 0, fuselage.ground_z - wheel }, wheel, "#1a202c", 1);
            try view.circle(writer, .{ distances.cg_x, 0, if (fuselage.box(.carga)) |load| load.center()[1] else distances.wing_z }, 0.012, "#ffffff", 1);
        } else for ([_]f64{ -0.19, 0, 0.19 }) |y| try view.circle(writer, .{ 0, y, fuselage.ground_z - wheel }, wheel, "#1a202c", 1);
    }
}

/// o desenho em SVG: de lado, de cima e de frente, com a fuselagem, a asa, a EH, a EV, o motor e a hélice, o chão e
/// as rodas; a legenda é cor e nome
pub fn writeSvg(writer: *std.Io.Writer, fuselage: Fuselage, distances: Distances, drawing: Drawing) !void {
    const scale = 420.0; // px por metro
    const width = 1500.0;
    const height = 1000.0;
    const nose = 40 + (distances.motor_x + 0.06) * scale;
    const highest = @min(distances.htail_z - drawing.vtail_height, fuselage.motor[1] - distances.propeller_diameter / 2);
    const side: View = .{ .origin = .{ nose, 70 + (-highest + 0.03) * scale }, .scale = scale, .horizontal = 0, .vertical = 2, .flip = -1 };
    const top: View = .{ .origin = .{ nose, side.origin[1] + (fuselage.ground_z + 0.05) * scale + 40 + drawing.wing_span / 2 * scale }, .scale = scale, .horizontal = 0, .vertical = 1, .flip = -1 };
    const front: View = .{ .origin = .{ 1120, side.origin[1] }, .scale = scale * 0.9, .horizontal = 1, .vertical = 2, .flip = 1 };
    try writer.print("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d}\" height=\"{d}\" font-family=\"sans-serif\">\n<rect width=\"100%\" height=\"100%\" fill=\"white\"/>\n", .{ width, @max(height, top.origin[1] + drawing.wing_span / 2 * scale + 30) });
    try writer.writeAll("<text x=\"20\" y=\"32\" font-size=\"22\" font-weight=\"bold\">Fuselagem</text>\n");
    const legend = [_][2][]const u8{ .{ "carga", colors.carga }, .{ "sótão", colors.loft }, .{ "tubos", colors.tube }, .{ "asa", colors.wing }, .{ "EH", colors.htail }, .{ "EV", colors.vtail }, .{ "motor", colors.motor }, .{ "chão", colors.ground } };
    var legend_x: f64 = 170;
    for (legend) |entry| {
        try writer.print("<rect x=\"{d:.0}\" y=\"19\" width=\"15\" height=\"15\" fill=\"{s}\"/><text x=\"{d:.0}\" y=\"32\" font-size=\"15\">{s}</text>\n", .{ legend_x, entry[1], legend_x + 20, entry[0] });
        legend_x += 34 + 9 * @as(f64, @floatFromInt(entry[0].len));
    }
    inline for (.{ .{ side, "de lado" }, .{ top, "de cima" }, .{ front, "de frente" } }) |entry| {
        try drawView(writer, entry[0], fuselage, distances, drawing);
        const label_y = if (entry[0].vertical == 1) entry[0].origin[1] - drawing.wing_span / 2 * scale - 10 else 70;
        const label_x = if (entry[0].horizontal == 1) entry[0].origin[0] - 60 else 20;
        try writer.print("<text x=\"{d:.0}\" y=\"{d:.0}\" font-size=\"15\" fill=\"#4a5568\">{s}</text>\n", .{ label_x, label_y, entry[1] });
    }
    try writer.writeAll("</svg>\n");
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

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

/// um avião pequeno: a carga curta e o motor logo na frente dela
const small: Distances = .{
    .wing_le_x = 0.10,
    .wing_chord = 0.20,
    .wing_z = -0.05,
    .motor_x = 0.13 + 0.054,
    .motor_z = 0.0,
    .propeller_diameter = 10 * 0.0254,
    .htail_x = -0.55,
    .htail_z = -0.15,
    .cg_x = 0.05,
    .load = .{ 0.16, 0.08, 0.09 },
    .electric = .{ 0.10, 0.05, 0.03 },
};

/// sem fuselagem: sem carga e sem elétrica de fora; o motor na frente da asa e a cauda presa nela
const bare: Distances = blk: {
    var plane = small;
    plane.load = .{ 0, 0, 0 };
    plane.electric = .{ 0, 0, 0 };
    break :blk plane;
};

test "fuselagem procedural: avião pequeno vai sem sótão, e sem carga e sem elétrica não há fuselagem" {
    const little = build(small, .{});
    try testing.expectEqual(.so_carga, little.shape);
    try testing.expectEqual(null, little.box(.@"sótão"));
    // o motor fica na frente da carga, a asa passa pelo topo dela
    const load = little.box(.carga).?;
    try testing.expectApproxEqAbs(load.front + 0.054, little.motor[0], 1e-12);
    try testing.expectApproxEqAbs(-0.05 - 0.0098, load.top, 1e-12);
    try testing.expect(little.problems.count() == 0);
    // pedir o sótão põe ele de volta
    try testing.expectEqual(.carga_e_sotao, build(small, .{ .loft = .sempre }).shape);
    // o avião de exemplo, com o motor longe da carga, ganha o sótão
    try testing.expectEqual(.carga_e_sotao, build(example, .{}).shape);

    const nothing = build(bare, .{});
    try testing.expectEqual(.sem_fuselagem, nothing.shape);
    try testing.expectEqual(0, nothing.box_count);
    // a cauda sai do meio da corda da asa, o motor fica onde Desempenho pôs
    try testing.expectApproxEqAbs(0.10 - 0.5 * 0.20, nothing.tube(.cauda).?.start[0], 1e-12);
    try testing.expectApproxEqAbs(small.motor_x, nothing.motor[0], 1e-12);
    // e o motor não fica no ar: um suporte vai do bordo de ataque até a bucha
    const holder = nothing.tube(.suporte).?;
    try testing.expectApproxEqAbs(0.10 + (if (nothing.neck > 1e-9) @as(f64, 0.010) else 0), holder.start[0], 1e-12);
    try testing.expectApproxEqAbs(small.motor_x - 0.054, holder.finish[0], 1e-12);
    // só a elétrica: um sótão sozinho até o fim da asa
    var pod = bare;
    pod.electric = small.electric;
    const alone = build(pod, .{});
    try testing.expectEqual(.so_sotao, alone.shape);
    try testing.expectApproxEqAbs(0.10 - 0.20, alone.box(.@"sótão").?.back, 1e-12);
}

test "fuselagem procedural: o desenho de lado, de cima e de frente, com a asa, a EH, a EV e o motor (-Dgraficos)" {
    var big = example;
    big.propeller_diameter = 22 * 0.0254;
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writeSvg(&out.writer, build(example, .{}), example, .{});
    // a asa, a EH e a EV aparecem nas três vistas
    try testing.expectEqual(3, std.mem.count(u8, out.written(), colors.wing) - 1); // menos a legenda
    try testing.expectEqual(3, std.mem.count(u8, out.written(), colors.vtail) - 1);
    const directory = @import("test_options").plot_dir;
    if (directory.len == 0) return;
    try std.Io.Dir.cwd().createDirPath(testing.io, directory);
    var pod = bare;
    pod.electric = small.electric;
    inline for (.{ .{ "fuselagem_14pol.svg", example }, .{ "fuselagem_22pol.svg", big }, .{ "fuselagem_pequeno.svg", small }, .{ "fuselagem_sem_fuselagem.svg", bare }, .{ "fuselagem_so_sotao.svg", pod } }) |case| {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const drawing: Drawing = if (case[1].wing_chord < 0.25) .{ .wing_span = 1.0, .htail_span = 0.3, .htail_chord = 0.08, .vtail_height = 0.13, .motor_length = 0.035, .motor_diameter = 0.035 } else .{};
        try writeSvg(&file.writer, build(case[1], .{}), case[1], drawing);
        var path: [512]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&path, "{s}/{s}", .{ directory, case[0] }), .data = file.written() });
    }
}
