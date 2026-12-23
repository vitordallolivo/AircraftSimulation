//! A arrumação de peças numa caixa (empacotamento 3D). Cada peça é uma lista de caixas retas no referencial dela; ela
//! gira só de 90 em 90° (as 24 orientações retas) e vai para um ponto extremo, um canto encostado nas paredes ou nas
//! peças que já entraram (Crainic, Perboli e Tadei, 2008, "Extreme Point-Based Heuristics for Three-Dimensional Bin
//! Packing", INFORMS Journal on Computing 20(3), 368–384; a conferir no PDF). Entre os pontos e as orientações que
//! cabem, fica o que deixa a caixa usada menor.
//!
//! O módulo é avulso: não sabe nada do avião. Recebe caixas e devolve onde cada peça foi parar, ou o motivo de não
//! caber (`check`): uma peça maior que a caixa em qualquer orientação, ou o volume de tudo maior que o da caixa,
//! são provas; uma peça que a busca não conseguiu pôr não é prova de que não cabe.
const std = @import("std");

pub const V3 = [3]f64;

/// uma caixa reta: o canto de baixo e as medidas
pub const Box = struct {
    low: V3,
    size: V3,

    /// o volume
    pub fn volume(box: Box) f64 {
        return box.size[0] * box.size[1] * box.size[2];
    }

    /// o canto de cima
    pub fn high(box: Box) V3 {
        return .{ box.low[0] + box.size[0], box.low[1] + box.size[1], box.low[2] + box.size[2] };
    }
};

/// uma peça: as caixas que a envolvem, no referencial dela (a peça gira e anda como uma coisa só)
pub const Item = struct { boxes: []const Box };

/// a caixa de transporte: as medidas internas (comprimento, largura, altura; 0 = sem limite) e a folga entre as peças
/// e entre elas e as paredes
pub const Rules = struct { container: V3, clearance: f64 = 0 };

/// onde a peça foi parar: a orientação (`rotations`) e o canto de baixo da caixa que a envolve depois de girada
pub const Placement = struct { rotation: u8, position: V3 };

/// o que não deu: a peça grande demais (`ItemTooBig`) ou as que sobraram (`NoArrangement`)
pub const Report = struct { item: ?usize = null, unplaced: []const usize = &.{} };

pub const Error = error{ ItemTooBig, VolumeTooBig, NoArrangement } || std.mem.Allocator.Error;

/// uma orientação reta: o eixo novo i é o eixo antigo `axis[i]` com o sinal `sign[i]`
pub const Rotation = struct { axis: [3]u2, sign: [3]f64 };

/// as 24 orientações retas (as rotações de 90° em 90°; o espelho não vale, a peça não vira do avesso)
pub const rotations: [24]Rotation = blk: {
    var list: [24]Rotation = undefined;
    var count: usize = 0;
    const permutations = [6][3]u2{ .{ 0, 1, 2 }, .{ 0, 2, 1 }, .{ 1, 0, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 2, 1, 0 } };
    const parity = [6]f64{ 1, -1, -1, 1, 1, -1 };
    for (permutations, parity) |axis, permutation_sign| {
        for (0..8) |mask| {
            const sign: [3]f64 = .{ if (mask & 1 != 0) -1 else 1, if (mask & 2 != 0) -1 else 1, if (mask & 4 != 0) -1 else 1 };
            if (permutation_sign * sign[0] * sign[1] * sign[2] > 0) {
                list[count] = .{ .axis = axis, .sign = sign };
                count += 1;
            }
        }
    }
    break :blk list;
};

/// gira um ponto pela orientação `rotation`
pub fn rotatePoint(rotation: u8, point: V3) V3 {
    const turn = rotations[rotation];
    return .{ turn.sign[0] * point[turn.axis[0]], turn.sign[1] * point[turn.axis[1]], turn.sign[2] * point[turn.axis[2]] };
}

fn rotateBox(rotation: u8, box: Box) Box {
    const turn = rotations[rotation];
    var rotated: Box = undefined;
    for (0..3) |i| {
        const from = turn.axis[i];
        rotated.size[i] = box.size[from];
        rotated.low[i] = if (turn.sign[i] > 0) box.low[from] else -(box.low[from] + box.size[from]);
    }
    return rotated;
}

/// a caixa que envolve a peça girada (o canto de baixo pode ser negativo)
pub fn rotatedBounds(item: Item, rotation: u8) Box {
    var low: V3 = @splat(std.math.inf(f64));
    var top: V3 = @splat(-std.math.inf(f64));
    for (item.boxes) |box| {
        const rotated = rotateBox(rotation, box);
        const corner = rotated.high();
        for (0..3) |i| {
            low[i] = @min(low[i], rotated.low[i]);
            top[i] = @max(top[i], corner[i]);
        }
    }
    return .{ .low = low, .size = .{ top[0] - low[0], top[1] - low[1], top[2] - low[2] } };
}

/// leva um ponto do referencial da peça para a caixa de transporte, pela arrumação
pub fn placePoint(item: Item, placement: Placement, point: V3) V3 {
    const bounds = rotatedBounds(item, placement.rotation);
    const rotated = rotatePoint(placement.rotation, point);
    return .{
        placement.position[0] + rotated[0] - bounds.low[0],
        placement.position[1] + rotated[1] - bounds.low[1],
        placement.position[2] + rotated[2] - bounds.low[2],
    };
}

/// sem limite numa direção (medida 0): o tamanho que nunca se alcança
const unlimited: f64 = 1.0e3;

fn space(rules: Rules) V3 {
    var inner: V3 = undefined;
    for (0..3) |i| inner[i] = if (rules.container[i] > 0) rules.container[i] - rules.clearance else unlimited;
    return inner;
}

/// as provas de que não cabe: uma peça maior que a caixa em todas as orientações, ou o volume das peças maior que o
/// da caixa. Passar daqui não garante que cabe
pub fn check(items: []const Item, rules: Rules, report: *Report) Error!void {
    const inner = space(rules);
    var total: f64 = 0;
    for (items, 0..) |item, index| {
        var fits = false;
        for (0..rotations.len) |rotation| {
            const bounds = rotatedBounds(item, @intCast(rotation));
            if (bounds.size[0] + rules.clearance <= inner[0] + 1e-12 and bounds.size[1] + rules.clearance <= inner[1] + 1e-12 and bounds.size[2] + rules.clearance <= inner[2] + 1e-12) fits = true;
        }
        if (!fits) {
            report.item = index;
            return error.ItemTooBig;
        }
        for (item.boxes) |box| total += box.volume();
    }
    if (rules.container[0] > 0 and rules.container[1] > 0 and rules.container[2] > 0 and total > rules.container[0] * rules.container[1] * rules.container[2]) return error.VolumeTooBig;
}

/// o resultado de uma tentativa: onde cada peça foi (null: não coube), quantas sobraram e a caixa usada (com a folga)
pub const Outcome = struct {
    placements: []?Placement,
    unplaced: usize,
    used: V3,

    /// o volume da caixa usada (m³)
    pub fn usedVolume(outcome: Outcome) f64 {
        return outcome.used[0] * outcome.used[1] * outcome.used[2];
    }
};

/// uma peça girada pronta para testar: as caixas (já com a folga) com o canto de baixo da envoltória em zero
pub const Turned = struct { boxes: []Box, size: V3 };

fn overlaps(first: Box, second: Box) bool {
    const tolerance = 1e-9;
    const first_high = first.high();
    const second_high = second.high();
    for (0..3) |i| {
        if (first.low[i] >= second_high[i] - tolerance or second.low[i] >= first_high[i] - tolerance) return false;
    }
    return true;
}

/// o que já está na caixa: as caixas das peças, guardadas também numa grade do chão da caixa (cada célula com as
/// caixas que passam por cima dela, com a faixa de altura de cada uma). Uma consulta (bate? até onde cai? o ponto está
/// dentro de uma peça?) olha só as células por baixo dela, e os vãos (debaixo de um painel, dentro de um corpo oco)
/// continuam livres, porque cada caixa guarda a altura de baixo e a de cima
const Packed = struct {
    boxes: std.ArrayList(Box) = .empty,
    cells: []std.ArrayList(u32) = &.{},
    cell_size: [2]f64 = .{ 1, 1 },
    counts: [2]usize = .{ 1, 1 },
    stamp: []u32 = &.{}, // a última consulta que viu cada caixa (uma caixa em várias células conta uma vez)
    query: u32 = 0,

    /// a grade para o espaço `inner` (sem limite num eixo, a soma das peças nele)
    fn init(memory: std.mem.Allocator, inner: V3, reach: [2]f64) !Packed {
        var grid: Packed = .{};
        for (0..2) |i| {
            const extent = if (inner[i] < unlimited) inner[i] else reach[i];
            grid.counts[i] = grid_cells;
            grid.cell_size[i] = @max(extent, 1e-6) / @as(f64, @floatFromInt(grid_cells));
        }
        grid.cells = try memory.alloc(std.ArrayList(u32), grid.counts[0] * grid.counts[1]);
        for (grid.cells) |*cell| cell.* = .empty;
        return grid;
    }

    fn cellRange(grid: *const Packed, low: f64, high: f64, axis: usize) [2]usize {
        const last = grid.counts[axis] - 1;
        const from = std.math.clamp(@floor(low / grid.cell_size[axis]), 0, @as(f64, @floatFromInt(last)));
        const to = std.math.clamp(@floor((high - 1e-12) / grid.cell_size[axis]), from, @as(f64, @floatFromInt(last)));
        return .{ @intFromFloat(from), @intFromFloat(to) };
    }

    fn add(grid: *Packed, memory: std.mem.Allocator, box: Box) !void {
        const index: u32 = @intCast(grid.boxes.items.len);
        try grid.boxes.append(memory, box);
        const top = box.high();
        const xs = grid.cellRange(box.low[0], top[0], 0);
        const ys = grid.cellRange(box.low[1], top[1], 1);
        for (xs[0]..xs[1] + 1) |cx| for (ys[0]..ys[1] + 1) |cy| try grid.cells[cx * grid.counts[1] + cy].append(memory, index);
    }

    /// as caixas guardadas debaixo do retângulo [low, high) do chão, cada uma uma vez só, para `visit`
    fn under(grid: *Packed, memory: std.mem.Allocator, low: [2]f64, high: [2]f64, context: anytype, comptime visit: fn (@TypeOf(context), Box) bool) !bool {
        if (grid.stamp.len < grid.boxes.items.len) {
            const grown = try memory.alloc(u32, @max(2 * grid.boxes.items.len, 64));
            @memset(grown, 0);
            @memcpy(grown[0..grid.stamp.len], grid.stamp);
            grid.stamp = grown;
        }
        grid.query +%= 1;
        if (grid.query == 0) {
            @memset(grid.stamp, 0);
            grid.query = 1;
        }
        const xs = grid.cellRange(low[0], high[0], 0);
        const ys = grid.cellRange(low[1], high[1], 1);
        for (xs[0]..xs[1] + 1) |cx| for (ys[0]..ys[1] + 1) |cy| for (grid.cells[cx * grid.counts[1] + cy].items) |index| {
            if (grid.stamp[index] == grid.query) continue;
            grid.stamp[index] = grid.query;
            if (visit(context, grid.boxes.items[index])) return true;
        };
        return false;
    }

    fn collides(grid: *Packed, memory: std.mem.Allocator, turned: Turned, at: V3) !bool {
        for (turned.boxes) |box| {
            const moved: Box = .{ .low = .{ box.low[0] + at[0], box.low[1] + at[1], box.low[2] + at[2] }, .size = box.size };
            const top = moved.high();
            const hit = try grid.under(memory, .{ moved.low[0], moved.low[1] }, .{ top[0], top[1] }, moved, struct {
                fn visit(mine: Box, other: Box) bool {
                    return overlaps(mine, other);
                }
            }.visit);
            if (hit) return true;
        }
        return false;
    }

    /// a altura mais baixa em que a peça girada, com o canto em (x, y), fica por cima de tudo o que está embaixo dela
    /// (cada caixa da peça apoiada no topo mais alto das caixas que ela cobre)
    fn drop(grid: *Packed, memory: std.mem.Allocator, turned: Turned, x: f64, y: f64) !f64 {
        var height: f64 = 0;
        for (turned.boxes) |box| {
            const footprint: Box = .{ .low = .{ box.low[0] + x, box.low[1] + y, -1.0e9 }, .size = .{ box.size[0], box.size[1], 2.0e9 } };
            var highest: struct { footprint: Box, top: f64 = 0 } = .{ .footprint = footprint };
            _ = try grid.under(memory, .{ footprint.low[0], footprint.low[1] }, .{ footprint.low[0] + box.size[0], footprint.low[1] + box.size[1] }, &highest, struct {
                fn visit(state: *@TypeOf(highest), other: Box) bool {
                    if (overlaps(state.footprint, other)) state.top = @max(state.top, other.high()[2]);
                    return false;
                }
            }.visit);
            if (highest.top > 0) height = @max(height, highest.top - box.low[2]);
        }
        return height;
    }

    /// o ponto empurrado contra o eixo `axis` até encostar numa peça ou na parede
    fn project(grid: *Packed, memory: std.mem.Allocator, point: V3, axis: usize) !V3 {
        var state: struct { point: V3, axis: usize, reach: f64 = 0 } = .{ .point = point, .axis = axis };
        // a faixa do chão que o ponto atravessa indo até a parede
        var low: [2]f64 = .{ point[0], point[1] };
        var high: [2]f64 = .{ point[0] + 1e-9, point[1] + 1e-9 };
        if (axis < 2) {
            low[axis] = 0;
            high[axis] = point[axis] + 1e-9;
        }
        _ = try grid.under(memory, low, high, &state, struct {
            fn visit(walk: *@TypeOf(state), box: Box) bool {
                const top = box.high();
                const first_other = (walk.axis + 1) % 3;
                const second_other = (walk.axis + 2) % 3;
                if (top[walk.axis] > walk.point[walk.axis] + 1e-9) return false;
                if (walk.point[first_other] < box.low[first_other] or walk.point[first_other] >= top[first_other]) return false;
                if (walk.point[second_other] < box.low[second_other] or walk.point[second_other] >= top[second_other]) return false;
                walk.reach = @max(walk.reach, top[walk.axis]);
                return false;
            }
        }.visit);
        var moved = point;
        moved[axis] = state.reach;
        return moved;
    }

    fn occupied(grid: *Packed, memory: std.mem.Allocator, point: V3) !bool {
        return grid.under(memory, .{ point[0], point[1] }, .{ point[0] + 1e-9, point[1] + 1e-9 }, point, struct {
            fn visit(spot: V3, box: Box) bool {
                const top = box.high();
                return spot[0] >= box.low[0] - 1e-9 and spot[0] < top[0] - 1e-9 and spot[1] >= box.low[1] - 1e-9 and spot[1] < top[1] - 1e-9 and spot[2] >= box.low[2] - 1e-9 and spot[2] < top[2] - 1e-9;
            }
        }.visit);
    }
};

/// as células da grade do chão em cada eixo
const grid_cells = 48;

fn turnedItem(memory: std.mem.Allocator, item: Item, rotation: u8, clearance: f64) !Turned {
    const bounds = rotatedBounds(item, rotation);
    const boxes = try memory.alloc(Box, item.boxes.len);
    for (item.boxes, boxes) |box, *out| {
        const rotated = rotateBox(rotation, box);
        out.* = .{
            .low = .{ rotated.low[0] - bounds.low[0], rotated.low[1] - bounds.low[1], rotated.low[2] - bounds.low[2] },
            .size = .{ rotated.size[0] + clearance, rotated.size[1] + clearance, rotated.size[2] + clearance },
        };
    }
    return .{ .boxes = boxes, .size = .{ bounds.size[0] + clearance, bounds.size[1] + clearance, bounds.size[2] + clearance } };
}

/// o teto de pontos extremos guardados (os mais baixos e mais ao fundo ficam)
const max_points = 200;

/// uma tentativa: as peças entram na ordem `order`; `hints[i]`, se não for null, é a orientação que a peça i tenta
/// primeiro (só se ela não couber em lugar nenhum assim é que as outras 23 entram)
pub fn decode(memory: std.mem.Allocator, items: []const Item, rules: Rules, order: []const usize, hints: []const ?u8) !Outcome {
    const shapes = try turnAll(memory, items, rules);
    return decodeTurned(memory, shapes, rules, order, hints);
}

/// as 24 orientações de cada peça, já com a folga; uma vez só para muitas arrumações (`decodeTurned`)
pub const Shapes = []const [rotations.len]Turned;

/// gira cada peça nas 24 orientações (com a folga de `rules`), para `decodeTurned`
pub fn turnAll(memory: std.mem.Allocator, items: []const Item, rules: Rules) !Shapes {
    const turned = try memory.alloc([rotations.len]Turned, items.len);
    for (items, turned) |item, *list| {
        for (list, 0..) |*entry, rotation| entry.* = try turnedItem(memory, item, @intCast(rotation), rules.clearance);
    }
    return turned;
}

/// o mesmo que `decode`, com as peças já giradas por `turnAll`
pub fn decodeTurned(memory: std.mem.Allocator, turned: Shapes, rules: Rules, order: []const usize, hints: []const ?u8) !Outcome {
    var scratch = std.heap.ArenaAllocator.init(memory);
    defer scratch.deinit();
    const temporary = scratch.allocator();
    const inner = space(rules);
    const placements = try memory.alloc(?Placement, turned.len);
    @memset(placements, null);
    var reach: [2]f64 = .{ 0, 0 };
    for (turned) |list| for (0..2) |i| {
        reach[i] += @max(list[0].size[0], @max(list[0].size[1], list[0].size[2]));
    };
    var packed_items = try Packed.init(temporary, inner, reach);
    var points: std.ArrayList(V3) = .empty;
    try points.append(temporary, .{ 0, 0, 0 });
    var used: V3 = .{ 0, 0, 0 };
    var unplaced: usize = 0;
    var drops: std.ArrayList(V3) = .empty;
    for (order) |index| {
        var best: ?struct { rotation: u8, at: V3, merit: [4]f64 } = null;
        for (0..2) |attempt| {
            if (best != null) break;
            const hint = hints[index];
            if (attempt == 1 and hint == null) break; // sem dica, a primeira volta já testou todas
            for (0..rotations.len) |rotation_index| {
                const rotation: u8 = @intCast(rotation_index);
                if (attempt == 0 and hint != null and hint.? != rotation) continue;
                const shape = turned[index][rotation];
                if (shape.size[0] > inner[0] + 1e-9 or shape.size[1] > inner[1] + 1e-9 or shape.size[2] > inner[2] + 1e-9) continue;
                // a queda só depende do lugar no chão (x, y): vários pontos em cima um do outro caem no mesmo lugar
                drops.clearRetainingCapacity();
                for (points.items) |corner| {
                    if (corner[0] + shape.size[0] > inner[0] + 1e-9 or corner[1] + shape.size[1] > inner[1] + 1e-9) continue;
                    // o melhor que este ponto pode dar (a peça no chão): se nem assim ganha, nem calcula a queda
                    if (best) |current| {
                        var floor_grown: V3 = undefined;
                        for (0..3) |i| floor_grown[i] = @max(used[i], (if (i == 2) 0 else corner[i]) + shape.size[i]);
                        if (floor_grown[0] * floor_grown[1] * floor_grown[2] > current.merit[0] + 1e-12) continue;
                    }
                    // o ponto e a peça solta de cima nele, caindo até encostar (assim uma peça arqueada encaixa na de
                    // baixo, que um canto reto não acha)
                    const landing = for (drops.items) |known| {
                        if (known[0] == corner[0] and known[1] == corner[1]) break known[2];
                    } else blk: {
                        const height = try packed_items.drop(temporary, shape, corner[0], corner[1]);
                        try drops.append(temporary, .{ corner[0], corner[1], height });
                        break :blk height;
                    };
                    const dropped: V3 = .{ corner[0], corner[1], landing };
                    for ([2]V3{ corner, dropped }, 0..) |point, kind| {
                        if (point[0] + shape.size[0] > inner[0] + 1e-9 or point[1] + shape.size[1] > inner[1] + 1e-9 or point[2] + shape.size[2] > inner[2] + 1e-9) continue;
                        var grown: V3 = undefined;
                        for (0..3) |i| grown[i] = @max(used[i], point[i] + shape.size[i]);
                        const merit: [4]f64 = .{ grown[0] * grown[1] * grown[2], point[2] + shape.size[2], point[0], point[1] };
                        if (best) |current| if (!lessThan(merit, current.merit)) continue;
                        if (kind == 0 and try packed_items.collides(temporary, shape, point)) continue; // a que caiu nunca bate
                        best = .{ .rotation = rotation, .at = point, .merit = merit };
                    }
                }
            }
        }
        const chosen = best orelse {
            unplaced += 1;
            continue;
        };
        const shape = turned[index][chosen.rotation];
        for (shape.boxes) |box| try packed_items.add(temporary, .{ .low = .{ box.low[0] + chosen.at[0], box.low[1] + chosen.at[1], box.low[2] + chosen.at[2] }, .size = box.size });
        for (0..3) |i| used[i] = @max(used[i], chosen.at[i] + shape.size[i]);
        // a posição de verdade: o espaço de trabalho começa meia folga para dentro da parede e as caixas cresceram
        // meia folga para cada lado
        placements[index] = .{ .rotation = chosen.rotation, .position = .{ chosen.at[0] + rules.clearance, chosen.at[1] + rules.clearance, chosen.at[2] + rules.clearance } };
        // os pontos novos: os três cantos de cada caixa da peça e cada um empurrado contra os outros dois eixos
        const start = packed_items.boxes.items.len - shape.boxes.len;
        for (packed_items.boxes.items[start..]) |box| {
            const top = box.high();
            const corners = [3]V3{ .{ top[0], box.low[1], box.low[2] }, .{ box.low[0], top[1], box.low[2] }, .{ box.low[0], box.low[1], top[2] } };
            for (corners, 0..) |corner, axis| {
                try addPoint(temporary, &points, &packed_items, corner, inner);
                try addPoint(temporary, &points, &packed_items, try packed_items.project(temporary, corner, (axis + 1) % 3), inner);
                try addPoint(temporary, &points, &packed_items, try packed_items.project(temporary, corner, (axis + 2) % 3), inner);
            }
        }
        // os pontos que ficaram dentro de uma peça saem
        var kept: usize = 0;
        for (points.items) |point| if (!try packed_items.occupied(temporary, point)) {
            points.items[kept] = point;
            kept += 1;
        };
        points.items.len = kept;
        if (points.items.len > max_points) try keepPoints(temporary, &points);
    }
    var used_total: V3 = undefined;
    for (0..3) |i| used_total[i] = if (used[i] > 0) used[i] + rules.clearance else 0;
    return .{ .placements = placements, .unplaced = unplaced, .used = used_total };
}

fn lessThan(first: [4]f64, second: [4]f64) bool {
    for (first, second) |a, b| {
        if (a < b - 1e-12) return true;
        if (a > b + 1e-12) return false;
    }
    return false;
}

/// corta a lista em `max_points`: primeiro um ponto de cada lugar no chão (x, y), o mais baixo, porque a peça solta
/// de cima cai até encostar e acha a altura sozinha; depois os mais baixos dos que sobram (os cantos debaixo de outra
/// peça, num vão, que a queda não alcança). Cortar só pelos mais baixos perdia os pontos em cima de uma pilha alta
fn keepPoints(memory: std.mem.Allocator, points: *std.ArrayList(V3)) !void {
    std.mem.sort(V3, points.items, {}, lowerPoint);
    const first_here = try memory.alloc(bool, points.items.len);
    defer memory.free(first_here);
    for (points.items, first_here, 0..) |point, *first, index| {
        first.* = true;
        for (points.items[0..index]) |earlier| {
            if (@abs(earlier[0] - point[0]) < 1e-4 and @abs(earlier[1] - point[1]) < 1e-4) {
                first.* = false;
                break;
            }
        }
    }
    const kept = try memory.alloc(V3, max_points);
    defer memory.free(kept);
    var used: usize = 0;
    for ([2]bool{ true, false }) |pass| for (points.items, first_here) |point, first| {
        if (first != pass or used == max_points) continue;
        kept[used] = point;
        used += 1;
    };
    @memcpy(points.items[0..used], kept[0..used]);
    points.items.len = used;
}

fn lowerPoint(_: void, first: V3, second: V3) bool {
    return lessThan(.{ first[2], first[0], first[1], 0 }, .{ second[2], second[0], second[1], 0 });
}

fn addPoint(memory: std.mem.Allocator, points: *std.ArrayList(V3), packed_items: *Packed, point: V3, inner: V3) !void {
    for (0..3) |i| if (point[i] >= inner[i] - 1e-9) return;
    if (try packed_items.occupied(memory, point)) return;
    for (points.items) |existing| {
        if (@abs(existing[0] - point[0]) < 1e-9 and @abs(existing[1] - point[1]) < 1e-9 and @abs(existing[2] - point[2]) < 1e-9) return;
    }
    try points.append(memory, point);
}

/// a ordem de sempre: da peça de maior volume para a menor
pub fn volumeOrder(memory: std.mem.Allocator, items: []const Item) ![]usize {
    const order = try memory.alloc(usize, items.len);
    for (order, 0..) |*slot, i| slot.* = i;
    const Context = struct {
        items: []const Item,
        fn larger(context: @This(), first: usize, second: usize) bool {
            const first_volume = rotatedBounds(context.items[first], 0).volume();
            const second_volume = rotatedBounds(context.items[second], 0).volume();
            return first_volume > second_volume or (first_volume == second_volume and first < second);
        }
    };
    std.mem.sort(usize, order, Context{ .items = items }, Context.larger);
    return order;
}

/// arruma tudo ou devolve o motivo: as provas (`check`) e depois uma tentativa na ordem do volume. As peças que
/// sobraram ficam em `report.unplaced`
pub fn pack(memory: std.mem.Allocator, items: []const Item, rules: Rules, report: *Report) Error![]Placement {
    try check(items, rules, report);
    const order = try volumeOrder(memory, items);
    const hints = try memory.alloc(?u8, items.len);
    @memset(hints, null);
    const outcome = try decode(memory, items, rules, order, hints);
    if (outcome.unplaced > 0) {
        var left: std.ArrayList(usize) = .empty;
        for (outcome.placements, 0..) |placement, i| if (placement == null) try left.append(memory, i);
        report.unplaced = left.items;
        return error.NoArrangement;
    }
    const placements = try memory.alloc(Placement, items.len);
    for (outcome.placements, placements) |placement, *out| out.* = placement.?;
    return placements;
}

test "as 24 orientações são todas diferentes e nenhuma espelha" {
    for (rotations, 0..) |first, i| {
        for (rotations[i + 1 ..]) |second| try std.testing.expect(!std.meta.eql(first, second));
        // o determinante +1: o triedro continua de mão direita
        const x = rotatePoint(@intCast(i), .{ 1, 0, 0 });
        const y = rotatePoint(@intCast(i), .{ 0, 1, 0 });
        const z = rotatePoint(@intCast(i), .{ 0, 0, 1 });
        const cross: V3 = .{ x[1] * y[2] - x[2] * y[1], x[2] * y[0] - x[0] * y[2], x[0] * y[1] - x[1] * y[0] };
        try std.testing.expectEqualSlices(f64, &z, &cross);
    }
}

test "três tábuas empilham numa caixa justa; uma quarta não cabe e a prova diz o volume" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const board: Item = .{ .boxes = &.{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.04, 0.7, 0.28 } }} }; // de pé, como sai do avião
    const rules: Rules = .{ .container = .{ 0.75, 0.30, 0.125 } };
    var report: Report = .{};
    const placements = try pack(memory, &.{ board, board, board }, rules, &report);
    for (placements) |placement| {
        const bounds = rotatedBounds(board, placement.rotation);
        try std.testing.expectApproxEqAbs(@as(f64, 0.04), bounds.size[2], 1e-12); // deitadas
        try std.testing.expect(placement.position[2] + bounds.size[2] <= rules.container[2] + 1e-12);
    }
    try std.testing.expectError(error.VolumeTooBig, pack(memory, &.{ board, board, board, board }, rules, &report));
    const long: Item = .{ .boxes = &.{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.8, 0.1, 0.1 } }} };
    try std.testing.expectError(error.ItemTooBig, pack(memory, &.{long}, rules, &report));
    try std.testing.expectEqual(@as(?usize, 0), report.item);
}

test "dois painéis arqueados empilhados encaixam: a pilha é mais baixa que duas caixas retas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    // um arco em três colunas (o meio mais alto), 0,1 de espessura de casca: reto, a caixa teria 0,15 de altura
    const arch: Item = .{ .boxes = &.{
        .{ .low = .{ 0, 0, 0 }, .size = .{ 1, 0.1, 0.1 } },
        .{ .low = .{ 0, 0.1, 0.05 }, .size = .{ 1, 0.1, 0.1 } },
        .{ .low = .{ 0, 0.2, 0 }, .size = .{ 1, 0.1, 0.1 } },
    } };
    var report: Report = .{};
    // duas caixas retas pediriam 0,30 de altura; encaixados, os arcos pedem 0,25
    _ = try pack(memory, &.{ arch, arch }, .{ .container = .{ 1, 0.3, 0.25 } }, &report);
}

test "uma peça em L deixa o canto livre para uma peça pequena" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    // o L: uma barra de 1 × 0,2 com um pé de 0,2 × 0,8 numa ponta, tudo com 0,1 de altura
    const ell: Item = .{ .boxes = &.{ .{ .low = .{ 0, 0, 0 }, .size = .{ 1, 0.2, 0.1 } }, .{ .low = .{ 0, 0.2, 0 }, .size = .{ 0.2, 0.8, 0.1 } } } };
    const block: Item = .{ .boxes = &.{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.7, 0.7, 0.1 } }} };
    var report: Report = .{};
    _ = try pack(memory, &.{ ell, block }, .{ .container = .{ 1, 1, 0.1 } }, &report);
}

/// uma mudança de casa numa van: peças que não são de avião (tábuas, cadeiras em L, um U de prateleira, caixas, tubos)
const moving_items = struct {
    const board = [_]Box{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.60, 0.30, 0.02 } }};
    const chair = [_]Box{ .{ .low = .{ 0, 0, 0 }, .size = .{ 0.40, 0.40, 0.05 } }, .{ .low = .{ 0, 0, 0.05 }, .size = .{ 0.05, 0.40, 0.40 } } };
    const shelf = [_]Box{ .{ .low = .{ 0, 0, 0 }, .size = .{ 0.80, 0.25, 0.02 } }, .{ .low = .{ 0, 0, 0.02 }, .size = .{ 0.02, 0.25, 0.20 } }, .{ .low = .{ 0.78, 0, 0.02 }, .size = .{ 0.02, 0.25, 0.20 } } };
    const carton = [_]Box{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.30, 0.20, 0.20 } }};
    const small = [_]Box{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.12, 0.10, 0.08 } }};
    const tube = [_]Box{.{ .low = .{ 0, 0, 0 }, .size = .{ 1.10, 0.04, 0.04 } }};
    const list = [_]Item{
        .{ .boxes = &board },  .{ .boxes = &board },  .{ .boxes = &board },  .{ .boxes = &chair }, .{ .boxes = &chair },
        .{ .boxes = &shelf },  .{ .boxes = &carton }, .{ .boxes = &carton }, .{ .boxes = &carton }, .{ .boxes = &small },
        .{ .boxes = &small },  .{ .boxes = &small },  .{ .boxes = &small },  .{ .boxes = &tube },  .{ .boxes = &tube },
    };
};

test "uma mudança numa van: peças que não são de avião, sem sobrar nenhuma nem bater uma na outra" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const items = &moving_items.list;
    const rules: Rules = .{ .container = .{ 1.20, 0.80, 0.60 }, .clearance = 0.005 };
    var report: Report = .{};
    const placements = try pack(memory, items, rules, &report);
    // cada caixa de cada peça dentro da van e longe das outras
    var placed: std.ArrayList(Box) = .empty;
    for (items, placements) |item, placement| {
        const bounds = rotatedBounds(item, placement.rotation);
        for (item.boxes) |box| {
            const turned = rotateBox(placement.rotation, box);
            var low: V3 = undefined;
            for (0..3) |i| {
                low[i] = turned.low[i] - bounds.low[i] + placement.position[i];
                try std.testing.expect(low[i] >= -1e-9 and low[i] + turned.size[i] <= rules.container[i] + 1e-9);
            }
            for (placed.items) |other| try std.testing.expect(!overlaps(.{ .low = low, .size = turned.size }, other));
            try placed.append(memory, .{ .low = low, .size = turned.size });
        }
    }
}
