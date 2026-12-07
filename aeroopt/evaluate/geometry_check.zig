//! A geometria de um avião montado antes da nota: se as peças cabem juntas. O avião vira uma cena de caixas, discos
//! e pontos (`core.geometry`): um painel de superfície entre duas estações é uma caixa (a corda, o trecho da
//! envergadura e a espessura do perfil), a fuselagem e cada tubo são caixas, o motor é uma caixa pequena e a hélice
//! um disco; a carga LAPES é um ponto que tem de estar dentro de alguma caixa. O núcleo responde se a hélice acerta
//! alguma peça, se a carga ficou de fora, se o avião é uma peça só e se algo bate no chão parado ou girado no trem
//! principal até o ângulo de rotação (`params.geometria` do problema).
const std = @import("std");
const core = @import("aerosim");
const aircraft_model = @import("aircraft_model");

const geometry = core.geometry;
const model = aircraft_model.aircraft;
const skeleton = aircraft_model.skeleton;
const Aircraft = model.Aircraft;

/// o que conferir (o menu Restrições das Variáveis)
pub const Settings = struct {
    rotation: f64 = 12, // ° acima da atitude parada, girando no trem principal
    clearance: f64 = 0, // folga das peças ao chão, em fração da envergadura
    prop_clearance: f64 = 0.02, // folga da hélice ao chão, em fração do diâmetro
    one_piece: bool = false, // o avião tem de ser uma peça só (as caixas se encostam)
};

/// o resultado: quantos problemas e o texto deles
pub const Outcome = struct {
    problems: usize = 0,
    text: [160]u8 = undefined,
    text_len: usize = 0,

    /// o texto dos problemas ("" se cabe)
    pub fn why(outcome: *const Outcome) []const u8 {
        return outcome.text[0..outcome.text_len];
    }

    fn add(outcome: *Outcome, comptime format: []const u8, arguments: anytype) void {
        outcome.problems += 1;
        var out: std.Io.Writer = .fixed(outcome.text[outcome.text_len..]);
        if (outcome.text_len > 0) out.writeAll("; ") catch return;
        out.print(format, arguments) catch return;
        outcome.text_len += out.buffered().len;
    }
};

/// quem é cada peça da cena (para dizer o que bateu)
const Owner = enum(i32) { surface = 0, fuselage = 100, boom = 200, motor = 300, payload = 400, _ };

fn ownerName(owner: i32) []const u8 {
    if (owner >= @intFromEnum(Owner.payload)) return "a carga";
    if (owner >= @intFromEnum(Owner.motor)) return "o motor";
    if (owner >= @intFromEnum(Owner.boom)) return "o tubo";
    if (owner >= @intFromEnum(Owner.fuselage)) return "a fuselagem";
    return "uma superfície";
}

/// a cena do avião (as caixas das superfícies, da fuselagem, dos tubos e dos motores, os discos das hélices e o
/// ponto da carga), com o pivô no chão sob o trem principal e as duas atitudes: parado e girado
pub fn sceneOf(plane: *const Aircraft, settings: Settings) geometry.Scene {
    var scene: geometry.Scene = .{};
    var span: f64 = 0;
    for (plane.surfaces, 0..) |*surface, index| {
        if (!surface.enabled) continue;
        var buffer: [model.limits.sections * 3]skeleton.Station = undefined;
        const list = skeleton.stations(plane, surface, &buffer);
        if (!surface.vertical) span = @max(span, 2 * list[list.len - 1].s);
        for (0..list.len -| 1) |k| {
            const root = list[k];
            const tip = list[k + 1];
            const sides: []const f64 = if (surface.symmetric and !surface.vertical) &.{ 1, -1 } else &.{1};
            for (sides) |side| addPanel(&scene, root, tip, side, surface.vertical, @intCast(@intFromEnum(Owner.surface) + @as(i32, @intCast(index))));
        }
    }
    const fuselage = plane.fuselage;
    if (fuselage.enabled) addBox(&scene, .{ fuselage.x_nose - fuselage.length / 2, 0, fuselage.z }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ fuselage.length / 2, fuselage.width / 2, fuselage.height / 2 }, @intFromEnum(Owner.fuselage));
    for (plane.allBooms(), 0..) |boom, index| if (boom.enabled) {
        const start = boom.start();
        const end = boom.end();
        const along = unit(.{ end[0] - start[0], end[1] - start[1], end[2] - start[2] });
        const middle = boom.middle();
        addBox(&scene, middle, along, perpendicular(along), .{ boom.length / 2, boom.diameter / 2, boom.diameter / 2 }, @intFromEnum(Owner.boom) + @as(i32, @intCast(index)));
    };
    for (plane.propulsion, 0..) |unit_item, index| if (unit_item.enabled) {
        const owner = @intFromEnum(Owner.motor) + @as(i32, @intCast(index));
        const thrust = skeleton.thrustAxis(unit_item.tilt, unit_item.toe);
        const direction: f64 = if (unit_item.x < 0) 1 else -1; // propulsora: o motor à frente da hélice; tratora: atrás
        const position = [3]f64{ unit_item.x, unit_item.y, unit_item.z };
        const motor_center = [3]f64{ position[0] + thrust[0] * direction * 0.065, position[1] + thrust[1] * direction * 0.065, position[2] + thrust[2] * direction * 0.065 };
        addBox(&scene, motor_center, thrust, perpendicular(thrust), .{ 0.055, 0.035, 0.035 }, owner);
        if (scene.n < geometry.max_parts) {
            scene.parts[@intCast(scene.n)] = .{ .kind = .disc, .owner = owner, .c = position, .ax = .{ thrust[0], thrust[1], thrust[2], 0, 0, 0, 0, 0, 0 }, .h = .{ unit_item.propeller.D / 2, 0, 0 } };
            scene.n += 1;
        }
    };
    if (plane.payload.enabled and scene.n < geometry.max_parts) {
        scene.parts[@intCast(scene.n)] = .{ .kind = .point, .owner = @intFromEnum(Owner.payload), .c = .{ plane.payload.x, plane.payload.y, plane.payload.z } };
        scene.n += 1;
    }

    // o chão: o pivô sob o trem principal; parado, a outra perna toca o chão; girado, até o ângulo de rotação
    var legs: [model.limits.gear_legs]skeleton.Leg = undefined;
    const count = skeleton.gearLegs(plane.gear, &legs);
    const main = mainLeg(plane.gear, legs[0..count]);
    scene.pivot = .{ main.x, 0, main.z };
    const parked = parkedAttitude(plane.gear, legs[0..count], main);
    scene.n_att = 2;
    scene.att = .{ parked, @max(parked, std.math.degreesToRadians(settings.rotation)) };
    scene.clearance = settings.clearance * span;
    var diameter: f64 = 0;
    for (plane.propulsion) |unit_item| diameter = @max(diameter, unit_item.propeller.D);
    scene.prop_clearance = settings.prop_clearance * diameter;
    scene.need_connected = @intFromBool(settings.one_piece);
    return scene;
}

/// confere o avião
pub fn check(plane: *const Aircraft, settings: Settings) Outcome {
    const scene = sceneOf(plane, settings);
    const report = geometry.check(&scene);
    var outcome: Outcome = .{};
    if (report.n_hits > 0) {
        const other = scene.parts[@intCast(report.hit_b[0])].owner;
        outcome.add("a hélice acerta {s}", .{ownerName(other)});
    }
    if (report.n_outside > 0) outcome.add("a carga fica fora do avião", .{});
    if (settings.one_piece and report.n_groups > 1) outcome.add("o avião não é uma peça só ({d} pedaços)", .{report.n_groups});
    if (report.low[0] < 0) outcome.add("{s} bate no chão parado", .{ownerName(scene.parts[@intCast(report.low_part[0])].owner)});
    if (report.low[1] < 0 and report.low[0] >= 0) outcome.add("{s} bate no chão girado a {d:.0}°", .{ ownerName(scene.parts[@intCast(report.low_part[1])].owner), std.math.radiansToDegrees(scene.att[1]) });
    return outcome;
}

/// a perna principal (a do trem principal, no centro entre as duas rodas)
fn mainLeg(gear: model.Gear, legs: []const skeleton.Leg) skeleton.Leg {
    if (!std.mem.eql(u8, gear.layout, "custom")) return .{ .x = gear.main_x, .y = 0, .z = gear.main_z };
    for (gear.custom) |leg| if (std.mem.eql(u8, leg.kind, "main")) return .{ .x = leg.x, .y = 0, .z = leg.z };
    return if (legs.len > 0) legs[0] else .{ .x = 0, .y = 0, .z = 0.2 };
}

/// a atitude parada: a outra perna (a do nariz ou a bequilha) também toca o chão. Altura de um ponto sobre o chão
/// girado θ em volta do pivô: Δx sen θ − Δz cos θ (z para baixo); a perna toca quando ela é zero, tan θ = Δz / Δx
fn parkedAttitude(gear: model.Gear, legs: []const skeleton.Leg, main: skeleton.Leg) f64 {
    const other: skeleton.Leg = blk: {
        if (std.mem.eql(u8, gear.layout, "custom")) {
            for (gear.custom) |leg| if (!std.mem.eql(u8, leg.kind, "main")) break :blk .{ .x = leg.x, .y = leg.y, .z = leg.z };
            return 0;
        }
        if (legs.len == 0) return 0;
        break :blk legs[0];
    };
    const dx = other.x - main.x;
    if (@abs(dx) < 1e-6) return 0;
    return std.math.atan((other.z - main.z) / dx);
}

fn addPanel(scene: *geometry.Scene, root: skeleton.Station, tip: skeleton.Station, side: f64, vertical: bool, owner: i32) void {
    const mirror = [3]f64{ 1, side, 1 };
    const root_le = [3]f64{ root.le[0], root.le[1] * mirror[1], root.le[2] };
    const tip_le = [3]f64{ tip.le[0], tip.le[1] * mirror[1], tip.le[2] };
    const span_direction = unit(.{ 0, tip_le[1] - root_le[1], tip_le[2] - root_le[2] });
    if (std.math.isNan(span_direction[0])) return;
    const length = @sqrt(sq(tip_le[1] - root_le[1]) + sq(tip_le[2] - root_le[2]));
    const chord = (root.chord + tip.chord) / 2;
    const sweep = @abs(tip_le[0] - root_le[0]);
    const center = [3]f64{ (root_le[0] + tip_le[0]) / 2 - chord / 2, (root_le[1] + tip_le[1]) / 2, (root_le[2] + tip_le[2]) / 2 };
    const thickness = 0.12 * chord; // espessura típica de perfil (a caixa envolve o perfil)
    _ = vertical;
    addBox(scene, center, .{ 1, 0, 0 }, span_direction, .{ chord / 2 + sweep / 2, length / 2, thickness / 2 }, owner);
}

/// uma caixa com o primeiro eixo `first` e o segundo `second` (o terceiro sai do produto vetorial)
fn addBox(scene: *geometry.Scene, center: [3]f64, first: [3]f64, second: [3]f64, half: [3]f64, owner: i32) void {
    if (scene.n >= geometry.max_parts) return;
    const third = unit(cross(first, second));
    const fixed_second = unit(cross(third, first));
    scene.parts[@intCast(scene.n)] = .{ .kind = .box, .owner = owner, .c = center, .ax = .{ first[0], first[1], first[2], fixed_second[0], fixed_second[1], fixed_second[2], third[0], third[1], third[2] }, .h = half };
    scene.n += 1;
}

/// um vetor unitário perpendicular a `direction`
fn perpendicular(direction: [3]f64) [3]f64 {
    const helper: [3]f64 = if (@abs(direction[1]) < 0.9) .{ 0, 1, 0 } else .{ 1, 0, 0 };
    return unit(cross(cross(direction, helper), direction));
}

fn cross(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

fn unit(v: [3]f64) [3]f64 {
    const length = @sqrt(sq(v[0]) + sq(v[1]) + sq(v[2]));
    if (!(length > 1e-12)) return .{ std.math.nan(f64), 0, 0 };
    return .{ v[0] / length, v[1] / length, v[2] / length };
}

fn sq(x: f64) f64 {
    return x * x;
}

test "um avião de exemplo cabe, e uma hélice enorme bate no chão" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const io = std.testing.io;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, "../data/aircraft/Convencional_original.aero", memory, .limited(1 << 24)) catch return error.SkipZigTest;
    var diagnosis: model.Diag = .{};
    var loaded = model.parse(std.testing.allocator, bytes, &diagnosis) catch return error.SkipZigTest;
    defer loaded.deinit();
    const plane = loaded.ac;
    const fine = check(&plane, .{ .rotation = 0 });
    try std.testing.expect(sceneOf(&plane, .{}).n > 4);
    var giant = plane;
    const units = try memory.dupe(model.Propulsion, plane.propulsion);
    for (units) |*unit_item| unit_item.propeller.D = 5;
    giant.propulsion = units;
    const bad = check(&giant, .{ .rotation = 0 });
    try std.testing.expect(bad.problems > fine.problems);
}
