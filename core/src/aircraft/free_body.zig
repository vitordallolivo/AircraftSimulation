//! A fuselagem livre: o avião descreve blocos (a carga, a elétrica num bloco só, o motor...), cada um numa posição ou
//! encostado num lado de outro bloco; volumes, as caixas retas que envolvem alguns blocos; e ligações entre volumes
//! (encostados ou por um tubo). Não há lista de tipos: o formato sai dos blocos.
//!
//! `build` confere o arranjo (bloco sem vizinho, blocos ou volumes que se cruzam, volume solto) e escreve no avião o que
//! as análises já usam: um corpo de estações quadradas por volume (com o arrasto pela forma), um compartimento e uma
//! massa por bloco, a massa da casca e um tubo por ligação. Os nomes do que escreveu ficam em `generated`, e o próximo
//! `build` troca só essas peças. Sem blocos nada muda.
const std = @import("std");
const model = @import("aircraft.zig");
const params = @import("params.zig");

const Aircraft = model.Aircraft;

/// a viscosidade do ar (Pa s): a mesma de `physics.section.reynolds` (ar a 15 °C)
const air_viscosity = 1.81e-5;
/// o fator de massa aparente k2 − k1 do corpo: o padrão da etapa Motores e montagem
const munk_factor = 0.9;
/// o fator de interferência asa-fuselagem R_wf (Roskam VI §4.3; a conferir no PDF)
const interference = 1.1;
/// o raio do canto das estações dos volumes (m): caixas retas
const corner = 0.004;
/// a distância (m) em que duas faces contam como encostadas
const touch_tolerance = 1e-4;
/// a distância (m) entre a raiz de uma superfície e a face de um volume para ela contar como presa nele
const surface_reach = 0.02;

/// uma caixa: o centro e as medidas (x, y, z), nas coordenadas do avião (x para a frente, z para baixo)
pub const Box = struct {
    center: [3]f64,
    size: [3]f64,

    /// o canto de menor coordenada no eixo `axis`
    pub fn low(box: Box, axis: usize) f64 {
        return box.center[axis] - box.size[axis] / 2;
    }

    /// o canto de maior coordenada no eixo `axis`
    pub fn high(box: Box, axis: usize) f64 {
        return box.center[axis] + box.size[axis] / 2;
    }

    /// quanto as duas caixas se cruzam no eixo `axis` (negativo: separadas)
    fn overlap(box: Box, other: Box, axis: usize) f64 {
        return @min(box.high(axis), other.high(axis)) - @max(box.low(axis), other.low(axis));
    }

    /// as duas caixas têm volume em comum (encostar não conta)
    pub fn crosses(box: Box, other: Box) bool {
        for (0..3) |axis| if (box.overlap(other, axis) <= 1e-9) return false;
        return true;
    }

    /// as duas caixas se tocam por uma face
    pub fn touches(box: Box, other: Box) bool {
        var flat: usize = 0;
        for (0..3) |axis| {
            const shared = box.overlap(other, axis);
            if (@abs(shared) <= touch_tolerance) flat += 1 else if (shared < 0) return false;
        }
        return flat == 1;
    }
};

/// um bloco já no lugar: o nome (o do bloco, ou "<nome> espelho" na cópia) e a caixa
pub const Placed = struct { name: []const u8, block: model.Block, box: Box };

/// o que impede o arranjo
pub const Problem = struct {
    kind: enum { bloco_sem_vizinho, blocos_cruzam, volume_vazio, volumes_cruzam, volume_solto, ligacao_sem_volume, nao_encosta, pecas_demais },
    first: []const u8,
    second: []const u8 = "",
};

/// o resultado de `build`: o avião com as peças da fuselagem livre, ou o de antes e o problema
pub const Built = struct {
    aircraft: Aircraft,
    problem: ?Problem = null,
    placed: []const Placed = &.{},
    volumes: []const Box = &.{},
};

/// o eixo e o sentido de cada lado (x para a frente, y para a direita, z para baixo)
fn sideAxis(side: model.BlockSide) struct { axis: usize, sign: f64 } {
    return switch (side) {
        .frente => .{ .axis = 0, .sign = 1 },
        .@"atrás" => .{ .axis = 0, .sign = -1 },
        .direita => .{ .axis = 1, .sign = 1 },
        .esquerda => .{ .axis = 1, .sign = -1 },
        .@"em cima" => .{ .axis = 2, .sign = -1 },
        .embaixo => .{ .axis = 2, .sign = 1 },
    };
}

/// põe os blocos no lugar: primeiro os que têm posição, depois os encostados, até não sobrar nenhum. Um bloco cujo
/// vizinho não existe (ou que forma um ciclo) dá o problema
pub fn place(memory: std.mem.Allocator, blocks: []const model.Block, problem: *?Problem) ![]const Placed {
    var placed: std.ArrayList(Placed) = .empty;
    const done = try memory.alloc(bool, blocks.len);
    @memset(done, false);
    var remaining = blocks.len;
    while (remaining > 0) {
        var progress = false;
        for (blocks, done) |block, *finished| {
            if (finished.*) continue;
            const size = [3]f64{ block.length, block.width, block.height };
            var center = [3]f64{ block.x, block.y, block.z };
            if (block.beside.len > 0) {
                const neighbour = for (placed.items) |item| {
                    if (std.mem.eql(u8, item.name, block.beside)) break item;
                } else continue;
                const side = sideAxis(block.face);
                center = neighbour.box.center;
                center[side.axis] += side.sign * (neighbour.box.size[side.axis] / 2 + size[side.axis] / 2 + block.gap);
                center = .{ center[0] + block.x, center[1] + block.y, center[2] + block.z };
            }
            try placed.append(memory, .{ .name = block.name, .block = block, .box = .{ .center = center, .size = size } });
            if (block.mirror) try placed.append(memory, .{ .name = try std.fmt.allocPrint(memory, "{s} espelho", .{block.name}), .block = block, .box = .{ .center = .{ center[0], -center[1], center[2] }, .size = size } });
            finished.* = true;
            remaining -= 1;
            progress = true;
        }
        if (!progress) break;
    }
    if (remaining > 0) for (blocks, done) |block, finished| if (!finished) {
        problem.* = .{ .kind = .bloco_sem_vizinho, .first = block.name, .second = block.beside };
        break;
    };
    return placed.items;
}

/// a caixa do volume: a que envolve os blocos dele (a cópia espelhada também), mais a folga
fn volumeBox(volume: model.Volume, placed: []const Placed) ?Box {
    var low: [3]f64 = @splat(std.math.inf(f64));
    var high: [3]f64 = @splat(-std.math.inf(f64));
    for (placed) |item| {
        if (!std.mem.eql(u8, item.block.inside, volume.name)) continue;
        for (0..3) |axis| {
            low[axis] = @min(low[axis], item.box.low(axis) - volume.clearance);
            high[axis] = @max(high[axis], item.box.high(axis) + volume.clearance);
        }
    }
    if (!std.math.isFinite(low[0])) return null;
    return .{ .center = .{ (low[0] + high[0]) / 2, (low[1] + high[1]) / 2, (low[2] + high[2]) / 2 }, .size = .{ high[0] - low[0], high[1] - low[1], high[2] - low[2] } };
}

/// uma superfície encosta no volume (em cima, embaixo ou atravessando a caixa) em algum ponto da envergadura
fn surfaceTouches(surface: model.Surface, box: Box) bool {
    if (!surface.enabled or surface.sections.len == 0) return false;
    const chord = surface.sections[0].chord;
    const along = @min(surface.x, box.high(0)) - @max(surface.x - chord, box.low(0));
    if (along <= 0) return false;
    // a envergadura: de y até a ponta (a última seção), dos dois lados se a superfície é simétrica
    const tip = surface.sections[surface.sections.len - 1].y;
    const inner = if (surface.symmetric) surface.y - tip else surface.y;
    if (surface.y + tip < box.low(1) - surface_reach or inner > box.high(1) + surface_reach) return false;
    return surface.z >= box.low(2) - surface_reach and surface.z <= box.high(2) + surface_reach;
}

/// a área de arrasto (m²) de uma caixa reta de `length` × `width` × `height` a `speed` m/s no ar de `density`: o atrito
/// com o fator de forma de corpo, Cf·R_wf·(1 + 60/f³ + 0,0025·f)·S_molhada, mais a base cega,
/// 0,029·(d_b/d_f)³ / √(C_D0·S/S_f)·S_f com d_b = d_f (Roskam, Airplane Design VI, §4.3; números das equações a conferir
/// no PDF). Cf = 0,455/(log10 Re)^2,58 (placa plana turbulenta, Prandtl-Schlichting); f = comprimento / diâmetro
/// equivalente da seção. Vale para corpos alongados (f de 2 para cima)
pub fn boxDragArea(length: f64, width: f64, height: f64, density: f64, speed: f64) f64 {
    const frontal = width * height;
    const diameter = @sqrt(4 * frontal / std.math.pi);
    const fineness = length / diameter;
    const wetted = 2 * length * (width + height) + 2 * frontal;
    const reynolds = @max(density * speed * length / air_viscosity, 1e3);
    const friction = 0.455 / std.math.pow(f64, std.math.log10(reynolds), 2.58);
    const body = interference * friction * (1 + 60 / (fineness * fineness * fineness) + 0.0025 * fineness) * wetted;
    const base = 0.029 / @sqrt(body / frontal) * frontal;
    return body + base;
}

/// os volumes `first` e `second` têm uma ligação "encaixado" (um pode entrar no outro)
fn nested(ac: Aircraft, first: []const u8, second: []const u8) bool {
    for (ac.links) |link| {
        if (link.kind != .encaixado) continue;
        const forward = std.mem.eql(u8, link.from, first) and std.mem.eql(u8, link.to, second);
        const backward = std.mem.eql(u8, link.from, second) and std.mem.eql(u8, link.to, first);
        if (forward or backward) return true;
    }
    return false;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |item| if (std.mem.eql(u8, item, name)) return true;
    return false;
}

fn find(root: []usize, index: usize) usize {
    var at = index;
    while (root[at] != at) at = root[at];
    return at;
}

/// confere o arranjo e escreve no avião as peças da fuselagem livre (trocando as que o último `build` escreveu)
pub fn build(memory: std.mem.Allocator, ac: Aircraft) !Built {
    if (ac.blocks.len == 0 and ac.volumes.len == 0 and ac.generated.len == 0) return .{ .aircraft = ac };
    var problem: ?Problem = null;
    const placed = try place(memory, ac.blocks, &problem);
    if (problem) |found| return .{ .aircraft = ac, .problem = found, .placed = placed };
    for (placed, 0..) |one, i| for (placed[i + 1 ..]) |other| if (one.box.crosses(other.box)) {
        return .{ .aircraft = ac, .problem = .{ .kind = .blocos_cruzam, .first = one.name, .second = other.name }, .placed = placed };
    };
    const boxes = try memory.alloc(Box, ac.volumes.len);
    for (ac.volumes, boxes) |volume, *box| box.* = volumeBox(volume, placed) orelse return .{ .aircraft = ac, .problem = .{ .kind = .volume_vazio, .first = volume.name }, .placed = placed };
    for (boxes, 0..) |box, i| for (boxes[i + 1 ..], i + 1..) |other, j| if (box.crosses(other) and !nested(ac, ac.volumes[i].name, ac.volumes[j].name)) {
        return .{ .aircraft = ac, .problem = .{ .kind = .volumes_cruzam, .first = ac.volumes[i].name, .second = ac.volumes[j].name }, .placed = placed, .volumes = boxes };
    };

    // ninguém solto: os volumes (e as superfícies, um nó só) ligados por encostar ou por uma ligação
    const surfaces_node = boxes.len;
    const root = try memory.alloc(usize, boxes.len + 1);
    for (root, 0..) |*slot, i| slot.* = i;
    var any_surface = false;
    for (boxes, 0..) |box, i| {
        for (boxes[i + 1 ..], i + 1..) |other, j| if (box.touches(other)) {
            root[find(root, i)] = find(root, j);
        };
        for (ac.surfaces) |surface| if (surfaceTouches(surface, box)) {
            root[find(root, i)] = find(root, surfaces_node);
            any_surface = true;
        };
    }
    const Ends = struct { from: usize, to: usize };
    const ends = try memory.alloc(Ends, ac.links.len);
    for (ac.links, ends) |link, *pair| {
        const from = for (ac.volumes, 0..) |volume, i| {
            if (std.mem.eql(u8, volume.name, link.from)) break i;
        } else return .{ .aircraft = ac, .problem = .{ .kind = .ligacao_sem_volume, .first = link.name, .second = link.from }, .placed = placed, .volumes = boxes };
        const to = for (ac.volumes, 0..) |volume, i| {
            if (std.mem.eql(u8, volume.name, link.to)) break i;
        } else return .{ .aircraft = ac, .problem = .{ .kind = .ligacao_sem_volume, .first = link.name, .second = link.to }, .placed = placed, .volumes = boxes };
        const holds = switch (link.kind) {
            .encostado => boxes[from].touches(boxes[to]),
            .encaixado => boxes[from].crosses(boxes[to]) or boxes[from].touches(boxes[to]),
            .asa => for (ac.surfaces) |surface| {
                if (surfaceTouches(surface, boxes[from]) and surfaceTouches(surface, boxes[to])) break true;
            } else false,
            .tubo, .@"pescoço" => true,
        };
        if (!holds) return .{ .aircraft = ac, .problem = .{ .kind = .nao_encosta, .first = link.from, .second = link.to }, .placed = placed, .volumes = boxes };
        root[find(root, from)] = find(root, to);
        pair.* = .{ .from = from, .to = to };
    }
    if (boxes.len > 0) {
        const anchor = find(root, if (any_surface) surfaces_node else 0);
        for (boxes, 0..) |_, i| if (find(root, i) != anchor) return .{ .aircraft = ac, .problem = .{ .kind = .volume_solto, .first = ac.volumes[i].name }, .placed = placed, .volumes = boxes };
    }

    // o avião sem as peças do último build
    var bodies: std.ArrayList(model.Fuselage) = .empty;
    for (ac.bodies) |body| if (!contains(ac.generated, body.name)) try bodies.append(memory, body);
    var compartments: std.ArrayList(model.Compartment) = .empty;
    for (ac.compartments) |compartment| if (!contains(ac.generated, compartment.name)) try compartments.append(memory, compartment);
    var items: std.ArrayList(model.PointMass) = .empty;
    for (ac.mass.items) |item| if (!contains(ac.generated, item.name)) try items.append(memory, item);
    var booms: std.ArrayList(model.Boom) = .empty;
    if (ac.booms.len == 0 and ac.boom.enabled) try booms.append(memory, ac.boom);
    for (ac.booms) |boom| if (!contains(ac.generated, boom.name)) try booms.append(memory, boom);
    var generated: std.ArrayList([]const u8) = .empty;

    const reference = params.references(&ac);
    const density = ac.environment.rho;
    for (ac.volumes, boxes) |volume, box| {
        const length, const width, const height = box.size;
        const content = length * width * height;
        try bodies.append(memory, .{
            .name = volume.name,
            .color = volume.color,
            .enabled = true,
            .x_nose = box.high(0),
            .y = box.center[1],
            .z = box.center[2],
            .length = length,
            .width = width,
            .height = height,
            .stations = try memory.dupe(model.BodyStation, &.{ .{ .x = 0, .width = width, .height = height, .corner = corner }, .{ .x = length, .width = width, .height = height, .corner = corner } }),
            .CDS = if (volume.shape_drag) boxDragArea(length, width, height, density, volume.drag_speed) else volume.drag_area,
            // o momento do corpo pela massa aparente (Munk), como na etapa Motores e montagem
            .Cma = 2 * munk_factor * content / (reference[0] * reference[1]),
            .Cnb = -2 * munk_factor * content / (reference[0] * reference[2]),
            .CYb = 0, // sem fonte para o C_Yβ de uma caixa: fica de fora (a conferir)
            .follow = volume.follow,
        });
        const skin_name = try std.fmt.allocPrint(memory, "{s}: casca", .{volume.name});
        const skin = volume.wall_density * (2 * length * (width + height) + 2 * width * height);
        try items.append(memory, .{ .name = skin_name, .mass = skin, .x = box.center[0], .y = box.center[1], .z = box.center[2], .follow = volume.follow });
        try generated.appendSlice(memory, &.{ volume.name, skin_name });
    }
    for (placed) |item| {
        const host = item.block.inside;
        try compartments.append(memory, .{ .name = item.name, .color = item.block.color, .kind = item.block.kind, .host = host, .x = item.box.center[0], .y = item.box.center[1], .z = item.box.center[2], .length = item.box.size[0], .width = item.box.size[1], .height = item.box.size[2], .follow = item.block.follow });
        try items.append(memory, .{ .name = item.name, .mass = item.block.mass, .x = item.box.center[0], .y = item.box.center[1], .z = item.box.center[2], .place = item.name });
        try generated.append(memory, item.name);
    }
    for (ac.links, ends) |link, pair| {
        if (link.kind != .tubo and link.kind != .@"pescoço") continue;
        const start, const finish = faceToFace(boxes[pair.from], boxes[pair.to]);
        const delta = [3]f64{ finish[0] - start[0], finish[1] - start[1], finish[2] - start[2] };
        const length = @sqrt(delta[0] * delta[0] + delta[1] * delta[1] + delta[2] * delta[2]);
        if (length <= 0) continue;
        // `Boom.end`: x − L cos θ cos ψ, y + L cos θ sin ψ, z − L sin θ
        const pitch = std.math.radiansToDegrees(std.math.asin(std.math.clamp(-delta[2] / length, -1, 1)));
        const yaw = std.math.radiansToDegrees(std.math.atan2(delta[1], -delta[0]));
        try booms.append(memory, .{ .name = link.name, .enabled = true, .x_start = start[0], .y = start[1], .z = start[2], .length = length, .diameter = link.diameter, .pitch = pitch, .yaw = yaw, .attach_tail = false });
        const tube_name = try std.fmt.allocPrint(memory, "{s}: tubo", .{link.name});
        try items.append(memory, .{ .name = tube_name, .mass = link.density * length, .x = (start[0] + finish[0]) / 2, .y = (start[1] + finish[1]) / 2, .z = (start[2] + finish[2]) / 2 });
        try generated.appendSlice(memory, &.{ link.name, tube_name });
    }
    if (bodies.items.len > model.limits.bodies or compartments.items.len > model.limits.compartments) return .{ .aircraft = ac, .problem = .{ .kind = .pecas_demais, .first = if (bodies.items.len > model.limits.bodies) "corpos" else "compartimentos" }, .placed = placed, .volumes = boxes };

    var result = ac;
    result.bodies = bodies.items;
    result.compartments = compartments.items;
    result.mass.items = items.items;
    result.booms = booms.items;
    result.generated = generated.items;
    return .{ .aircraft = result, .placed = placed, .volumes = boxes };
}

/// o tubo entre duas caixas: do meio da face de `from` virada para `to` ao meio da face de `to` virada para `from`
/// (o eixo é o da maior distância entre os centros)
fn faceToFace(from: Box, to: Box) [2][3]f64 {
    var axis: usize = 0;
    for (1..3) |i| if (@abs(to.center[i] - from.center[i]) > @abs(to.center[axis] - from.center[axis])) {
        axis = i;
    };
    const ahead = to.center[axis] > from.center[axis];
    var start = from.center;
    var finish = to.center;
    start[axis] = if (ahead) from.high(axis) else from.low(axis);
    finish[axis] = if (ahead) to.low(axis) else to.high(axis);
    return .{ start, finish };
}

/// o texto curto do problema, para a tela
pub fn describe(memory: std.mem.Allocator, problem: Problem) ![]const u8 {
    return switch (problem.kind) {
        .bloco_sem_vizinho => std.fmt.allocPrint(memory, "{s}: \"{s}\" não existe", .{ problem.first, problem.second }),
        .blocos_cruzam => std.fmt.allocPrint(memory, "{s} entra em {s}", .{ problem.first, problem.second }),
        .volume_vazio => std.fmt.allocPrint(memory, "{s} sem blocos", .{problem.first}),
        .volumes_cruzam => std.fmt.allocPrint(memory, "{s} entra em {s}", .{ problem.first, problem.second }),
        .volume_solto => std.fmt.allocPrint(memory, "{s} está solto", .{problem.first}),
        .ligacao_sem_volume => std.fmt.allocPrint(memory, "{s}: \"{s}\" não existe", .{ problem.first, problem.second }),
        .nao_encosta => std.fmt.allocPrint(memory, "{s} não encosta em {s}", .{ problem.first, problem.second }),
        .pecas_demais => std.fmt.allocPrint(memory, "{s} demais", .{problem.first}),
    };
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

/// uma asa reta de 1,5 m × 0,3 m, com a raiz em x = 0,1, z = −0,07 (em cima do volume dos testes)
const test_wing: model.Surface = .{ .name = "asa", .x = 0.1, .z = -0.07, .sections = &.{ .{ .y = 0, .chord = 0.3 }, .{ .y = 0.75, .chord = 0.3 } } };

test "dois blocos, a elétrica em cima da carga, num volume: a caixa, o corpo, as massas e o CG" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const plane: Aircraft = .{
        .surfaces = &.{test_wing},
        .mass = .{ .base_mass = 1, .base_cg = .{ 0, 0, 0 }, .items = &.{} },
        .blocks = &.{
            .{ .name = "carga", .inside = "caixa", .length = 0.3, .width = 0.1, .height = 0.08, .mass = 2 },
            .{ .name = "elétrica", .kind = "elétrica", .inside = "caixa", .length = 0.15, .width = 0.08, .height = 0.045, .mass = 0.7, .beside = "carga", .face = .@"em cima" },
        },
        .volumes = &.{.{ .name = "caixa", .clearance = 0.01 }},
    };
    const built = try build(memory, plane);
    try testing.expect(built.problem == null);
    // a elétrica em cima: centro z = −(0,04 + 0,0225) = −0,0625; a caixa vai de −0,095 a 0,05 em z
    try testing.expectApproxEqAbs(-0.0625, built.placed[1].box.center[2], 1e-12);
    const box = built.volumes[0];
    try testing.expectApproxEqAbs(0.32, box.size[0], 1e-12);
    try testing.expectApproxEqAbs(0.12, box.size[1], 1e-12);
    try testing.expectApproxEqAbs(0.145, box.size[2], 1e-12);
    const result = built.aircraft;
    try testing.expectEqual(1, result.bodies.len);
    try testing.expectApproxEqAbs(0.16, result.bodies[0].x_nose, 1e-12);
    try testing.expectEqual(2, result.compartments.len);
    try testing.expectEqualStrings("caixa", result.compartments[1].host);
    // a casca: 1,1 kg/m² × (2·0,32·(0,12 + 0,145) + 2·0,12·0,145) = 0,22484 kg
    try testing.expectApproxEqAbs(0.22484, result.mass.items[0].mass, 1e-9);
    const dry = params.dryMass(&result);
    try testing.expectApproxEqAbs(1 + 2 + 0.7 + 0.22484, dry.m, 1e-9);
    // x do CG: só a casca e os blocos estão fora de x = 0... todos em x = 0: o CG fica em 0
    try testing.expectApproxEqAbs(0, dry.cg[0], 1e-12);
    // de novo: troca as peças, não duplica
    const again = try build(memory, result);
    try testing.expectEqual(1, again.aircraft.bodies.len);
    try testing.expectEqual(result.mass.items.len, again.aircraft.mass.items.len);
}

test "blocos que se cruzam, vizinho que não existe e volume solto são recusados" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const crossing = try build(memory, .{ .blocks = &.{ .{ .name = "a" }, .{ .name = "b", .x = 0.05 } } });
    try testing.expectEqual(.blocos_cruzam, crossing.problem.?.kind);
    const missing = try build(memory, .{ .blocks = &.{.{ .name = "a", .beside = "nada" }} });
    try testing.expectEqual(.bloco_sem_vizinho, missing.problem.?.kind);
    // dois volumes longe um do outro, sem ligação: um fica solto; com um tubo, passa
    const blocks = [_]model.Block{ .{ .name = "frente", .inside = "nariz" }, .{ .name = "trás", .inside = "cauda", .x = -0.8 } };
    const volumes = [_]model.Volume{ .{ .name = "nariz" }, .{ .name = "cauda" } };
    const loose = try build(memory, .{ .blocks = &blocks, .volumes = &volumes });
    try testing.expectEqual(.volume_solto, loose.problem.?.kind);
    const linked = try build(memory, .{ .blocks = &blocks, .volumes = &volumes, .links = &.{.{ .name = "tubo", .from = "nariz", .to = "cauda" }} });
    try testing.expect(linked.problem == null);
    const boom = linked.aircraft.booms[0];
    // da face de trás do nariz (x = −0,108) à da frente da cauda (x = −0,692): 0,584 m, reto
    try testing.expectApproxEqAbs(-0.108, boom.x_start, 1e-12);
    try testing.expectApproxEqAbs(0.584, boom.length, 1e-12);
    try testing.expectApproxEqAbs(-0.692, boom.end()[0], 1e-12);
    try testing.expectApproxEqAbs(0, boom.pitch, 1e-12);
}

test "bloco espelhado e o arrasto da caixa pela forma" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var problem: ?Problem = null;
    const placed = try place(memory, &.{ .{ .name = "centro" }, .{ .name = "pod", .beside = "centro", .face = .direita, .gap = 0.2, .mirror = true } }, &problem);
    try testing.expect(problem == null);
    try testing.expectEqual(3, placed.len);
    try testing.expectApproxEqAbs(0.3, placed[1].box.center[1], 1e-12);
    try testing.expectApproxEqAbs(-0.3, placed[2].box.center[1], 1e-12);
    // 0,4 × 0,12 × 0,1 m a 13 m/s, ρ = 1,1: Re = 316 022, Cf = 0,005 597, f = 3,236, S_molhada = 0,2 m²,
    // atrito 0,003 421 m², base 0,000 652 m² (conta à parte com as fórmulas do comentário)
    try testing.expectApproxEqRel(0.0040730, boxDragArea(0.4, 0.12, 0.1, 1.1, 13), 1e-4);
}

test "volumes encaixados podem se cruzar, presos pela asa precisam da mesma asa, e o arrasto da forma liga e desliga" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    // o sótão entra 1 cm no compartimento de carga (as folgas): sem a ligação, os dois se cruzam; encaixados, vale
    const blocks = [_]model.Block{ .{ .name = "carga", .inside = "carga", .height = 0.19 }, .{ .name = "elétrica", .inside = "sótão", .z = -0.12, .height = 0.04 } };
    const volumes = [_]model.Volume{ .{ .name = "carga" }, .{ .name = "sótão", .shape_drag = true } };
    const crossing = try build(memory, .{ .blocks = &blocks, .volumes = &volumes });
    try testing.expectEqual(.volumes_cruzam, crossing.problem.?.kind);
    const nested_ok = try build(memory, .{ .blocks = &blocks, .volumes = &volumes, .links = &.{.{ .name = "encaixe", .from = "sótão", .to = "carga", .kind = .encaixado }} });
    try testing.expect(nested_ok.problem == null);
    // o arrasto: desligado (padrão) vale o digitado, 0; ligado, o da forma
    const bodies = nested_ok.aircraft.bodies;
    try testing.expectEqual(0, bodies[0].CDS);
    const box = nested_ok.volumes[1];
    try testing.expectApproxEqRel(boxDragArea(box.size[0], box.size[1], box.size[2], 1.225, 13), bodies[1].CDS, 1e-12);
    // dois casulos, um de cada lado, presos na mesma asa (a raiz em z = −0,06, encostada no topo deles)
    const pods = [_]model.Block{ .{ .name = "casulo", .inside = "direito", .y = 0.3 }, .{ .name = "casulo 2", .inside = "esquerdo", .y = -0.3 } };
    const sides = [_]model.Volume{ .{ .name = "direito" }, .{ .name = "esquerdo" } };
    const wing: model.Surface = .{ .name = "asa", .x = 0.15, .z = -0.06, .sections = &.{ .{ .y = 0, .chord = 0.3 }, .{ .y = 1, .chord = 0.3 } } };
    const by_wing = try build(memory, .{ .surfaces = &.{wing}, .blocks = &pods, .volumes = &sides, .links = &.{.{ .name = "asa", .from = "direito", .to = "esquerdo", .kind = .asa }} });
    try testing.expect(by_wing.problem == null);
    const no_wing = try build(memory, .{ .blocks = &pods, .volumes = &sides, .links = &.{.{ .name = "asa", .from = "direito", .to = "esquerdo", .kind = .asa }} });
    try testing.expectEqual(.nao_encosta, no_wing.problem.?.kind);
}
