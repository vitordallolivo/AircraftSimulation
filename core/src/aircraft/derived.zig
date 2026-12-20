//! O avião derivado uma vez: a corda média aerodinâmica (CMA) de cada superfície, as referências S, c e b, a massa
//! seca e o CG. Todas as contas que precisam da CMA ou do CG leem daqui, e não refazem a integral cada uma do seu
//! jeito.
//!
//! A CMA de uma asa de seções lineares é exata por trecho: c̄ = ∫c² dy / ∫c dy, na posição ȳ = ∫c·y dy / ∫c dy
//! (Raymer, Aircraft Design: A Conceptual Approach, seção 7.2; Anderson, Aircraft Performance and Design, cap. 8 — a
//! conferir no PDF). O bordo de ataque da CMA fica no x da superfície menos o recuo da seção em ȳ, e o centro
//! aerodinâmico a 25 % da CMA atrás dele.
const std = @import("std");
const core = @import("aerosim");
const model = @import("aircraft.zig");
const params = @import("params.zig");

const Aircraft = model.Aircraft;

/// a CMA de uma superfície: o tamanho (m), a posição na envergadura (m), o x do bordo de ataque e o x do centro
/// aerodinâmico (25 %), no eixo do corpo (x para a frente)
pub const MeanChord = struct { chord: f64, station: f64, x_leading: f64, x_center: f64 };

/// a fração da CMA em que fica o centro aerodinâmico da seção (perfil fino; Anderson, Fundamentals of
/// Aerodynamics, cap. 4)
pub const aerodynamic_center_fraction = 0.25;

/// o tamanho da CMA e a posição dela na envergadura, pela integral exata das seções da superfície `surface`
pub fn chordAndStation(surface: *const model.Surface) struct { chord: f64, station: f64 } {
    var buffer: [model.limits.sections]model.Section = undefined;
    const sections = model.sortedSections(surface, &buffer);
    var squares: f64 = 0;
    var area_sum: f64 = 0;
    var moment: f64 = 0;
    if (sections.len > 1) for (sections[0 .. sections.len - 1], sections[1..]) |inner, outer| {
        const width = outer.y - inner.y;
        squares += width * (inner.chord * inner.chord + inner.chord * outer.chord + outer.chord * outer.chord) / 3;
        area_sum += width * (inner.chord + outer.chord) / 2;
        moment += width * (inner.chord * (2 * inner.y + outer.y) + outer.chord * (inner.y + 2 * outer.y)) / 6;
    };
    return .{
        .chord = if (area_sum > 0) squares / area_sum else 0,
        .station = if (area_sum > 0) moment / area_sum else 0,
    };
}

/// a CMA da superfície `surface` do avião `aircraft` (com a posição dela no tubo, se estiver montada num)
pub fn meanChord(aircraft: *const Aircraft, surface: *const model.Surface) MeanChord {
    var buffer: [model.limits.sections]model.Section = undefined;
    const sections = model.sortedSections(surface, &buffer);
    const found = chordAndStation(surface);
    const x_leading = model.tailOnBoom(aircraft, surface).x - model.sectionAt(sections, found.station, "x_offset");
    return .{ .chord = found.chord, .station = found.station, .x_leading = x_leading, .x_center = x_leading - aerodynamic_center_fraction * found.chord };
}

/// o avião derivado: as referências, a CMA da asa principal, a massa seca, o CG e as inércias. Quem precisa de
/// qualquer um desses números recebe um `Model` em vez de recalcular
pub const Model = struct {
    /// área de referência (m²): `Sref` do avião, ou a área da asa principal
    reference_area: f64,
    /// corda de referência (m): `cref` do avião, ou a CMA da asa principal
    reference_chord: f64,
    /// envergadura de referência (m): `bref` do avião, ou a envergadura da asa principal
    reference_span: f64,
    /// a CMA da asa principal (a primeira superfície ligada com papel "wing"); null sem asa
    wing: ?MeanChord,
    /// massa seca (kg), CG (m) e tensor de inércia no CG (kg·m²), pela soma dos itens (`params.dryMass`)
    mass: f64,
    cg: [3]f64,
    inertia: [3][3]f64,

    /// deriva o modelo do avião `aircraft`
    pub fn derive(aircraft: *const Aircraft) Model {
        const references = params.references(aircraft);
        const dry = params.dryMass(aircraft);
        const main_wing = params.firstSurface(aircraft, "wing");
        return .{
            .reference_area = references[0],
            .reference_chord = references[1],
            .reference_span = references[2],
            .wing = if (main_wing) |surface| meanChord(aircraft, surface) else null,
            .mass = dry.m,
            .cg = dry.cg,
            .inertia = dry.I,
        };
    }

    /// uma posição x (m) em porcentagem da corda de referência, medida do bordo de ataque da CMA da asa
    pub fn percentOfChord(derived_model: *const Model, x: f64) f64 {
        const wing_chord = derived_model.wing orelse return std.math.nan(f64);
        return (wing_chord.x_leading - x) / derived_model.reference_chord * 100;
    }
};

/// o eixo de um comando do piloto, na ordem da mistura das superfícies (`Control.gains`)
pub const CommandAxis = enum(u2) { pitch, roll, yaw };

/// o curso do comando `axis` no avião (graus, positivo): o menor dos cursos (para cima e para baixo) das superfícies
/// que respondem a ele, dividido pelo ganho da mistura; null se nenhuma delas tem curso no arquivo
pub fn commandTravel(aircraft: *const Aircraft, axis: CommandAxis) ?f64 {
    var travel: ?f64 = null;
    for (aircraft.surfaces) |surface| {
        if (!surface.enabled) continue;
        for (surface.controls) |control| {
            const gain = @abs(control.gains()[@intFromEnum(axis)]);
            if (gain == 0) continue;
            const up = control.deflection_up orelse continue;
            const down = control.deflection_down orelse continue;
            const reach = @min(up, down) / gain;
            travel = if (travel) |previous| @min(previous, reach) else reach;
        }
    }
    return travel;
}

/// a revisão do avião: muda quando qualquer valor do avião muda (o resumo do avião inteiro em JSON). Quem guarda algo
/// calculado para um avião (as tabelas da Missão, os MTOW salvos) compara a revisão, e não o nome ou meia dúzia de
/// campos. O refino dos solvers fica de fora: a tela põe o "Refino dos Solvers" no avião de cada rodada, e isso não
/// é outro avião
pub fn revision(aircraft: *const Aircraft) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    var buffer: [4096]u8 = undefined;
    var hashing: HashingWriter = .{ .hasher = &hasher, .interface = .{ .vtable = &HashingWriter.vtable, .buffer = &buffer } };
    var without_refinement = aircraft.*;
    without_refinement.numerics = .{};
    std.json.Stringify.value(without_refinement, .{ .emit_null_optional_fields = false }, &hashing.interface) catch {};
    hashing.interface.flush() catch {};
    return hasher.final();
}

/// um `std.Io.Writer` que só passa os bytes pelo resumo (sem guardar o texto)
const HashingWriter = struct {
    hasher: *std.hash.Wyhash,
    interface: std.Io.Writer,

    const vtable: std.Io.Writer.VTable = .{ .drain = drain };

    fn drain(writer: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *HashingWriter = @fieldParentPtr("interface", writer);
        self.hasher.update(writer.buffered());
        writer.end = 0;
        var consumed: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            self.hasher.update(bytes);
            consumed += bytes.len;
        }
        const last = data[data.len - 1];
        for (0..splat) |_| self.hasher.update(last);
        return consumed + last.len * splat;
    }
};

test "o curso do comando é o menor curso das superfícies que respondem a ele" {
    const elevator = [_]model.Control{.{ .kind = "elevator", .deflection_up = 25, .deflection_down = 20 }};
    const ailerons = [_]model.Control{.{ .kind = "aileron" }};
    const surfaces = [_]model.Surface{ .{ .controls = &elevator }, .{ .controls = &ailerons } };
    const plane: Aircraft = .{ .surfaces = &surfaces };
    try std.testing.expectEqual(@as(?f64, 20), commandTravel(&plane, .pitch));
    try std.testing.expectEqual(@as(?f64, null), commandTravel(&plane, .roll));
}

test "a revisão muda com qualquer valor do avião" {
    var plane: Aircraft = .{};
    const before = revision(&plane);
    try std.testing.expectEqual(before, revision(&plane));
    plane.mass.base_mass += 0.1;
    try std.testing.expect(revision(&plane) != before);
}

test "a CMA de uma asa retangular é a corda, no meio da semienvergadura" {
    var sections = [_]model.Section{ .{ .y = 0, .chord = 0.4 }, .{ .y = 1.2, .chord = 0.4 } };
    const surface: model.Surface = .{ .sections = &sections };
    const found = chordAndStation(&surface);
    try std.testing.expectApproxEqAbs(@as(f64, 0.4), found.chord, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.6), found.station, 1e-12);
}

test "a CMA de uma asa trapezoidal: c̄ = (2/3) c_r (1 + λ + λ²)/(1 + λ) (Raymer, eq. 7.5 — a conferir no PDF)" {
    var sections = [_]model.Section{ .{ .y = 0, .chord = 0.5 }, .{ .y = 1.0, .chord = 0.25 } };
    const surface: model.Surface = .{ .sections = &sections };
    const taper = 0.5;
    const expected = 2.0 / 3.0 * 0.5 * (1 + taper + taper * taper) / (1 + taper);
    try std.testing.expectApproxEqRel(expected, chordAndStation(&surface).chord, 1e-12);
}
