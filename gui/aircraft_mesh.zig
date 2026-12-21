//! As peças de um avião prontas para a vista 3D (`view3d`): o esqueleto do AeroDrive (`aircraft_model.skeleton`)
//! virado em triângulos com a cor e a sombra de cada tipo, a caixa que envolve o avião, o raio que escolhe a peça
//! clicada e o corte da vista lateral. A Montagem do aerosim e a Visão dos Projetos da equipe desenham por aqui.
const std = @import("std");
const rl = @import("raylib");
const aircraft_model = @import("aircraft_model");
const view3d = @import("view3d.zig");

const model = aircraft_model.aircraft;
const skeleton = aircraft_model.skeleton;
const Diagnosis = model.Diag;

pub const Triangle = struct {
    a: view3d.Body,
    b: view3d.Body,
    c: view3d.Body,
    color: rl.Color,
    component: u16 = 0, // a peça da GUI a que o triângulo pertence (`Mesh.components`)
};

/// as peças de um avião prontas para a vista 3D: cada triângulo com a cor e a sombra
pub const Mesh = struct {
    skeleton: skeleton.Skeleton,
    arena: std.heap.ArenaAllocator,
    solid: []Triangle, // opacos (desenhados primeiro)
    translucent: []Triangle, // disco da hélice, tanque, líquido
    low: view3d.Body, // caixa que envolve o avião (corpo)
    high: view3d.Body,
    piece_count: usize,
    components: []const []const u8 = &.{}, // as chaves da GUI das peças ("surface:0", "prop:1", "gear"...)

    /// libera tudo
    pub fn deinit(mesh: *Mesh) void {
        mesh.skeleton.deinit();
        mesh.arena.deinit();
    }

    /// o centro da caixa
    pub fn center(mesh: *const Mesh) view3d.Body {
        return .{ 0.5 * (mesh.low[0] + mesh.high[0]), 0.5 * (mesh.low[1] + mesh.high[1]), 0.5 * (mesh.low[2] + mesh.high[2]) };
    }

    /// o maior lado da caixa (m)
    pub fn size(mesh: *const Mesh) f64 {
        return @max(mesh.high[0] - mesh.low[0], @max(mesh.high[1] - mesh.low[1], mesh.high[2] - mesh.low[2]));
    }

    /// desenha os triângulos (dentro de `View.begin`/`end`)
    pub fn draw(mesh: *const Mesh) void {
        mesh.drawMoving(null, .{ 0, 0, 0 });
    }

    /// desenha com a peça `moving` deslocada de `offset` (o arraste, antes de soltar o mouse)
    pub fn drawMoving(mesh: *const Mesh, moving: ?u16, offset: view3d.Body) void {
        for ([2][]Triangle{ mesh.solid, mesh.translucent }) |list| for (list) |t| {
            if (moving != null and moving.? == t.component) {
                view3d.triangle(add(t.a, offset), add(t.b, offset), add(t.c, offset), t.color);
            } else view3d.triangle(t.a, t.b, t.c, t.color);
        };
    }

    /// a peça que um raio pegou e a distância do olho até ela
    pub const Hit = struct { component: u16, distance: f64 };

    /// a peça mais perto do olho que o raio (`View.ray`) cruza, e a distância até ela; nulo se não pega nenhuma
    pub fn pick(mesh: *const Mesh, ray: [2]view3d.Body) ?Hit {
        var best: ?Hit = null;
        for ([2][]Triangle{ mesh.solid, mesh.translucent }) |list| for (list) |t| {
            const distance = rayHits(ray, .{ t.a, t.b, t.c }) orelse continue;
            if (best == null or distance < best.?.distance) best = .{ .component = t.component, .distance = distance };
        };
        return best;
    }

    /// desenha só o que fica do lado `point[axis] >= at` do plano (o corte: a vista lateral cortada no plano de
    /// simetria, sem a metade da frente). O triângulo que o plano atravessa é recortado nele
    pub fn drawCut(mesh: *const Mesh, axis: usize, at: f64) void {
        for (mesh.solid) |t| cutTriangle(t, axis, at);
        for (mesh.translucent) |t| cutTriangle(t, axis, at);
    }
};

fn add(a: view3d.Body, b: view3d.Body) view3d.Body {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

/// a distância ao longo do raio (origem, direção) até o triângulo `corners`, ou nulo se não cruza (Möller e Trumbore,
/// "Fast, minimum storage ray-triangle intersection", J. Graphics Tools 2(1), 1997). A distância sai nas unidades da
/// direção (metros, se ela é unitária)
fn rayHits(ray: [2][3]f64, corners: [3][3]f64) ?f64 {
    const origin, const direction = ray;
    const edge1 = difference(corners[1], corners[0]);
    const edge2 = difference(corners[2], corners[0]);
    const across = crossOf(direction, edge2);
    const determinant = dotOf(edge1, across);
    if (@abs(determinant) < 1e-12) return null; // o raio corre paralelo ao triângulo
    const inverse = 1 / determinant;
    const from_corner = difference(origin, corners[0]);
    const weight1 = inverse * dotOf(from_corner, across); // as coordenadas baricêntricas do ponto em que o raio cruza
    if (weight1 < 0 or weight1 > 1) return null;
    const turned = crossOf(from_corner, edge1);
    const weight2 = inverse * dotOf(direction, turned);
    if (weight2 < 0 or weight1 + weight2 > 1) return null;
    const distance = inverse * dotOf(edge2, turned);
    return if (distance > 0) distance else null;
}

fn difference(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn dotOf(a: [3]f64, b: [3]f64) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn crossOf(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

/// o pedaço do triângulo do lado de cá do plano (Sutherland–Hodgman com um plano só): sobra nada, um triângulo ou
/// um quadrilátero (dois triângulos)
fn cutTriangle(t: Triangle, axis: usize, at: f64) void {
    const corners = [3]view3d.Body{ t.a, t.b, t.c };
    var kept: [4]view3d.Body = undefined;
    var count: usize = 0;
    for (0..3) |i| {
        const here = corners[i];
        const next = corners[(i + 1) % 3];
        const here_in = here[axis] >= at;
        const next_in = next[axis] >= at;
        if (here_in) {
            kept[count] = here;
            count += 1;
        }
        if (here_in != next_in) {
            const fraction = (at - here[axis]) / (next[axis] - here[axis]);
            kept[count] = .{ here[0] + fraction * (next[0] - here[0]), here[1] + fraction * (next[1] - here[1]), here[2] + fraction * (next[2] - here[2]) };
            count += 1;
        }
    }
    if (count >= 3) view3d.triangle(kept[0], kept[1], kept[2], t.color);
    if (count == 4) view3d.triangle(kept[0], kept[2], kept[3], t.color);
}

/// as peças do avião `ac` pelo esqueleto do AeroDrive
pub fn buildMesh(gpa: std.mem.Allocator, ac: *const model.Aircraft, diagnosis: *Diagnosis) !Mesh {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const allocator = arena.allocator();
    var built = try skeleton.build(gpa, ac, diagnosis);
    errdefer built.deinit();
    var solid: std.ArrayList(Triangle) = .empty;
    var translucent: std.ArrayList(Triangle) = .empty;
    var low: view3d.Body = .{ std.math.inf(f64), std.math.inf(f64), std.math.inf(f64) };
    var high: view3d.Body = .{ -std.math.inf(f64), -std.math.inf(f64), -std.math.inf(f64) };
    var keys: std.ArrayList([]const u8) = .empty;
    for (built.pieces) |piece| {
        const component: u16 = blk: {
            for (keys.items, 0..) |key, k| if (std.mem.eql(u8, key, piece.component)) break :blk @intCast(k);
            try keys.append(allocator, try allocator.dupe(u8, piece.component));
            break :blk @intCast(keys.items.len - 1);
        };
        const rgba = skeleton.rgba(piece.color);
        const color: rl.Color = .{ .r = @intFromFloat(rgba[0] * 255), .g = @intFromFloat(rgba[1] * 255), .b = @intFromFloat(rgba[2] * 255), .a = @intFromFloat(rgba[3] * 255) };
        const list = if (rgba[3] < 1) &translucent else &solid;
        for (piece.mesh.f) |face| {
            const a = piece.mesh.v[face[0]];
            const b = piece.mesh.v[face[1]];
            const c = piece.mesh.v[face[2]];
            try list.append(allocator, .{ .a = a, .b = b, .c = c, .color = view3d.shaded(a, b, c, color), .component = component });
        }
        for (piece.mesh.v) |point| {
            for (0..3) |k| {
                low[k] = @min(low[k], point[k]);
                high[k] = @max(high[k], point[k]);
            }
        }
    }
    if (solid.items.len + translucent.items.len == 0) {
        low = .{ -0.5, -0.5, -0.1 };
        high = .{ 0.5, 0.5, 0.1 };
    }
    return .{ .skeleton = built, .arena = arena, .solid = solid.items, .translucent = translucent.items, .low = low, .high = high, .piece_count = built.pieces.len, .components = keys.items };
}

test "o raio cruza o triângulo na distância certa e passa ao lado dele" {
    const floor = [3][3]f64{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } }; // no plano z = 0
    // de 2 m acima (z para baixo no corpo: z = −2), descendo: cruza a 2 m
    try std.testing.expectApproxEqAbs(@as(f64, 2), rayHits(.{ .{ 0.2, 0.2, -2 }, .{ 0, 0, 1 } }, floor).?, 1e-12);
    try std.testing.expect(rayHits(.{ .{ 0.8, 0.8, -2 }, .{ 0, 0, 1 } }, floor) == null); // fora (u + v > 1)
    try std.testing.expect(rayHits(.{ .{ 0.2, 0.2, -2 }, .{ 0, 0, -1 } }, floor) == null); // o triângulo fica atrás
    try std.testing.expect(rayHits(.{ .{ 0.2, 0.2, -2 }, .{ 1, 0, 0 } }, floor) == null); // paralelo
}
