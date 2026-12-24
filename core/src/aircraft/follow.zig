//! O que anda junto com um motor. Uma massa pontual, um compartimento ou um corpo com `follow = "motor 1"` anda com
//! esse motor: mover o motor move a peça do mesmo tanto, e o CG atualiza. O que está dentro de quem anda também anda
//! (a massa no compartimento, o compartimento no corpo), a não ser que ela diga outro motor. As posições continuam no
//! arquivo em coordenadas do avião, como sempre; a ligação é só o nome do motor.
//!
//! A massa do próprio motor (`Propulsion.carries_mass`) fica no meio do corpo dele e a da hélice no disco da hélice
//! (`motorMassPoints`); `dryMass` as soma. Desligada, como nos arquivos antigos, nada muda.
const std = @import("std");
const model = @import("aircraft.zig");
const skeleton = @import("skeleton.zig");
const vec3 = @import("vec3.zig");

const Aircraft = model.Aircraft;
const V3 = vec3.V3;

/// quantas massas pontuais podem seguir um motor (as mesmas 128 que `dryMass` soma)
pub const max_items = 128;

/// as peças que andam com um motor, pelos índices nas listas do avião
pub const Followers = struct {
    items: std.StaticBitSet(max_items) = .initEmpty(),
    compartments: std.StaticBitSet(model.limits.compartments) = .initEmpty(),
    /// 0 é a fuselagem principal; os seguintes, `bodies` (a ordem de `Aircraft.bodyAt`)
    bodies: std.StaticBitSet(model.limits.bodies + 1) = .initEmpty(),

    /// quantas peças andam com o motor
    pub fn count(followers: Followers) usize {
        return followers.items.count() + followers.compartments.count() + followers.bodies.count();
    }
};

/// as peças que andam com o motor `motor_name`: as que dizem o nome dele e as que estão dentro delas sem dizer outro
pub fn of(ac: *const Aircraft, motor_name: []const u8) Followers {
    var found: Followers = .{};
    if (motor_name.len == 0) return found;
    const body_count = @min(ac.bodyCount(), model.limits.bodies + 1);
    for (0..body_count) |index| if (std.mem.eql(u8, ac.bodyAt(index).follow, motor_name)) found.bodies.set(index);
    for (ac.compartments[0..@min(ac.compartments.len, model.limits.compartments)], 0..) |compartment, index| {
        const follows = if (compartment.follow.len > 0) std.mem.eql(u8, compartment.follow, motor_name) else movedBody(ac, &found, compartment.host);
        if (follows) found.compartments.set(index);
    }
    for (ac.mass.items[0..@min(ac.mass.items.len, max_items)], 0..) |item, index| {
        const follows = if (item.follow.len > 0) std.mem.eql(u8, item.follow, motor_name) else movedCompartment(ac, &found, item.place);
        if (follows) found.items.set(index);
    }
    return found;
}

fn movedBody(ac: *const Aircraft, found: *const Followers, name: []const u8) bool {
    if (name.len == 0) return false;
    var iterator = found.bodies.iterator(.{});
    while (iterator.next()) |index| if (std.mem.eql(u8, ac.bodyAt(index).name, name)) return true;
    return false;
}

fn movedCompartment(ac: *const Aircraft, found: *const Followers, name: []const u8) bool {
    if (name.len == 0) return false;
    var iterator = found.compartments.iterator(.{});
    while (iterator.next()) |index| if (std.mem.eql(u8, ac.compartments[index].name, name)) return true;
    return false;
}

/// o avião com o motor `motor_index` e tudo o que anda com ele movidos de `delta` (m, eixos do avião). As listas que
/// mudam são cópias em `memory`; o avião de entrada fica como estava
pub fn moved(memory: std.mem.Allocator, ac: *const Aircraft, motor_index: usize, delta: V3) !Aircraft {
    var result = ac.*;
    const motors = try memory.dupe(model.Propulsion, ac.propulsion);
    const unit = &motors[motor_index];
    unit.x += delta[0];
    unit.y += delta[1];
    unit.z += delta[2];
    result.propulsion = motors;
    const followers = of(ac, ac.propulsion[motor_index].name);
    if (followers.items.count() > 0) {
        const items = try memory.dupe(model.PointMass, ac.mass.items);
        var iterator = followers.items.iterator(.{});
        while (iterator.next()) |index| {
            items[index].x += delta[0];
            items[index].y += delta[1];
            items[index].z += delta[2];
        }
        result.mass.items = items;
    }
    if (followers.compartments.count() > 0) {
        const compartments = try memory.dupe(model.Compartment, ac.compartments);
        var iterator = followers.compartments.iterator(.{});
        while (iterator.next()) |index| {
            compartments[index].x += delta[0];
            compartments[index].y += delta[1];
            compartments[index].z += delta[2];
        }
        result.compartments = compartments;
    }
    if (followers.bodies.isSet(0)) result.fuselage = movedBodyCopy(ac.fuselage, delta);
    if (ac.bodies.len > 0 and followers.bodies.count() > @intFromBool(followers.bodies.isSet(0))) {
        const bodies = try memory.dupe(model.Fuselage, ac.bodies);
        for (bodies, 1..) |*body, index| if (followers.bodies.isSet(index)) {
            body.* = movedBodyCopy(body.*, delta);
        };
        result.bodies = bodies;
    }
    return result;
}

/// o corpo movido de `delta`: o nariz e o ponto das forças (as estações e as chapas saem do nariz)
pub fn movedBodyCopy(body: model.Fuselage, delta: V3) model.Fuselage {
    var result = body;
    result.x_nose += delta[0];
    result.y += delta[1];
    result.z += delta[2];
    if (body.aero_point) |point| result.aero_point = vec3.add(point, delta);
    return result;
}

/// onde a massa de um motor com `carries_mass` fica: a do motor no meio do corpo dele, a da hélice no disco
pub const MassPoints = struct { motor: V3, propeller: V3 };

/// os pontos da massa do motor e da hélice (`carries_mass`)
pub fn motorMassPoints(unit: model.Propulsion) MassPoints {
    return .{ .motor = skeleton.motorCenter(unit), .propeller = .{ unit.x, unit.y, unit.z } };
}

/// o nome da massa pontual que repete a massa de um motor que já a leva (`carries_mass`): o item "<motor>: motor" ou
/// "<motor>: hélice" que o Dimensionamento gravava. null quando não há repetição
pub fn repeatedMass(ac: *const Aircraft, unit: model.Propulsion) ?[]const u8 {
    if (!unit.carries_mass or ac.mass.include_propulsion) return null;
    for (ac.mass.items) |item| {
        if (!std.mem.startsWith(u8, item.name, unit.name)) continue;
        const rest = item.name[unit.name.len..];
        if (std.mem.eql(u8, rest, ": motor") or std.mem.eql(u8, rest, ": hélice")) return item.name;
    }
    return null;
}

// ------------------------------------------------------------------ testes

const params = @import("params.zig");

/// `comptime`: a lista do motor fica na memória do programa, não na pilha desta função
fn testPlane(comptime carries: bool) Aircraft {
    return .{
        .propulsion = &.{.{ .name = "motor 1", .x = 0.5, .motor = .{ .mass = 0.3 }, .propeller = .{ .mass = 0 }, .carries_mass = carries }},
        .mass = .{ .base_mass = 6.33, .base_cg = .{ 0, 0, 0 } },
    };
}

test "motor de 0,3 kg num avião de 6,63 kg: 10 cm para a frente andam o CG 4,5 mm" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const plane = testPlane(true);
    const before = params.dryMass(&plane);
    try std.testing.expectApproxEqAbs(6.63, before.m, 1e-12);
    const after = params.dryMass(&try moved(arena.allocator(), &plane, 0, .{ 0.1, 0, 0 }));
    // 0,3 kg · 0,1 m / 6,63 kg = 4,52 mm
    try std.testing.expectApproxEqAbs(0.3 * 0.1 / 6.63, after.cg[0] - before.cg[0], 1e-12);
    try std.testing.expectApproxEqAbs(4.5e-3, after.cg[0] - before.cg[0], 0.05e-3);
}

test "arquivo antigo (massa fora do motor): mover o motor não muda a massa nem o CG" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const plane = testPlane(false);
    const before = params.dryMass(&plane);
    const after = params.dryMass(&try moved(arena.allocator(), &plane, 0, .{ 0.1, 0, 0 }));
    try std.testing.expectEqual(before.m, after.m);
    try std.testing.expectEqual(before.cg, after.cg);
    try std.testing.expectApproxEqAbs(6.33, before.m, 1e-12);
}

test "o corpo preso ao motor leva o compartimento e a elétrica dentro dele; o resto fica" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const plane: Aircraft = .{
        .fuselage = .{ .name = "carga", .enabled = true },
        .bodies = &.{.{ .name = "sótão", .enabled = true, .x_nose = 0.4, .follow = "motor 1" }},
        .compartments = &.{
            .{ .name = "elétrica", .host = "sótão", .x = 0.2 },
            .{ .name = "carga paga", .host = "carga", .x = 0.0 },
            .{ .name = "servo", .host = "sótão", .follow = "motor 2", .x = 0.1 },
        },
        .propulsion = &.{ .{ .name = "motor 1", .x = 0.5 }, .{ .name = "motor 2", .x = -0.5 } },
        .mass = .{ .items = &.{
            .{ .name = "bateria", .mass = 0.4, .x = 0.2, .place = "elétrica" },
            .{ .name = "carga", .mass = 2.0, .place = "carga paga" },
            .{ .name = "ESC", .mass = 0.05, .x = 0.3, .follow = "motor 1" },
            .{ .name = "solta", .mass = 0.05 },
        } },
    };
    const followers = of(&plane, "motor 1");
    try std.testing.expectEqual(@as(usize, 4), followers.count());
    try std.testing.expect(followers.bodies.isSet(1) and !followers.bodies.isSet(0));
    try std.testing.expect(followers.compartments.isSet(0) and !followers.compartments.isSet(1) and !followers.compartments.isSet(2));
    try std.testing.expect(followers.items.isSet(0) and followers.items.isSet(2) and !followers.items.isSet(1) and !followers.items.isSet(3));
    const after = try moved(arena.allocator(), &plane, 0, .{ 0.1, 0, 0.02 });
    try std.testing.expectApproxEqAbs(0.6, after.propulsion[0].x, 1e-12);
    try std.testing.expectEqual(@as(f64, -0.5), after.propulsion[1].x);
    try std.testing.expectApproxEqAbs(0.5, after.bodies[0].x_nose, 1e-12);
    try std.testing.expectApproxEqAbs(0.3, after.compartments[0].x, 1e-12);
    try std.testing.expectEqual(@as(f64, 0.1), after.compartments[2].x);
    try std.testing.expectApproxEqAbs(0.3, after.mass.items[0].x, 1e-12);
    try std.testing.expectApproxEqAbs(0.02, after.mass.items[0].z, 1e-12);
    try std.testing.expectEqual(@as(f64, 0), after.mass.items[1].x);
    try std.testing.expectApproxEqAbs(0.4, after.mass.items[2].x, 1e-12);
    try std.testing.expectEqual(@as(f64, 0.6), after.fuselage.x_nose);
    try std.testing.expectEqual(@as(f64, 0.4), plane.bodies[0].x_nose); // a entrada fica como estava
}

test "a massa do motor que já está num item aparece como repetida" {
    const plane: Aircraft = .{
        .propulsion = &.{.{ .name = "motor 1", .carries_mass = true }},
        .mass = .{ .items = &.{ .{ .name = "sistemas" }, .{ .name = "motor 1: motor" } } },
    };
    try std.testing.expectEqualStrings("motor 1: motor", repeatedMass(&plane, plane.propulsion[0]).?);
    const without: Aircraft = .{ .propulsion = &.{.{ .name = "motor 1", .carries_mass = true }} };
    try std.testing.expect(repeatedMass(&without, without.propulsion[0]) == null);
}
