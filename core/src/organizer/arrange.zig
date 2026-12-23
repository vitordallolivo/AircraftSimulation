//! O avião na caixa de transporte: tira as peças (`pieces`), junta as que têm união fixa em grupos rígidos, dá a cada
//! grupo a forma em caixas no referencial dele e arruma os grupos (`packing`). A arrumação rápida (pontos extremos na
//! ordem do volume) é o ponto de partida; o genético do núcleo (`optim.ga`) procura uma ordem e uma orientação melhores,
//! com uma chave aleatória por grupo para a ordem e um gene de orientação por grupo (o "random-key" de Bean, 1994,
//! "Genetics and random keys for sequencing and optimization", ORSA Journal on Computing 6(2); a conferir no PDF).
const std = @import("std");
const aerosim = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const packing = @import("packing.zig");
const pieces_mod = @import("pieces.zig");

const model = aircraft_model.aircraft;
const skeleton = aircraft_model.skeleton;
const ga = aerosim.optim.ga;

pub const V3 = [3]f64;

/// um grupo rígido: as peças (índices em `Arrangement.pieces`), o referencial e a forma para a arrumação
pub const Group = struct { name: []const u8, members: []const usize, frame: pieces_mod.Frame, item: packing.Item };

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
        const entry = arrangement.groups[group];
        return packing.placePoint(entry.item, placement, entry.frame.toLocal(point));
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
        var name: std.ArrayList(u8) = .empty;
        for (group_of, 0..) |owner, piece| if (owner == index) {
            if (members.items.len > 0) try name.appendSlice(memory, " + ");
            try name.appendSlice(memory, pieces[piece].name);
            try members.append(memory, piece);
        };
        const frame = pieces_mod.frameOf(pieces, members.items);
        item.* = .{ .boxes = try pieces_mod.boxesOf(memory, pieces, members.items, frame, ac.transport.slices) };
        group.* = .{ .name = name.items, .members = members.items, .frame = frame, .item = item.* };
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

/// a nota de uma tentativa (maior é melhor): cada grupo de fora pesa mais que qualquer caixa; depois, a caixa usada
/// a nota de uma arrumação: cada peça fora pesa muito, e entre duas com o mesmo número de peças fora, a que deixa
/// menos volume fora e depois a que usa menos caixa ganha (assim uma roda fora é melhor que um painel fora)
fn score(items: []const packing.Item, outcome: packing.Outcome) f64 {
    var left_out: f64 = 0;
    for (items, outcome.placements) |item, placement| if (placement == null) {
        for (item.boxes) |box| left_out += box.volume();
    };
    return -(@as(f64, @floatFromInt(outcome.unplaced)) * 1.0e3 + left_out * 1.0e3 + outcome.usedVolume());
}

/// a arrumação rápida (ordem do volume, todas as orientações) e o genético por cima dela; fica a melhor. Os indivíduos
/// de uma geração são arrumados ao mesmo tempo, um por núcleo (`parallel.forEach`); o resultado não depende de quantos
/// núcleos há
fn improve(memory: std.mem.Allocator, items: []const packing.Item, rules: packing.Rules, transport: model.Transport) !packing.Outcome {
    const order = try packing.volumeOrder(memory, items);
    const free = try memory.alloc(?u8, items.len);
    @memset(free, null);
    const shapes = try packing.turnAll(memory, items, rules);
    var best = try packing.decodeTurned(memory, shapes, rules, order, free);
    const count = items.len;
    // uma chave e uma orientação por grupo; com grupos demais para o genético, fica a arrumação rápida
    if (transport.generations == 0 or count < 2 or 2 * count > ga.max_genes) return reinsert(memory, items, shapes, rules, order, best);
    const population: usize = std.math.clamp(transport.population, 4, ga.max_pop);
    var config: ga.GaCfg = .{ .n_genes = @intCast(2 * count), .pop = @intCast(population), .seed = @intCast(transport.seed) };
    for (0..count) |k| {
        config.lo[k] = 0;
        config.hi[k] = 1;
        config.card[count + k] = packing.rotations.len;
    }
    var options: ga.Options = .{
        .islands = transport.islands,
        .migration_every = @max(transport.migration_every, 1),
        .immigrants = std.math.clamp(transport.immigrants, 0, 1),
        .restart_after = transport.restart_after,
        .total_generations = transport.generations,
    };
    const genes = try memory.alloc(f64, population * 2 * count);
    const children = try memory.alloc(f64, population * 2 * count);
    const fitness = try memory.alloc(f64, population);
    ga.initWith(&config, options, genes);
    var evaluation: Evaluation = .{
        .items = items,
        .shapes = shapes,
        .rules = rules,
        .genes = genes,
        .count = count,
        .orders = try memory.alloc(usize, population * count),
        .hints = try memory.alloc(?u8, population * count),
        .outcomes = try memory.alloc(packing.Outcome, population),
        .fitness = fitness,
        .arenas = try memory.alloc(std.heap.ArenaAllocator, population),
    };
    for (evaluation.arenas) |*arena| arena.* = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer for (evaluation.arenas) |*arena| arena.deinit();
    const best_order = try memory.dupe(usize, order);
    const threads = aerosim.parallel.workers(population);
    for (0..transport.generations) |_| {
        for (evaluation.arenas) |*arena| _ = arena.reset(.retain_capacity);
        evaluation.failed.store(false, .monotonic);
        aerosim.parallel.forEach(population, threads, &evaluation, Evaluation.run);
        if (evaluation.failed.load(.monotonic)) return error.OutOfMemory;
        var improved = false;
        for (0..population) |individual| if (fitness[individual] > score(items, best)) {
            const outcome = evaluation.outcomes[individual];
            best = .{ .placements = try memory.dupe(?packing.Placement, outcome.placements), .unplaced = outcome.unplaced, .used = outcome.used };
            @memcpy(best_order, evaluation.orders[individual * count ..][0..count]);
            improved = true;
        };
        options.stalled = if (improved) 0 else options.stalled + 1;
        ga.nextWith(&config, options, genes, fitness, children);
        @memcpy(genes, children);
        config.generation += 1;
    }
    return reinsert(memory, items, shapes, rules, best_order, best);
}

/// uma geração do genético para `parallel.forEach`: cada indivíduo vira uma ordem e as orientações e é arrumado na
/// memória dele (uma arena por indivíduo, então as threads não dividem nada)
const Evaluation = struct {
    items: []const packing.Item,
    shapes: packing.Shapes,
    rules: packing.Rules,
    genes: []const f64,
    count: usize,
    orders: []usize,
    hints: []?u8,
    outcomes: []packing.Outcome,
    fitness: []f64,
    arenas: []std.heap.ArenaAllocator,
    failed: std.atomic.Value(bool) = .init(false),

    fn run(evaluation: *Evaluation, individual: usize) void {
        const count = evaluation.count;
        const chromosome = evaluation.genes[individual * 2 * count ..][0 .. 2 * count];
        const keyed = evaluation.orders[individual * count ..][0..count];
        const hints = evaluation.hints[individual * count ..][0..count];
        for (keyed, 0..) |*slot, k| slot.* = k;
        std.mem.sort(usize, keyed, chromosome[0..count], struct {
            fn lower(keys: []const f64, first: usize, second: usize) bool {
                return keys[first] < keys[second] or (keys[first] == keys[second] and first < second);
            }
        }.lower);
        for (hints, 0..) |*hint, k| hint.* = @intFromFloat(std.math.clamp(chromosome[count + k], 0, @as(f64, packing.rotations.len - 1)));
        const outcome = packing.decodeTurned(evaluation.arenas[individual].allocator(), evaluation.shapes, evaluation.rules, keyed, hints) catch {
            evaluation.failed.store(true, .monotonic);
            evaluation.fitness[individual] = -std.math.inf(f64);
            return;
        };
        evaluation.outcomes[individual] = outcome;
        evaluation.fitness[individual] = score(evaluation.items, outcome);
    }
};

/// a busca local por cima da melhor arrumação, enquanto sobra peça. Dois movimentos, e fica o primeiro que melhora a
/// nota (e recomeça); para quando nenhum melhora:
/// - cada peça de fora entra logo depois de uma peça arrumada, com essa peça numa das 24 orientações (uma peça
///   arqueada virada faz uma cavidade que a de fora ocupa) ou sem mexer nela;
/// - uma peça já arrumada muda de lugar na ordem, com a orientação dela ou solta: indo antes, ela pode cair num vão
///   (entre dois painéis) e deixar livre o canto que tomava de uma peça de fora
fn reinsert(memory: std.mem.Allocator, items: []const packing.Item, shapes: packing.Shapes, rules: packing.Rules, start_order: []const usize, start: packing.Outcome) !packing.Outcome {
    var best = start;
    const count = items.len;
    const order = try memory.dupe(usize, start_order);
    const hints = try memory.alloc(?u8, count);
    const trial_order = try memory.alloc(usize, count);
    const trial_hints = try memory.alloc(?u8, count);
    // as tentativas que a busca pode gastar: cada uma é uma arrumação inteira
    var budget: usize = local_budget * count;
    var rounds: usize = 0;
    search: while (best.unplaced > 0 and rounds < 4 * count and budget > 0) : (rounds += 1) {
        for (hints, best.placements) |*hint, placement| hint.* = if (placement) |chosen| chosen.rotation else null;
        for (0..count) |left_out| {
            if (best.placements[left_out] != null) continue;
            for (0..count) |host| {
                if (best.placements[host] == null) continue;
                moveAfter(order, left_out, host, trial_order);
                for (0..packing.rotations.len + 1) |turn| {
                    @memcpy(trial_hints, hints);
                    if (turn < packing.rotations.len) {
                        if (hints[host] == @as(u8, @intCast(turn))) continue;
                        trial_hints[host] = @intCast(turn);
                    }
                    if (budget == 0) break :search;
                    budget -= 1;
                    const outcome = try packing.decodeTurned(memory, shapes, rules, trial_order, trial_hints);
                    if (score(items, outcome) > score(items, best)) {
                        best = outcome;
                        @memcpy(order, trial_order);
                        continue :search;
                    }
                }
            }
        }
        // uma peça arrumada vai para logo depois de outra (ou para o começo), antes de onde estava
        for (0..count) |moved| {
            if (best.placements[moved] == null) continue;
            const position = std.mem.indexOfScalar(usize, order, moved).?;
            for (0..position) |slot| {
                const host: ?usize = if (slot == 0) null else order[slot - 1];
                if (host) |index| moveAfter(order, moved, index, trial_order) else moveFirst(order, moved, trial_order);
                for ([2]bool{ false, true }) |loose| {
                    @memcpy(trial_hints, hints);
                    if (loose) trial_hints[moved] = null;
                    if (budget == 0) break :search;
                    budget -= 1;
                    const outcome = try packing.decodeTurned(memory, shapes, rules, trial_order, trial_hints);
                    if (score(items, outcome) > score(items, best)) {
                        best = outcome;
                        @memcpy(order, trial_order);
                        continue :search;
                    }
                }
            }
        }
        break;
    }
    return best;
}

/// quantas arrumações a busca local pode tentar, por peça
const local_budget = 30;

/// a ordem `order` com `moved` tirada de onde estava e posta logo depois de `host`, em `out`
fn moveAfter(order: []const usize, moved: usize, host: usize, out: []usize) void {
    var used: usize = 0;
    for (order) |index| {
        if (index == moved) continue;
        out[used] = index;
        used += 1;
        if (index == host) {
            out[used] = moved;
            used += 1;
        }
    }
}

/// a ordem `order` com `moved` no começo, em `out`
fn moveFirst(order: []const usize, moved: usize, out: []usize) void {
    out[0] = moved;
    var used: usize = 1;
    for (order) |index| if (index != moved) {
        out[used] = index;
        used += 1;
    };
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
            const placed = packing.placePoint(group.item, placement.?, group.frame.toLocal(point));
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
