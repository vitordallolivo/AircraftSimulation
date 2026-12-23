//! O avião na caixa de transporte: tira as peças (`pieces`), junta as que têm união fixa em grupos rígidos, dá a cada
//! grupo a forma em caixas no referencial dele e arruma os grupos (`packing`). A arrumação rápida (na ordem do
//! volume) é o ponto de partida. Quem fecha a caixa é a busca local (`refine`), que começa com as três maiores peças e
//! só põe a próxima depois: ela sorteia mudanças de ordem e de postura (a orientação, uma inclinação pequena, a parede
//! em que a peça encosta) e fica com a melhor. Se ainda sobra peça, entra o genético do núcleo (`optim.ga`), com uma
//! chave aleatória por grupo para a ordem e um gene de postura por grupo (o "random-key" de Bean, 1994, "Genetics and
//! random keys for sequencing and optimization", ORSA Journal on Computing 6(2); a conferir no PDF).
const std = @import("std");
const aerosim = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const packing = @import("packing.zig");
const pieces_mod = @import("pieces.zig");

const model = aircraft_model.aircraft;
const skeleton = aircraft_model.skeleton;
const ga = aerosim.optim.ga;

pub const V3 = [3]f64;

/// um grupo rígido: as peças (índices em `Arrangement.pieces`), o referencial de cada inclinação (o primeiro, sem
/// nenhuma) e a forma para a arrumação
pub const Group = struct {
    name: []const u8,
    members: []const usize,
    frames: []const pieces_mod.Frame,
    item: packing.Item,

    /// um ponto do avião, de uma peça deste grupo, na caixa de transporte
    pub fn placedPoint(group: Group, placement: packing.Placement, point: V3) V3 {
        return packing.placePoint(group.item, placement, group.frames[placement.lean].toLocal(point));
    }
};

/// a arrumação do avião: as peças, os grupos, onde cada grupo foi (null: não coube), a caixa pedida e a usada
pub const Arrangement = struct {
    arena: std.heap.ArenaAllocator,
    pieces: []const pieces_mod.Piece,
    groups: []const Group,
    placements: []const ?packing.Placement,
    container: V3,
    used: V3,
    unplaced: []const usize, // os grupos que não couberam

    /// libera tudo
    pub fn deinit(arrangement: *Arrangement) void {
        arrangement.arena.deinit();
    }

    /// um ponto do avião, de uma peça do grupo `group`, na caixa de transporte (null: o grupo ficou de fora)
    pub fn placedPoint(arrangement: *const Arrangement, group: usize, point: V3) ?V3 {
        const placement = arrangement.placements[group] orelse return null;
        return arrangement.groups[group].placedPoint(placement, point);
    }

    /// o volume das peças (a soma das caixas de cada grupo), para a ocupação
    pub fn piecesVolume(arrangement: *const Arrangement) f64 {
        var total: f64 = 0;
        for (arrangement.groups) |group| for (group.item.boxes) |box| {
            total += box.volume();
        };
        return total;
    }
};

/// uma linha do diagnóstico da caixa, como as verificações das análises: o que se verificou, o valor achado, o limite,
/// o porquê e o que fazer
pub const Finding = struct {
    failed: bool,
    item: []const u8,
    value: []const u8 = "",
    criterion: []const u8 = "",
    why: []const u8 = "",
    fix: []const u8 = "",
};

/// as medidas da envoltória de um grupo, da maior para a menor (m)
fn sortedSize(item: packing.Item) V3 {
    var size = packing.rotatedBounds(item, 0).size;
    std.mem.sort(f64, &size, {}, std.sort.desc(f64));
    return size;
}

/// o diagnóstico de uma arrumação: a ocupação da caixa e uma linha por grupo que ficou de fora, com o que garante que
/// ele cabe (deitado por cima de tudo, a altura usada mais a menor medida dele)
pub fn findings(memory: std.mem.Allocator, arrangement: *const Arrangement) ![]const Finding {
    var list: std.ArrayList(Finding) = .empty;
    const box_volume = arrangement.container[0] * arrangement.container[1] * arrangement.container[2];
    try list.append(memory, .{
        .failed = false,
        .item = "ocupação",
        .value = try std.fmt.allocPrint(memory, "{d:.1} L", .{1000 * arrangement.piecesVolume()}),
        .criterion = try std.fmt.allocPrint(memory, "caixa {d:.1} L", .{1000 * box_volume}),
        .why = "o volume das peças (a forma em colunas, com a espessura de cada lugar) contra o da caixa",
    });
    for (arrangement.unplaced) |index| {
        const group = arrangement.groups[index];
        const size = sortedSize(group.item);
        const needed = arrangement.used[2] + size[2];
        try list.append(memory, .{
            .failed = true,
            .item = try memory.dupe(u8, group.name),
            .value = try std.fmt.allocPrint(memory, "{d:.0} × {d:.0} × {d:.0} mm", .{ 1000 * size[0], 1000 * size[1], 1000 * size[2] }),
            .criterion = try std.fmt.allocPrint(memory, "sobra {d:.0} mm em cima", .{1000 * @max(arrangement.container[2] - arrangement.used[2], 0)}),
            .why = "nenhum vão livre da arrumação tem o tamanho da peça em nenhuma das 24 orientações",
            .fix = try std.fmt.allocPrint(memory, "caixa com {d:.0} mm de altura (+{d:.0} mm) leva a peça deitada por cima; ou um corte a mais nela, ou peças menores no vão", .{ 1000 * needed, 1000 * @max(needed - arrangement.container[2], 0) }),
        });
    }
    return list.items;
}

/// o diagnóstico quando nem dá para tentar: a peça maior que a caixa (`ItemTooBig`) ou o volume das peças maior que
/// o da caixa (`VolumeTooBig`)
pub fn proofFinding(memory: std.mem.Allocator, err: Error, group: ?[]const u8, transport: model.Transport) !Finding {
    return switch (err) {
        error.ItemTooBig => .{
            .failed = true,
            .item = if (group) |name| try memory.dupe(u8, name) else "uma peça",
            .value = "maior que a caixa",
            .criterion = try std.fmt.allocPrint(memory, "caixa {d:.0} × {d:.0} × {d:.0} mm", .{ 1000 * transport.length, 1000 * transport.width, 1000 * transport.height }),
            .why = "a peça não entra na caixa vazia em nenhuma das 24 orientações",
            .fix = "um corte a mais na peça (nos cortes da superfície ou do corpo) ou a caixa maior",
        },
        error.VolumeTooBig => .{
            .failed = true,
            .item = "volume",
            .value = "as peças passam do volume da caixa",
            .criterion = try std.fmt.allocPrint(memory, "caixa {d:.1} L", .{1000 * transport.length * transport.width * transport.height}),
            .why = "mesmo sem nenhum vão entre elas, as peças não cabem",
            .fix = "a caixa maior ou peças menores",
        },
        else => .{ .failed = true, .item = "arrumação", .value = @errorName(err) },
    };
}

/// o motivo, quando não cabe: o grupo grande demais (`ItemTooBig`)
pub const Report = struct { group: ?[]const u8 = null };

pub const Error = packing.Error || skeleton.Error;

/// o nome de um grupo: o da maior peça dele
fn mainName(pieces: []const pieces_mod.Piece, members: []const usize) []const u8 {
    var largest: f64 = -1;
    var name: []const u8 = "";
    for (members) |member| {
        var low: V3 = @splat(std.math.inf(f64));
        var high: V3 = @splat(-std.math.inf(f64));
        for (pieces[member].triangles) |triangle| for (triangle.points) |point| for (0..3) |i| {
            low[i] = @min(low[i], point[i]);
            high[i] = @max(high[i], point[i]);
        };
        const size = @max(high[0] - low[0], high[1] - low[1], high[2] - low[2]);
        if (size <= largest) continue;
        largest = size;
        name = pieces[member].name;
    }
    return name;
}

/// as inclinações testadas num painel (graus, em volta do eixo comprido dele)
const lean_angles = [_]f64{ -2, -1, 1, 2 };

/// a melhor arrumação que achou, mesmo com grupos de fora (`Arrangement.unplaced`); as provas de que não cabe
/// (`packing.check`) voltam como erro, com o grupo em `report`
pub fn attempt(gpa: std.mem.Allocator, ac: *const model.Aircraft, diag: *model.Diag, report: *Report) Error!Arrangement {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const memory = arena.allocator();
    var built = try skeleton.build(gpa, ac, diag);
    defer built.deinit();
    const pieces = try pieces_mod.collect(memory, ac, &built);
    const group_of = try pieces_mod.groupsOf(memory, pieces, ac.joints, ac.transport.all_removable);
    var group_count: usize = 0;
    for (group_of) |group| group_count = @max(group_count, group + 1);
    const groups = try memory.alloc(Group, group_count);
    const items = try memory.alloc(packing.Item, group_count);
    for (groups, items, 0..) |*group, *item, index| {
        var members: std.ArrayList(usize) = .empty;
        for (group_of, 0..) |owner, piece| if (owner == index) {
            try members.append(memory, piece);
        };
        const frame = pieces_mod.frameOf(pieces, members.items);
        var frames: std.ArrayList(pieces_mod.Frame) = .empty;
        try frames.append(memory, frame);
        item.* = .{ .boxes = try pieces_mod.boxesOf(memory, pieces, members.items, frame, ac.transport.slices) };
        // uma peça larga e fina (um painel) também entra inclinada
        const size = sortedSize(item.*);
        if (size[2] < 0.4 * size[1] and size[1] > 0.4 * ac.transport.width) {
            var leans: std.ArrayList([]const packing.Box) = .empty;
            for (lean_angles) |angle| {
                const leaning = frame.leaned(std.math.degreesToRadians(angle));
                try frames.append(memory, leaning);
                try leans.append(memory, try pieces_mod.boxesOf(memory, pieces, members.items, leaning, ac.transport.slices));
            }
            item.leans = leans.items;
        }
        group.* = .{ .name = mainName(pieces, members.items), .members = members.items, .frames = frames.items, .item = item.* };
    }
    const rules: packing.Rules = .{ .container = .{ ac.transport.length, ac.transport.width, ac.transport.height }, .clearance = ac.transport.clearance };
    var packing_report: packing.Report = .{};
    packing.check(items, rules, &packing_report) catch |err| {
        if (packing_report.item) |index| report.group = try gpa.dupe(u8, groups[index].name);
        return err;
    };
    const best = try improve(memory, items, rules, ac.transport);
    var unplaced: std.ArrayList(usize) = .empty;
    for (best.placements, 0..) |placement, index| if (placement == null) try unplaced.append(memory, index);
    var container = rules.container;
    for (&container, best.used) |*size, used| if (size.* == 0) {
        size.* = used;
    };
    return .{ .arena = arena, .pieces = pieces, .groups = groups, .placements = best.placements, .container = container, .used = best.used, .unplaced = unplaced.items };
}

/// arruma tudo ou devolve o erro: as provas (`ItemTooBig`, `VolumeTooBig`) ou `NoArrangement`, com o primeiro
/// grupo que ficou de fora em `report`
pub fn arrange(gpa: std.mem.Allocator, ac: *const model.Aircraft, diag: *model.Diag, report: *Report) Error!Arrangement {
    var arrangement = try attempt(gpa, ac, diag, report);
    if (arrangement.unplaced.len > 0) {
        report.group = try gpa.dupe(u8, arrangement.groups[arrangement.unplaced[0]].name);
        arrangement.deinit();
        return error.NoArrangement;
    }
    return arrangement;
}

/// a nota de uma arrumação dos grupos de `order` (maior é melhor): manda o volume (o da caixa em volta de cada um) do que
/// ficou de fora; depois, quantos ficaram de fora e a caixa usada. Uma peça grande é a mais difícil de encaixar, então
/// ela vem antes de muitas pequenas
fn score(items: []const packing.Item, order: []const usize, outcome: packing.Outcome) f64 {
    var left_out: f64 = 0;
    for (order) |index| if (outcome.placements[index] == null) {
        left_out += packing.rotatedBounds(items[index], 0).volume();
    };
    return -(@as(f64, @floatFromInt(outcome.unplaced)) + left_out * 1.0e5 + outcome.usedVolume());
}

/// a arrumação rápida (ordem do volume, todas as orientações), o genético e a busca local por cima dela; fica a
/// melhor. As tentativas de uma geração são feitas ao mesmo tempo, uma por núcleo (`parallel.forEach`); o resultado não
/// depende de quantos núcleos há
fn improve(memory: std.mem.Allocator, items: []const packing.Item, rules: packing.Rules, transport: model.Transport) !packing.Outcome {
    const count = items.len;
    const shapes = try packing.turnAll(memory, items, rules);
    const order = try packing.volumeOrder(memory, items);
    const stances = try memory.alloc(?packing.Stance, count);
    @memset(stances, null);
    if (transport.generations == 0 or count < 2) return packing.decodeTurned(memory, shapes, rules, order, stances);
    // as posturas que cabem na caixa vazia, de cada peça: a busca sorteia entre elas
    const choices = try memory.alloc([]const ?packing.Stance, count);
    for (choices, shapes) |*list, turned| list.* = try stancesOf(memory, turned, rules);
    const population: usize = std.math.clamp(transport.population, 4, ga.max_pop);
    var batch: Batch = try .init(memory, items, shapes, rules, population);
    defer batch.deinit();
    var best: Best = .{ .outcome = undefined, .order = order, .stances = stances };
    var prng = std.Random.DefaultPrng.init(transport.seed);
    // das peças grandes para as pequenas: cada uma que entra só abre caminho para a próxima quando todas couberam
    // As grandes são as difíceis, então cada etapa pode gastar até metade das levas que restam
    var rounds: usize = refine_rounds * @as(usize, transport.generations) * count;
    for (@min(first_pieces, count)..count + 1) |amount| {
        batch.active = amount;
        best.outcome = try packing.decodeTurned(memory, shapes, rules, order[0..amount], stances);
        rounds -= try refine(memory, &batch, choices, prng.random(), rounds / 2, &best);
    }
    if (best.outcome.unplaced > 0 and 2 * count <= ga.max_genes) {
        try evolve(memory, &batch, choices, transport, &best);
        _ = try refine(memory, &batch, choices, prng.random(), refine_rounds * @as(usize, transport.generations), &best);
    }
    return best.outcome;
}

/// com quantas peças, das maiores, a busca começa
const first_pieces = 3;

/// a melhor arrumação até agora, com a ordem e as posturas que dão nela
const Best = struct {
    outcome: packing.Outcome,
    order: []usize,
    stances: []?packing.Stance,

    /// fica com a tentativa `trial` da leva
    fn take(best: *Best, memory: std.mem.Allocator, batch: *const Batch, trial: usize) !void {
        const outcome = batch.outcomes[trial];
        best.outcome = .{ .placements = try memory.dupe(?packing.Placement, outcome.placements), .unplaced = outcome.unplaced, .used = outcome.used };
        @memcpy(best.order[0..batch.active], batch.orderOf(trial));
        @memcpy(best.stances, batch.stancesOf(trial));
    }
};

/// as posturas de uma peça que cabem na caixa vazia; a primeira opção, null, deixa a arrumação escolher
fn stancesOf(memory: std.mem.Allocator, turned: []const packing.Turned, rules: packing.Rules) ![]const ?packing.Stance {
    var list: std.ArrayList(?packing.Stance) = .empty;
    try list.append(memory, null);
    for (turned, 0..) |shape, index| if (packing.fitsAlone(shape, rules)) for (0..4) |corner| {
        try list.append(memory, .{ .rotation = @intCast(index % packing.rotations.len), .lean = @intCast(index / packing.rotations.len), .far = .{ corner & 1 != 0, corner & 2 != 0 } });
    };
    return list.items;
}

/// uma leva de tentativas (cada uma com a ordem e as posturas dela), arrumadas ao mesmo tempo. Cada uma tem a memória
/// dela, então as threads não dividem nada
const Batch = struct {
    items: []const packing.Item,
    shapes: packing.Shapes,
    rules: packing.Rules,
    size: usize,
    active: usize, // quantos grupos entram nas tentativas (o começo da ordem)
    orders: []usize,
    stances: []?packing.Stance,
    outcomes: []packing.Outcome,
    scores: []f64,
    arenas: []std.heap.ArenaAllocator,
    failed: std.atomic.Value(bool) = .init(false),

    fn init(memory: std.mem.Allocator, items: []const packing.Item, shapes: packing.Shapes, rules: packing.Rules, size: usize) !Batch {
        const batch: Batch = .{
            .items = items,
            .shapes = shapes,
            .rules = rules,
            .size = size,
            .active = items.len,
            .orders = try memory.alloc(usize, size * items.len),
            .stances = try memory.alloc(?packing.Stance, size * items.len),
            .outcomes = try memory.alloc(packing.Outcome, size),
            .scores = try memory.alloc(f64, size),
            .arenas = try memory.alloc(std.heap.ArenaAllocator, size),
        };
        for (batch.arenas) |*arena| arena.* = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        return batch;
    }

    fn deinit(batch: *Batch) void {
        for (batch.arenas) |*arena| arena.deinit();
    }

    fn orderOf(batch: *const Batch, trial: usize) []usize {
        return batch.orders[trial * batch.items.len ..][0..batch.active];
    }

    fn stancesOf(batch: *const Batch, trial: usize) []?packing.Stance {
        return batch.stances[trial * batch.items.len ..][0..batch.items.len];
    }

    /// arruma todas e devolve a melhor
    fn run(batch: *Batch) !usize {
        for (batch.arenas) |*arena| _ = arena.reset(.retain_capacity);
        batch.failed.store(false, .monotonic);
        aerosim.parallel.forEach(batch.size, aerosim.parallel.workers(batch.size), batch, one);
        if (batch.failed.load(.monotonic)) return error.OutOfMemory;
        return std.mem.indexOfMax(f64, batch.scores);
    }

    fn one(batch: *Batch, trial: usize) void {
        batch.outcomes[trial] = packing.decodeTurned(batch.arenas[trial].allocator(), batch.shapes, batch.rules, batch.orderOf(trial), batch.stancesOf(trial)) catch {
            batch.failed.store(true, .monotonic);
            batch.scores[trial] = -std.math.inf(f64);
            return;
        };
        batch.scores[trial] = score(batch.items, batch.orderOf(trial), batch.outcomes[trial]);
    }
};

/// o genético: por grupo, uma chave aleatória (a ordem) e a postura
fn evolve(memory: std.mem.Allocator, batch: *Batch, choices: []const []const ?packing.Stance, transport: model.Transport, best: *Best) !void {
    const count = choices.len;
    var config: ga.GaCfg = .{ .n_genes = @intCast(2 * count), .pop = @intCast(batch.size), .seed = @intCast(transport.seed) };
    for (choices, 0..) |list, k| config.card[count + k] = @intCast(list.len);
    var options: ga.Options = .{
        .islands = transport.islands,
        .migration_every = @max(transport.migration_every, 1),
        .immigrants = std.math.clamp(transport.immigrants, 0, 1),
        .restart_after = transport.restart_after,
        .total_generations = transport.generations,
    };
    const genes = try memory.alloc(f64, batch.size * 2 * count);
    const children = try memory.alloc(f64, genes.len);
    ga.initWith(&config, options, genes);
    // o primeiro indivíduo é a arrumação rápida
    for (best.order, 0..) |item, position| {
        genes[item] = (@as(f64, @floatFromInt(position)) + 0.5) / @as(f64, @floatFromInt(count));
        genes[count + item] = 0;
    }
    for (0..transport.generations) |_| {
        for (0..batch.size) |trial| {
            const chromosome = genes[trial * 2 * count ..][0 .. 2 * count];
            const order = batch.orderOf(trial);
            for (order, 0..) |*slot, k| slot.* = k;
            std.mem.sort(usize, order, chromosome[0..count], struct {
                fn lower(keys: []const f64, first: usize, second: usize) bool {
                    return keys[first] < keys[second] or (keys[first] == keys[second] and first < second);
                }
            }.lower);
            for (batch.stancesOf(trial), choices, chromosome[count..]) |*stance, list, gene| stance.* = list[@min(@as(usize, @intFromFloat(@max(gene, 0))), list.len - 1)];
        }
        const winner = try batch.run();
        const improved = batch.scores[winner] > score(batch.items, best.order[0..batch.active], best.outcome);
        if (improved) try best.take(memory, batch, winner);
        options.stalled = if (improved) 0 else options.stalled + 1;
        ga.nextWith(&config, options, genes, batch.scores, children);
        @memcpy(genes, children);
        config.generation += 1;
    }
}

/// a busca local por cima da melhor arrumação, enquanto sobra peça: em cada leva, cada tentativa é a melhor com uma,
/// duas ou três mudanças sorteadas (uma peça muda de lugar na ordem, de postura ou as duas coisas; metade das vezes é
/// uma das que ficaram de fora). Fica a melhor da leva se ela não é pior: andar entre arrumações iguais abre caminho.
/// Devolve quantas levas gastou
fn refine(memory: std.mem.Allocator, batch: *Batch, choices: []const []const ?packing.Stance, random: std.Random, rounds: usize, best: *Best) !usize {
    const active = best.order[0..batch.active];
    var left_out: std.ArrayList(usize) = .empty;
    for (0..rounds) |round| {
        if (best.outcome.unplaced == 0) return round;
        left_out.clearRetainingCapacity();
        for (active) |index| if (best.outcome.placements[index] == null) try left_out.append(memory, index);
        for (0..batch.size) |trial| {
            const order = batch.orderOf(trial);
            const stances = batch.stancesOf(trial);
            @memcpy(order, active);
            @memcpy(stances, best.stances);
            for (0..1 + random.uintLessThan(usize, 3)) |_| {
                const item = if (random.boolean()) left_out.items[random.uintLessThan(usize, left_out.items.len)] else active[random.uintLessThan(usize, active.len)];
                const kind = random.uintLessThan(u8, 3);
                if (kind != 0) stances[item] = choices[item][random.uintLessThan(usize, choices[item].len)];
                if (kind != 1) moveTo(order, item, random.uintLessThan(usize, active.len));
            }
        }
        const winner = try batch.run();
        if (batch.scores[winner] >= score(batch.items, active, best.outcome)) try best.take(memory, batch, winner);
    }
    return rounds;
}

/// quantas levas a busca local faz por geração do genético e por peça
const refine_rounds = 4;

/// tira `item` de onde está em `order` e põe na posição `position`
fn moveTo(order: []usize, item: usize, position: usize) void {
    const from = std.mem.indexOfScalar(usize, order, item).?;
    if (from < position) std.mem.copyForwards(usize, order[from..position], order[from + 1 .. position + 1]) else std.mem.copyBackwards(usize, order[position + 1 .. from + 1], order[position..from]);
    order[position] = item;
}

const test_plane =
    \\{"name": "teste", "surfaces": [
    \\  {"name": "asa", "role": "wing", "x": 0, "z": 0, "symmetric": true, "cuts": [0.3],
    \\   "sections": [{"y": 0, "chord": 0.25}, {"y": 0.9, "chord": 0.25}]},
    \\  {"name": "EH", "role": "htail", "x": -0.8, "z": 0, "symmetric": true,
    \\   "sections": [{"y": 0, "chord": 0.12}, {"y": 0.22, "chord": 0.12}]}],
    \\ "fuselage": {"enabled": true, "name": "gaiola", "x_nose": 0.15, "length": 0.25, "width": 0.12, "height": 0.12,
    \\  "hollow_wall": 0.004, "stations": [{"x": 0, "width": 0.12, "height": 0.12, "corner": 0.004},
    \\  {"x": 0.25, "width": 0.12, "height": 0.12, "corner": 0.004}]},
    \\ "transport": {"length": 0.75, "width": 0.3, "height": 0.2, "all_removable": true, "generations": 4, "population": 8}}
;

test "um avião desmontado cabe na caixa: cada peça dentro dela e nenhuma de fora" {
    const gpa = std.testing.allocator;
    var diag: model.Diag = .{};
    var loaded = try model.parse(gpa, test_plane, &diag);
    defer loaded.deinit();
    var report: Report = .{};
    var result = try arrange(gpa, &loaded.ac, &diag, &report);
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 0), result.unplaced.len);
    // a asa cortada em três, a EH e a gaiola
    try std.testing.expect(result.groups.len >= 5);
    for (result.groups, result.placements) |group, placement| {
        for (group.members) |member| for (result.pieces[member].triangles) |triangle| for (triangle.points) |point| {
            const placed = group.placedPoint(placement.?, point);
            for (0..3) |k| {
                try std.testing.expect(placed[k] >= -1e-6);
                try std.testing.expect(placed[k] <= result.container[k] + 1e-6);
            }
        };
    }
}

test "uma peça maior que a caixa dá o erro com o nome dela" {
    const gpa = std.testing.allocator;
    var diag: model.Diag = .{};
    var loaded = try model.parse(gpa, test_plane, &diag);
    defer loaded.deinit();
    loaded.ac.transport.length = 0.5; // os pedaços da asa têm 0,6 m
    var report: Report = .{};
    try std.testing.expectError(error.ItemTooBig, arrange(gpa, &loaded.ac, &diag, &report));
    defer if (report.group) |name| gpa.free(name);
    try std.testing.expect(std.mem.startsWith(u8, report.group.?, "asa"));
}

test "uma chapa com janela ocupa só o material, e um tubo atravessado sai reto da caixa" {
    const plane =
        \\{"name": "teste", "surfaces": [], "fuselage": {"enabled": true, "name": "chapa", "x_nose": 0, "length": 0.3, "width": 0.1, "height": 0.2,
        \\  "stations": [{"x": 0, "width": 0.1, "height": 0.2, "corner": 0}, {"x": 0.3, "width": 0.1, "height": 0.2, "corner": 0}],
        \\  "plates": [{"face": "lateral", "offset": 0, "thickness": 0.004, "outline": [[0, -0.1], [0.3, -0.1], [0.3, 0.1], [0, 0.1]],
        \\   "windows": [[[0.05, -0.05], [0.25, -0.05], [0.25, 0.05], [0.05, 0.05]]]}]},
        \\ "gear": {"layout": "custom", "custom": []},
        \\ "booms": [{"name": "eixo", "enabled": true, "x_start": 0, "y": 0, "z": 0.3, "length": 0.25, "diameter": 0.01, "yaw": 90}],
        \\ "transport": {"length": 0.4, "width": 0.3, "height": 0.1, "all_removable": true, "generations": 0}}
    ;
    const gpa = std.testing.allocator;
    var diag: model.Diag = .{};
    var loaded = try model.parse(gpa, plane, &diag);
    defer loaded.deinit();
    var report: Report = .{};
    var result = try arrange(gpa, &loaded.ac, &diag, &report);
    defer result.deinit();
    var found: usize = 0;
    for (result.groups) |group| {
        const size = sortedSize(group.item);
        if (std.mem.eql(u8, group.name, "chapa")) {
            found += 1;
            var volume: f64 = 0;
            for (group.item.boxes) |box| volume += box.volume();
            try std.testing.expectApproxEqRel(@as(f64, (0.3 * 0.2 - 0.2 * 0.1) * 0.004), volume, 0.02);
            try std.testing.expectApproxEqAbs(@as(f64, 0.004), size[2], 1e-6);
        } else if (std.mem.eql(u8, group.name, "eixo")) {
            found += 1;
            try std.testing.expectApproxEqAbs(@as(f64, 0.25), size[0], 1e-3);
            try std.testing.expect(size[1] < 0.011);
        }
    }
    try std.testing.expectEqual(@as(usize, 2), found);
}
