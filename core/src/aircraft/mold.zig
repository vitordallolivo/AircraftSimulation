//! A fuselagem por molde: uma família desenhada numa grade, sem medidas. Cada casa diz qual bloco fica ali (a carga, a
//! elétrica, o motor...) e dentro de qual volume; a coluna diz quem vem antes (a coluna 0 é o nariz) e a linha quem fica
//! em cima (a linha 0 é o topo). As medidas saem dos blocos: cada coluna é tão comprida quanto o bloco mais comprido
//! dela, cada linha tão alta quanto o bloco mais alto, então o molde estica com a carga. Uma coluna vazia entre dois
//! volumes vira um vão com tubo.
//!
//! As regras são explícitas e cada uma pode ficar desligada (zero ou vazio): a altura do eixo do motor acima do fundo da
//! fuselagem (a hélice), a distância máxima da elétrica ao motor (os cabos), a face por onde a carga despachável sai
//! (tem que estar livre) e os tipos de bloco que podem ficar do lado de fora (o motor, a elétrica, o líquido que
//! balança). O lugar no avião (x e z) vem de Desempenho: o do motor ou o do CG. O que não obedece sai na lista de
//! problemas, e o molde não é escondido nem mudado por conta própria, a não ser subir o motor até a altura pedida.
//!
//! O resultado é a descrição da fuselagem livre (`Aircraft.blocks`, `volumes`, `links`), a mesma que a Montagem lê.
const std = @import("std");
const model = @import("aircraft.zig");
const free_body = @import("free_body.zig");
const arrangements = @import("arrangements.zig");

/// uma casa da grade (`Aircraft.mold_cells`)
pub const Cell = model.MoldCell;

/// de onde vem o lugar da fuselagem: o ponto (x, z) do nariz, do centro do motor ou do CG dos blocos (m)
pub const Anchor = union(enum) {
    /// o nariz em x = 0, o topo em z = 0
    none,
    /// o nariz e o topo neste (x, z)
    nose: [2]f64,
    /// o centro do primeiro motor neste (x, z), de Desempenho
    motor: [2]f64,
    /// o CG dos blocos neste (x, z)
    cg: [2]f64,
};

/// um molde: o nome da família, as casas e as regras
pub const Mold = struct {
    name: []const u8 = "",
    cells: []const Cell = &.{},
    settings: model.MoldSettings = .{},
    anchor: Anchor = .none,
};

/// o molde do avião: as casas e as regras dele, com o x pelo que Desempenho deu (o primeiro motor ou o CG de projeto)
pub fn ofAircraft(ac: model.Aircraft) Mold {
    const settings = ac.mold;
    const anchor: Anchor = switch (settings.anchor) {
        .nariz => .{ .nose = .{ settings.anchor_x, settings.anchor_z } },
        .motor => if (ac.propulsion.len > 0) .{ .motor = .{ ac.propulsion[0].x, ac.propulsion[0].z } } else .{ .nose = .{ settings.anchor_x, settings.anchor_z } },
        .cg => .{ .cg = if (ac.design_cg) |cg| .{ cg[0], cg[2] } else .{ settings.anchor_x, settings.anchor_z } },
    };
    return .{ .cells = ac.mold_cells, .settings = settings, .anchor = anchor };
}

pub const ProblemKind = enum {
    /// a casa cita um bloco que não existe
    bloco_sem_casa,
    /// duas casas no mesmo lugar
    casas_iguais,
    /// o bloco está fora e o tipo dele não pode
    fora_sem_permissao,
    /// o bloco de fora não encosta em nenhum volume
    solto,
    /// subir o motor até a altura pedida o tirou da face do volume
    motor_baixo,
    /// a elétrica está longe do motor
    eletrica_longe,
    /// a face da carga despachável está tapada
    carga_presa,
};

pub const Problem = struct { kind: ProblemKind, block: []const u8 };

/// o molde montado: a fuselagem livre e o que não obedece às regras
pub const Built = struct {
    blocks: []const model.Block,
    volumes: []const model.Volume,
    links: []const model.Link,
    boxes: []const free_body.Box,
    problems: []const Problem,
};

fn find(blocks: []const model.Block, name: []const u8) ?usize {
    for (blocks, 0..) |block, i| if (std.mem.eql(u8, block.name, name)) return i;
    return null;
}

fn isKind(block: model.Block, kind: []const u8) bool {
    return std.mem.eql(u8, block.kind, kind);
}

/// monta o molde com as medidas dos `blocks`: põe cada bloco na casa dele, envolve os de cada volume, liga por tubo o
/// volume que não encosta em outro, sobe o motor até a altura pedida, põe tudo no x de Desempenho e confere as regras
pub fn build(memory: std.mem.Allocator, mold: Mold, blocks: []const model.Block) !Built {
    var problems: std.ArrayList(Problem) = .empty;
    const rules = mold.settings;
    // as medidas da grade: cada coluna e cada linha do tamanho do maior bloco dela, mais as paredes do volume
    var columns: usize = 0;
    var rows: usize = 0;
    for (mold.cells) |cell| {
        columns = @max(columns, @as(usize, cell.column) + 1);
        rows = @max(rows, @as(usize, cell.row) + 1);
    }
    const widths = try memory.alloc(f64, columns);
    const heights = try memory.alloc(f64, rows);
    @memset(widths, 0);
    @memset(heights, 0);
    var used: std.ArrayList(usize) = .empty;
    for (mold.cells, 0..) |cell, i| {
        const index = find(blocks, cell.block) orelse {
            try problems.append(memory, .{ .kind = .bloco_sem_casa, .block = cell.block });
            continue;
        };
        for (mold.cells[0..i]) |other| if (other.column == cell.column and other.row == cell.row) try problems.append(memory, .{ .kind = .casas_iguais, .block = cell.block });
        const wall = if (cell.inside.len > 0) 2 * rules.clearance else 0;
        widths[cell.column] = @max(widths[cell.column], blocks[index].length + wall);
        heights[cell.row] = @max(heights[cell.row], blocks[index].height + wall);
        try used.append(memory, i);
    }
    // uma coluna vazia é um vão: o tamanho dela é o da coluna vizinha mais curta, só para separar
    for (widths, 0..) |*width, column| if (width.* == 0) {
        const before = if (column > 0) widths[column - 1] else 0;
        const after = if (column + 1 < widths.len) widths[column + 1] else 0;
        width.* = @max(0.05, @min(before, after) / 2);
    };
    for (heights) |*height| if (height.* == 0) {
        height.* = 0.05;
    };
    const column_start = try memory.alloc(f64, columns + 1);
    const row_start = try memory.alloc(f64, rows + 1);
    column_start[0] = 0;
    row_start[0] = 0;
    for (widths, 0..) |width, i| column_start[i + 1] = column_start[i] + width;
    for (heights, 0..) |height, i| row_start[i + 1] = row_start[i] + height;
    // cada bloco rente à frente da casa (o motor no nariz fica onde está quando a carga cresce) e no meio da altura:
    // x para a frente (o nariz em 0, a coluna anda para trás), z para baixo
    const placed = try memory.alloc(model.Block, used.items.len);
    for (used.items, placed) |cell_index, *block| {
        const cell = mold.cells[cell_index];
        block.* = blocks[find(blocks, cell.block).?];
        block.inside = cell.inside;
        block.beside = "";
        block.mirror = false;
        const wall = if (cell.inside.len > 0) rules.clearance else 0;
        block.x = -(column_start[cell.column] + wall + block.length / 2);
        block.y = 0;
        block.z = row_start[cell.row] + heights[cell.row] / 2;
    }
    // os blocos de fora encostam no volume da casa vizinha: o motor e quem mais estiver fora vai para a face
    var volume_names: std.ArrayList([]const u8) = .empty;
    for (mold.cells) |cell| if (cell.inside.len > 0) {
        const known = for (volume_names.items) |name| {
            if (std.mem.eql(u8, name, cell.inside)) break true;
        } else false;
        if (!known) try volume_names.append(memory, cell.inside);
    };
    const boxes = try memory.alloc(free_body.Box, volume_names.items.len);
    const volumes = try memory.alloc(model.Volume, volume_names.items.len);
    for (volume_names.items, boxes, volumes) |name, *box, *volume| {
        volume.* = .{ .name = name, .clearance = rules.clearance };
        box.* = wrap(placed, name, rules.clearance);
    }
    for (placed) |*block| {
        if (block.inside.len > 0) continue;
        const allowed = isKind(block.*, "motor") or (rules.electric_outside and isKind(block.*, "elétrica")) or (rules.liquid_outside and isKind(block.*, "líquido"));
        if (!allowed) try problems.append(memory, .{ .kind = .fora_sem_permissao, .block = block.name });
        snap(block, boxes);
    }
    // a hélice: o eixo do motor pelo menos `motor_height` acima do fundo da fuselagem
    if (rules.motor_height > 0) {
        var bottom: f64 = -std.math.inf(f64);
        for (boxes) |box| bottom = @max(bottom, box.high(2));
        for (placed) |*block| if (isKind(block.*, "motor") and block.inside.len == 0) {
            const highest = bottom - rules.motor_height;
            if (block.z > highest) block.z = highest;
        };
    }
    for (placed) |block| if (block.inside.len == 0) {
        const box = boxOf(block);
        const held = for (boxes) |volume| {
            if (box.touches(volume)) break true;
        } else false;
        if (!held) try problems.append(memory, .{ .kind = if (isKind(block, "motor") and rules.motor_height > 0) .motor_baixo else .solto, .block = block.name });
    };
    // os cabos: cada elétrica perto de algum motor
    if (rules.electric_reach > 0) for (placed) |electric| if (isKind(electric, "elétrica")) {
        var nearest = std.math.inf(f64);
        for (placed) |motor| if (isKind(motor, "motor")) {
            nearest = @min(nearest, distance(electric, motor));
        };
        if (std.math.isFinite(nearest) and nearest > rules.electric_reach) try problems.append(memory, .{ .kind = .eletrica_longe, .block = electric.name });
    };
    // a carga despachável: da caixa dela até fora da fuselagem pela face pedida, nada no caminho
    for (used.items, placed) |cell_index, block| if (mold.cells[cell_index].dispatch) {
        if (blocked(block, mold.cells[cell_index].dispatch_face, placed, boxes)) try problems.append(memory, .{ .kind = .carga_presa, .block = block.name });
    };
    // o lugar de Desempenho, em x e em z: tudo anda junto
    const shift: [2]f64 = switch (mold.anchor) {
        .none => .{ 0, 0 },
        .nose => |target| target,
        .motor => |target| for (placed) |block| {
            if (isKind(block, "motor")) break .{ target[0] - block.x, target[1] - block.z };
        } else .{ 0, 0 },
        .cg => |target| cg: {
            var mass: f64 = 0;
            var moment = [2]f64{ 0, 0 };
            for (placed) |block| {
                mass += block.mass;
                moment[0] += block.mass * block.x;
                moment[1] += block.mass * block.z;
            }
            break :cg if (mass > 0) .{ target[0] - moment[0] / mass, target[1] - moment[1] / mass } else .{ 0, 0 };
        },
    };
    for (placed) |*block| {
        block.x += shift[0];
        block.z += shift[1];
    }
    for (boxes) |*box| {
        box.center[0] += shift[0];
        box.center[2] += shift[1];
    }
    // nada solto: o volume que não encosta em nenhum ganha um tubo até o vizinho mais perto
    var links: std.ArrayList(model.Link) = .empty;
    for (boxes, 0..) |box, k| {
        if (boxes.len < 2) break;
        const touching = for (boxes, 0..) |other, j| {
            if (j != k and box.touches(other)) break true;
        } else false;
        if (touching) continue;
        var nearest: usize = if (k == 0) 1 else 0;
        var best = std.math.inf(f64);
        for (boxes, 0..) |other, j| if (j != k) {
            const gap = @abs(other.center[0] - box.center[0]) + @abs(other.center[2] - box.center[2]);
            if (gap < best) {
                best = gap;
                nearest = j;
            }
        };
        // um tubo só por par: o segundo volume do par não liga de novo
        const repeated = for (links.items) |link| {
            if (std.mem.eql(u8, link.from, volumes[nearest].name) and std.mem.eql(u8, link.to, volumes[k].name)) break true;
        } else false;
        if (!repeated) try links.append(memory, .{ .name = try std.fmt.allocPrint(memory, "tubo {d}", .{links.items.len + 1}), .from = volumes[k].name, .to = volumes[nearest].name, .kind = .tubo });
    }
    return .{ .blocks = placed, .volumes = volumes, .links = links.items, .boxes = boxes, .problems = problems.items };
}

/// o avião com a fuselagem do molde: os blocos das casas no lugar (os outros ficam como estão), os volumes do molde
/// (o volume que o usuário já tem com o mesmo nome guarda a casca e o arrasto dele) e os tubos. Sem casas, o avião
/// volta igual
pub fn apply(memory: std.mem.Allocator, ac: model.Aircraft) !struct { aircraft: model.Aircraft, problems: []const Problem } {
    if (ac.mold_cells.len == 0) return .{ .aircraft = ac, .problems = &.{} };
    const built = try build(memory, ofAircraft(ac), ac.blocks);
    var out = ac;
    const blocks = try memory.dupe(model.Block, ac.blocks);
    for (blocks) |*block| if (find(built.blocks, block.name)) |index| {
        block.* = built.blocks[index];
    };
    const volumes = try memory.dupe(model.Volume, built.volumes);
    for (volumes) |*volume| for (ac.volumes) |own| if (std.mem.eql(u8, own.name, volume.name)) {
        volume.* = own;
        volume.clearance = ac.mold.clearance;
    };
    out.blocks = blocks;
    out.volumes = volumes;
    out.links = built.links;
    return .{ .aircraft = out, .problems = built.problems };
}

fn boxOf(block: model.Block) free_body.Box {
    return .{ .center = .{ block.x, block.y, block.z }, .size = .{ block.length, block.width, block.height } };
}

fn distance(a: model.Block, b: model.Block) f64 {
    return @sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y) + (a.z - b.z) * (a.z - b.z));
}

/// a caixa que envolve os blocos do volume `name`, mais a folga
fn wrap(placed: []const model.Block, name: []const u8, clearance: f64) free_body.Box {
    var low: [3]f64 = @splat(std.math.inf(f64));
    var high: [3]f64 = @splat(-std.math.inf(f64));
    for (placed) |block| if (std.mem.eql(u8, block.inside, name)) {
        const box = boxOf(block);
        for (0..3) |axis| {
            low[axis] = @min(low[axis], box.low(axis) - clearance);
            high[axis] = @max(high[axis], box.high(axis) + clearance);
        }
    };
    return .{ .center = .{ (low[0] + high[0]) / 2, (low[1] + high[1]) / 2, (low[2] + high[2]) / 2 }, .size = .{ high[0] - low[0], high[1] - low[1], high[2] - low[2] } };
}

/// encosta o bloco de fora na face do volume mais perto, no comprimento (o motor na frente ou atrás) ou na altura
fn snap(block: *model.Block, boxes: []const free_body.Box) void {
    var best = std.math.inf(f64);
    var target = [2]f64{ block.x, block.z };
    for (boxes) |box| {
        const overlaps_height = block.z + block.height / 2 > box.low(2) and block.z - block.height / 2 < box.high(2);
        const overlaps_length = block.x + block.length / 2 > box.low(0) and block.x - block.length / 2 < box.high(0);
        if (overlaps_height) {
            const front = box.high(0) + block.length / 2;
            const back = box.low(0) - block.length / 2;
            const x = if (block.x > box.center[0]) front else back;
            if (@abs(x - block.x) < best) {
                best = @abs(x - block.x);
                target = .{ x, block.z };
            }
        }
        if (overlaps_length) {
            const above = box.low(2) - block.height / 2;
            const below = box.high(2) + block.height / 2;
            const z = if (block.z < box.center[2]) above else below;
            if (@abs(z - block.z) < best) {
                best = @abs(z - block.z);
                target = .{ block.x, z };
            }
        }
    }
    block.x = target[0];
    block.z = target[1];
}

/// algo tapa a saída da carga pela `face`: outro bloco ou outro volume no caminho, da carga até fora de tudo
fn blocked(cargo: model.Block, face: model.BlockSide, placed: []const model.Block, boxes: []const free_body.Box) bool {
    const far = 100.0;
    var path = boxOf(cargo);
    const axis: usize, const sign: f64 = switch (face) {
        .frente => .{ 0, 1 },
        .@"atrás" => .{ 0, -1 },
        .direita => .{ 1, 1 },
        .esquerda => .{ 1, -1 },
        .@"em cima" => .{ 2, -1 },
        .embaixo => .{ 2, 1 },
    };
    // o caminho: a caixa da carga esticada até longe, começando rente à face dela
    path.center[axis] += sign * (path.size[axis] / 2 + far / 2);
    path.size[axis] = far;
    for (placed) |other| if (!std.mem.eql(u8, other.name, cargo.name) and path.crosses(boxOf(other))) return true;
    // a parede do próprio volume abre (é a porta); outro volume no caminho tapa
    for (boxes) |box| {
        const own = box.crosses(boxOf(cargo));
        if (!own and path.crosses(box)) return true;
    }
    return false;
}

/// o texto curto de um problema
pub fn describe(memory: std.mem.Allocator, problem: Problem) ![]const u8 {
    return switch (problem.kind) {
        .bloco_sem_casa => std.fmt.allocPrint(memory, "\"{s}\" não existe", .{problem.block}),
        .casas_iguais => std.fmt.allocPrint(memory, "\"{s}\" em cima de outra casa", .{problem.block}),
        .fora_sem_permissao => std.fmt.allocPrint(memory, "\"{s}\" não pode ficar fora", .{problem.block}),
        .solto => std.fmt.allocPrint(memory, "\"{s}\" solto", .{problem.block}),
        .motor_baixo => std.fmt.allocPrint(memory, "\"{s}\" sem altura", .{problem.block}),
        .eletrica_longe => std.fmt.allocPrint(memory, "\"{s}\" longe do motor", .{problem.block}),
        .carga_presa => std.fmt.allocPrint(memory, "\"{s}\" não sai", .{problem.block}),
    };
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

const example_blocks = [_]model.Block{
    .{ .name = "carga", .kind = "carga", .length = 0.3, .width = 0.1, .height = 0.08, .mass = 2 },
    .{ .name = "elétrica", .kind = "elétrica", .length = 0.15, .width = 0.08, .height = 0.045, .mass = 0.7 },
    .{ .name = "motor", .kind = "motor", .length = 0.06, .width = 0.05, .height = 0.05, .mass = 0.3 },
};

/// o molde dos MDOs: carga embaixo, elétrica em cima dela num sótão, motor na frente do sótão
const two_boxes: Mold = .{ .name = "duas caixas", .cells = &.{
    .{ .block = "motor", .column = 0, .row = 0 },
    .{ .block = "elétrica", .column = 1, .row = 0, .inside = "sótão" },
    .{ .block = "carga", .column = 1, .row = 1, .inside = "carga", .dispatch = true },
} };

test "molde de duas caixas: as medidas saem dos blocos e o motor encosta na frente do sótão" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const built = try build(arena.allocator(), two_boxes, &example_blocks);
    try testing.expectEqual(0, built.problems.len);
    // a coluna 0 tem o motor (0,06 m); a carga começa depois dele, mais a folga de 0,008 m
    try testing.expectApproxEqAbs(-(0.06 + 0.008 + 0.15), built.blocks[2].x, 1e-12);
    // o sótão começa rente à coluna dele, onde o motor acaba
    try testing.expectApproxEqAbs(-0.06, built.boxes[0].high(0), 1e-12);
    try testing.expectApproxEqAbs(-0.03, built.blocks[0].x, 1e-12);
    // o motor encosta na frente do sótão
    try testing.expect(boxOf(built.blocks[0]).touches(built.boxes[0]));
    // a carga sai por baixo e nada tapa; os dois volumes se tocam, sem tubo
    try testing.expectEqual(0, built.links.len);
    // e a fuselagem livre aceita
    const body = try free_body.build(arena.allocator(), .{ .blocks = built.blocks, .volumes = built.volumes, .links = built.links });
    try testing.expectEqual(null, body.problem);
}

test "molde: a carga mais comprida estica a coluna e o motor anda junto" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var longer = example_blocks;
    longer[0].length = 0.5;
    const short = try build(arena.allocator(), two_boxes, &example_blocks);
    const long = try build(arena.allocator(), two_boxes, &longer);
    // a carga cresceu 0,2 m; o centro da coluna dela anda 0,1 m para trás, e o motor fica no nariz
    try testing.expectApproxEqAbs(short.blocks[2].x - 0.1, long.blocks[2].x, 1e-12);
    try testing.expectApproxEqAbs(short.blocks[0].x, long.blocks[0].x, 1e-12);
}

test "regras: motor baixo sobe até a altura, elétrica longe, carga presa e bloco fora sem permissão" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    // o motor sobe: eixo 0,15 m acima do fundo (0,08 + 0,045 + 4·0,008 = 0,157 m): fica 7 mm abaixo do topo, ainda na face
    var high = two_boxes;
    high.settings.motor_height = 0.15;
    const raised = try build(memory, high, &example_blocks);
    try testing.expectEqual(0, raised.problems.len);
    try testing.expectApproxEqAbs(0.157 - 0.15, raised.blocks[0].z, 1e-12);
    // pedir 0,30 m tira o motor do sótão
    high.settings.motor_height = 0.30;
    try testing.expectEqual(ProblemKind.motor_baixo, (try build(memory, high, &example_blocks)).problems[0].kind);
    // cabos de 0,05 m não chegam: a elétrica está a 0,113 m do motor (0,03 + 0,008 + 0,075)
    var reach = two_boxes;
    reach.settings.electric_reach = 0.05;
    try testing.expectEqual(ProblemKind.eletrica_longe, (try build(memory, reach, &example_blocks)).problems[0].kind);
    // a carga que sai por cima bate no sótão
    var up = two_boxes;
    up.cells = &.{ two_boxes.cells[0], two_boxes.cells[1], .{ .block = "carga", .column = 1, .row = 1, .inside = "carga", .dispatch = true, .dispatch_face = .@"em cima" } };
    try testing.expectEqual(ProblemKind.carga_presa, (try build(memory, up, &example_blocks)).problems[0].kind);
    // a carga fora de um volume não pode
    var loose = two_boxes;
    loose.cells = &.{ two_boxes.cells[0], two_boxes.cells[1], .{ .block = "carga", .column = 1, .row = 1 } };
    try testing.expectEqual(ProblemKind.fora_sem_permissao, (try build(memory, loose, &example_blocks)).problems[0].kind);
}

test "molde: o x e o z vêm de Desempenho, pelo motor ou pelo CG" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var at_motor = two_boxes;
    at_motor.anchor = .{ .motor = .{ 0.25, 0.1 } };
    const motor = (try build(arena.allocator(), at_motor, &example_blocks)).blocks[0];
    try testing.expectApproxEqAbs(0.25, motor.x, 1e-12);
    try testing.expectApproxEqAbs(0.1, motor.z, 1e-12);
    var at_cg = two_boxes;
    at_cg.anchor = .{ .cg = .{ -0.1, 0.02 } };
    const built = try build(arena.allocator(), at_cg, &example_blocks);
    var moment = [2]f64{ 0, 0 };
    for (built.blocks) |block| moment = .{ moment[0] + block.mass * block.x, moment[1] + block.mass * block.z };
    try testing.expectApproxEqAbs(-0.1, moment[0] / 3.0, 1e-12);
    try testing.expectApproxEqAbs(0.02, moment[1] / 3.0, 1e-12);
}

test "molde com vão: uma coluna vazia separa os volumes e eles ganham um tubo" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const apart: Mold = .{ .cells = &.{
        .{ .block = "motor", .column = 0 },
        .{ .block = "elétrica", .column = 1, .inside = "nariz" },
        .{ .block = "carga", .column = 3, .inside = "carga" },
    } };
    const built = try build(arena.allocator(), apart, &example_blocks);
    try testing.expectEqual(0, built.problems.len);
    try testing.expectEqual(1, built.links.len);
    const body = try free_body.build(arena.allocator(), .{ .blocks = built.blocks, .volumes = built.volumes, .links = built.links });
    try testing.expectEqual(null, body.problem);
}

test "cinco moldes com a carga de 0,30 m e de 0,45 m: todos valem, e o desenho com -Dgraficos" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const molds = [_]Mold{
        two_boxes,
        .{ .name = "uma caixa", .cells = &.{
            .{ .block = "motor", .column = 0 },
            .{ .block = "elétrica", .column = 1, .inside = "caixa" },
            .{ .block = "carga", .column = 2, .inside = "caixa", .dispatch = true },
        } },
        .{ .name = "nariz e carga", .cells = &.{
            .{ .block = "motor", .column = 0 },
            .{ .block = "elétrica", .column = 1, .inside = "nariz" },
            .{ .block = "carga", .column = 3, .inside = "carga", .dispatch = true },
        } },
        .{ .name = "motor atrás", .cells = &.{
            .{ .block = "carga", .column = 0, .inside = "caixa", .dispatch = true },
            .{ .block = "elétrica", .column = 1, .inside = "caixa" },
            .{ .block = "motor", .column = 2 },
        } },
        .{ .name = "elétrica fora", .cells = &.{
            .{ .block = "motor", .column = 0 },
            .{ .block = "carga", .column = 1, .inside = "caixa", .dispatch = true, .dispatch_face = .@"em cima" },
            .{ .block = "elétrica", .column = 1, .row = 1 },
        } },
    };
    var arrangements_list: std.ArrayList(arrangements.Arrangement) = .empty;
    var captions: std.ArrayList([]const u8) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    for (molds, 0..) |shape, family| {
        try names.append(memory, shape.name);
        for ([_]f64{ 0.30, 0.45 }) |length| {
            var sized = example_blocks;
            sized[0].length = length;
            const built = try build(memory, shape, &sized);
            for (built.problems) |problem| std.log.err("{s}: {s}", .{ shape.name, try describe(memory, problem) });
            try testing.expectEqual(0, built.problems.len);
            const body = try free_body.build(memory, .{ .blocks = built.blocks, .volumes = built.volumes, .links = built.links });
            try testing.expectEqual(null, body.problem);
            // o desenho pinta pela ordem da lista de blocos: põe na ordem de `example_blocks`
            const ordered = try memory.alloc(model.Block, example_blocks.len);
            for (ordered, example_blocks) |*block, example| block.* = built.blocks[find(built.blocks, example.name).?];
            try arrangements_list.append(memory, .{ .blocks = ordered, .volumes = built.volumes, .links = built.links, .boxes = built.boxes, .family = family });
            try captions.append(memory, try std.fmt.allocPrint(memory, "{s}, carga {d:.2} m", .{ shape.name, length }));
        }
    }
    const directory = @import("test_options").plot_dir;
    if (directory.len > 0) {
        var out: std.Io.Writer.Allocating = .init(memory);
        try arrangements.writeSvg(&out.writer, &example_blocks, .{ .arrangements = arrangements_list.items, .families = names.items, .truncated = false }, "Moldes", captions.items);
        try std.Io.Dir.cwd().createDirPath(testing.io, directory);
        const path = try std.fmt.allocPrint(memory, "{s}/moldes_fuselagem.svg", .{directory});
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = out.written() });
    }
}

test "o molde do avião: x e z do motor vêm do primeiro motor de Desempenho, e o CG do CG de projeto" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const units = [_]model.Propulsion{.{ .name = "motor", .x = 0.2, .z = -0.04 }};
    var ac: model.Aircraft = .{ .blocks = &example_blocks, .mold_cells = two_boxes.cells, .propulsion = &units, .mold = .{ .anchor = .motor } };
    const motor = (try build(arena.allocator(), ofAircraft(ac), ac.blocks)).blocks[0];
    try testing.expectApproxEqAbs(0.2, motor.x, 1e-12);
    try testing.expectApproxEqAbs(-0.04, motor.z, 1e-12);
    ac.mold.anchor = .cg;
    ac.design_cg = .{ -0.05, 0, 0 };
    const built = try build(arena.allocator(), ofAircraft(ac), ac.blocks);
    var moment: f64 = 0;
    for (built.blocks) |block| moment += block.mass * block.x;
    try testing.expectApproxEqAbs(-0.05, moment / 3.0, 1e-12);
}

test "o avião com molde: os blocos vão para as casas e o volume do usuário guarda a casca" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const own = [_]model.Volume{.{ .name = "sótão", .wall_density = 2.5 }};
    const ac: model.Aircraft = .{ .blocks = &example_blocks, .volumes = &own, .mold_cells = two_boxes.cells };
    const molded = try apply(arena.allocator(), ac);
    try testing.expectEqual(0, molded.problems.len);
    try testing.expectEqual(2, molded.aircraft.volumes.len);
    try testing.expectEqual(2.5, molded.aircraft.volumes[0].wall_density);
    try testing.expectEqualStrings("carga", molded.aircraft.blocks[0].inside);
    const body = try free_body.build(arena.allocator(), molded.aircraft);
    try testing.expectEqual(null, body.problem);
}
