//! A arrumação de peças numa caixa (empacotamento 3D). Cada peça é uma lista de caixas retas no referencial dela; ela
//! gira de 90 em 90° (as 24 orientações retas), em cada forma que recebeu (a reta e as inclinadas, `Item.leans`), e vai
//! para um ponto extremo, um canto encostado nas paredes ou nas peças que já entraram (Crainic, Perboli e Tadei, 2008, "Extreme Point-Based Heuristics for Three-Dimensional Bin
//! Packing", INFORMS Journal on Computing 20(3), 368–384; a conferir no PDF). Em cada ponto
//! ela desce à altura livre mais baixa (`Packed.lowest`), que pode ser o vão embaixo ou dentro de outra. Entre os pontos e
//! as orientações que cabem, fica o que deixa a caixa usada menor.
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

/// uma peça: as caixas que a envolvem, no referencial dela (a peça gira e anda como uma coisa só), e a mesma peça
/// inclinada de alguns graus em volta do eixo comprido (`leans`): dois painéis arqueados se fecham melhor tortos
pub const Item = struct {
    boxes: []const Box,
    leans: []const []const Box = &.{},

    /// as caixas da peça na inclinação `lean` (0: reta)
    pub fn shape(item: Item, lean: u8) []const Box {
        return if (lean == 0) item.boxes else item.leans[lean - 1];
    }
};

/// a caixa de transporte: as medidas internas (comprimento, largura, altura; 0 = sem limite) e a folga entre as peças
/// e entre elas e as paredes
pub const Rules = struct { container: V3, clearance: f64 = 0 };

/// onde a peça foi parar: a orientação (`rotations`) e o canto de baixo da caixa que a envolve depois de girada
pub const Placement = struct { rotation: u8, lean: u8 = 0, position: V3 };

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

/// a caixa que envolve a peça girada, sem inclinação (o canto de baixo pode ser negativo)
pub fn rotatedBounds(item: Item, rotation: u8) Box {
    return boundsOf(item.boxes, rotation);
}

fn boundsOf(boxes: []const Box, rotation: u8) Box {
    var low: V3 = @splat(std.math.inf(f64));
    var top: V3 = @splat(-std.math.inf(f64));
    for (boxes) |box| {
        const rotated = rotateBox(rotation, box);
        const corner = rotated.high();
        for (0..3) |i| {
            low[i] = @min(low[i], rotated.low[i]);
            top[i] = @max(top[i], corner[i]);
        }
    }
    return .{ .low = low, .size = .{ top[0] - low[0], top[1] - low[1], top[2] - low[2] } };
}

/// leva um ponto do referencial da peça (o da inclinação de `placement`) para a caixa de transporte, pela arrumação
pub fn placePoint(item: Item, placement: Placement, point: V3) V3 {
    const bounds = boundsOf(item.shape(placement.lean), placement.rotation);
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

/// até que folga (fração da largura da caixa) uma peça é testada também no meio dela, e em quantos passos
const small_slack = 0.1;
const slack_steps = 5;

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
            grid.counts[i] = grid_cells[i];
            grid.cell_size[i] = @max(extent, 1e-6) / @as(f64, @floatFromInt(grid_cells[i]));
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

    /// a altura mais baixa em que a peça girada, com o canto em (x, y), não bate em nada: no chão, num vão debaixo ou
    /// dentro de outra peça, ou por cima de tudo. Começa no chão e, enquanto uma caixa dela bate numa guardada, sobe
    /// até o topo desta. null: só acima de `ceiling`. `blocker` é a caixa da peça que barrou da última vez: começa por
    /// ela, que quase sempre barra também no lugar vizinho
    fn lowest(grid: *Packed, memory: std.mem.Allocator, turned: Turned, x: f64, y: f64, ceiling: f64, blocker: *usize) !?f64 {
        const Climb = struct { box: Box, height: f64, ceiling: f64 };
        var height: f64 = 0;
        if (height > ceiling) return null;
        var clear: usize = 0; // quantas caixas seguidas não bateram na altura de agora
        var index: usize = blocker.*;
        while (clear < turned.boxes.len) : (index = (index + 1) % turned.boxes.len) {
            const box = turned.boxes[index];
            var climb: Climb = .{ .box = .{ .low = .{ box.low[0] + x, box.low[1] + y, box.low[2] }, .size = box.size }, .height = height, .ceiling = ceiling };
            // uma caixa que subiu pode bater numa que já tinha passado: repete até não subir mais
            while (true) {
                const before = climb.height;
                const over = try grid.under(memory, .{ climb.box.low[0], climb.box.low[1] }, .{ climb.box.low[0] + box.size[0], climb.box.low[1] + box.size[1] }, &climb, struct {
                    fn visit(state: *Climb, other: Box) bool {
                        const lifted: Box = .{ .low = .{ state.box.low[0], state.box.low[1], state.box.low[2] + state.height }, .size = state.box.size };
                        if (!overlaps(lifted, other)) return false;
                        state.height = other.high()[2] - state.box.low[2];
                        return state.height > state.ceiling;
                    }
                }.visit);
                if (over) {
                    blocker.* = index;
                    return null;
                }
                if (climb.height == before) break;
            }
            clear = if (climb.height == height) clear + 1 else 1;
            height = climb.height;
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
};

/// as células da grade do chão em cada eixo
const grid_cells = [2]usize{ 12, 96 };

fn turnedItem(memory: std.mem.Allocator, shape: []const Box, rotation: u8, clearance: f64) !Turned {
    const bounds = boundsOf(shape, rotation);
    const boxes = try memory.alloc(Box, shape.len);
    for (shape, boxes) |box, *out| {
        const rotated = rotateBox(rotation, box);
        out.* = .{
            .low = .{ rotated.low[0] - bounds.low[0], rotated.low[1] - bounds.low[1], rotated.low[2] - bounds.low[2] },
            .size = .{ rotated.size[0] + clearance, rotated.size[1] + clearance, rotated.size[2] + clearance },
        };
    }
    return .{ .boxes = boxes, .size = .{ bounds.size[0] + clearance, bounds.size[1] + clearance, bounds.size[2] + clearance } };
}

/// o teto de pontos guardados
const max_points = 400;
/// a menos disto (m) de outro ponto, o canto de uma caixa de dentro da peça não vira ponto novo (os da peça inteira
/// entram sempre)
const point_gap = 5.0e-3;

/// a postura de uma peça na caixa: a orientação, a inclinação e, entre dois lugares da mesma altura, se ela fica no
/// começo ou no fundo da caixa em cada eixo do chão
pub const Stance = struct { rotation: u8, lean: u8 = 0, far: [2]bool = .{ false, false } };

/// uma tentativa: as peças entram na ordem `order`; `stances[i]` é a postura da peça i (null, ou se
/// assim ela não couber em lugar nenhum: a melhor das 24 orientações, sem inclinação)
pub fn decode(memory: std.mem.Allocator, items: []const Item, rules: Rules, order: []const usize, stances: []const ?Stance) !Outcome {
    const shapes = try turnAll(memory, items, rules);
    return decodeTurned(memory, shapes, rules, order, stances);
}

/// as 24 orientações de cada peça em cada inclinação (`lean * 24 + rotation`), já com a folga; uma vez só para muitas
/// arrumações (`decodeTurned`)
pub const Shapes = []const []const Turned;

/// gira cada peça nas 24 orientações (com a folga de `rules`), para `decodeTurned`
pub fn turnAll(memory: std.mem.Allocator, items: []const Item, rules: Rules) !Shapes {
    const turned = try memory.alloc([]const Turned, items.len);
    for (items, turned) |item, *list| {
        const shapes = try memory.alloc(Turned, rotations.len * (1 + item.leans.len));
        for (shapes, 0..) |*entry, k| entry.* = try turnedItem(memory, item.shape(@intCast(k / rotations.len)), @intCast(k % rotations.len), rules.clearance);
        list.* = shapes;
    }
    return turned;
}

/// verdadeiro se a peça girada cabe na caixa vazia
pub fn fitsAlone(shape: Turned, rules: Rules) bool {
    const inner = space(rules);
    for (0..3) |i| if (shape.size[i] > inner[i] + 1e-9) return false;
    return true;
}

/// o mesmo que `decode`, com as peças já giradas por `turnAll`
pub fn decodeTurned(memory: std.mem.Allocator, turned: Shapes, rules: Rules, order: []const usize, stances: []const ?Stance) !Outcome {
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
    var points: std.ArrayList([2]f64) = .empty;
    try points.append(temporary, .{ 0, 0 });
    // a caixa que a arrumação ocupa: num eixo com limite, o chão da caixa inteiro está à disposição e só a altura conta
    var used: V3 = .{ if (inner[0] < unlimited) inner[0] else 0, if (inner[1] < unlimited) inner[1] else 0, 0 };
    var reached: V3 = .{ 0, 0, 0 };
    var unplaced: usize = 0;
    var spots: std.ArrayList([2]f64) = .empty;
    for (order) |index| {
        var best: ?struct { stance: Stance, at: V3, merit: [4]f64 } = null;
        for (0..2) |attempt| {
            if (best != null) break;
            const wanted = stances[index];
            if (attempt == 1 and wanted == null) break; // sem postura pedida, a primeira volta já testou todas
            const asked = attempt == 0 and wanted != null;
            for (0..if (asked) 1 else rotations.len) |rotation| {
                const stance: Stance = if (asked) wanted.? else .{ .rotation = @intCast(rotation) };
                const shape = turned[index][stance.lean * rotations.len + stance.rotation];
                if (!fitsAlone(shape, rules)) continue;
                try spotsFor(temporary, &spots, points.items, shape, inner);
                var blocker: usize = 0;
                for (spots.items) |spot| {
                    var grown: V3 = .{ @max(used[0], spot[0] + shape.size[0]), @max(used[1], spot[1] + shape.size[1]), 0 };
                    // até que altura este lugar ainda ganha do melhor (e cabe na caixa)
                    var ceiling = inner[2] - shape.size[2] + 1e-9;
                    if (best) |current| ceiling = @min(ceiling, current.merit[0] / (grown[0] * grown[1]) - shape.size[2] + 1e-9);
                    if (used[2] > shape.size[2] + ceiling) {
                        if (best != null and grown[0] * grown[1] * used[2] > best.?.merit[0] + 1e-12) continue;
                        ceiling = @min(inner[2] - shape.size[2] + 1e-9, used[2] - shape.size[2] + 1e-9);
                    }
                    const height = try packed_items.lowest(temporary, shape, spot[0], spot[1], ceiling, &blocker) orelse continue;
                    grown[2] = @max(used[2], height + shape.size[2]);
                    const merit: [4]f64 = .{ grown[0] * grown[1] * grown[2], height + shape.size[2], if (stance.far[0]) -spot[0] else spot[0], if (stance.far[1]) -spot[1] else spot[1] };
                    if (best) |current| if (!lessThan(merit, current.merit)) continue;
                    best = .{ .stance = stance, .at = .{ spot[0], spot[1], height }, .merit = merit };
                }
            }
        }
        const chosen = best orelse {
            unplaced += 1;
            continue;
        };
        const shape = turned[index][chosen.stance.lean * rotations.len + chosen.stance.rotation];
        for (shape.boxes) |box| try packed_items.add(temporary, .{ .low = .{ box.low[0] + chosen.at[0], box.low[1] + chosen.at[1], box.low[2] + chosen.at[2] }, .size = box.size });
        for (0..3) |i| {
            used[i] = @max(used[i], chosen.at[i] + shape.size[i]);
            reached[i] = @max(reached[i], chosen.at[i] + shape.size[i]);
        }
        // a posição de verdade: o espaço de trabalho começa meia folga para dentro da parede e as caixas cresceram
        // meia folga para cada lado
        placements[index] = .{ .rotation = chosen.stance.rotation, .lean = chosen.stance.lean, .position = .{ chosen.at[0] + rules.clearance, chosen.at[1] + rules.clearance, chosen.at[2] + rules.clearance } };
        // os pontos novos: os cantos da peça inteira e os de cada caixa dela, no chão, e cada um empurrado contra os
        // outros eixos
        const envelope: Box = .{ .low = chosen.at, .size = shape.size };
        try addCorners(temporary, &points, &packed_items, envelope, inner, 1e-9);
        const start = packed_items.boxes.items.len - shape.boxes.len;
        for (start..packed_items.boxes.items.len) |added| try addCorners(temporary, &points, &packed_items, packed_items.boxes.items[added], inner, point_gap);
    }
    var used_total: V3 = undefined;
    for (0..3) |i| used_total[i] = if (reached[i] > 0) reached[i] + rules.clearance else 0;
    return .{ .placements = placements, .unplaced = unplaced, .used = used_total };
}

fn lessThan(first: [4]f64, second: [4]f64) bool {
    for (first, second) |a, b| {
        if (a < b - 1e-12) return true;
        if (a > b + 1e-12) return false;
    }
    return false;
}

/// os lugares no chão onde a peça girada pode ficar: o canto dela em cada ponto e, com a mesma largura ou o mesmo
/// comprimento do ponto, encostada nas paredes do fundo. A altura sai de `Packed.lowest`
fn spotsFor(memory: std.mem.Allocator, spots: *std.ArrayList([2]f64), points: []const [2]f64, shape: Turned, inner: V3) !void {
    spots.clearRetainingCapacity();
    const far: [2]f64 = .{ inner[0] - shape.size[0], inner[1] - shape.size[1] };
    for (points) |point| {
        try spots.append(memory, point);
        if (inner[0] < unlimited) try spots.append(memory, .{ far[0], point[1] });
        if (inner[1] < unlimited) try spots.append(memory, .{ point[0], far[1] });
    }
    if (inner[0] < unlimited and inner[1] < unlimited) try spots.append(memory, far);
    // uma peça quase da largura da caixa: os lugares no meio da folga, onde um painel arqueado assenta melhor no de baixo
    if (inner[1] < unlimited and far[1] > 0 and far[1] < small_slack * inner[1]) {
        const count = spots.items.len;
        for (0..count) |index| for (1..slack_steps) |step| {
            const share = @as(f64, @floatFromInt(step)) / slack_steps;
            const from = spots.items[index];
            if (from[1] == 0) try spots.append(memory, .{ from[0], share * far[1] });
        };
    }
    std.mem.sort([2]f64, spots.items, {}, struct {
        fn lower(_: void, first: [2]f64, second: [2]f64) bool {
            return first[0] < second[0] or (first[0] == second[0] and first[1] < second[1]);
        }
    }.lower);
    var kept: usize = 0;
    for (spots.items) |spot| {
        if (spot[0] < 0 or spot[1] < 0 or spot[0] > far[0] + 1e-9 or spot[1] > far[1] + 1e-9) continue;
        if (kept > 0 and std.meta.eql(spots.items[kept - 1], spot)) continue;
        spots.items[kept] = spot;
        kept += 1;
    }
    spots.items.len = kept;
}

/// os cantos de uma caixa vistos de cima, e cada um empurrado contra as paredes ou a peça vizinha
fn addCorners(memory: std.mem.Allocator, points: *std.ArrayList([2]f64), packed_items: *Packed, box: Box, inner: V3, gap: f64) !void {
    const top = box.high();
    const corners = [3]V3{ .{ top[0], box.low[1], box.low[2] }, .{ box.low[0], top[1], box.low[2] }, box.low };
    for (corners, 0..) |corner, axis| {
        try addPoint(points, memory, corner, inner, gap);
        for (0..2) |along| if (along != axis) try addPoint(points, memory, try packed_items.project(memory, corner, along), inner, gap);
    }
}

fn addPoint(points: *std.ArrayList([2]f64), memory: std.mem.Allocator, point: V3, inner: V3, gap: f64) !void {
    if (points.items.len >= max_points or point[0] >= inner[0] - 1e-9 or point[1] >= inner[1] - 1e-9) return;
    for (points.items) |existing| if (@abs(existing[0] - point[0]) < gap and @abs(existing[1] - point[1]) < gap) return;
    try points.append(memory, .{ point[0], point[1] });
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
    const stances = try memory.alloc(?Stance, items.len);
    @memset(stances, null);
    const outcome = try decode(memory, items, rules, order, stances);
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

test "uma peça entra debaixo de uma mesa já guardada" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    // o tampo e dois pés: o vão embaixo tem 0,8 de largura e 0,3 de altura
    const table: Item = .{ .boxes = &.{
        .{ .low = .{ 0, 0, 0.3 }, .size = .{ 1, 1, 0.1 } },
        .{ .low = .{ 0, 0, 0 }, .size = .{ 0.1, 1, 0.3 } },
        .{ .low = .{ 0.9, 0, 0 }, .size = .{ 0.1, 1, 0.3 } },
    } };
    const block: Item = .{ .boxes = &.{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.8, 0.9, 0.3 } }} };
    const items = [_]Item{ table, block };
    const rules: Rules = .{ .container = .{ 1, 1, 0.4 } };
    const outcome = try decode(memory, &items, rules, &.{ 0, 1 }, &.{ .{ .rotation = 0 }, .{ .rotation = 0 } });
    try std.testing.expectEqual(@as(usize, 0), outcome.unplaced);
    try std.testing.expectApproxEqAbs(@as(f64, 0), outcome.placements[1].?.position[2], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.1), outcome.placements[1].?.position[0], 1e-9);
}

test "a postura pedida vale: a peça inclinada e encostada no fundo" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const straight = [_]Box{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.5, 0.2, 0.1 } }};
    const leaning = [_]Box{.{ .low = .{ 0, 0, 0 }, .size = .{ 0.5, 0.19, 0.12 } }};
    const item: Item = .{ .boxes = &straight, .leans = &.{&leaning} };
    const outcome = try decode(arena.allocator(), &.{item}, .{ .container = .{ 1, 0.3, 0.2 } }, &.{0}, &.{.{ .rotation = 0, .lean = 1, .far = .{ true, false } }});
    try std.testing.expectEqual(@as(u8, 1), outcome.placements[0].?.lean);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), outcome.placements[0].?.position[0], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.12), outcome.used[2], 1e-12);
}
