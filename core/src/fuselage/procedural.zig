//! A fuselagem procedural: a fuselagem sai das distâncias que o projeto já tem. Recebe a lista de superfícies
//! (asas, EH, EV, canard, em qualquer número: convencional, asa voadora, tandem, biplano), o motor de Desempenho com a
//! hélice, o x_CG de projeto e o tamanho da carga e da elétrica. Devolve a caixa de carga, o sótão (onde a asa
//! principal passa e a elétrica fica), a cauda até a superfície mais de trás (um tubo redondo ou uma placa), o
//! pescoço do motor quando a hélice é grande, o suporte do motor quando não há fuselagem, o chão e as rodas.
//!
//! O usuário desenha a própria fuselagem com `Edit`: cada ajuste muda as faces de uma peça, tira a peça ou põe um
//! bloco novo. O ajuste entra logo depois que a peça é montada, então as peças que dependem dela se refazem em volta
//! dela. O aeroopt usa só as regras; o aerosim guarda os ajustes do usuário.
//!
//! Cada regra é um campo de `Rules`, com um valor de partida que o usuário muda. Eixos do aerosim: x para a frente,
//! z para baixo (z negativo é para cima), metros. Sem alocação: tudo cabe em arrays fixos.

const std = @import("std");

/// o papel de uma superfície no avião
pub const SurfaceRole = enum { asa, eh, ev, canard };

/// uma superfície vista pela fuselagem: onde fica a raiz e o tamanho da planta
pub const Surface = struct {
    role: SurfaceRole,
    /// x do bordo de ataque da raiz
    le_x: f64,
    chord: f64,
    /// z da raiz
    z: f64,
    /// a envergadura (asa, EH, canard) ou a altura (EV)
    span: f64,
    /// a corda da ponta; 0 é igual à da raiz
    tip_chord: f64 = 0,
    /// y da raiz: EV dupla fora do meio
    y: f64 = 0,
    /// quanto o bordo de ataque da ponta fica atrás do da raiz (enflechamento)
    sweep_x: f64 = 0,
    /// a superfície de comando no bordo de fuga (elevon, profundor), em fração da corda; 0 sem
    control_fraction: f64 = 0,

    /// x do bordo de fuga da raiz
    pub fn trailingX(surface: Surface) f64 {
        return surface.le_x - surface.chord;
    }

    /// a corda da ponta, já trocando o 0 pela corda da raiz
    pub fn tipChord(surface: Surface) f64 {
        return if (surface.tip_chord > 0) surface.tip_chord else surface.chord;
    }

    /// o bordo de ataque e o de fuga a uma distância `y` do meio; null fora da envergadura
    pub fn chordAt(surface: Surface, y: f64) ?[2]f64 {
        if (surface.role == .ev or surface.span <= 0) return null;
        const fraction = @abs(y) / (surface.span / 2);
        if (fraction > 1 + 1e-9) return null;
        const leading = surface.le_x - fraction * surface.sweep_x;
        return .{ leading, leading - (surface.chord + fraction * (surface.tipChord() - surface.chord)) };
    }
};

/// as distâncias que vêm do projeto
pub const Distances = struct {
    /// todas as superfícies, em qualquer ordem
    surfaces: []const Surface,
    /// x da frente do motor (o plano da hélice), de Desempenho
    motor_x: f64,
    /// z do eixo do motor, de Desempenho; acima do sótão, o motor ganha pescoço
    motor_z: f64,
    propeller_diameter: f64,
    /// x do CG de projeto
    cg_x: f64,
    /// a caixa de carga por fora: comprimento, largura, altura; zerada, não há carga
    load: [3]f64,
    /// o bloco da elétrica: comprimento, largura, altura; zerado, a elétrica fica fora da fuselagem
    electric: [3]f64,

    /// a asa principal: a que tem o x_CG na corda; sem nenhuma, a primeira asa na frente do CG (tandem), ou a
    /// primeira da lista
    pub fn mainWing(distances: Distances) ?Surface {
        var ahead: ?Surface = null;
        var first: ?Surface = null;
        for (distances.surfaces) |surface| {
            if (surface.role != .asa) continue;
            if (first == null) first = surface;
            if (surface.trailingX() < distances.cg_x and distances.cg_x < surface.le_x) return surface;
            if (surface.trailingX() >= distances.cg_x and (ahead == null or surface.trailingX() < ahead.?.trailingX())) ahead = surface;
        }
        return ahead orelse first;
    }

    /// onde a cauda vai: a superfície atrás de `behind` com o bordo de ataque mais de trás (no empate, a que não é EV),
    /// porque a bucha de todas as de trás fica no fim do tubo; nada atrás (asa voadora), sem cauda
    pub fn tailTarget(distances: Distances, behind: f64) ?Surface {
        var best: ?Surface = null;
        for (distances.surfaces) |surface| {
            if (surface.le_x >= behind or surface.y != 0) continue;
            const current = best orelse {
                best = surface;
                continue;
            };
            if (surface.le_x < current.le_x - 1e-9 or (@abs(surface.le_x - current.le_x) <= 1e-9 and current.role == .ev)) best = surface;
        }
        return best;
    }
};

/// como a cauda se prende
pub const TailKind = enum {
    /// um tubo redondo do sótão até a bucha da superfície de trás
    tubo,
    /// uma placa vertical da carga até a superfície de trás
    placa,
};

/// se uma peça existe
pub const Presence = enum { auto, sempre, nunca };

/// as regras; cada uma pode mudar. Os valores de partida foram medidos num avião de competição feito assim (carga
/// embaixo, sótão em cima, cauda num tubo), peça por peça nas plantas dele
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
    /// a cauda acaba este tanto abaixo da superfície de trás: a bucha dela a prende
    tail_below_htail: f64 = 0.020,
    /// a cauda acaba este tanto antes do bordo de ataque da superfície de trás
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
    /// quantas vigas de cauda: 1 no meio, ou 2 saindo da asa (twin boom, com cauda em H)
    tail_booms: u8 = 1,
    /// a distância entre as duas vigas
    boom_spacing: f64 = 0.30,
    /// a seção da carga e do sótão
    section: Section = .reta,
    /// no trapézio, a largura de baixo sobre a de cima
    trapezoid_ratio: f64 = 0.6,
};

/// a seção de uma caixa vista de frente: reta, trapézio (mais larga em cima) ou arredondada (com carenagem)
pub const Section = enum { reta, trapezio, redonda };


/// o que a fuselagem acabou tendo: avião pequeno vai sem sótão; sem carga e sem sótão não há fuselagem, e o motor e
/// a cauda se prendem na asa
pub const Shape = enum { carga_e_sotao, so_carga, so_sotao, sem_fuselagem };

/// `bloco` é uma caixa que o usuário desenhou
pub const BoxPart = enum { carga, @"sótão", placa_da_cauda, bloco };

/// uma caixa reta, vista de lado (frente, trás, cima, baixo) e com a largura
pub const Box = struct {
    part: BoxPart,
    section: Section = .reta,
    /// no trapézio, a largura de baixo sobre a de cima
    bottom_ratio: f64 = 1,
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

/// `bucha`: o pedaço curto que sobe do fim da cauda até a superfície de trás e a prende
pub const TubePart = enum { cauda, @"pescoço", suporte, bucha };

/// um tubo redondo de um ponto (x, z) a outro
pub const Tube = struct {
    part: TubePart,
    start: [2]f64,
    finish: [2]f64,
    diameter: f64,
    /// y do tubo: as duas vigas ficam uma de cada lado
    y: f64 = 0,

    pub fn length(tube: Tube) f64 {
        return std.math.hypot(tube.finish[0] - tube.start[0], tube.finish[1] - tube.start[1]);
    }

    /// a área da seção: um círculo, não um quadrado
    pub fn sectionArea(tube: Tube) f64 {
        return std.math.pi * tube.diameter * tube.diameter / 4;
    }
};

/// a peça que um ajuste muda
pub const Piece = union(enum) { box: BoxPart, tube: TubePart };

/// um ajuste do usuário numa peça: as faces que ele mexeu (as outras ficam como a regra pôs), ou tirar a peça. Um
/// ajuste em `.box = .bloco` põe uma caixa nova, com as faces dadas
pub const Edit = struct {
    piece: Piece,
    remove: bool = false,
    front: ?f64 = null,
    back: ?f64 = null,
    top: ?f64 = null,
    bottom: ?f64 = null,
    width: ?f64 = null,
    start: ?[2]f64 = null,
    finish: ?[2]f64 = null,
    diameter: ?f64 = null,
};

/// o que não fecha nas distâncias
pub const Problem = enum {
    /// o motor ficou atrás da frente da carga
    motor_atras_da_carga,
    /// o x_CG fora da corda da asa principal (num tandem o CG fica entre as asas: não conta)
    cg_fora_da_asa,
    /// a superfície de trás na frente da carga
    eh_na_frente,
    /// a regra baixou o motor que Desempenho pôs
    motor_abaixo_do_pedido,
    /// sem sótão, o motor foi para a frente da carga, longe de onde Desempenho o pôs
    motor_fora_do_lugar,
    /// uma superfície não encosta em nenhuma peça
    superficie_solta,
    /// a lista não tem asa
    sem_asa,
};

/// a fuselagem montada
pub const Fuselage = struct {
    shape: Shape = .carga_e_sotao,
    boxes: [8]Box = undefined,
    box_count: usize = 0,
    tubes: [6]Tube = undefined,
    tube_count: usize = 0,
    /// o eixo do motor (x, z)
    motor: [2]f64,
    /// a altura do pescoço (0: sem pescoço)
    neck: f64,
    ground_z: f64,
    /// onde as pernas do trem se prendem (o fundo da fuselagem, ou a asa)
    gear_top_z: f64 = 0,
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

    fn addBox(fuselage: *Fuselage, item: ?Box) void {
        const value = item orelse return;
        if (fuselage.box_count == fuselage.boxes.len) return;
        fuselage.boxes[fuselage.box_count] = value;
        fuselage.box_count += 1;
    }

    fn addTube(fuselage: *Fuselage, item: ?Tube) void {
        const value = item orelse return;
        if (fuselage.tube_count == fuselage.tubes.len) return;
        fuselage.tubes[fuselage.tube_count] = value;
        fuselage.tube_count += 1;
    }
};

/// a caixa com os ajustes do usuário; null se ele a tirou
fn editedBox(item: Box, edits: []const Edit) ?Box {
    var result = item;
    for (edits) |edit| {
        if (edit.piece != .box or edit.piece.box != item.part) continue;
        if (edit.remove) return null;
        if (edit.front) |value| result.front = value;
        if (edit.back) |value| result.back = value;
        if (edit.top) |value| result.top = value;
        if (edit.bottom) |value| result.bottom = value;
        if (edit.width) |value| result.width = value;
    }
    return result;
}

/// o tubo com os ajustes do usuário; null se ele o tirou
fn editedTube(item: Tube, edits: []const Edit) ?Tube {
    var result = item;
    for (edits) |edit| {
        if (edit.piece != .tube or edit.piece.tube != item.part) continue;
        if (edit.remove) return null;
        if (edit.start) |value| result.start = value;
        if (edit.finish) |value| result.finish = value;
        if (edit.diameter) |value| result.diameter = value;
    }
    return result;
}

/// se o usuário tirou a peça
fn removed(piece: Piece, edits: []const Edit) bool {
    for (edits) |edit| if (std.meta.eql(edit.piece, piece) and edit.remove) return true;
    return false;
}

/// monta a fuselagem pelas regras, peça por peça, na ordem em que uma depende da outra, com os ajustes do usuário
/// entrando logo depois de cada peça. Carga zerada é avião sem caixa de carga; sem carga e sem sótão, não há
/// fuselagem
pub fn build(distances: Distances, rules: Rules, edits: []const Edit) Fuselage {
    const load_length, const load_width, const load_height = distances.load;
    const electric_width, const electric_height = .{ distances.electric[1], distances.electric[2] };
    var fuselage: Fuselage = .{ .motor = undefined, .neck = 0, .ground_z = 0, .nose_wheel_x = 0, .main_wheels_x = 0 };
    const wing: Surface = distances.mainWing() orelse blk: {
        fuselage.problems.insert(.sem_asa);
        break :blk .{ .role = .asa, .le_x = distances.cg_x, .chord = 0, .z = 0, .span = 0 };
    };
    const has_load = load_length > 0 and load_width > 0 and load_height > 0 and !removed(.{ .box = .carga }, edits);
    const has_electric = distances.electric[0] > 0 and electric_width > 0 and electric_height > 0;

    // a carga: centrada no x_CG
    const mount_front = distances.motor_x - rules.motor_mount;
    const load_front = if (rules.load_at_cg) distances.cg_x + load_length / 2 else mount_front;
    // o sótão só existe se pedido, ou (auto) se o motor fica longe da frente da carga; sem carga, ele leva a
    // elétrica até a asa
    const has_loft = !removed(.{ .box = .@"sótão" }, edits) and switch (rules.loft) {
        .sempre => true,
        .nunca => false,
        .auto => if (has_load) mount_front - load_front > rules.loft_gap else has_electric,
    };
    fuselage.shape = if (has_load and has_loft) .carga_e_sotao else if (has_load) .so_carga else if (has_loft) .so_sotao else .sem_fuselagem;

    // o sótão: a asa principal passa por ele, a frente presa no motor, a elétrica dentro; sem carga, vai até o
    // fim da asa. A traseira acompanha a da carga (logo abaixo)
    const loft_height = electric_height + 2 * rules.wall;
    const loft_middle_rule = wing.z - rules.wing_below_middle;
    var loft: Box = .{ .part = .@"sótão", .front = mount_front, .back = wing.trailingX(), .top = loft_middle_rule - loft_height / 2, .bottom = loft_middle_rule + loft_height / 2, .width = @max(electric_width + 2 * rules.wall, load_width - 0.01), .section = rules.section, .bottom_ratio = if (rules.section == .trapezio) rules.trapezoid_ratio else 1 };
    if (has_loft) loft = editedBox(loft, edits).?;
    const loft_middle = (loft.top + loft.bottom) / 2;
    // a carga entra no sótão por baixo; sem sótão, a asa passa pelo topo dela
    const load_top = if (has_loft) loft.bottom - rules.fit else wing.z - rules.wing_below_middle;
    var load: Box = .{ .part = .carga, .front = load_front, .back = load_front - load_length, .top = load_top, .bottom = load_top + load_height, .width = load_width, .section = rules.section, .bottom_ratio = if (rules.section == .trapezio) rules.trapezoid_ratio else 1 };
    if (has_load) {
        load = editedBox(load, edits).?;
        fuselage.addBox(load);
        if (!loftBackEdited(edits)) loft.back = load.back;
    }
    if (has_loft) fuselage.addBox(loft);

    // onde o motor e a cauda se prendem: no sótão, na frente da carga, ou na asa
    const mount_middle = if (has_loft) loft_middle else if (has_load) load.center()[1] else wing.z;
    const mount_top = if (has_loft) loft.top else if (has_load) load.top else wing.z;
    const motor_x = if (has_loft or !has_load) distances.motor_x else load.front + rules.motor_mount;
    const bottom = if (has_load) load.bottom else if (has_loft) loft.bottom else wing.z;
    const body_back = if (has_load) load.back else if (has_loft) loft.back else wing.le_x;

    // a cauda: entra atrás da carga (ou do sótão, ou na asa) e vai até a bucha da superfície mais de trás; asa
    // voadora não tem cauda
    if (distances.tailTarget(body_back)) |target| {
        const tail_front = if (has_load or has_loft) body_back + rules.tail_fit else wing.le_x - rules.tail_on_wing * wing.chord;
        const tail_back = target.le_x + rules.tail_before_htail;
        const tail_top = target.z + rules.tail_below_htail;
        if (rules.tail == .placa and has_load) {
            const plate_bottom = if (has_loft) loft.bottom - rules.plate_above_loft_bottom else load.top + rules.plate_above_loft_bottom;
            fuselage.addBox(editedBox(.{ .part = .placa_da_cauda, .front = tail_front, .back = tail_back, .top = tail_top, .bottom = plate_bottom, .width = rules.plate_width }, edits));
        } else if (rules.tail_booms >= 2) {
            // duas vigas: saem da asa, uma de cada lado, e vão até a superfície de trás
            const boom_front = wing.le_x - rules.tail_on_wing * wing.chord;
            for ([_]f64{ -1, 1 }) |side| {
                const y = side * rules.boom_spacing / 2;
                fuselage.addTube(editedTube(.{ .part = .cauda, .start = .{ boom_front, wing.z }, .finish = .{ tail_back, tail_top }, .diameter = rules.tail_tube_diameter, .y = y }, edits));
                fuselage.addTube(editedTube(.{ .part = .bucha, .start = .{ tail_back, tail_top }, .finish = .{ tail_back, target.z }, .diameter = rules.tail_tube_diameter / 2, .y = y }, edits));
            }
        } else fuselage.addTube(editedTube(.{ .part = .cauda, .start = .{ tail_front, mount_middle }, .finish = .{ tail_back, tail_top }, .diameter = rules.tail_tube_diameter }, edits));
        if (rules.tail_booms < 2 or rules.tail == .placa) fuselage.addTube(editedTube(.{ .part = .bucha, .start = .{ tail_back, tail_top }, .finish = .{ tail_back, target.z }, .diameter = rules.tail_tube_diameter / 2 }, edits));
        if (has_load and target.le_x >= load.back) fuselage.problems.insert(.eh_na_frente);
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
        const neck_x = (if (has_loft or has_load) motor_x - rules.motor_mount else wing.le_x) + rules.neck_diameter / 2;
        fuselage.addTube(editedTube(.{ .part = .@"pescoço", .start = .{ neck_x, mount_top }, .finish = .{ neck_x, motor_z }, .diameter = rules.neck_diameter }, edits));
    }
    // sem fuselagem, o motor fica num suporte que sai do bordo de ataque da asa (ou do pescoço) até a bucha dele
    if (fuselage.shape == .sem_fuselagem and motor_x - rules.motor_mount > wing.le_x) {
        const root_x = wing.le_x + (if (fuselage.neck > 1e-9) rules.neck_diameter / 2 else 0);
        fuselage.addTube(editedTube(.{ .part = .suporte, .start = .{ root_x, motor_z }, .finish = .{ motor_x - rules.motor_mount, motor_z }, .diameter = rules.neck_diameter }, edits));
    }

    // os blocos que o usuário desenhou
    for (edits) |edit| {
        if (edit.piece != .box or edit.piece.box != .bloco or edit.remove) continue;
        fuselage.addBox(.{ .part = .bloco, .front = edit.front orelse 0, .back = edit.back orelse 0, .top = edit.top orelse 0, .bottom = edit.bottom orelse 0, .width = edit.width orelse 0 });
    }

    // o chão: a hélice não bate e há perna embaixo de tudo
    var lowest = bottom;
    for (fuselage.boxes[0..fuselage.box_count]) |item| lowest = @max(lowest, item.bottom);
    fuselage.gear_top_z = lowest;
    fuselage.ground_z = @max(lowest + rules.leg_min, motor_z + radius + rules.propeller_clearance);

    // o trem: a roda do nariz na frente (da carga, do sótão ou da asa); as principais onde o nariz leva a fração
    // pedida do peso, fração = (x_CG − x_principal) / (x_nariz − x_principal)
    const nose_front = if (has_load) load.front else if (has_loft) loft.front else wing.le_x;
    // sem fuselagem, a perna do nariz fica embaixo da asa, não na frente dela
    fuselage.nose_wheel_x = if (has_load or has_loft) nose_front + rules.nose_wheel_ahead else nose_front - rules.nose_wheel_ahead;
    fuselage.main_wheels_x = (distances.cg_x - rules.nose_load * fuselage.nose_wheel_x) / (1 - rules.nose_load);

    if (has_load and has_loft and loft.front < load.front) fuselage.problems.insert(.motor_atras_da_carga);
    if (@abs(motor_x - distances.motor_x) > rules.loft_gap) fuselage.problems.insert(.motor_fora_do_lugar);
    const wings = countRole(distances.surfaces, .asa);
    if (wings == 1 and !(wing.trailingX() < distances.cg_x and distances.cg_x < wing.le_x)) fuselage.problems.insert(.cg_fora_da_asa);
    if (distances.motor_z < motor_z - 1e-9) fuselage.problems.insert(.motor_abaixo_do_pedido);
    for (distances.surfaces) |surface| if (!touches(fuselage, distances.surfaces, surface, wing)) fuselage.problems.insert(.superficie_solta);
    return fuselage;
}

fn loftBackEdited(edits: []const Edit) bool {
    for (edits) |edit| if (edit.piece == .box and edit.piece.box == .@"sótão" and edit.back != null) return true;
    return false;
}

fn anyControl(surfaces: []const Surface) bool {
    for (surfaces) |surface| if (surface.control_fraction > 0) return true;
    return false;
}

fn countRole(surfaces: []const Surface, role: SurfaceRole) usize {
    var count: usize = 0;
    for (surfaces) |surface| count += @intFromBool(surface.role == role);
    return count;
}

/// se a raiz da superfície encosta numa peça (pela faixa de x): a asa principal sempre encosta, é nela que tudo se
/// prende quando não há fuselagem; uma superfície fora do meio (EV na ponta) tem que ficar em cima de outra
fn touches(fuselage: Fuselage, surfaces: []const Surface, surface: Surface, wing: Surface) bool {
    if (std.meta.eql(surface, wing)) return true;
    const front = surface.le_x;
    const back = surface.trailingX();
    if (surface.y != 0) {
        for (surfaces) |other| {
            const chord = other.chordAt(surface.y) orelse continue;
            if (back < chord[0] and front > chord[1]) return true;
        }
        return false;
    }
    for (fuselage.boxes[0..fuselage.box_count]) |item| if (back <= item.front and front >= item.back) return true;
    for (fuselage.tubes[0..fuselage.tube_count]) |item| {
        const tube_front = @max(item.start[0], item.finish[0]) + item.diameter;
        const tube_back = @min(item.start[0], item.finish[0]) - item.diameter;
        if (back <= tube_front and front >= tube_back) return true;
    }
    return false;
}

/// o texto curto de um problema
pub fn describe(problem: Problem) []const u8 {
    return switch (problem) {
        .motor_atras_da_carga => "motor atrás da carga",
        .cg_fora_da_asa => "CG fora da asa",
        .eh_na_frente => "cauda na frente da carga",
        .motor_abaixo_do_pedido => "motor abaixo do pedido",
        .motor_fora_do_lugar => "motor fora do lugar",
        .superficie_solta => "superfície solta",
        .sem_asa => "sem asa",
    };
}

/// o tamanho do motor e a bitola do trem, só para o desenho
pub const Drawing = struct {
    motor_length: f64 = 0.045,
    motor_diameter: f64 = 0.05,
    wheel_track: f64 = 0.38,
    wheel_diameter: f64 = 0.06,
};

const colors = .{ .carga = "#2b6cb0", .loft = "#dd8a1e", .plate = "#4a5568", .block = "#d53f8c", .tube = "#1a202c", .wing = "#2f855a", .htail = "#68d391", .vtail = "#805ad5", .canard = "#319795", .motor = "#c53030", .ground = "#718096", .leg = "#a0aec0", .control = "#0bc5ea" };

fn surfaceColor(role: SurfaceRole) []const u8 {
    return switch (role) {
        .asa => colors.wing,
        .eh => colors.htail,
        .ev => colors.vtail,
        .canard => colors.canard,
    };
}

fn boxColor(part: BoxPart) []const u8 {
    return switch (part) {
        .carga => colors.carga,
        .@"sótão" => colors.loft,
        .placa_da_cauda => colors.plate,
        .bloco => colors.block,
    };
}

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

/// uma superfície numa vista: a planta de cima (a EV é uma linha), o perfil de lado (a EV é a planta), a envergadura
/// de frente
fn drawSurface(writer: *std.Io.Writer, view: View, surface: Surface) !void {
    const color = surfaceColor(surface.role);
    const tip = surface.tipChord();
    const half = surface.span / 2;
    const le = surface.le_x;
    const root_back = surface.trailingX();
    if (surface.role == .ev) {
        const top_z = surface.z - surface.span;
        switch (view.vertical) {
            1 => try view.line(writer, .{ le, surface.y, 0 }, .{ root_back, surface.y, 0 }, color, 4),
            else => if (view.horizontal == 0)
                try view.polygon(writer, &.{ .{ le, 0, surface.z }, .{ root_back, 0, surface.z }, .{ root_back, 0, top_z }, .{ root_back + tip, 0, top_z } }, color, 0.8)
            else
                try view.line(writer, .{ 0, surface.y, surface.z }, .{ 0, surface.y, top_z }, color, 4),
        }
        return;
    }
    switch (view.vertical) {
        1 => {
            const tip_le = le - surface.sweep_x;
            try view.polygon(writer, &.{ .{ le, 0, 0 }, .{ tip_le, half, 0 }, .{ tip_le - tip, half, 0 }, .{ root_back, 0, 0 }, .{ tip_le - tip, -half, 0 }, .{ tip_le, -half, 0 } }, color, if (surface.role == .asa) 0.35 else 0.7);
            // o comando no bordo de fuga, de cada lado
            const fraction = surface.control_fraction;
            if (fraction > 0) for ([_]f64{ -1, 1 }) |side| try view.polygon(writer, &.{ .{ root_back + fraction * surface.chord, 0, 0 }, .{ tip_le - tip + fraction * tip, side * half, 0 }, .{ tip_le - tip, side * half, 0 }, .{ root_back, 0, 0 } }, colors.control, 0.8);
        },
        else => if (view.horizontal == 0)
            try view.line(writer, .{ le, 0, surface.z }, .{ root_back, 0, surface.z }, color, if (surface.role == .asa) 7 else 5)
        else
            try view.line(writer, .{ 0, -half, surface.z }, .{ 0, half, surface.z }, color, if (surface.role == .asa) 6 else 4),
    }
}

/// uma caixa numa vista: de frente aparece a seção (reta, trapézio ou arredondada); arredondada, os cantos são
/// redondos também de lado e de cima
fn drawBox(writer: *std.Io.Writer, view: View, item: Box) !void {
    const color = boxColor(item.part);
    const half = item.width / 2;
    if (view.horizontal == 1) switch (item.section) {
        .reta => {},
        .trapezio => return view.polygon(writer, &.{ .{ 0, -half, item.top }, .{ 0, half, item.top }, .{ 0, half * item.bottom_ratio, item.bottom }, .{ 0, -half * item.bottom_ratio, item.bottom } }, color, 0.85),
        .redonda => {
            const center = view.at(.{ 0, 0, (item.top + item.bottom) / 2 });
            return writer.print("<ellipse cx=\"{d:.1}\" cy=\"{d:.1}\" rx=\"{d:.1}\" ry=\"{d:.1}\" fill=\"{s}\" fill-opacity=\"0.85\"/>\n", .{ center[0], center[1], half * view.scale, item.height() / 2 * view.scale, color });
        },
    };
    if (item.section == .redonda) {
        const a = view.at(.{ item.front, -half, item.top });
        const b = view.at(.{ item.back, half, item.bottom });
        const width = @abs(a[0] - b[0]);
        const height = @abs(a[1] - b[1]);
        return writer.print("<rect x=\"{d:.1}\" y=\"{d:.1}\" width=\"{d:.1}\" height=\"{d:.1}\" rx=\"{d:.1}\" fill=\"{s}\" fill-opacity=\"0.85\"/>\n", .{ @min(a[0], b[0]), @min(a[1], b[1]), width, height, @min(width, height) / 2, color });
    }
    try view.rect(writer, .{ item.front, -half, item.top }, .{ item.back, half, item.bottom }, color, 0.85);
}

/// as peças de um avião desenhadas numa vista: fuselagem, superfícies, motor, hélice, chão e rodas
fn drawView(writer: *std.Io.Writer, view: View, fuselage: Fuselage, distances: Distances, drawing: Drawing) !void {
    const radius = distances.propeller_diameter / 2;
    // o chão, do tamanho do avião
    const size = extent(distances);
    if (view.vertical == 2) try view.line(writer, .{ distances.motor_x + 0.05, -size.half_span - 0.05, fuselage.ground_z }, .{ size.rearmost - 0.05, size.half_span + 0.05, fuselage.ground_z }, colors.ground, 1.5);
    for (fuselage.boxes[0..fuselage.box_count]) |item| try drawBox(writer, view, item);
    for (fuselage.tubes[0..fuselage.tube_count]) |item| {
        const from = [3]f64{ item.start[0], item.y, item.start[1] };
        const to = [3]f64{ item.finish[0], item.y, item.finish[1] };
        if (view.horizontal == 1) {
            try view.circle(writer, to, item.diameter / 2, colors.tube, 1); // de frente, o tubo é um círculo
        } else try view.line(writer, from, to, colors.tube, item.diameter * view.scale);
    }
    for (distances.surfaces) |surface| try drawSurface(writer, view, surface);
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
    if (view.vertical == 2) {
        const wheel = drawing.wheel_diameter / 2;
        // as pernas: de cada roda até onde o trem se prende; as principais abrem para os lados
        const axle = fuselage.ground_z - wheel;
        if (view.horizontal == 0) {
            for ([_]f64{ fuselage.nose_wheel_x, fuselage.main_wheels_x }) |x| {
                const top = legTop(fuselage, distances, x);
                try view.line(writer, .{ x, 0, axle }, .{ top[0], 0, top[1] }, colors.leg, 4);
                try view.circle(writer, .{ x, 0, axle }, wheel, "#1a202c", 1);
            }
        } else for ([_]f64{ -drawing.wheel_track / 2, 0, drawing.wheel_track / 2 }) |y| {
            try view.line(writer, .{ 0, y, axle }, .{ 0, y * 0.15, legTop(fuselage, distances, fuselage.main_wheels_x)[1] }, colors.leg, 4);
            try view.circle(writer, .{ 0, y, axle }, wheel, "#1a202c", 1);
        }
    }
}

/// onde a perna de uma roda em `x` se prende (x, z): no fundo da peça mais baixa que passa sobre ela; sem nenhuma,
/// no canto de baixo da peça mais perto (a perna vai inclinada), ou na asa
fn legTop(fuselage: Fuselage, distances: Distances, x: f64) [2]f64 {
    var best: ?[2]f64 = null;
    for (fuselage.boxes[0..fuselage.box_count]) |item| {
        if (x > item.front or x < item.back) continue;
        if (best == null or item.bottom > best.?[1]) best = .{ x, item.bottom };
    }
    if (best) |found| return found;
    var nearest: ?[2]f64 = null;
    var distance: f64 = std.math.inf(f64);
    for (fuselage.boxes[0..fuselage.box_count]) |item| for ([_]f64{ item.front, item.back }) |corner| {
        if (@abs(corner - x) < distance) {
            distance = @abs(corner - x);
            nearest = .{ corner, item.bottom };
        }
    };
    if (nearest) |found| return found;
    const wing = distances.mainWing() orelse return .{ x, fuselage.gear_top_z };
    return .{ std.math.clamp(x, wing.trailingX(), wing.le_x), wing.z };
}

/// a maior meia envergadura e o z mais alto das superfícies, para o tamanho do desenho
fn extent(distances: Distances) struct { half_span: f64, highest: f64, rearmost: f64 } {
    var half_span: f64 = 0.1;
    var highest: f64 = 0;
    var rearmost: f64 = 0;
    for (distances.surfaces) |surface| {
        if (surface.role != .ev) half_span = @max(half_span, surface.span / 2);
        highest = @min(highest, if (surface.role == .ev) surface.z - surface.span else surface.z);
        rearmost = @min(rearmost, surface.trailingX());
    }
    return .{ .half_span = half_span, .highest = highest, .rearmost = rearmost };
}

/// o desenho em SVG: de lado, de cima e de frente, com a fuselagem, as superfícies, o motor e a hélice, o chão e as
/// rodas; a legenda é cor e nome, só do que aparece
pub fn writeSvg(writer: *std.Io.Writer, fuselage: Fuselage, distances: Distances, drawing: Drawing) !void {
    const size = extent(distances);
    const nose = 40 + (distances.motor_x + 0.06) * 1.0;
    const length = distances.motor_x + 0.06 - size.rearmost + 0.05;
    const scale = @min(420.0, 760.0 / length); // px por metro
    const highest = @min(size.highest, fuselage.motor[1] - distances.propeller_diameter / 2);
    const side_y = 80 + (-highest + 0.03) * scale;
    const side: View = .{ .origin = .{ 40 + nose * scale - 40 * scale + 40, side_y }, .scale = scale, .horizontal = 0, .vertical = 2, .flip = -1 };
    const side_x = 40 + (distances.motor_x + 0.06) * scale;
    const side_view: View = .{ .origin = .{ side_x, side.origin[1] }, .scale = scale, .horizontal = 0, .vertical = 2, .flip = -1 };
    const top: View = .{ .origin = .{ side_x, side_y + (fuselage.ground_z + 0.03) * scale + 50 + size.half_span * scale }, .scale = scale, .horizontal = 0, .vertical = 1, .flip = -1 };
    const front_scale = @min(scale, 560.0 / (2 * size.half_span));
    const front: View = .{ .origin = .{ 1170, side_y }, .scale = front_scale, .horizontal = 1, .vertical = 2, .flip = 1 };
    const height = top.origin[1] + size.half_span * scale + 30;
    try writer.print("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1500\" height=\"{d:.0}\" font-family=\"sans-serif\">\n<rect width=\"100%\" height=\"100%\" fill=\"white\"/>\n", .{height});
    try writer.writeAll("<text x=\"20\" y=\"32\" font-size=\"22\" font-weight=\"bold\">Fuselagem</text>\n");
    // a legenda: só o que aparece
    var legend_x: f64 = 170;
    const Entry = struct { name: []const u8, color: []const u8, shown: bool };
    const entries = [_]Entry{
        .{ .name = "carga", .color = colors.carga, .shown = fuselage.box(.carga) != null },
        .{ .name = "sótão", .color = colors.loft, .shown = fuselage.box(.@"sótão") != null },
        .{ .name = "placa", .color = colors.plate, .shown = fuselage.box(.placa_da_cauda) != null },
        .{ .name = "bloco", .color = colors.block, .shown = fuselage.box(.bloco) != null },
        .{ .name = "tubos", .color = colors.tube, .shown = fuselage.tube_count > 0 },
        .{ .name = "asa", .color = colors.wing, .shown = countRole(distances.surfaces, .asa) > 0 },
        .{ .name = "EH", .color = colors.htail, .shown = countRole(distances.surfaces, .eh) > 0 },
        .{ .name = "EV", .color = colors.vtail, .shown = countRole(distances.surfaces, .ev) > 0 },
        .{ .name = "canard", .color = colors.canard, .shown = countRole(distances.surfaces, .canard) > 0 },
        .{ .name = "comando", .color = colors.control, .shown = anyControl(distances.surfaces) },
        .{ .name = "motor", .color = colors.motor, .shown = true },
        .{ .name = "trem", .color = colors.leg, .shown = true },
        .{ .name = "chão", .color = colors.ground, .shown = true },
    };
    for (entries) |entry| {
        if (!entry.shown) continue;
        try writer.print("<rect x=\"{d:.0}\" y=\"19\" width=\"15\" height=\"15\" fill=\"{s}\"/><text x=\"{d:.0}\" y=\"32\" font-size=\"15\">{s}</text>\n", .{ legend_x, entry.color, legend_x + 20, entry.name });
        legend_x += 34 + 9 * @as(f64, @floatFromInt(entry.name.len));
    }
    inline for (.{ .{ side_view, "de lado", 20.0, 66.0 }, .{ top, "de cima", 20.0, -1.0 }, .{ front, "de frente", 1110.0, 66.0 } }) |entry| {
        try drawView(writer, entry[0], fuselage, distances, drawing);
        const label_y = if (entry[3] < 0) entry[0].origin[1] - size.half_span * scale - 12 else entry[3];
        try writer.print("<text x=\"{d:.0}\" y=\"{d:.0}\" font-size=\"15\" fill=\"#4a5568\">{s}</text>\n", .{ entry[2], label_y, entry[1] });
    }
    try writer.writeAll("</svg>\n");
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

/// um avião convencional de exemplo: asa alta de 0,30 m de corda, EH e EV a 0,9 m atrás, hélice de 14 pol
const conventional = [_]Surface{
    .{ .role = .asa, .le_x = 0.10, .chord = 0.30, .z = -0.08, .span = 1.8 },
    .{ .role = .eh, .le_x = -0.80, .chord = 0.12, .z = -0.30, .span = 0.5 },
    .{ .role = .ev, .le_x = -0.80, .chord = 0.12, .tip_chord = 0.07, .z = -0.30, .span = 0.25 },
};
const example: Distances = .{
    .surfaces = &conventional,
    .motor_x = 0.30,
    .motor_z = 0.0,
    .propeller_diameter = 14 * 0.0254,
    .cg_x = 0.01,
    .load = .{ 0.25, 0.12, 0.18 },
    .electric = .{ 0.15, 0.09, 0.04 },
};

/// um avião pequeno: a carga curta e o motor logo na frente dela
const small_surfaces = [_]Surface{
    .{ .role = .asa, .le_x = 0.10, .chord = 0.20, .z = -0.05, .span = 1.0 },
    .{ .role = .eh, .le_x = -0.55, .chord = 0.08, .z = -0.15, .span = 0.3 },
    .{ .role = .ev, .le_x = -0.55, .chord = 0.08, .tip_chord = 0.05, .z = -0.15, .span = 0.13 },
};
const small: Distances = .{
    .surfaces = &small_surfaces,
    .motor_x = 0.13 + 0.054,
    .motor_z = 0.0,
    .propeller_diameter = 10 * 0.0254,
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

/// asa voadora: uma asa só, enflechada, com elevon e sem EV
const flying_surfaces = [_]Surface{
    .{ .role = .asa, .le_x = 0.20, .chord = 0.45, .tip_chord = 0.18, .z = -0.06, .span = 1.6, .sweep_x = 0.25, .control_fraction = 0.25 },
};
const flying: Distances = .{
    .surfaces = &flying_surfaces,
    .motor_x = 0.30,
    .motor_z = 0.0,
    .propeller_diameter = 12 * 0.0254,
    .cg_x = 0.05,
    .load = .{ 0.22, 0.10, 0.10 },
    .electric = .{ 0.12, 0.07, 0.035 },
};

/// tandem: duas asas, o CG entre elas, sem EH
const tandem_surfaces = [_]Surface{
    .{ .role = .asa, .le_x = 0.15, .chord = 0.22, .z = -0.08, .span = 1.4 },
    .{ .role = .asa, .le_x = -0.60, .chord = 0.22, .z = -0.25, .span = 1.4 },
    .{ .role = .ev, .le_x = -0.62, .chord = 0.14, .tip_chord = 0.08, .z = -0.25, .span = 0.22 },
};
const tandem: Distances = .{
    .surfaces = &tandem_surfaces,
    .motor_x = 0.35,
    .motor_z = 0.0,
    .propeller_diameter = 14 * 0.0254,
    .cg_x = -0.15,
    .load = .{ 0.25, 0.12, 0.16 },
    .electric = .{ 0.15, 0.09, 0.04 },
};

test "fuselagem procedural: a carga no x_CG, o sótão preso no motor, a carga encaixada nele" {
    const fuselage = build(example, .{}, &.{});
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
    const fuselage = build(example, .{}, &.{});
    const tail = fuselage.tube(.cauda).?;
    // do engaste (60 mm na frente da traseira da carga) até 8,6 mm antes da EH, 20 mm abaixo dela
    try testing.expectApproxEqAbs(fuselage.box(.carga).?.back + 0.060, tail.start[0], 1e-12);
    try testing.expectApproxEqAbs(-0.80 + 0.0086, tail.finish[0], 1e-12);
    try testing.expectApproxEqAbs(-0.30 + 0.020, tail.finish[1], 1e-12);
    // a seção é um círculo: π·0,016²/4, não 0,016²
    try testing.expectApproxEqAbs(std.math.pi * 0.016 * 0.016 / 4.0, tail.sectionArea(), 1e-15);
    try testing.expectEqual(null, fuselage.box(.placa_da_cauda));
    const plated = build(example, .{ .tail = .placa }, &.{});
    try testing.expectEqual(null, plated.tube(.cauda));
    try testing.expectApproxEqAbs(0.021, plated.box(.placa_da_cauda).?.width, 1e-12);
}

test "fuselagem procedural: o chão fica abaixo da hélice e as rodas dão 16 % do peso ao nariz" {
    const fuselage = build(example, .{}, &.{});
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
    const raised = build(big, .{}, &.{});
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
    high.motor_z = build(example, .{}, &.{}).motor[1] - 0.06;
    try testing.expectApproxEqAbs(0.06, build(high, .{}, &.{}).neck, 1e-12);
}

test "fuselagem procedural: o que não fecha vira problema" {
    var wrong = example;
    wrong.cg_x = 0.5;
    try testing.expect(build(wrong, .{}, &.{}).problems.contains(.cg_fora_da_asa));
    // um canard muito na frente do nariz não encosta em nada
    const loose = conventional ++ [_]Surface{.{ .role = .canard, .le_x = 0.9, .chord = 0.1, .z = -0.1, .span = 0.4 }};
    wrong = example;
    wrong.surfaces = &loose;
    try testing.expect(build(wrong, .{}, &.{}).problems.contains(.superficie_solta));
    wrong.surfaces = conventional[1..];
    try testing.expect(build(wrong, .{}, &.{}).problems.contains(.sem_asa));
}

test "fuselagem procedural: avião pequeno vai sem sótão, e sem carga e sem elétrica não há fuselagem" {
    const little = build(small, .{}, &.{});
    try testing.expectEqual(.so_carga, little.shape);
    try testing.expectEqual(null, little.box(.@"sótão"));
    // o motor fica na frente da carga, a asa passa pelo topo dela
    const load = little.box(.carga).?;
    try testing.expectApproxEqAbs(load.front + 0.054, little.motor[0], 1e-12);
    try testing.expectApproxEqAbs(-0.05 - 0.0098, load.top, 1e-12);
    try testing.expect(little.problems.count() == 0);
    try testing.expectEqual(.carga_e_sotao, build(small, .{ .loft = .sempre }, &.{}).shape);
    try testing.expectEqual(.carga_e_sotao, build(example, .{}, &.{}).shape);

    const nothing = build(bare, .{}, &.{});
    try testing.expectEqual(.sem_fuselagem, nothing.shape);
    try testing.expectEqual(0, nothing.box_count);
    // a cauda sai do meio da corda da asa, o motor fica onde Desempenho pôs, num suporte até a bucha
    try testing.expectApproxEqAbs(0.10 - 0.5 * 0.20, nothing.tube(.cauda).?.start[0], 1e-12);
    try testing.expectApproxEqAbs(small.motor_x, nothing.motor[0], 1e-12);
    try testing.expectApproxEqAbs(small.motor_x - 0.054, nothing.tube(.suporte).?.finish[0], 1e-12);
    try testing.expect(nothing.problems.count() == 0);
    // só a elétrica: um sótão sozinho até o fim da asa
    var pod = bare;
    pod.electric = small.electric;
    const alone = build(pod, .{}, &.{});
    try testing.expectEqual(.so_sotao, alone.shape);
    try testing.expectApproxEqAbs(0.10 - 0.20, alone.box(.@"sótão").?.back, 1e-12);
}

test "fuselagem procedural: asa voadora não tem cauda, e no tandem a cauda vai até a asa de trás" {
    const wing_only = build(flying, .{}, &.{});
    try testing.expectEqual(null, wing_only.tube(.cauda));
    try testing.expect(wing_only.problems.count() == 0);
    // uma EV na ponta encosta na asa enflechada; sem o enflechamento, a ponta fica na frente dela e ela fica solta
    var fins = [_]Surface{ flying_surfaces[0], .{ .role = .ev, .le_x = -0.05, .chord = 0.18, .z = -0.06, .span = 0.15, .y = 0.8 } };
    var finned = flying;
    finned.surfaces = &fins;
    try testing.expect(!build(finned, .{}, &.{}).problems.contains(.superficie_solta));
    fins[0].sweep_x = 0;
    try testing.expect(build(finned, .{}, &.{}).problems.contains(.superficie_solta));
    const pair = build(tandem, .{}, &.{});
    // o sótão passa pela asa da frente; a cauda acaba 8,6 mm antes da EV, que fica na asa de trás, 20 mm abaixo dela
    try testing.expectApproxEqAbs(-0.08 - 0.0098, pair.box(.@"sótão").?.center()[1], 1e-12);
    try testing.expectApproxEqAbs(-0.62 + 0.0086, pair.tube(.cauda).?.finish[0], 1e-12);
    try testing.expectApproxEqAbs(-0.25 + 0.020, pair.tube(.cauda).?.finish[1], 1e-12);
    // o CG entre as asas não é problema no tandem
    try testing.expect(pair.problems.count() == 0);
}

/// duas vigas: a mesma asa do convencional, a EH entre as vigas e uma EV em cima de cada viga (cauda em H)
const twin_surfaces = [_]Surface{
    conventional[0],
    .{ .role = .eh, .le_x = -0.80, .chord = 0.12, .z = -0.12, .span = 0.40 },
    .{ .role = .ev, .le_x = -0.80, .chord = 0.12, .tip_chord = 0.08, .z = -0.12, .span = 0.20, .y = 0.15 },
    .{ .role = .ev, .le_x = -0.80, .chord = 0.12, .tip_chord = 0.08, .z = -0.12, .span = 0.20, .y = -0.15 },
};

test "fuselagem procedural: duas vigas de cauda saem da asa, e a caixa pode ser trapézio ou arredondada" {
    var twin = example;
    twin.surfaces = &twin_surfaces;
    const booms = build(twin, .{ .tail_booms = 2 }, &.{});
    var count: usize = 0;
    for (booms.tubes[0..booms.tube_count]) |item| {
        if (item.part != .cauda) continue;
        count += 1;
        try testing.expectApproxEqAbs(0.15, @abs(item.y), 1e-12);
        try testing.expectApproxEqAbs(0.10 - 0.5 * 0.30, item.start[0], 1e-12);
    }
    try testing.expectEqual(2, count);
    try testing.expect(booms.problems.count() == 0);
    const trapezoid = build(example, .{ .section = .trapezio }, &.{});
    try testing.expectApproxEqAbs(0.6, trapezoid.box(.carga).?.bottom_ratio, 1e-12);
    try testing.expectEqual(.redonda, build(example, .{ .section = .redonda }, &.{}).box(.carga).?.section);
}

test "fuselagem procedural: o usuário desenha a fuselagem, e o resto se refaz em volta" {
    // a carga 4 cm mais comprida para trás: o sótão acompanha e a cauda sai da nova traseira
    const rule = build(example, .{}, &.{});
    const longer = rule.box(.carga).?.back - 0.04;
    const drawn = build(example, .{}, &.{.{ .piece = .{ .box = .carga }, .back = longer }});
    try testing.expectApproxEqAbs(longer, drawn.box(.@"sótão").?.back, 1e-12);
    try testing.expectApproxEqAbs(longer + 0.060, drawn.tube(.cauda).?.start[0], 1e-12);
    // o sótão mais alto: a carga desce junto, porque ela entra 40 mm nele
    const raised = build(example, .{}, &.{.{ .piece = .{ .box = .@"sótão" }, .bottom = rule.box(.@"sótão").?.bottom + 0.02 }});
    try testing.expectApproxEqAbs(rule.box(.carga).?.top + 0.02, raised.box(.carga).?.top, 1e-12);
    // tirar o sótão e pôr um bloco desenhado
    const custom = build(example, .{}, &.{
        .{ .piece = .{ .box = .@"sótão" }, .remove = true },
        .{ .piece = .{ .box = .bloco }, .front = 0.25, .back = 0.12, .top = -0.10, .bottom = -0.05, .width = 0.08 },
    });
    try testing.expectEqual(null, custom.box(.@"sótão"));
    try testing.expectApproxEqAbs(0.13, custom.box(.bloco).?.length(), 1e-12);
    // um tubo mais grosso
    const thick = build(example, .{}, &.{.{ .piece = .{ .tube = .cauda }, .diameter = 0.025 }});
    try testing.expectApproxEqAbs(0.025, thick.tube(.cauda).?.diameter, 1e-12);
}

test "fuselagem procedural: o desenho de lado, de cima e de frente, com todas as superfícies (-Dgraficos)" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writeSvg(&out.writer, build(example, .{}, &.{}), example, .{});
    // a asa, a EH e a EV aparecem nas três vistas, mais a legenda
    try testing.expectEqual(4, std.mem.count(u8, out.written(), colors.wing));
    try testing.expectEqual(4, std.mem.count(u8, out.written(), colors.vtail));
    const directory = @import("test_options").plot_dir;
    if (directory.len == 0) return;
    try std.Io.Dir.cwd().createDirPath(testing.io, directory);
    var big = example;
    big.propeller_diameter = 22 * 0.0254;
    var pod = bare;
    pod.electric = small.electric;
    const rule = build(example, .{}, &.{});
    const edits = [_]Edit{
        .{ .piece = .{ .box = .carga }, .back = rule.box(.carga).?.back - 0.08, .bottom = rule.box(.carga).?.bottom - 0.04 },
        .{ .piece = .{ .box = .bloco }, .front = 0.05, .back = -0.12, .top = rule.box(.carga).?.bottom - 0.04, .bottom = rule.box(.carga).?.bottom - 0.01, .width = 0.10 },
    };
    const small_drawing: Drawing = .{ .motor_length = 0.035, .motor_diameter = 0.035, .wheel_track = 0.25, .wheel_diameter = 0.045 };
    var twin = example;
    twin.surfaces = &twin_surfaces;
    const Case = struct { name: []const u8, distances: Distances, edits: []const Edit, drawing: Drawing, rules: Rules = .{} };
    const cases = [_]Case{
        .{ .name = "fuselagem_14pol.svg", .distances = example, .edits = &.{}, .drawing = .{} },
        .{ .name = "fuselagem_22pol.svg", .distances = big, .edits = &.{}, .drawing = .{} },
        .{ .name = "fuselagem_pequeno.svg", .distances = small, .edits = &.{}, .drawing = small_drawing },
        .{ .name = "fuselagem_so_sotao.svg", .distances = pod, .edits = &.{}, .drawing = small_drawing },
        .{ .name = "fuselagem_sem_fuselagem.svg", .distances = bare, .edits = &.{}, .drawing = small_drawing },
        .{ .name = "fuselagem_asa_voadora.svg", .distances = flying, .edits = &.{}, .drawing = .{} },
        .{ .name = "fuselagem_tandem.svg", .distances = tandem, .edits = &.{}, .drawing = .{} },
        .{ .name = "fuselagem_desenhada.svg", .distances = example, .edits = &edits, .drawing = .{} },
        .{ .name = "fuselagem_duas_vigas.svg", .distances = twin, .edits = &.{}, .drawing = .{}, .rules = .{ .tail_booms = 2, .section = .redonda } },
        .{ .name = "fuselagem_trapezio.svg", .distances = example, .edits = &.{}, .drawing = .{}, .rules = .{ .section = .trapezio } },
    };
    for (cases) |case| {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        try writeSvg(&file.writer, build(case.distances, case.rules, case.edits), case.distances, case.drawing);
        var path: [512]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&path, "{s}/{s}", .{ directory, case.name }), .data = file.written() });
    }
}
