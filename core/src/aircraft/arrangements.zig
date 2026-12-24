//! Todos os tipos de fuselagem que um conjunto de blocos permite. Não há lista de tipos: o gerador passa por todas as
//! maneiras de juntar os blocos em volumes (as partições do conjunto) e, em cada volume e entre os volumes, por todas
//! as ordens de lado (frente, atrás, em cima, embaixo). A ordem é guardada num par de sequências (Murata e outros,
//! "VLSI module placement based on rectangle-packing by the sequence-pair", IEEE TCAD 15(12), 1996, §III): toda
//! combinação dá um arranjo sem peça em cima de peça, e cada arranjo sem sobreposição tem um par.
//!
//! O par (P, N) diz, para cada dois blocos a e b: a antes de b em P e em N, a fica à frente de b; antes em P e depois
//! em N, a fica em cima de b. As posições saem do caminho mais longo nas duas direções (o bloco encosta no que o
//! limita). Cada arranjo sai como a descrição da fuselagem livre (`Aircraft.blocks`, `volumes` e `links`); volume que
//! não encosta em nenhum outro ganha um tubo até o mais perto, porque nada fica solto.
//!
//! A família é a partição com a ordem dos volumes; os arranjos de uma família diferem só na ordem dos blocos dentro de
//! cada volume.
const std = @import("std");
const model = @import("aircraft.zig");
const free_body = @import("free_body.zig");

/// quantos blocos o gerador aceita: com 6 já são 203 partições e até (6!)² ordens num volume só
pub const max_blocks = 6;

/// um arranjo: a descrição da fuselagem livre e a família dele
pub const Arrangement = struct {
    blocks: []const model.Block,
    volumes: []const model.Volume,
    links: []const model.Link,
    /// a caixa de cada volume, na ordem de `volumes`
    boxes: []const free_body.Box,
    /// o índice da família (a partição e a ordem dos volumes) na lista `Result.families`
    family: usize,
};

/// o resultado: os arranjos (até o limite) e o texto curto de cada família
pub const Result = struct {
    arrangements: []const Arrangement,
    families: []const []const u8,
    /// parou no limite antes de passar por todos
    truncated: bool,
};

/// as opções do gerador
pub const Options = struct {
    /// a folga entre o bloco e a parede do volume (m)
    clearance: f64 = 0.008,
    /// quantos arranjos guardar no máximo
    limit: usize = 100_000,
};

/// a posição de cada caixa pelo par de sequências: `ahead` e `down` são as distâncias da frente e do topo (m)
const Packed = struct { ahead: []f64, down: []f64 };

/// as caixas `sizes` (comprimento, altura) postas pelo par (`positive`, `negative`): cada uma encosta na que a limita,
/// atrás da que vem à frente dela e embaixo da que vem em cima (caminho mais longo)
fn pack(memory: std.mem.Allocator, sizes: []const [2]f64, positive: []const usize, negative: []const usize) !Packed {
    const count = sizes.len;
    const rank_positive = try memory.alloc(usize, count);
    const rank_negative = try memory.alloc(usize, count);
    for (positive, 0..) |item, rank| rank_positive[item] = rank;
    for (negative, 0..) |item, rank| rank_negative[item] = rank;
    const ahead = try memory.alloc(f64, count);
    const down = try memory.alloc(f64, count);
    @memset(ahead, 0);
    @memset(down, 0);
    // na ordem de N, todo bloco que limita outro já foi posto (o que vem antes em N)
    for (negative) |item| {
        for (negative[0..rank_negative[item]]) |other| {
            if (rank_positive[other] < rank_positive[item]) {
                ahead[item] = @max(ahead[item], ahead[other] + sizes[other][0]); // o outro à frente
            }
        }
    }
    // em cima: antes em P e depois em N; na ordem de P ao contrário de N, quem limita vem antes
    for (positive) |item| {
        for (positive[0..rank_positive[item]]) |other| {
            if (rank_negative[other] > rank_negative[item]) {
                down[item] = @max(down[item], down[other] + sizes[other][1]); // o outro em cima
            }
        }
    }
    return .{ .ahead = ahead, .down = down };
}

/// a próxima permutação de `items` em ordem lexicográfica; falso depois da última
fn nextPermutation(items: []usize) bool {
    if (items.len < 2) return false;
    var i = items.len - 1;
    while (i > 0 and items[i - 1] >= items[i]) i -= 1;
    if (i == 0) return false;
    var j = items.len - 1;
    while (items[j] <= items[i - 1]) j -= 1;
    std.mem.swap(usize, &items[i - 1], &items[j]);
    std.mem.reverse(usize, items[i..]);
    return true;
}

/// todas as partições de `count` itens, como o grupo de cada item (as sequências de crescimento restrito)
fn partitions(memory: std.mem.Allocator, count: usize) ![]const []const usize {
    var out: std.ArrayList([]const usize) = .empty;
    const groups = try memory.alloc(usize, count);
    @memset(groups, 0);
    while (true) {
        try out.append(memory, try memory.dupe(usize, groups));
        // a próxima: o último item que ainda pode subir sobe; os depois dele voltam a 0
        var i = count;
        const advanced = while (i > 1) {
            i -= 1;
            var highest: usize = 0;
            for (groups[0..i]) |group| highest = @max(highest, group);
            if (groups[i] <= highest) {
                groups[i] += 1;
                @memset(groups[i + 1 ..], 0);
                break true;
            }
        } else false;
        if (!advanced) break;
    }
    return out.items;
}

/// os pares de sequências de `count` itens, um por vez
const PairWalk = struct {
    positive: []usize,
    negative: []usize,
    started: bool = false,

    fn init(memory: std.mem.Allocator, count: usize) !PairWalk {
        const positive = try memory.alloc(usize, count);
        const negative = try memory.alloc(usize, count);
        for (positive, negative, 0..) |*p, *n, i| {
            p.* = i;
            n.* = i;
        }
        return .{ .positive = positive, .negative = negative };
    }

    /// volta ao primeiro par (já entregue: o próximo `next` dá o segundo)
    fn restart(walk: *PairWalk) void {
        for (walk.positive, walk.negative, 0..) |*p, *n, i| {
            p.* = i;
            n.* = i;
        }
        walk.started = true;
    }

    /// o próximo par; falso quando acabou
    fn next(walk: *PairWalk) bool {
        if (!walk.started) {
            walk.started = true;
            return true;
        }
        if (nextPermutation(walk.negative)) return true;
        for (walk.negative, 0..) |*n, i| n.* = i;
        return nextPermutation(walk.positive);
    }
};

/// a posição de `box` em relação a `other`, pela forma: à frente ou atrás quando não se cruzam no comprimento, em cima
/// ou embaixo quando não se cruzam na altura (os dois quando estão na diagonal)
fn relation(box: free_body.Box, other: free_body.Box) []const u8 {
    const tolerance = 1e-6;
    const ahead = box.low(0) >= other.high(0) - tolerance;
    const behind = box.high(0) <= other.low(0) + tolerance;
    const above = box.high(2) <= other.low(2) + tolerance; // z para baixo
    const below = box.low(2) >= other.high(2) - tolerance;
    if (ahead and above) return "à frente e em cima de";
    if (ahead and below) return "à frente e embaixo de";
    if (behind and above) return "atrás e em cima de";
    if (behind and below) return "atrás e embaixo de";
    if (ahead) return "à frente de";
    if (behind) return "atrás de";
    if (above) return "em cima de";
    return "embaixo de";
}

/// o texto da família: os volumes (os blocos de cada um) e a posição de um volume em relação ao outro, tirada da forma
fn familyName(memory: std.mem.Allocator, blocks: []const model.Block, members: []const []const usize, boxes: []const free_body.Box) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (members, 0..) |group, k| {
        if (k > 0) try text.appendSlice(memory, " | ");
        try text.append(memory, '[');
        for (group, 0..) |block, i| {
            if (i > 0) try text.appendSlice(memory, " + ");
            try text.appendSlice(memory, blocks[block].name);
        }
        try text.append(memory, ']');
    }
    for (0..members.len) |a| for (a + 1..members.len) |b| {
        try text.print(memory, "{s}{d} {s} {d}", .{ if (a == 0 and b == 1) " · " else "; ", a + 1, relation(boxes[a], boxes[b]), b + 1 });
    };
    return text.items;
}

/// a forma do arranjo, para tirar os repetidos: a partição e a posição de cada bloco, em décimos de milímetro (dois
/// pares de sequências diferentes podem dar o mesmo desenho)
fn shapeKey(memory: std.mem.Allocator, groups: []const usize, placed: []const model.Block) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (groups, placed) |group, block| try text.print(memory, "{d}:{d}:{d};", .{ group, @as(i64, @intFromFloat(@round(block.x * 1e4))), @as(i64, @intFromFloat(@round(block.z * 1e4))) });
    return text.items;
}

/// todos os arranjos dos `blocks` (até `options.limit`): as partições em volumes, a ordem dentro de cada volume e a
/// ordem dos volumes. As medidas e a massa dos blocos ficam; a posição sai do arranjo
pub fn generate(memory: std.mem.Allocator, blocks: []const model.Block, options: Options) !Result {
    if (blocks.len == 0) return .{ .arrangements = &.{}, .families = &.{}, .truncated = false };
    if (blocks.len > max_blocks) return error.TooManyBlocks;
    var arrangements: std.ArrayList(Arrangement) = .empty;
    var families: std.ArrayList([]const u8) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var family_index: std.StringHashMapUnmanaged(usize) = .empty;
    for (try partitions(memory, blocks.len)) |groups| {
        var volume_count: usize = 0;
        for (groups) |group| volume_count = @max(volume_count, group + 1);
        const members = try memory.alloc([]const usize, volume_count);
        for (members, 0..) |*member, k| {
            var list: std.ArrayList(usize) = .empty;
            for (groups, 0..) |group, i| if (group == k) try list.append(memory, i);
            member.* = list.items;
        }
        // a ordem dentro de cada volume: um contador misto pelos pares de cada volume
        const inner = try memory.alloc(PairWalk, volume_count);
        for (inner, members) |*walk, member| walk.* = try PairWalk.init(memory, member.len);
        var outer = try PairWalk.init(memory, volume_count);
        while (outer.next()) {
            for (inner) |*walk| walk.restart();
            while (true) {
                if (arrangements.items.len >= options.limit) return .{ .arrangements = arrangements.items, .families = families.items, .truncated = true };
                var arrangement = try build(memory, blocks, members, inner, outer, options);
                const shape = try seen.getOrPut(memory, try shapeKey(memory, groups, arrangement.blocks));
                if (!shape.found_existing) {
                    const name = try familyName(memory, blocks, members, arrangement.boxes);
                    const family = try family_index.getOrPut(memory, name);
                    if (!family.found_existing) {
                        family.value_ptr.* = families.items.len;
                        try families.append(memory, name);
                    }
                    arrangement.family = family.value_ptr.*;
                    try arrangements.append(memory, arrangement);
                }
                // o próximo do contador misto: o primeiro volume que ainda tem par avança, os anteriores voltam
                const advanced = for (inner) |*walk| {
                    if (walk.next()) break true;
                    walk.restart();
                } else false;
                if (!advanced) break;
            }
        }
    }
    return .{ .arrangements = arrangements.items, .families = families.items, .truncated = false };
}

/// um arranjo: os blocos no lugar dentro de cada volume, os volumes no lugar entre eles e as ligações
fn build(memory: std.mem.Allocator, blocks: []const model.Block, members: []const []const usize, inner: []const PairWalk, outer: PairWalk, options: Options) !Arrangement {
    const placed = try memory.dupe(model.Block, blocks);
    const volumes = try memory.alloc(model.Volume, members.len);
    const volume_sizes = try memory.alloc([2]f64, members.len);
    const widths = try memory.alloc(f64, members.len);
    const local_ahead = try memory.alloc(f64, blocks.len);
    const local_down = try memory.alloc(f64, blocks.len);
    for (members, inner, volumes, volume_sizes, widths, 0..) |member, walk, *volume, *size, *width, k| {
        const sizes = try memory.alloc([2]f64, member.len);
        for (member, sizes) |block, *item| item.* = .{ blocks[block].length, blocks[block].height };
        const spots = try pack(memory, sizes, walk.positive, walk.negative);
        var length: f64 = 0;
        var height: f64 = 0;
        width.* = 0;
        for (member, 0..) |block, i| {
            local_ahead[block] = spots.ahead[i];
            local_down[block] = spots.down[i];
            length = @max(length, spots.ahead[i] + sizes[i][0]);
            height = @max(height, spots.down[i] + sizes[i][1]);
            width.* = @max(width.*, blocks[block].width);
        }
        size.* = .{ length + 2 * options.clearance, height + 2 * options.clearance };
        volume.* = .{ .name = try std.fmt.allocPrint(memory, "volume {d}", .{k + 1}), .clearance = options.clearance };
    }
    const spots = try pack(memory, volume_sizes, outer.positive, outer.negative);
    for (members, 0..) |member, k| for (member) |block| {
        // x para a frente e z para baixo: a frente do conjunto em x = 0, o topo em z = 0
        placed[block].beside = "";
        placed[block].inside = volumes[k].name;
        placed[block].x = -(spots.ahead[k] + options.clearance + local_ahead[block] + blocks[block].length / 2);
        placed[block].y = 0;
        placed[block].z = spots.down[k] + options.clearance + local_down[block] + blocks[block].height / 2;
        placed[block].mirror = false;
    };
    // nada solto: o volume que não encosta em nenhum ganha um tubo até o mais perto
    var links: std.ArrayList(model.Link) = .empty;
    const boxes = try memory.alloc(free_body.Box, members.len);
    for (boxes, volume_sizes, widths, 0..) |*box, size, width, k| box.* = .{
        .center = .{ -(spots.ahead[k] + size[0] / 2), 0, spots.down[k] + size[1] / 2 },
        .size = .{ size[0], width + 2 * options.clearance, size[1] },
    };
    for (boxes, 0..) |box, k| {
        const touching = for (boxes, 0..) |other, j| {
            if (j != k and box.touches(other)) break true;
        } else false;
        if (touching or boxes.len < 2) continue;
        var nearest: usize = if (k == 0) 1 else 0;
        var best = std.math.inf(f64);
        for (boxes, 0..) |other, j| {
            if (j == k) continue;
            var distance: f64 = 0;
            for (0..3) |axis| distance += (other.center[axis] - box.center[axis]) * (other.center[axis] - box.center[axis]);
            if (distance < best) {
                best = distance;
                nearest = j;
            }
        }
        try links.append(memory, .{ .name = try std.fmt.allocPrint(memory, "tubo {d}", .{links.items.len + 1}), .from = volumes[k].name, .to = volumes[nearest].name, .kind = .tubo });
    }
    return .{ .blocks = placed, .volumes = volumes, .links = links.items, .boxes = boxes, .family = 0 };
}

/// as cores dos blocos sem cor própria, na ordem da lista
const palette = [_][]const u8{ "#2b6cb0", "#dd8a1e", "#c53030", "#2f855a", "#6b46c1", "#2c7a7b" };

fn blockColor(blocks: []const model.Block, index: usize) []const u8 {
    return if (blocks[index].color.len > 0) blocks[index].color else palette[index % palette.len];
}

/// o desenho de lado de todos os `result.arrangements` (SVG), um quadro por arranjo, em ordem de família: o volume em
/// cinza, os blocos na cor deles, o tubo em traço; em cima, a legenda (cor e nome de cada bloco)
pub fn writeSideSvg(writer: *std.Io.Writer, blocks: []const model.Block, result: Result) !void {
    const columns = 10;
    const cell_width = 180.0;
    const cell_height = 150.0;
    const header = 70.0;
    // a mesma escala em todos os quadros: o maior arranjo cabe
    var widest: f64 = 1e-6;
    for (result.arrangements) |arrangement| {
        var low: [3]f64 = @splat(std.math.inf(f64));
        var high: [3]f64 = @splat(-std.math.inf(f64));
        for (arrangement.boxes) |box| for ([_]usize{ 0, 2 }) |axis| {
            low[axis] = @min(low[axis], box.low(axis));
            high[axis] = @max(high[axis], box.high(axis));
        };
        widest = @max(widest, @max((high[0] - low[0]) / (cell_width - 30), (high[2] - low[2]) / (cell_height - 40)));
    }
    const scale = 1 / widest;
    const rows = (result.arrangements.len + columns - 1) / columns;
    try writer.print("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d}\" height=\"{d}\" font-family=\"sans-serif\">\n", .{ columns * cell_width, header + @as(f64, @floatFromInt(rows)) * cell_height });
    try writer.writeAll("<rect width=\"100%\" height=\"100%\" fill=\"white\"/>\n");
    try writer.print("<text x=\"16\" y=\"30\" font-size=\"22\" font-weight=\"bold\">{d} arranjos, {d} famílias</text>\n", .{ result.arrangements.len, result.families.len });
    var legend_x: f64 = 16;
    for (blocks, 0..) |block, i| {
        try writer.print("<rect x=\"{d:.1}\" y=\"44\" width=\"14\" height=\"14\" fill=\"{s}\"/><text x=\"{d:.1}\" y=\"56\" font-size=\"14\">{s}</text>\n", .{ legend_x, blockColor(blocks, i), legend_x + 20, block.name });
        legend_x += 30 + 9 * @as(f64, @floatFromInt(block.name.len));
    }
    try writer.print("<rect x=\"{d:.1}\" y=\"44\" width=\"14\" height=\"14\" fill=\"#e2e8f0\" stroke=\"#4a5568\"/><text x=\"{d:.1}\" y=\"56\" font-size=\"14\">volume</text>\n", .{ legend_x, legend_x + 20 });
    legend_x += 90;
    try writer.print("<line x1=\"{d:.1}\" y1=\"51\" x2=\"{d:.1}\" y2=\"51\" stroke=\"#1a202c\" stroke-width=\"3\" stroke-dasharray=\"5 3\"/><text x=\"{d:.1}\" y=\"56\" font-size=\"14\">tubo</text>\n", .{ legend_x, legend_x + 16, legend_x + 22 });
    var slot: usize = 0;
    for (0..result.families.len) |family| for (result.arrangements) |arrangement| {
        if (arrangement.family != family) continue;
        const origin_x = @as(f64, @floatFromInt(slot % columns)) * cell_width;
        const origin_y = header + @as(f64, @floatFromInt(slot / columns)) * cell_height;
        slot += 1;
        try writer.print("<text x=\"{d:.1}\" y=\"{d:.1}\" font-size=\"12\" fill=\"#4a5568\">família {d}</text>\n", .{ origin_x + 10, origin_y + 16, family + 1 });
        // o nariz à esquerda: x do avião para a frente, então a tela anda com −x; z para baixo, como na tela
        const left = origin_x + 15;
        const top = origin_y + 28;
        const sx = struct {
            fn at(base: f64, factor: f64, value: f64) f64 {
                return base - value * factor;
            }
        };
        for (arrangement.links) |link| {
            var from: ?free_body.Box = null;
            var to: ?free_body.Box = null;
            for (arrangement.volumes, arrangement.boxes) |volume, box| {
                if (std.mem.eql(u8, volume.name, link.from)) from = box;
                if (std.mem.eql(u8, volume.name, link.to)) to = box;
            }
            if (from == null or to == null) continue;
            try writer.print("<line x1=\"{d:.1}\" y1=\"{d:.1}\" x2=\"{d:.1}\" y2=\"{d:.1}\" stroke=\"#1a202c\" stroke-width=\"3\" stroke-dasharray=\"5 3\"/>\n", .{
                sx.at(left, scale, from.?.center[0]), top + from.?.center[2] * scale, sx.at(left, scale, to.?.center[0]), top + to.?.center[2] * scale,
            });
        }
        for (arrangement.boxes) |box| try writer.print("<rect x=\"{d:.1}\" y=\"{d:.1}\" width=\"{d:.1}\" height=\"{d:.1}\" fill=\"#e2e8f0\" stroke=\"#4a5568\"/>\n", .{
            sx.at(left, scale, box.high(0)), top + box.low(2) * scale, box.size[0] * scale, box.size[2] * scale,
        });
        for (arrangement.blocks, 0..) |block, i| try writer.print("<rect x=\"{d:.1}\" y=\"{d:.1}\" width=\"{d:.1}\" height=\"{d:.1}\" fill=\"{s}\"/>\n", .{
            sx.at(left, scale, block.x + block.length / 2), top + (block.z - block.height / 2) * scale, block.length * scale, block.height * scale, blockColor(blocks, i),
        });
    };
    try writer.writeAll("</svg>\n");
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

test "partições: 1, 2, 5, 15 e 52 maneiras de juntar 1 a 5 blocos (números de Bell)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]usize{ 1, 2, 5, 15, 52 }, 1..) |expected, count| try testing.expectEqual(expected, (try partitions(arena.allocator(), count)).len);
}

test "par de sequências: dois blocos dão à frente, atrás, em cima e embaixo, sem se cruzar" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const sizes = [_][2]f64{ .{ 0.3, 0.1 }, .{ 0.15, 0.05 } };
    // (ab, ab): a à frente de b, b começa onde a acaba
    const ahead = try pack(memory, &sizes, &.{ 0, 1 }, &.{ 0, 1 });
    try testing.expectEqual(0.3, ahead.ahead[1]);
    try testing.expectEqual(0, ahead.down[1]);
    // (ab, ba): a em cima de b
    const above = try pack(memory, &sizes, &.{ 0, 1 }, &.{ 1, 0 });
    try testing.expectEqual(0, above.ahead[1]);
    try testing.expectEqual(0.1, above.down[1]);
}

test "todos os arranjos de 2 e 3 blocos: 8 e 116, cada um sem sobreposição e sem nada solto" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const blocks = [_]model.Block{
        .{ .name = "carga", .length = 0.3, .width = 0.1, .height = 0.08, .mass = 2 },
        .{ .name = "elétrica", .length = 0.15, .width = 0.08, .height = 0.045, .mass = 0.7 },
        .{ .name = "motor", .length = 0.06, .width = 0.05, .height = 0.05, .mass = 0.3 },
    };
    // 2 blocos: juntos (4 ordens) ou separados (4 ordens dos volumes); 3 blocos: 36 + 3·(4·4) + 36
    try testing.expectEqual(8, (try generate(memory, blocks[0..2], .{})).arrangements.len);
    const all = try generate(memory, &blocks, .{});
    try testing.expectEqual(116, all.arrangements.len);
    try testing.expect(!all.truncated);
    // famílias: 1 (tudo junto) + 3·4 (um par junto, quatro lados) + 34 (cada um no seu volume: os 36 pares de
    // sequências dão 34 desenhos, dois se repetem)
    try testing.expectEqual(47, all.families.len);
    for (all.arrangements) |arrangement| {
        const built = try free_body.build(memory, .{ .blocks = arrangement.blocks, .volumes = arrangement.volumes, .links = arrangement.links });
        if (built.problem) |problem| {
            std.debug.print("família {s}: {s}\n", .{ all.families[arrangement.family], try free_body.describe(memory, problem) });
            return error.TestUnexpectedResult;
        }
    }
    // o desenho de todos, com -Dgraficos=<pasta>
    const directory = @import("test_options").plot_dir;
    if (directory.len > 0) {
        var out: std.Io.Writer.Allocating = .init(memory);
        try writeSideSvg(&out.writer, &blocks, all);
        try std.Io.Dir.cwd().createDirPath(testing.io, directory);
        const path = try std.fmt.allocPrint(memory, "{s}/arranjos_fuselagem.svg", .{directory});
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = out.written() });
    }
}

test "o limite corta a lista e diz que cortou" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const blocks = [_]model.Block{ .{ .name = "a" }, .{ .name = "b" }, .{ .name = "c" } };
    const cut = try generate(arena.allocator(), &blocks, .{ .limit = 10 });
    try testing.expectEqual(10, cut.arrangements.len);
    try testing.expect(cut.truncated);
}
