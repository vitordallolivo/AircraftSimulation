//! Leitura do arquivo do avião salvo pela GUI (`data/aircraft/*.json`, "meus aviões").
//!
//! O arquivo é `{"formato": ..., "aeronave": {...}}` (ou a aeronave direto). Só os campos que o
//! aerodrive usa são lidos; o resto é ignorado. Depois de ler, `validate` confere tudo o que pode
//! quebrar o desenho e devolve um erro com o nome do componente em `Diag` (nunca trava).
const std = @import("std");
const core = @import("aerosim");
const fz = @import("fuzz.zig");
const aero_file = @import("aero_file.zig");

// ------------------------------------------------------------------ esquema (nomes iguais aos do JSON)
/// seção da superfície; `airfoil` null: o perfil da superfície (entre seções as propriedades são interpoladas)
pub const Section = struct { y: f64 = 0, chord: f64 = 0.3, x_offset: f64 = 0, twist: f64 = 0, airfoil: ?Airfoil = null };

/// alguma seção tem perfil próprio
pub fn mixedAirfoils(s: *const Surface) bool {
    for (s.sections) |q| if (q.airfoil != null) return true;
    return false;
}

pub const Control = struct {
    kind: []const u8 = "aileron",
    color: []const u8 = "",
    span_start: f64 = 0.6,
    span_end: f64 = 1.0,
    chord_frac: f64 = 0.25,
    tau: ?f64 = null, // efetividade; null: perfil fino
    deflection: f64 = 0, // deflexão fixa (flape, flaperon baixado)
    mix: ?[3]f64 = null, // [arfagem, rolagem, guinada]; null: a do tipo (kindGains)
    // o curso do comando (graus, positivos): bordo de fuga para cima e para baixo. null: sem limite na simulação; o
    // AeroDrive usa então o estol da superfície (`features.controlLimit`) como o manche a 100 %
    deflection_up: ?f64 = null,
    deflection_down: ?f64 = null,

    pub fn gains(c: Control) [3]f64 {
        return c.mix orelse kindGains(c.kind);
    }
    /// o que o comando faz, pela mistura (o nome é só nome)
    pub fn role(c: Control) []const u8 {
        const g = c.gains();
        const p = g[0] != 0;
        const r = g[1] != 0;
        const y = g[2] != 0;
        if (p and !r and !y) return "elevator";
        if (!p and r and !y) return "aileron";
        if (!p and !r and y) return "rudder";
        if (p and r and !y) return "elevon";
        if (p and !r and y) return "ruddervator";
        if (!p and !r and !y) return "flap";
        return "mixed";
    }
};

/// a mistura de cada tipo (igual a `KIND_MIX` do aerosim)
pub fn kindGains(kind: []const u8) [3]f64 {
    const eq = std.mem.eql;
    if (eq(u8, kind, "elevator")) return .{ 1, 0, 0 };
    if (eq(u8, kind, "aileron") or eq(u8, kind, "flaperon")) return .{ 0, 1, 0 };
    if (eq(u8, kind, "elevon")) return .{ 1, 1, 0 };
    if (eq(u8, kind, "rudder")) return .{ 0, 0, 1 };
    if (eq(u8, kind, "ruddervator")) return .{ 1, 0, 1 };
    return .{ 0, 0, 0 };
}

pub const Device = struct {
    kind: []const u8 = "winglet",
    eta: f64 = 1.0,
    dx: f64 = 0,
    height: f64 = 0.15,
    root_chord: f64 = 0,
    taper: f64 = 0.6,
    sweep: f64 = 30,
    cant: f64 = 10,
    toe: f64 = 0,
    profile: []const u8 = "NACA 0010",
    cl_alpha: f64 = 5.9,
    cd0: f64 = 0.012,
    oswald: f64 = 0.8,
    enabled: bool = true,
};

pub const Airfoil = struct {
    name: []const u8 = "NACA 0012",
    coords: []const [2]f64 = &.{},
    cl_alpha: f64 = 5.9, // 1/rad (2D)
    alpha0: ?f64 = null, // graus; null: perfil fino
    cl_max: f64 = 1.4,
    cd0: f64 = 0.01,
    cm_ac: ?f64 = null, // null: perfil fino
    inverted: bool = false, // montado de cabeça para baixo: o contorno do arquivo espelhado em y
};

pub const Surface = struct {
    name: []const u8 = "asa",
    color: []const u8 = "", // a cor no desenho ("#3a7bd5"); vazia: a do tipo da peça. A física não lê
    role: []const u8 = "wing",
    group: []const u8 = "", // asas com o mesmo grupo voam juntas (a interferência entre asas pega o grupo da asa principal)
    x: f64 = 0,
    y: f64 = 0,
    z: f64 = 0,
    sections: []const Section = &.{},
    dihedral: f64 = 0,
    incidence: f64 = 0,
    airfoil: Airfoil = .{},
    symmetric: bool = true,
    vertical: bool = false,
    controls: []const Control = &.{},
    devices: []const Device = &.{},
    oswald: f64 = 0.85,
    eta: f64 = 1.0,
    downwash: bool = false,
    enabled: bool = true,
    // sobrescritas (null: do perfil e da geometria)
    CLa: ?f64 = null,
    CL0: ?f64 = null,
    CLmax: ?f64 = null,
    CD0: ?f64 = null,
    Cmac: ?f64 = null,
    eps0: ?f64 = null, // graus
    depsda: ?f64 = null,
    mass: f64 = 0,
    /// onde a raiz fica presa (`mount` da GUI): "" ou "solta", "tubo:i", "ponta:j", "ponta_dir:j", "ponta_esq:j"
    mount: []const u8 = "",
    /// onde a superfície se corta para o transporte (m ao longo da envergadura, a partir da raiz; numa simétrica, dos
    /// dois lados, e 0 corta no meio). Sem cortes, ela viaja inteira
    cuts: []const f64 = &.{},
};

/// uma estação de um corpo: a seção a `x` metros do nariz para trás, de `width` × `height` com cantos de raio `corner`
/// (0: retângulo; metade do lado menor: as pontas redondas) e o centro `z` metros abaixo do eixo do corpo
pub const BodyStation = struct { x: f64 = 0, width: f64 = 0.15, height: f64 = 0.15, corner: f64 = 0.02, z: f64 = 0 };

/// a seção de um corpo num ponto do comprimento (largura, altura, raio do canto e o z do centro, em relação ao corpo)
pub const BodySection = struct { width: f64, height: f64, corner: f64, z: f64 };

/// o plano de uma chapa de um corpo: de lado (o contorno em distância do nariz e z, afastada em y), deitada (distância e
/// y, afastada em z) ou de frente (y e z, afastada na distância do nariz)
pub const PlateFace = enum { lateral, deitada, frontal };

/// uma chapa de um corpo: um contorno plano com janelas, de espessura `thickness` em volta de `offset`. As coordenadas
/// saem do nariz do corpo, em metros, com o z para baixo
pub const Plate = struct {
    face: PlateFace = .lateral,
    offset: f64 = 0,
    thickness: f64 = 0.005,
    outline: []const [2]f64 = &.{},
    windows: []const []const [2]f64 = &.{},
};

/// um corpo: a fuselagem principal (`Aircraft.fuselage`) ou outro (`Aircraft.bodies`: pod, nacele, segunda fuselagem).
/// A forma vem das estações (`stations`), como as seções da asa; sem estações, é o corpo de sempre: `length`,
/// `width` e `height`, crescendo no nariz e afinando até a cauda. A aerodinâmica é por coeficientes (área de arrasto,
/// C_mα, C_nβ, C_Yβ), iguais com ou sem estações; a massa fica no meio do corpo (45 % do comprimento).
pub const Fuselage = struct {
    name: []const u8 = "fuselagem",
    color: []const u8 = "",
    enabled: bool = false,
    x_nose: f64 = 0.6,
    y: f64 = 0,
    length: f64 = 1.2,
    width: f64 = 0.15,
    height: f64 = 0.15,
    z: f64 = 0,
    CDS: f64 = 0.03,
    Cma: f64 = 0.1,
    Cnb: f64 = -0.03,
    CYb: f64 = -0.15,
    aero_point: ?[3]f64 = null,
    mass: f64 = 0,
    stations: []const BodyStation = &.{},
    /// as chapas de um corpo aberto (compartimento, bandeja): com elas, o desenho e a caixa usam as chapas no lugar da
    /// casca das estações; a aerodinâmica e o volume seguem as estações
    plates: []const Plate = &.{},
    /// onde o corpo se corta para o transporte (m a partir do nariz). Sem cortes, ele viaja inteiro
    cuts: []const f64 = &.{},
    /// a parede do corpo no transporte (m): 0, ele é maciço; maior, ele é oco (uma gaiola, uma carenagem) e cabe peça
    /// dentro dele na caixa
    hollow_wall: f64 = 0,
    /// o nome do motor com que o corpo anda ("" = parado): mover o motor move o corpo, o que está dentro dele e o CG
    follow: []const u8 = "",

    /// o comprimento do corpo: o da última estação, ou `length` sem estações
    pub fn totalLength(body: Fuselage) f64 {
        var longest: f64 = 0;
        for (body.stations) |station| longest = @max(longest, station.x);
        return if (body.stations.len >= 2) longest else body.length;
    }

    /// a seção a `distance` metros do nariz: entre duas estações, interpolada em linha reta; sem estações, a elipse do
    /// corpo de sempre (o tamanho cresce num quarto de seno até 30 % do comprimento e afina até 25 % na cauda)
    pub fn sectionAt(body: Fuselage, distance: f64) BodySection {
        if (body.stations.len < 2) {
            const fraction = if (body.length > 0) distance / body.length else 0;
            var scale = if (fraction < 0.3) @sin(std.math.pi * @min(fraction / 0.3, 1.0) / 2) else 1.0 - 0.75 * std.math.pow(f64, (fraction - 0.3) / 0.7, 1.5);
            scale = @max(scale, 0.02);
            const width = scale * body.width;
            const height = scale * body.height;
            return .{ .width = width, .height = height, .corner = 0.5 * @min(width, height), .z = 0 };
        }
        var before = body.stations[0];
        var after = body.stations[body.stations.len - 1];
        for (body.stations) |station| {
            if (station.x <= distance and station.x >= before.x) before = station;
            if (station.x >= distance and station.x <= after.x) after = station;
        }
        const span = after.x - before.x;
        const t = if (span > 0) std.math.clamp((distance - before.x) / span, 0, 1) else 0;
        const width = std.math.lerp(before.width, after.width, t);
        const height = std.math.lerp(before.height, after.height, t);
        return .{
            .width = width,
            .height = height,
            .corner = std.math.clamp(std.math.lerp(before.corner, after.corner, t), 0, 0.5 * @min(width, height)),
            .z = std.math.lerp(before.z, after.z, t),
        };
    }

    /// a área de uma seção: retângulo de cantos arredondados, w·h − (4 − π)·r² (geometria)
    pub fn sectionArea(section: BodySection) f64 {
        return section.width * section.height - (4 - std.math.pi) * section.corner * section.corner;
    }

    /// o perímetro de uma seção: retângulo de cantos arredondados, 2·(w + h) − (8 − 2π)·r (geometria)
    pub fn sectionPerimeter(section: BodySection) f64 {
        return 2 * (section.width + section.height) - (8 - 2 * std.math.pi) * section.corner;
    }

    /// o volume do corpo (m³): a área das seções somada ao longo do comprimento (ponto médio, 200 fatias)
    pub fn volume(body: Fuselage) f64 {
        return body.alongLength(sectionArea);
    }

    /// a área molhada (m²): o perímetro das seções somado ao longo do comprimento (sem a inclinação das paredes)
    pub fn wettedArea(body: Fuselage) f64 {
        return body.alongLength(sectionPerimeter);
    }

    /// onde a massa do corpo fica (45 % do comprimento atrás do nariz, no eixo)
    pub fn massPoint(body: Fuselage) [3]f64 {
        return .{ body.x_nose - 0.45 * body.totalLength(), body.y, body.z };
    }

    /// o ponto em que entram as forças do corpo (`aero_point`, ou 40 % do comprimento)
    pub fn aeroPoint(body: Fuselage) [3]f64 {
        return body.aero_point orelse .{ body.x_nose - 0.4 * body.totalLength(), body.y, body.z };
    }

    fn alongLength(body: Fuselage, comptime ofSection: fn (BodySection) f64) f64 {
        const slices = 200;
        const length = body.totalLength();
        var total: f64 = 0;
        for (0..slices) |i| total += ofSection(body.sectionAt((@as(f64, @floatFromInt(i)) + 0.5) / slices * length));
        return total * length / slices;
    }
};

/// um compartimento: o espaço dentro de um corpo ou de uma superfície (`host`, o nome da peça) onde fica a carga, a
/// eletrônica, o motor... (`kind` é livre). É uma caixa de centro (x, y, z) e medidas `length` × `width` × `height`; as
/// massas pontuais dizem em qual compartimento estão (`PointMass.place`)
pub const Compartment = struct {
    name: []const u8 = "compartimento",
    color: []const u8 = "",
    kind: []const u8 = "carga",
    host: []const u8 = "",
    enabled: bool = true,
    x: f64 = 0,
    y: f64 = 0,
    z: f64 = 0,
    length: f64 = 0.2,
    width: f64 = 0.1,
    height: f64 = 0.08,
    /// o nome do motor com que o compartimento anda ("" = parado, ou junto do corpo em que está)
    follow: []const u8 = "",

    /// o volume da caixa (m³)
    pub fn volume(compartment: Compartment) f64 {
        return compartment.length * compartment.width * compartment.height;
    }
};

/// tubo: sai de (x_start, y, z) para trás, com inclinação (pitch, + ponta de trás sobe) e abertura
/// (yaw, + ponta de trás para +y). `boom` (um só, com attach_tail) é o formato antigo; `booms` o novo,
/// em que a GUI já grava as superfícies na posição em que ficam presas.
pub const Boom = struct {
    name: []const u8 = "tubo",
    color: []const u8 = "",
    enabled: bool = false,
    x_start: f64 = -0.3,
    y: f64 = 0,
    length: f64 = 0.8,
    diameter: f64 = 0.025,
    z: f64 = 0,
    pitch: f64 = 0,
    yaw: f64 = 0,
    attach_tail: bool = true,
    mass: f64 = 0,

    pub fn start(b: Boom) [3]f64 {
        return .{ b.x_start, b.y, b.z };
    }
    pub fn end(b: Boom) [3]f64 {
        const t = std.math.degreesToRadians(b.pitch);
        const p = std.math.degreesToRadians(b.yaw);
        return .{ b.x_start - b.length * @cos(t) * @cos(p), b.y + b.length * @cos(t) * @sin(p), b.z - b.length * @sin(t) };
    }
    pub fn xEnd(b: Boom) f64 {
        return b.end()[0];
    }
    pub fn middle(b: Boom) [3]f64 {
        const e = b.end();
        return .{ 0.5 * (b.x_start + e[0]), 0.5 * (b.y + e[1]), 0.5 * (b.z + e[2]) };
    }
};
pub const Propeller = struct { D: f64 = 0.381, Ip: f64 = 5.4e-4, mass: f64 = 0.05, J: []const f64 = &.{}, CT: []const f64 = &.{}, CP: []const f64 = &.{} };
pub const Motor = struct { Kv: f64 = 310, Rm: f64 = 0.02, B: f64 = 3e-5, tauc: f64 = 0.015, Imax: f64 = 80, Jm: f64 = 1e-4, mass: f64 = 0.5, diameter: f64 = 0.07, length: f64 = 0.11 };
pub const Battery = struct {
    cells: f64 = 6,
    V_cell: f64 = 3.7,
    Rint: f64 = 0.035,
    capacity_mAh: f64 = 5000,
    mass: f64 = 0.8,

    pub fn voc(b: Battery) f64 {
        return b.cells * b.V_cell;
    }
};
pub const ThrustPoly = struct {
    name: []const u8 = "",
    coefs: []const f64 = &.{},
    x_var: []const u8 = "V",
    y_var: []const u8 = "none",
    gain: f64 = 1,
    rho_exp: f64 = 0,
    rho0: f64 = 1.225,
    xmax: f64 = 0,
    ymax: f64 = 0,
    x_const: f64 = 0,
    y_const: f64 = 0,
};
pub const Propulsion = struct {
    name: []const u8 = "motor",
    color: []const u8 = "",
    x: f64 = 0.55,
    y: f64 = 0,
    z: f64 = 0,
    tilt: f64 = 0,
    tilt_range: f64 = 0, // eixo móvel (graus): tilt + comando·faixa; 0 = fixo
    toe: f64 = 0,
    sense: f64 = 1,
    yaw_mix: f64 = 0,
    thrust_model: []const u8 = "motor",
    thrust_poly: ThrustPoly = .{},
    motor: Motor = .{},
    propeller: Propeller = .{},
    battery: Battery = .{},
    enabled: bool = true,
    /// onde o motor se prende: o nome de um corpo, de uma superfície ou de um tubo; "" = a peça mais perto. O suporte
    /// (o pescoço) sai da traseira do motor até essa peça, e um motor longe de tudo ganha um pescoço comprido
    mount: []const u8 = "",
    neck_mass: f64 = 0,
    /// para que o motor serve: empurrar no cruzeiro, sustentar no voo parado (VTOL) ou os dois (o eixo que gira)
    duty: MotorDuty = .cruzeiro,
    /// a massa do motor e a da hélice contam no próprio motor (`follow.motorMassPoints`): mover o motor move o CG.
    /// Desligado, como nos arquivos antigos, a massa dele fica onde o arquivo a pôs (na massa vazia ou num item)
    carries_mass: bool = false,
};

/// a função de um motor; o nome é o que a tela e o arquivo mostram
pub const MotorDuty = enum { cruzeiro, @"sustentação", @"os dois" };
pub const GearLeg = struct { kind: []const u8 = "main", x: f64 = 0, y: f64 = 0, z: f64 = 0.2, k: f64 = 4000, c: f64 = 120 };

/// uma roda do trem: o ponto de contato com o chão (x, y, z), a mola e o amortecedor da perna, o diâmetro e a massa
/// da roda e onde a perna se prende (`mount`: o nome de um corpo, de uma superfície ou de um tubo; "" = a peça que
/// estiver em cima dela)
pub const Wheel = struct {
    x: f64 = 0,
    y: f64 = 0,
    z: f64 = 0.2,
    k: f64 = 4000,
    c: f64 = 120,
    diameter: f64 = 0.06,
    width: f64 = 0.025,
    mass: f64 = 0,
    mount: []const u8 = "",
};

/// o papel de uma roda no chão: a que esterça (a da frente no triciclo, a de trás no convencional), as principais e
/// o patim (só nas pernas livres, `custom`)
pub const WheelKind = enum { steer, main, skid };

/// uma roda com o papel dela
pub const PlacedWheel = struct { kind: WheelKind, wheel: Wheel };

/// o trem de pouso. São dois arranjos: triciclo (uma roda na frente, duas atrás) e convencional (duas na frente, uma
/// atrás). Cada roda tem posição própria em `wheels`, na ordem [a sozinha, a esquerda, a direita]; sem `wheels`, as
/// posições de sempre (a sozinha em `steer_*`, as outras duas em `main_*`, simétricas pela bitola). `custom` são as
/// pernas livres que as análises montam por dentro. O patim (`tail_skid`, `skid_*`) dos arquivos antigos é ignorado.
pub const Gear = struct {
    layout: []const u8 = "tricycle",
    color: []const u8 = "",
    main_x: f64 = -0.05,
    main_track: f64 = 0.6,
    main_z: f64 = 0.22,
    main_k: f64 = 4000,
    main_c: f64 = 120,
    steer_x: f64 = 0.45,
    steer_z: f64 = 0.22,
    steer_k: f64 = 2000,
    steer_c: f64 = 60,
    steer_max: f64 = 20, // o maior ângulo da roda direcionável (graus); ela segue o leme até aqui
    tail_skid: bool = true,
    skid_x: f64 = -1.1,
    skid_z: f64 = 0,
    skid_k: f64 = 6000,
    skid_c: f64 = 150,
    custom: []const GearLeg = &.{},
    wheels: []const Wheel = &.{},
    mu_roll: f64 = 0.04,
    mu_lat: f64 = 0.6,
    mu_brake: f64 = 1.0,
    mu_skid: f64 = 0.35,
    mu_landing: f64 = 0.4,

    /// as três rodas na ordem [a sozinha, a esquerda, a direita]: as de `wheels` ou as posições de sempre
    pub fn threeWheels(gear: Gear) [3]Wheel {
        if (gear.wheels.len >= 3) return gear.wheels[0..3].*;
        return .{
            .{ .x = gear.steer_x, .y = 0, .z = gear.steer_z, .k = gear.steer_k, .c = gear.steer_c },
            .{ .x = gear.main_x, .y = -gear.main_track / 2, .z = gear.main_z, .k = gear.main_k, .c = gear.main_c },
            .{ .x = gear.main_x, .y = gear.main_track / 2, .z = gear.main_z, .k = gear.main_k, .c = gear.main_c },
        };
    }

    /// as rodas com o papel de cada uma (as pernas livres, ou as três do arranjo); devolve quantas
    pub fn placed(gear: Gear, out: *[limits.gear_legs]PlacedWheel) usize {
        if (std.mem.eql(u8, gear.layout, "custom")) {
            const n = @min(gear.custom.len, out.len);
            for (gear.custom[0..n], out[0..n]) |leg, *wheel| wheel.* = .{
                .kind = std.meta.stringToEnum(WheelKind, leg.kind) orelse .main,
                .wheel = .{ .x = leg.x, .y = leg.y, .z = leg.z, .k = leg.k, .c = leg.c },
            };
            return n;
        }
        for (gear.threeWheels(), 0..) |wheel, i| out[i] = .{ .kind = if (i == 0) .steer else .main, .wheel = wheel };
        return 3;
    }
};
pub const Tank = struct {
    name: []const u8 = "tanque",
    color: []const u8 = "",
    x: f64 = 0.1,
    y: f64 = 0,
    z: f64 = 0.05,
    side: f64 = 0.14,
    volume: f64 = 2.0, // L
    height: f64 = 0.12,
    rho: f64 = 1000,
    zeta: f64 = 0.03,
    shape: []const u8 = "square",

    pub fn baseArea(t: Tank) f64 {
        return if (std.mem.eql(u8, t.shape, "square")) t.side * t.side else std.math.pi * t.side * t.side / 4.0;
    }
    /// altura do líquido (m), pelo volume — igual a `SloshTank.fill`
    pub fn fill(t: Tank) f64 {
        return t.volume / 1000.0 / t.baseArea();
    }
};
pub const Payload = struct {
    enabled: bool = false,
    mass: f64 = 2,
    x: f64 = 0,
    y: f64 = 0,
    z: f64 = 0.08,
    bay: f64 = 0.35,
    Fext_g: f64 = 2,
    mu_b: f64 = 0.3,
    CdS_chute: f64 = 0.45,
    target_n: f64 = 0, // o alvo da carga no chão (m, norte)
    target_e: f64 = 0,
    aim: bool = true, // a Missão procura onde soltar para a carga cair no alvo
};
/// uma massa pontual; `place` é o nome do compartimento em que ela fica ("" = solta) e `follow` o nome do motor com que
/// ela anda ("" = parada); `follow.zig` move as duas coisas juntas
pub const PointMass = struct { name: []const u8 = "", mass: f64 = 0.1, x: f64 = 0, y: f64 = 0, z: f64 = 0, place: []const u8 = "", follow: []const u8 = "" };
pub const Mass = struct {
    base_mass: f64 = 8.39,
    base_cg: [3]f64 = .{ 0, 0, 0 },
    Ixx: f64 = 0.9,
    Iyy: f64 = 1.2,
    Izz: f64 = 1.9,
    Ixz: f64 = 0.04,
    items: []const PointMass = &.{},
    include_propulsion: bool = false,
    include_structure: bool = false,
};
pub const Environment = struct {
    rho: f64 = 1.225,
    /// a altitude-densidade (m) que o arquivo grava; sem ela (arquivo antigo), `densityAltitude` sai do ρ
    density_altitude: ?f64 = null,
    wind_speed: f64 = 4,
    wind_from: f64 = 30,
    wind_elev: f64 = 3,
    h_ref: f64 = 10,
    gust: bool = false,
    gust_T: f64 = 1,
    gust_U: []const f64 = &.{ -1, -2, -1 },

    /// a altitude-densidade (m): a gravada no arquivo, ou a da atmosfera padrão com o ρ do dia
    /// (`core.atmosphere.densityAltitude`)
    pub fn densityAltitude(environment: Environment) f64 {
        if (environment.density_altitude) |height| if (std.math.isFinite(height)) return height;
        return core.atmosphere.densityAltitude(environment.rho);
    }
};
pub const Takeoff = struct { VR: f64 = 12.5, sR: f64 = 37.5, de0: f64 = 0, de1: f64 = -6, rate_de: f64 = 60, ht: f64 = 2, rate_thr: f64 = 2, h_end: f64 = 6 };
/// um número com nome (as derivadas da tabela aerodinâmica: `Cmq`, `Clp`...)
pub const NamedValue = struct { name: []const u8, value: f64 };

/// a tabela de coeficientes do avião inteiro para o modelo aerodinâmico "tabela" (`Params.aero_tab`): vem da entrega
/// da Aerodinâmica (a polar) e da Estabilidade (as derivadas); α em graus, crescente
pub const AeroTableData = struct {
    alpha: []const f64 = &.{},
    CL: []const f64 = &.{},
    CD: []const f64 = &.{},
    Cm: []const f64 = &.{},
    ref: [3]f64 = .{ 0, 0, 0 },
    derivatives: []const NamedValue = &.{},
};

pub const SimSettings = struct { dt: f64 = 1e-3, tmax: f64 = 400, dtlog: f64 = 0.02, Mst: f64 = 50, slosh: bool = true, aero_table: ?AeroTableData = null };
/// os mesmos nomes do núcleo (`types.Autopilot`); ângulos em graus no arquivo
pub const Autopilot = struct {
    auto_calibrate: bool = true,
    CL0: f64 = 0.45,
    CLa: f64 = 4.5,
    alpha_max: f64 = 11,
    g_up: f64 = 0.08,
    g_down: f64 = 0.10,
    Khr: f64 = 0.5,
    Kvs: f64 = 0.5,
    Kn_h: f64 = 0.065,
    Kn_hd: f64 = 0.13,
    Kn_ih: f64 = 0.01,
    Kae: f64 = 4,
    KIa: f64 = 4,
    Kfn: f64 = 1.2,
    Lorb: f64 = 50,
    tlead: f64 = 0.8,
    Kthe: f64 = 1.5,
    Kqe: f64 = 0.25,
    KV: f64 = 0.25,
    KIV: f64 = 0.08,
    KHT: f64 = 0.10,
    Dtrim: f64 = 0.55,
    Kchi: f64 = 0.8,
    kvf: f64 = 0.05,
    chi_inf: f64 = 60,
    korb: f64 = 0.5,
    phimax: f64 = 30,
    Kphia: f64 = 2,
    Kpa: f64 = 0.10,
    Kbeta: f64 = 1,
    tau_phi: f64 = 0.3,
    pmax_cmd: f64 = 60,
    Ky: f64 = 0.15,
    Ki: f64 = 0.02,
    Kpsi: f64 = 1.5,
    Kr: f64 = 0.3,
    Kbeq: f64 = 0.5,
    hflare: f64 = 2.5,
    tau_flare: f64 = 1,
    kCL: f64 = 0.95,
    de_max: f64 = 20,
    da_max: f64 = 20,
    dr_max: f64 = 25,
};
pub const Leg = struct {
    kind: []const u8 = "straight", // straight | turn
    length: f64 = 100,
    radius: f64 = 50, // 0 = automático
    angle: f64 = 180,
    side: f64 = 1,
    h: ?f64 = null,
    V: ?f64 = null,
    name: []const u8 = "perna",
    takeoff: bool = false,
    landing: bool = false,
    clearance: f64 = 0,
};
pub const MissionEvent = struct { kind: []const u8 = "drop", leg: i64 = 0, s: f64 = 0 };
pub const Mission = struct {
    name: []const u8 = "missão",
    legs: []const Leg = &.{},
    events: []const MissionEvent = &.{},
    n0: f64 = 0,
    e0: f64 = 0,
    chi0: f64 = 0,
    h0: f64 = 0,
    V0: f64 = 14,
};
pub const Ballast = struct { enabled: bool = false, mass: f64 = 0.3, x: f64 = 0.4, y: f64 = 0, z: f64 = 0 };
pub const Airfield = struct {
    takeoff_from: []const u8 = "chão",
    table_height: f64 = 1.0,
    table_length: f64 = 15.0,
    table_back: f64 = 1.0,
    table_width: f64 = 2.0,
    landing_on: []const u8 = "chão",
    platform_height: f64 = 0.5,
    platform_length: f64 = 80.0,
    platform_width: f64 = 6.0,
    platform_start: f64 = 50.0,
    x_warning: f64 = 60.0,
    z_warning: f64 = 1.0,
    landing_max: f64 = 0, // a distância máxima de pouso (m); 0: não verifica
};

/// um modificador da GUI (`aerosim/model/modifiers.py: Modifier`): o tipo pelo nome da GUI ("solo.mccormick",
/// "esteira.disco"...), os ajustes pelo nome e as superfícies e motores que ele pega (vazio = todos)
pub const Modifier = struct {
    kind: []const u8 = "solo.mccormick",
    enabled: bool = true,
    name: []const u8 = "",
    params: std.json.ArrayHashMap(f64) = .{},
    targets: []const []const u8 = &.{},
    props: []const i64 = &.{},

    /// um ajuste pelo nome (o padrão se o arquivo não tem)
    pub fn value(modifier: *const Modifier, key: []const u8, fallback: f64) f64 {
        return modifier.params.map.get(key) orelse fallback;
    }
};

/// os dados do envelope "como na planilha" (`PerformanceData` da GUI; Envelope_main original)
pub const Performance = struct {
    alpha_cruise: f64 = 2.0, // graus
    load_factor: f64 = 2.0, // n de projeto: V* = V_e √n
    rho0: f64 = 1.225,
    cdp_x: f64 = 12.0, // C_Dp = c1 · cdp_x + c2
    cdp_wing: [2]f64 = .{ 0.0, 0.012 },
    cdp_htail: [2]f64 = .{ 0.0, 0.012 },
    K: ?f64 = null, // C_Di = K C_L²; null: 1/(π e AR) da asa
    ceiling_min: f64 = 500.0,
};

/// o que uma união entre duas peças faz no transporte: fixa (as duas viajam juntas, como uma peça só) ou desmontável
pub const JointKind = enum { fixed, removable };

/// uma união entre duas peças do transporte, pelos nomes que a arrumação dá a elas (`organizer.pieces`)
pub const Joint = struct { first: []const u8 = "", second: []const u8 = "", kind: JointKind = .fixed };

/// a caixa de transporte e as regras da arrumação (`organizer`)
pub const Transport = struct {
    /// as medidas internas da caixa (m); 0 numa direção = sem limite nela (a arrumação devolve a caixa que usou)
    length: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,
    /// a folga entre as peças e entre elas e as paredes (m)
    clearance: f64 = 0,
    /// tudo desmontável: as uniões fixas não valem
    all_removable: bool = false,
    /// em quantas fatias cada peça vira caixas (mais fatias: a forma mais justa, a conta mais lenta)
    slices: u32 = 6,
    /// o genético que melhora a ordem e as orientações (0 gerações = só a arrumação rápida)
    generations: u32 = 30,
    population: u32 = 24,
    seed: u32 = 1,
    /// as ilhas do genético (subpopulações que evoluem separadas e trocam o melhor a cada `migration_every` gerações)
    islands: u32 = 1,
    migration_every: u32 = 5,
    /// a fração de cada geração que nasce sorteada, sem pais
    immigrants: f64 = 0,
    /// depois de tantas gerações sem melhorar, fica só a elite e o resto é sorteado (0 = nunca)
    restart_after: u32 = 0,
};

/// de que lado do outro bloco um bloco encosta (x para a frente, y para a direita, z para baixo)
pub const BlockSide = enum { frente, @"atrás", @"em cima", embaixo, esquerda, direita };

/// um bloco da fuselagem livre: uma caixa com massa (a carga, a elétrica num bloco só, o motor...). Fica em (x, y, z)
/// ou encostado num lado de outro bloco (`beside`), a `gap` metros dele; aí (x, y, z) é um deslocamento a mais.
/// `mirror` põe uma cópia do outro lado (y trocado de sinal). `inside` é o nome do volume em que ele fica ("" = solto)
pub const Block = struct {
    name: []const u8 = "bloco",
    color: []const u8 = "",
    kind: []const u8 = "carga",
    inside: []const u8 = "",
    length: f64 = 0.2,
    width: f64 = 0.1,
    height: f64 = 0.08,
    mass: f64 = 0.5,
    beside: []const u8 = "",
    face: BlockSide = .@"atrás",
    gap: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,
    z: f64 = 0,
    mirror: bool = false,
    follow: []const u8 = "",
};

/// um volume da fuselagem livre: a caixa reta que envolve os blocos que dizem estar nele (`Block.inside`), com a folga
/// e a casca. Vira um corpo de estações quadradas, com a massa da casca e o arrasto pela forma
pub const Volume = struct {
    name: []const u8 = "volume",
    color: []const u8 = "",
    clearance: f64 = 0.008,
    wall_density: f64 = 1.1,
    /// o arrasto pela forma da caixa (Roskam); desligado, vale a área de arrasto digitada (`drag_area`)
    shape_drag: bool = false,
    drag_area: f64 = 0,
    drag_speed: f64 = 13,
    follow: []const u8 = "",
};

/// uma ligação entre dois volumes: encostados (só confere que se tocam), um tubo (o tubo de cauda), um pescoço (o mesmo
/// tubo, curto, em qualquer direção), pela asa (os dois presos na mesma superfície) ou encaixados (um entra no outro,
/// como o sótão em cima do compartimento de carga)
pub const LinkKind = enum { encostado, tubo, @"pescoço", asa, encaixado };

/// a ligação `kind` do volume `from` ao `to`; o tubo sai do meio da face de `from` virada para `to`
pub const Link = struct {
    name: []const u8 = "ligação",
    from: []const u8 = "",
    to: []const u8 = "",
    kind: LinkKind = .tubo,
    diameter: f64 = 0.016,
    density: f64 = 0.06,
};

/// de onde vem o lugar (x, z) da fuselagem por molde: o nariz em (`anchor_x`, `anchor_z`), o motor no lugar do primeiro
/// motor (de Desempenho) ou o CG dos blocos no CG de projeto (`design_cg`; sem ele, em `anchor_x`, `anchor_z`)
pub const MoldAnchor = enum { nariz, motor, cg };

/// as regras da fuselagem por molde (`mold_cells`); zero desliga a regra
pub const MoldSettings = struct {
    /// a altura mínima do eixo do motor acima do fundo da fuselagem (m): o raio da hélice mais a folga
    motor_height: f64 = 0,
    /// a distância máxima do centro da elétrica ao centro do motor (m): os cabos
    electric_reach: f64 = 0,
    /// a elétrica pode ficar do lado de fora
    electric_outside: bool = true,
    /// o líquido (sloshing) pode ficar do lado de fora
    liquid_outside: bool = true,
    /// a folga entre o bloco e a parede do volume (m)
    clearance: f64 = 0.008,
    anchor: MoldAnchor = .nariz,
    anchor_x: f64 = 0,
    anchor_z: f64 = 0,
};

/// uma casa do molde: o bloco (pelo nome), a coluna (0 = nariz) e a linha (0 = topo), e o volume (`inside`, "" = de fora).
/// A carga despachável (`dispatch`) sai pela face `dispatch_face`, que tem que estar livre
pub const MoldCell = struct {
    block: []const u8 = "",
    column: u8 = 0,
    row: u8 = 0,
    inside: []const u8 = "",
    dispatch: bool = false,
    dispatch_face: BlockSide = .embaixo,
};

pub const Aircraft = struct {
    name: []const u8 = "aeronave",
    surfaces: []const Surface = &.{},
    fuselage: Fuselage = .{},
    bodies: []const Fuselage = &.{}, // os outros corpos (pods, naceles, segunda fuselagem)
    compartments: []const Compartment = &.{},
    joints: []const Joint = &.{}, // as uniões fixas entre as peças no transporte (sem nenhuma: tudo desmontável)
    transport: Transport = .{},
    boom: Boom = .{}, // formato antigo (um tubo)
    booms: []const Boom = &.{}, // formato novo (quantos quiser)
    propulsion: []const Propulsion = &.{},
    gear: Gear = .{},
    tanks: []const Tank = &.{},
    payload: Payload = .{},
    ballast: Ballast = .{},
    airfield: Airfield = .{},
    mass: Mass = .{},
    environment: Environment = .{},
    takeoff: Takeoff = .{},
    autopilot: Autopilot = .{},
    sim: SimSettings = .{},
    numerics: core.numerics.Numerics = .{}, // o refino dos solvers do núcleo (iterações, tolerâncias, passos); sem a chave: o de sempre
    mission: Mission = .{},
    performance: Performance = .{},
    modifiers: ?[]const Modifier = null, // null (arquivo sem a chave): o padrão da GUI, só o efeito solo de McCormick
    shared_battery: bool = false,
    power_limit: f64 = 0, // limite da potência tirada da bateria pelo avião todo (W), dividido igual entre os motores; 0 = sem limite
    Sref: ?f64 = null, // null ou 0: da asa
    cref: ?f64 = null,
    bref: ?f64 = null,
    design_cg: ?[3]f64 = null, // o CG de projeto (x, y, z) que a sprint grava: as dimensões da Montagem se medem dele
    design_cg_percents: []const f64 = &.{}, // a faixa de xCG (% CMA) da Empenagem e comandos, da frente para trás: os xCG que a Decolagem testa; vazio: só o xCG do avião
    /// a fuselagem livre: os blocos, os volumes que os envolvem e as ligações; `free_body.build` escreve os corpos, os
    /// compartimentos, as massas e os tubos que saem deles (os nomes ficam em `generated`). Vazio: nada muda
    blocks: []const Block = &.{},
    volumes: []const Volume = &.{},
    links: []const Link = &.{},
    generated: []const []const u8 = &.{},
    /// a fuselagem por molde: a família numa grade sem medidas; com casas, ela põe os blocos, os volumes e os tubos
    /// (`mold.build`) antes da fuselagem livre. Vazio: os blocos ficam onde o usuário pôs
    mold_cells: []const MoldCell = &.{},
    mold: MoldSettings = .{},

    /// os tubos, dos dois formatos: `booms` (novo) ou o `boom` único (antigo)
    pub fn allBooms(ac: *const Aircraft) []const Boom {
        if (ac.booms.len > 0) return ac.booms;
        return @as(*const [1]Boom, &ac.boom);
    }

    /// quantos corpos o avião descreve: a fuselagem principal (ligada ou não) e os outros
    pub fn bodyCount(ac: *const Aircraft) usize {
        return 1 + ac.bodies.len;
    }

    /// o corpo `index`: 0 é a fuselagem principal, os seguintes são `bodies`
    pub fn bodyAt(ac: *const Aircraft, index: usize) Fuselage {
        return if (index == 0) ac.fuselage else ac.bodies[index - 1];
    }
};

// ------------------------------------------------------------------ limites e erros
pub const limits = struct {
    pub const surfaces = 16;
    pub const sections = 32;
    pub const controls = 8;
    pub const devices = 8;
    pub const props = 8;
    pub const tanks = 8;
    pub const gear_legs = 16;
    pub const bodies = 16;
    pub const stations = 32;
    pub const plates = 32;
    pub const plate_points = 128;
    pub const compartments = 16;
    pub const cuts = 16;
    pub const joints = 64;
    pub const size = 50.0; // m: qualquer coordenada/medida acima disto é arquivo estragado
};

pub const Error = error{
    NotJson,
    // o `.aero` (`aero_file.zig`)
    NotAero,
    NewerFormat,
    BadManifest,
    BadAircraft,
    NoAircraft,
    BadField,
    TooMany,
    NonFinite,
    TooLarge,
    NotPositive,
    TooFewSections,
    BadFraction,
};

/// o que deu errado, em português, para mostrar na tela
pub const Diag = struct {
    buf: [160]u8 = undefined,
    len: usize = 0,

    pub fn set(d: *Diag, comptime fmt: []const u8, args: anytype) void {
        const s = std.fmt.bufPrint(&d.buf, fmt, args) catch d.buf[0..];
        d.len = s.len;
    }
    pub fn text(d: *const Diag) []const u8 {
        return d.buf[0..d.len];
    }
};

/// a aeronave lida e a memória dela (libere com `deinit`)
pub const Loaded = struct {
    arena: std.heap.ArenaAllocator,
    ac: Aircraft,

    pub fn deinit(l: *Loaded) void {
        l.arena.deinit();
    }
};

/// lê o texto do arquivo e valida
pub fn parse(gpa: std.mem.Allocator, bytes: []const u8, diag: *Diag) (Error || std.mem.Allocator.Error)!Loaded {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    // o `.aero` (zip com o avião em ZON) chega aqui como o mesmo texto JSON
    const text = if (aero_file.looksLike(bytes)) (try aero_file.readDocument(a, bytes, diag)).json else bytes;
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        diag.set("o arquivo não é JSON válido ({s})", .{@errorName(e)});
        return error.NotJson;
    };
    const obj = switch (root) {
        .object => |o| o,
        else => {
            diag.set("o arquivo não tem uma aeronave", .{});
            return error.NoAircraft;
        },
    };
    const node = obj.get("aeronave") orelse root;
    if (node != .object or node.object.get("surfaces") == null) {
        diag.set("o arquivo não tem uma aeronave (falta 'surfaces')", .{});
        return error.NoAircraft;
    }
    const ac = std.json.parseFromValueLeaky(Aircraft, a, node, .{ .ignore_unknown_fields = true }) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        if (e == error.MissingField) {
            diag.set("falta um campo obrigatório na aeronave: salve de novo pela GUI (ela completa o que falta)", .{});
        } else diag.set("campo com tipo errado na aeronave ({s})", .{@errorName(e)});
        return error.BadField;
    };
    try validate(&ac, diag);
    return .{ .arena = arena, .ac = ac };
}

fn num(diag: *Diag, what: []const u8, field: []const u8, v: f64) Error!void {
    if (!std.math.isFinite(v)) {
        diag.set("{s}: '{s}' não é um número finito", .{ what, field });
        return error.NonFinite;
    }
    if (@abs(v) > limits.size) {
        diag.set("{s}: '{s}' = {d} fora de ±{d} m", .{ what, field, v, limits.size });
        return error.TooLarge;
    }
}

fn pos(diag: *Diag, what: []const u8, field: []const u8, v: f64) Error!void {
    try num(diag, what, field, v);
    if (!(v > 0)) {
        diag.set("{s}: '{s}' tem de ser > 0 (está {d})", .{ what, field, v });
        return error.NotPositive;
    }
}

/// o contorno de uma chapa: três pontos ou mais, todos dentro do tamanho de um avião
fn checkOutline(diag: *Diag, name: []const u8, outline: []const [2]f64) Error!void {
    try count(diag, name, outline.len, limits.plate_points);
    if (outline.len < 3) {
        diag.set("{s}: o contorno de uma chapa precisa de pelo menos 3 pontos", .{name});
        return error.TooFewSections;
    }
    for (outline) |point| for (point) |coordinate| try num(diag, name, "contorno", coordinate);
}

fn count(diag: *Diag, what: []const u8, n: usize, max: usize) Error!void {
    if (n > max) {
        diag.set("{s}: {d} itens (máximo {d})", .{ what, n, max });
        return error.TooMany;
    }
}

/// tudo o que o desenho precisa estar certo; mensagens com o nome do componente
pub fn validate(ac: *const Aircraft, diag: *Diag) Error!void {
    try count(diag, "superfícies", ac.surfaces.len, limits.surfaces);
    for (ac.surfaces) |s| {
        if (!s.enabled) continue;
        try count(diag, s.name, s.sections.len, limits.sections);
        try count(diag, s.name, s.controls.len, limits.controls);
        try count(diag, s.name, s.devices.len, limits.devices);
        if (s.sections.len < 2) {
            diag.set("{s}: precisa de pelo menos 2 seções (raiz e ponta)", .{s.name});
            return error.TooFewSections;
        }
        inline for (.{ "x", "y", "z", "dihedral", "incidence" }) |f| try num(diag, s.name, f, @field(s, f));
        for (s.sections) |q| {
            try num(diag, s.name, "y", q.y);
            try num(diag, s.name, "x_offset", q.x_offset);
            try num(diag, s.name, "twist", q.twist);
            try pos(diag, s.name, "chord", q.chord);
        }
        if (!(semispan(&s) > 0)) {
            diag.set("{s}: envergadura nula", .{s.name});
            return error.NotPositive;
        }
        if (@abs(s.dihedral) > 90 or @abs(s.incidence) > 45) {
            diag.set("{s}: diedro/incidência fora do razoável", .{s.name});
            return error.TooLarge;
        }
        for (s.controls) |c| {
            inline for (.{ "span_start", "span_end", "chord_frac", "deflection" }) |f| {
                if (!std.math.isFinite(@field(c, f))) {
                    diag.set("{s}/{s}: '{s}' não é finito", .{ s.name, c.kind, f });
                    return error.NonFinite;
                }
            }
            if (c.chord_frac <= 0 or c.chord_frac >= 1 or c.span_start > c.span_end or @abs(c.deflection) > 90) {
                diag.set("{s}/{s}: frações do comando fora de 0..1", .{ s.name, c.kind });
                return error.BadFraction;
            }
        }
        for (s.devices) |d| {
            if (!d.enabled) continue;
            inline for (.{ "eta", "dx", "root_chord", "taper", "sweep", "cant", "toe" }) |f| try num(diag, d.kind, f, @field(d, f));
            try num(diag, d.kind, "height", d.height);
            if (d.taper < 0 or @abs(d.sweep) > 80) {
                diag.set("{s}: afilamento/enflechamento fora do razoável", .{d.kind});
                return error.BadFraction;
            }
        }
    }
    if (ac.fuselage.enabled) {
        const f = ac.fuselage;
        inline for (.{ "x_nose", "z" }) |n| try num(diag, "fuselagem", n, @field(f, n));
        inline for (.{ "length", "width", "height" }) |n| try pos(diag, "fuselagem", n, @field(f, n));
    }
    try count(diag, "corpos", ac.bodies.len, limits.bodies);
    for (0..ac.bodyCount()) |index| {
        const body = ac.bodyAt(index);
        if (!body.enabled) continue;
        try count(diag, body.name, body.stations.len, limits.stations);
        inline for (.{ "x_nose", "y", "z" }) |n| try num(diag, body.name, n, @field(body, n));
        for (body.stations) |station| {
            inline for (.{ "x", "z", "corner" }) |n| try num(diag, body.name, n, @field(station, n));
            inline for (.{ "width", "height" }) |n| try pos(diag, body.name, n, @field(station, n));
        }
        if (body.stations.len == 1) {
            diag.set("{s}: precisa de pelo menos 2 estações (nariz e cauda)", .{body.name});
            return error.TooFewSections;
        }
        try count(diag, body.name, body.plates.len, limits.plates);
        for (body.plates) |plate| {
            try num(diag, body.name, "offset", plate.offset);
            try pos(diag, body.name, "thickness", plate.thickness);
            try checkOutline(diag, body.name, plate.outline);
            try count(diag, body.name, plate.windows.len, limits.plates);
            for (plate.windows) |window| try checkOutline(diag, body.name, window);
        }
    }
    try count(diag, "compartimentos", ac.compartments.len, limits.compartments);
    try count(diag, "uniões", ac.joints.len, limits.joints);
    inline for (.{ "length", "width", "height", "clearance" }) |field| {
        try num(diag, "caixa de transporte", field, @field(ac.transport, field));
        if (@field(ac.transport, field) < 0) {
            diag.set("caixa de transporte: '{s}' não pode ser negativo", .{field});
            return error.NotPositive;
        }
    }
    for (ac.surfaces) |surface| {
        try count(diag, surface.name, surface.cuts.len, limits.cuts);
        for (surface.cuts) |cut| try num(diag, surface.name, "cuts", cut);
    }
    for (0..ac.bodyCount()) |index| {
        const body = ac.bodyAt(index);
        try count(diag, body.name, body.cuts.len, limits.cuts);
        for (body.cuts) |cut| try num(diag, body.name, "cuts", cut);
        try num(diag, body.name, "hollow_wall", body.hollow_wall);
        if (body.hollow_wall < 0) {
            diag.set("{s}: a parede do corpo oco não pode ser negativa", .{body.name});
            return error.NotPositive;
        }
    }
    for (ac.compartments) |compartment| {
        if (!compartment.enabled) continue;
        inline for (.{ "x", "y", "z" }) |n| try num(diag, compartment.name, n, @field(compartment, n));
        inline for (.{ "length", "width", "height" }) |n| try pos(diag, compartment.name, n, @field(compartment, n));
    }
    for (ac.allBooms()) |b| if (b.enabled) {
        inline for (.{ "x_start", "y", "z" }) |n| try num(diag, "tubo", n, @field(b, n));
        inline for (.{ "pitch", "yaw" }) |n| if (!(@abs(@field(b, n)) <= 180)) { // o não número também cai aqui
            diag.set("{s}: '{s}' tem de estar entre -180 e 180 graus", .{ b.name, n });
            return error.BadFraction;
        };
        inline for (.{ "length", "diameter" }) |n| try pos(diag, "tubo", n, @field(b, n));
    };
    try count(diag, "motores", ac.propulsion.len, limits.props);
    for (ac.propulsion) |u| {
        if (!u.enabled) continue;
        inline for (.{ "x", "y", "z", "tilt", "toe" }) |n| try num(diag, u.name, n, @field(u, n));
        try pos(diag, u.name, "propeller.D", u.propeller.D);
        try num(diag, u.name, "neck_mass", u.neck_mass);
    }
    try count(diag, "tanques", ac.tanks.len, limits.tanks);
    for (ac.tanks) |t| {
        inline for (.{ "x", "y", "z" }) |n| try num(diag, t.name, n, @field(t, n));
        inline for (.{ "side", "height" }) |n| try pos(diag, t.name, n, @field(t, n));
        if (!std.math.isFinite(t.volume) or t.volume < 0 or t.fill() > limits.size) {
            diag.set("{s}: volume de líquido inválido", .{t.name});
            return error.BadFraction;
        }
    }
    try count(diag, "trem (custom)", ac.gear.custom.len, limits.gear_legs);
    const g = ac.gear;
    inline for (.{ "main_x", "main_track", "main_z", "steer_x", "steer_z", "skid_x", "skid_z" }) |n| try num(diag, "trem", n, @field(g, n));
    for (g.custom) |q| inline for (.{ "x", "y", "z" }) |n| try num(diag, "trem (custom)", n, @field(q, n));
    if (ac.payload.enabled) inline for (.{ "x", "y", "z" }) |n| try num(diag, "LAPES", n, @field(ac.payload, n));
    if (ac.ballast.enabled) {
        inline for (.{ "x", "y", "z" }) |n| try num(diag, "lastro", n, @field(ac.ballast, n));
        if (!std.math.isFinite(ac.ballast.mass) or ac.ballast.mass < 0 or ac.ballast.mass > 1000) {
            diag.set("lastro: massa inválida", .{});
            return error.BadFraction;
        }
    }
}

// ------------------------------------------------------------------ geometria derivada (igual à GUI)
pub fn semispan(s: *const Surface) f64 {
    var m: f64 = 0;
    for (s.sections) |q| m = @max(m, q.y);
    return m;
}

/// seções em ordem de y (a GUI não obriga a ordem); `buf` guarda a cópia
pub fn sortedSections(s: *const Surface, buf: *[limits.sections]Section) []const Section {
    const n = @min(s.sections.len, limits.sections);
    @memcpy(buf[0..n], s.sections[0..n]);
    std.mem.sort(Section, buf[0..n], {}, struct {
        fn lt(_: void, a: Section, b: Section) bool {
            return a.y < b.y;
        }
    }.lt);
    return buf[0..n];
}

/// interpolação linear de um campo das seções (ordenadas) em y (igual a `_interp_sections`)
pub fn sectionAt(ss: []const Section, y: f64, comptime field: []const u8) f64 {
    if (ss.len == 0) return 0;
    if (y <= ss[0].y) return @field(ss[0], field);
    for (ss[0 .. ss.len - 1], ss[1..]) |a, b| {
        if (y <= b.y) {
            const f = if (b.y > a.y) (y - a.y) / (b.y - a.y) else 0.0;
            return @field(a, field) + f * (@field(b, field) - @field(a, field));
        }
    }
    return @field(ss[ss.len - 1], field);
}

/// amarrações da GUI (`Aircraft.apply_constraints`): cauda na ponta do tubo
pub fn tailOnBoom(ac: *const Aircraft, s: *const Surface) struct { x: f64, z: f64 } {
    const isTail = std.mem.eql(u8, s.role, "htail") or std.mem.eql(u8, s.role, "vtail");
    if (ac.boom.enabled and ac.boom.attach_tail and isTail and s.sections.len > 0) {
        var root = s.sections[0];
        for (s.sections) |q| {
            if (q.y < root.y) root = q;
        }
        const b = ac.boom;
        return .{ .x = b.xEnd() + root.chord, .z = if (std.mem.eql(u8, s.role, "htail")) b.z else b.z - b.diameter / 2 };
    }
    return .{ .x = s.x, .z = s.z };
}

/// onde a raiz da superfície `index` fica presa (`Aircraft.mount_point` da GUI): "tubo:i" põe o bordo de fuga da
/// raiz na ponta do tubo i; "ponta:j" põe o bordo de ataque da raiz no da ponta da superfície j (cauda em T,
/// winglet), no plano de simetria se j é espelhada; "ponta_dir:j" e "ponta_esq:j" numa das duas pontas. `surfaces`
/// são as posições atuais (a GUI move em ordem, então uma EH presa numa EV presa num tubo segue as duas). Nulo:
/// solta
pub fn mountPoint(ac: *const Aircraft, surfaces: []const Surface, index: usize) ?[3]f64 {
    const surface = surfaces[index];
    const colon = std.mem.indexOfScalar(u8, surface.mount, ':') orelse return null;
    const kind = surface.mount[0..colon];
    const target = std.fmt.parseInt(usize, surface.mount[colon + 1 ..], 10) catch return null;
    if (surface.sections.len == 0) return null;
    var root = surface.sections[0];
    for (surface.sections) |section| if (section.y < root.y) {
        root = section;
    };
    if (std.mem.eql(u8, kind, "tubo")) {
        if (target >= ac.booms.len or !ac.booms[target].enabled) return null;
        const boom = ac.booms[target];
        const tip = boom.end();
        return .{ tip[0] + root.chord, tip[1], if (surface.vertical) tip[2] - boom.diameter / 2 else tip[2] };
    }
    const on_tip = std.mem.eql(u8, kind, "ponta") or std.mem.eql(u8, kind, "ponta_dir") or std.mem.eql(u8, kind, "ponta_esq");
    if (!on_tip or target >= surfaces.len or target == index) return null;
    const other = surfaces[target];
    if (other.sections.len == 0) return null;
    const tip_station = semispan(&other);
    var buffer: [limits.sections]Section = undefined;
    const sections = sortedSections(&other, &buffer);
    const tip_offset = sectionAt(sections, tip_station, "x_offset");
    if (other.vertical) return .{ other.x - tip_offset, other.y, other.z - tip_station };
    const dihedral = std.math.degreesToRadians(other.dihedral);
    var side = other.y + tip_station * @cos(dihedral);
    if (std.mem.eql(u8, kind, "ponta_esq") and other.symmetric) side = other.y - tip_station * @cos(dihedral);
    if (std.mem.eql(u8, kind, "ponta") and other.symmetric) side = other.y;
    return .{ other.x - tip_offset, side, other.z - tip_station * @sin(dihedral) };
}

/// as amarrações da GUI (`Aircraft.apply_constraints`): cada superfície presa vai para o ponto dela (x e z; y também
/// se ela é vertical ou não espelhada), em duas passadas pela lista. Escreve em `surfaces` (uma cópia das do avião)
pub fn applyMounts(ac: *const Aircraft, surfaces: []Surface) void {
    for (0..2) |_| {
        for (surfaces, 0..) |*surface, i| {
            const point = mountPoint(ac, surfaces, i) orelse continue;
            surface.x = point[0];
            surface.z = point[2];
            if (surface.vertical or !surface.symmetric) surface.y = point[1];
        }
    }
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

const minimal =
    \\{"aeronave": {"name": "teste", "surfaces": [{"name": "asa", "sections": [{"y": 0, "chord": 0.3}, {"y": 1, "chord": 0.2}]}]}}
;

test "lê o arquivo mínimo e ignora campos desconhecidos" {
    var d: Diag = .{};
    var l = try parse(testing.allocator, minimal, &d);
    defer l.deinit();
    try testing.expectEqualStrings("teste", l.ac.name);
    try testing.expectEqual(@as(f64, 1), semispan(&l.ac.surfaces[0]));
    var buf: [limits.sections]Section = undefined;
    try testing.expectApproxEqAbs(@as(f64, 0.25), sectionAt(sortedSections(&l.ac.surfaces[0], &buf), 0.5, "chord"), 1e-12);
}

test "tubos: formato novo (lista, inclinação, duplo) e o antigo (um só)" {
    var d: Diag = .{};
    var l = try parse(testing.allocator,
        \\{"surfaces": [{"name": "asa", "sections": [{"y": 0, "chord": 0.3}, {"y": 1, "chord": 0.2}]}],
        \\ "booms": [{"enabled": true, "x_start": -0.1, "y": -0.4, "length": 1, "pitch": 10},
        \\           {"enabled": true, "x_start": -0.1, "y": 0.4, "length": 1}]}
    , &d);
    defer l.deinit();
    try testing.expectEqual(@as(usize, 2), l.ac.allBooms().len);
    const e = l.ac.allBooms()[0].end();
    try testing.expectApproxEqAbs(-0.1 - @cos(std.math.degreesToRadians(10.0)), e[0], 1e-12);
    try testing.expectApproxEqAbs(-@sin(std.math.degreesToRadians(10.0)), e[2], 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0.4), l.ac.allBooms()[1].end()[1], 1e-12);
    var o = try parse(testing.allocator,
        \\{"surfaces": [{"name": "asa", "sections": [{"y": 0, "chord": 0.3}, {"y": 1, "chord": 0.2}]}],
        \\ "boom": {"enabled": true, "x_start": -0.2, "length": 0.9}}
    , &d);
    defer o.deinit();
    try testing.expectEqual(@as(usize, 1), o.ac.allBooms().len);
    try testing.expectApproxEqAbs(@as(f64, -1.1), o.ac.allBooms()[0].xEnd(), 1e-12);
}

test "erros esperados, com mensagem" {
    var d: Diag = .{};
    try testing.expectError(error.NotJson, parse(testing.allocator, "{", &d));
    try testing.expectError(error.NoAircraft, parse(testing.allocator, "[1,2]", &d));
    try testing.expectError(error.TooFewSections, parse(testing.allocator,
        \\{"surfaces": [{"name": "asa", "sections": [{"y": 0}]}]}
    , &d));
    try testing.expect(std.mem.indexOf(u8, d.text(), "asa") != null);
    try testing.expectError(error.NotPositive, parse(testing.allocator,
        \\{"surfaces": [{"name": "EH", "sections": [{"y": 0, "chord": -1}, {"y": 1}]}]}
    , &d));
    try testing.expectError(error.BadField, parse(testing.allocator,
        \\{"surfaces": [{"name": 3}]}
    , &d));
    try testing.expectError(error.TooLarge, parse(testing.allocator,
        \\{"surfaces": [], "fuselage": {"enabled": true, "x_nose": 1e9}}
    , &d));
}

fn fuzzParse(_: void, src: *fz.Src) anyerror!void {
    // bytes quaisquer: só pode dar um dos erros previstos (ou ler), nunca travar nem vazar memória
    var buf: [1024]u8 = undefined;
    const n = src.bytes(&buf);
    var d: Diag = .{};
    var l = parse(testing.allocator, buf[0..n], &d) catch |e| {
        try testing.expect(d.len > 0 or e == error.OutOfMemory);
        return;
    };
    l.deinit();
}

test "fuzz: leitura de bytes quaisquer" {
    try fz.check({}, fuzzParse, .{ .corpus = &.{minimal} });
}

fn fuzzValues(_: void, src: *fz.Src) anyerror!void {
    // estrutura válida com números quaisquer: validate aceita ou dá erro, e o que passa é finito
    var secs: [4]Section = undefined;
    for (&secs) |*q| q.* = .{ .y = src.any(), .chord = src.any(), .x_offset = src.any(), .twist = src.any() };
    const ctl = [_]Control{.{ .chord_frac = src.any(), .span_start = src.any(), .span_end = src.any() }};
    const surf = [_]Surface{.{ .sections = secs[0..src.int(u8, 0, 4)], .controls = &ctl, .dihedral = src.any() }};
    const ac: Aircraft = .{ .surfaces = &surf };
    var d: Diag = .{};
    validate(&ac, &d) catch return;
    for (surf[0].sections) |q| try testing.expect(std.math.isFinite(q.chord) and q.chord > 0);
}

test "fuzz: valores quaisquer na estrutura" {
    try fz.check({}, fuzzValues, .{});
}
