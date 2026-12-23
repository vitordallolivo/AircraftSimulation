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

/// a arrumação rápida (ordem do volume, todas as orientações) e o genético por cima dela; fica a melhor
fn improve(memory: std.mem.Allocator, items: []const packing.Item, rules: packing.Rules, transport: model.Transport) !packing.Outcome {
    const order = try packing.volumeOrder(memory, items);
    const free = try memory.alloc(?u8, items.len);
    @memset(free, null);
    var best = try packing.decode(memory, items, rules, order, free);
    const count = items.len;
    // uma chave e uma orientação por grupo; com grupos demais para o genético, fica a arrumação rápida
    if (transport.generations == 0 or count < 2 or 2 * count > ga.max_genes) return reinsert(memory, items, rules, order, best);
    const population: usize = std.math.clamp(transport.population, 4, ga.max_pop);
    var config: ga.GaCfg = .{ .n_genes = @intCast(2 * count), .pop = @intCast(population), .seed = @intCast(transport.seed) };
    for (0..count) |k| {
        config.lo[k] = 0;
        config.hi[k] = 1;
        config.card[count + k] = packing.rotations.len;
    }
    const genes = try memory.alloc(f64, population * 2 * count);
    const children = try memory.alloc(f64, population * 2 * count);
    const fitness = try memory.alloc(f64, population);
    ga.init(&config, genes);
    const keyed = try memory.alloc(usize, count);
    const hints = try memory.alloc(?u8, count);
    const best_order = try memory.dupe(usize, order);
    for (0..transport.generations) |_| {
        for (0..population) |individual| {
            const chromosome = genes[individual * 2 * count ..][0 .. 2 * count];
            for (keyed, 0..) |*slot, k| slot.* = k;
            std.mem.sort(usize, keyed, chromosome[0..count], struct {
                fn lower(keys: []const f64, first: usize, second: usize) bool {
                    return keys[first] < keys[second] or (keys[first] == keys[second] and first < second);
                }
            }.lower);
            for (hints, 0..) |*hint, k| hint.* = @intFromFloat(std.math.clamp(chromosome[count + k], 0, @as(f64, packing.rotations.len - 1)));
            const outcome = try packing.decode(memory, items, rules, keyed, hints);
            fitness[individual] = score(items, outcome);
            if (fitness[individual] > score(items, best)) {
                best = outcome;
                @memcpy(best_order, keyed);
            }
        }
        ga.next(&config, genes, fitness, children);
        @memcpy(genes, children);
        config.generation += 1;
    }
    return reinsert(memory, items, rules, best_order, best);
}

/// a busca local por cima da melhor arrumação, enquanto sobra peça: cada peça de fora entra logo depois de uma peça
/// arrumada, com essa peça numa das 24 orientações (uma peça arqueada virada faz uma cavidade que a de fora ocupa) ou
/// sem mexer nela. Fica a primeira troca que melhora a nota, e recomeça; para quando nenhuma melhora
fn reinsert(memory: std.mem.Allocator, items: []const packing.Item, rules: packing.Rules, start_order: []const usize, start: packing.Outcome) !packing.Outcome {
    var best = start;
    const order = try memory.dupe(usize, start_order);
    const hints = try memory.alloc(?u8, items.len);
    const trial_order = try memory.alloc(usize, items.len);
    const trial_hints = try memory.alloc(?u8, items.len);
    var rounds: usize = 0;
    search: while (best.unplaced > 0 and rounds < items.len) : (rounds += 1) {
        for (hints, best.placements) |*hint, placement| hint.* = if (placement) |chosen| chosen.rotation else null;
        for (0..items.len) |left_out| {
            if (best.placements[left_out] != null) continue;
            for (0..items.len) |host| {
                if (best.placements[host] == null) continue;
                // a ordem com a peça de fora logo depois da hospedeira
                var used: usize = 0;
                for (order) |index| {
                    if (index == left_out) continue;
                    trial_order[used] = index;
                    used += 1;
                    if (index == host) {
                        trial_order[used] = left_out;
                        used += 1;
                    }
                }
                for (0..packing.rotations.len + 1) |turn| {
                    @memcpy(trial_hints, hints);
                    if (turn < packing.rotations.len) {
                        if (hints[host] == @as(u8, @intCast(turn))) continue;
                        trial_hints[host] = @intCast(turn);
                    }
                    const outcome = try packing.decode(memory, items, rules, trial_order, trial_hints);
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
