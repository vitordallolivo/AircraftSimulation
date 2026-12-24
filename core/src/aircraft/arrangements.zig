//! Todos os tipos de fuselagem que um conjunto de blocos permite. Não há lista de tipos: o gerador passa por todas as
//! maneiras de juntar os blocos em volumes (as partições do conjunto) e, em cada volume e entre os volumes, por todas
//! as posições de um em relação ao outro (frente, atrás, em cima, embaixo e ao lado). Os blocos de fora (o motor
//! sempre, a elétrica se o usuário deixar) não entram em volume: o motor encosta na frente ou atrás de um volume, e a
//! elétrica de fora encosta numa face do volume onde o motor está.
//!
//! A posição relativa é escolhida por par de caixas: para cada dois, um eixo onde eles se separam e quem vem antes.
//! Em cada eixo as escolhas formam um grafo; sem ciclo, cada caixa encosta na que a limita (o caminho mais longo, como
//! no grafo de restrições do par de sequências: Murata e outros, "VLSI module placement based on rectangle-packing by
//! the sequence-pair", IEEE TCAD 15(12), 1996, §III). Toda arrumação sem sobreposição tem, em cada par, um eixo que
//! separa, então passar por todas as escolhas passa por todas as arrumações; as que dão o mesmo desenho (ou o desenho
//! espelhado, esquerda pela direita) contam uma vez só.
//!
//! Regras de quem monta: nada fica solto (o volume que não encosta em nenhum ganha um tubo até o mais perto) e a
//! elétrica fica junto do motor por causa dos cabos (dentro ou do lado de fora do volume onde o motor está preso).
//!
//! Cada arranjo sai como a descrição da fuselagem livre (`Aircraft.blocks`, `volumes` e `links`). A família é a
//! partição com a posição dos volumes entre si e a face onde cada bloco de fora encosta; os arranjos de uma família
//! diferem só na ordem dos blocos dentro de cada volume.
const std = @import("std");
const model = @import("aircraft.zig");
const free_body = @import("free_body.zig");

/// quantos blocos o gerador aceita: com 6 já são 203 partições e até 6^15 escolhas num volume só
pub const max_blocks = 6;

/// onde o bloco pode ficar
pub const Placement = enum {
    /// dentro de um volume
    dentro,
    /// encostado do lado de fora (o motor)
    fora,
    /// nos dois jeitos (a elétrica)
    os_dois,

    /// o padrão pelo tipo do bloco: o motor fica fora, a elétrica dentro ou fora, o resto dentro
    pub fn of(block: model.Block) Placement {
        if (isMotor(block)) return .fora;
        if (isElectric(block)) return .os_dois;
        return .dentro;
    }
};

fn isMotor(block: model.Block) bool {
    return std.mem.eql(u8, block.kind, "motor");
}

fn isElectric(block: model.Block) bool {
    return std.mem.eql(u8, block.kind, "elétrica");
}

/// um arranjo: a descrição da fuselagem livre e a família dele
pub const Arrangement = struct {
    blocks: []const model.Block,
    volumes: []const model.Volume,
    links: []const model.Link,
    /// a caixa de cada volume, na ordem de `volumes`
    boxes: []const free_body.Box,
    /// o índice da família na lista `Result.families`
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
    /// também lado a lado (esquerda e direita); sem isso, só a vista de lado
    beside: bool = true,
    /// onde cada bloco pode ficar, na ordem dos blocos; vazio = pelo tipo (`Placement.of`)
    placements: []const Placement = &.{},
};

/// os eixos: 0 para trás (a partir do nariz), 1 para a direita (a partir da esquerda), 2 para baixo (a partir do topo)
const axes = 3;

/// as escolhas possíveis de um par (a, b): o eixo é `escolha / 2`; par, a vem antes de b nele; ímpar, b antes de a
fn choicesOf(options: Options) []const u8 {
    return if (options.beside) &.{ 0, 1, 2, 3, 4, 5 } else &.{ 0, 1, 4, 5 };
}

/// as caixas `sizes` (comprimento, largura, altura) postas pelas escolhas de cada par (na ordem (0,1), (0,2), ...,
/// (1,2), ...): cada uma encosta na que a limita em cada eixo. Nulo se as escolhas formam um ciclo num eixo
fn pack(memory: std.mem.Allocator, sizes: []const [3]f64, choices: []const u8) !?[][3]f64 {
    const count = sizes.len;
    const spots = try memory.alloc([3]f64, count);
    for (spots) |*spot| spot.* = @splat(0);
    // o caminho mais longo por relaxação: sem ciclo, `count` passadas bastam; se a última ainda mudou, há ciclo
    for (0..count + 1) |pass| {
        var changed = false;
        var pair: usize = 0;
        for (0..count) |a| for (a + 1..count) |b| {
            const choice = choices[pair];
            pair += 1;
            const axis = choice / 2;
            const first, const second = if (choice % 2 == 0) .{ a, b } else .{ b, a };
            const reach = spots[first][axis] + sizes[first][axis];
            if (spots[second][axis] < reach - 1e-12) {
                spots[second][axis] = reach;
                changed = true;
            }
        };
        if (!changed) return spots;
        if (pass == count) return null;
    }
    return null;
}

/// um contador misto: cada dígito anda pelas escolhas; `next` dá a próxima combinação, falso depois da última
const Counter = struct {
    digits: []u8,
    choices: []const u8,

    fn init(memory: std.mem.Allocator, length: usize, choices: []const u8) !Counter {
        const digits = try memory.alloc(u8, length);
        @memset(digits, 0);
        return .{ .digits = digits, .choices = choices };
    }

    fn restart(counter: *Counter) void {
        @memset(counter.digits, 0);
    }

    fn next(counter: *Counter) bool {
        for (counter.digits) |*digit| {
            digit.* += 1;
            if (digit.* < counter.choices.len) return true;
            digit.* = 0;
        }
        return false;
    }

    /// as escolhas de cada par, na ordem dos pares
    fn values(counter: Counter, memory: std.mem.Allocator) ![]u8 {
        const out = try memory.alloc(u8, counter.digits.len);
        for (out, counter.digits) |*value, digit| value.* = counter.choices[digit];
        return out;
    }
};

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

/// onde um bloco de fora encosta: o volume, a face e, nas faces de cima, de baixo e do lado, se fica rente à frente,
/// no meio ou rente atrás do volume
const Spot = struct { host: usize, face: model.BlockSide, along: Along = .meio };

const Along = enum { frente, meio, @"atrás" };

/// os lugares de um bloco de fora: o motor só na frente ou atrás de um volume (a traseira dele presa nele); o resto em
/// qualquer face (a esquerda é a direita espelhada), nas de cima, de baixo e do lado em três posições
fn spotsOf(memory: std.mem.Allocator, block: model.Block, volume_count: usize) ![]const Spot {
    var spots: std.ArrayList(Spot) = .empty;
    for (0..volume_count) |host| {
        for ([_]model.BlockSide{ .frente, .@"atrás" }) |face| try spots.append(memory, .{ .host = host, .face = face });
        if (isMotor(block)) continue;
        for ([_]model.BlockSide{ .@"em cima", .embaixo, .direita }) |face| for ([_]Along{ .frente, .meio, .@"atrás" }) |along| {
            try spots.append(memory, .{ .host = host, .face = face, .along = along });
        };
    }
    return spots.items;
}

/// a posição de `box` em relação a `other`, pela forma: os eixos em que não se cruzam
fn relation(memory: std.mem.Allocator, box: free_body.Box, other: free_body.Box) ![]const u8 {
    const tolerance = 1e-6;
    var parts: std.ArrayList(u8) = .empty;
    if (box.low(0) >= other.high(0) - tolerance) try parts.appendSlice(memory, "à frente");
    if (box.high(0) <= other.low(0) + tolerance) try parts.appendSlice(memory, "atrás");
    if (box.high(1) <= other.low(1) + tolerance or box.low(1) >= other.high(1) - tolerance) {
        if (parts.items.len > 0) try parts.appendSlice(memory, " e ");
        try parts.appendSlice(memory, "ao lado");
    }
    if (box.high(2) <= other.low(2) + tolerance or box.low(2) >= other.high(2) - tolerance) {
        if (parts.items.len > 0) try parts.appendSlice(memory, " e ");
        try parts.appendSlice(memory, if (box.high(2) <= other.low(2) + tolerance) "em cima" else "embaixo");
    }
    try parts.appendSlice(memory, " de");
    return parts.items;
}

/// o texto da família: os volumes (os blocos de cada um), a posição de um volume em relação ao outro e onde cada
/// bloco de fora encosta
fn familyName(memory: std.mem.Allocator, blocks: []const model.Block, members: []const []const usize, outdoor: []const usize, spots: []const Spot, boxes: []const free_body.Box) ![]const u8 {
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
        try text.print(memory, "{s}{d} {s} {d}", .{ if (a == 0 and b == 1) " · " else "; ", a + 1, try relation(memory, boxes[a], boxes[b]), b + 1 });
    };
    for (outdoor, spots) |block, spot| {
        const side = if (spot.face == .direita) "ao lado" else @tagName(spot.face);
        const along = switch (spot.along) {
            .meio => "",
            .frente => ", na frente",
            .@"atrás" => ", atrás",
        };
        try text.print(memory, " · {s} {s} do {d}{s}", .{ blocks[block].name, side, spot.host + 1, along });
    }
    return text.items;
}

/// a forma do arranjo, para tirar os repetidos: o grupo e a posição de cada bloco, em décimos de milímetro; o
/// desenho espelhado (y trocado de sinal) tem a mesma chave
fn shapeKey(memory: std.mem.Allocator, groups: []const usize, placed: []const model.Block) ![]const u8 {
    var keys: [2][]const u8 = undefined;
    for (&keys, [_]f64{ 1, -1 }) |*key, mirror| {
        var text: std.ArrayList(u8) = .empty;
        for (groups, placed) |group, block| try text.print(memory, "{d}:{d}:{d}:{d};", .{
            group,
            @as(i64, @intFromFloat(@round(block.x * 1e4))),
            @as(i64, @intFromFloat(@round(mirror * block.y * 1e4))),
            @as(i64, @intFromFloat(@round(block.z * 1e4))),
        });
        key.* = text.items;
    }
    return if (std.mem.order(u8, keys[0], keys[1]) == .lt) keys[0] else keys[1];
}

/// todos os arranjos dos `blocks` (até `options.limit`): quem fica dentro e quem fica fora, as partições em volumes, a
/// ordem dentro de cada volume, a ordem dos volumes e onde cada bloco de fora encosta. As medidas e a massa dos blocos
/// ficam; a posição sai do arranjo
pub fn generate(memory: std.mem.Allocator, blocks: []const model.Block, options: Options) !Result {
    if (blocks.len == 0) return .{ .arrangements = &.{}, .families = &.{}, .truncated = false };
    if (blocks.len > max_blocks) return error.TooManyBlocks;
    var walk: Walk = .{ .memory = memory, .blocks = blocks, .options = options };
    // quem pode ficar dos dois jeitos: um contador de bits passa por todas as escolhas
    var either: std.ArrayList(usize) = .empty;
    const placements = try memory.alloc(Placement, blocks.len);
    for (placements, blocks, 0..) |*placement, block, i| {
        placement.* = if (options.placements.len == blocks.len) options.placements[i] else Placement.of(block);
        if (placement.* == .os_dois) try either.append(memory, i);
    }
    for (0..@as(usize, 1) << @intCast(either.items.len)) |mask| {
        var indoor: std.ArrayList(usize) = .empty;
        var motors: std.ArrayList(usize) = .empty;
        var others: std.ArrayList(usize) = .empty;
        for (placements, blocks, 0..) |placement, block, i| {
            const out = switch (placement) {
                .dentro => false,
                .fora => true,
                .os_dois => (mask >> @intCast(std.mem.indexOfScalar(usize, either.items, i).?)) & 1 == 1,
            };
            try (if (!out) &indoor else if (isMotor(block)) &motors else &others).append(memory, i);
        }
        if (indoor.items.len == 0) continue; // sem volume não há onde encostar
        // os motores primeiro: a elétrica de fora pode encostar num deles
        try motors.appendSlice(memory, others.items);
        if (try walk.split(indoor.items, motors.items)) return walk.result(true);
    }
    return walk.result(false);
}

/// o estado da passada: o que já saiu e as chaves já vistas
const Walk = struct {
    memory: std.mem.Allocator,
    blocks: []const model.Block,
    options: Options,
    arrangements: std.ArrayList(Arrangement) = .empty,
    families: std.ArrayList([]const u8) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    family_index: std.StringHashMapUnmanaged(usize) = .empty,

    fn result(walk: *Walk, truncated: bool) Result {
        return .{ .arrangements = walk.arrangements.items, .families = walk.families.items, .truncated = truncated };
    }

    /// todos os arranjos com estes blocos dentro e estes fora; verdadeiro se bateu no limite
    fn split(walk: *Walk, indoor: []const usize, outdoor: []const usize) !bool {
        const memory = walk.memory;
        const choices = choicesOf(walk.options);
        for (try partitions(memory, indoor.len)) |local_groups| {
            var volume_count: usize = 0;
            for (local_groups) |group| volume_count = @max(volume_count, group + 1);
            const members = try memory.alloc([]const usize, volume_count);
            for (members, 0..) |*member, k| {
                var list: std.ArrayList(usize) = .empty;
                for (local_groups, indoor) |group, block| if (group == k) try list.append(memory, block);
                member.* = list.items;
            }
            const inner = try memory.alloc(Counter, volume_count);
            for (inner, members) |*counter, member| counter.* = try Counter.init(memory, member.len * (member.len -| 1) / 2, choices);
            var outer = try Counter.init(memory, volume_count * (volume_count - 1) / 2, choices);
            // os de fora: um lugar cada, por um contador misto
            const options_of = try memory.alloc([]const Spot, outdoor.len);
            for (options_of, outdoor) |*list, block| list.* = try spotsOf(memory, walk.blocks[block], volume_count);
            const digits = try memory.alloc(usize, outdoor.len);
            const spots = try memory.alloc(Spot, outdoor.len);
            while (true) {
                for (inner) |*counter| counter.restart();
                while (true) {
                    @memset(digits, 0);
                    while (true) {
                        for (spots, options_of, digits) |*spot, list, digit| spot.* = list[digit];
                        if (walk.arrangements.items.len >= walk.options.limit) return true;
                        if (try walk.build(members, inner, outer, outdoor, spots)) |arrangement| try walk.keep(arrangement, local_groups, indoor, members, outdoor, spots);
                        const advanced = for (digits, options_of) |*digit, list| {
                            digit.* += 1;
                            if (digit.* < list.len) break true;
                            digit.* = 0;
                        } else false;
                        if (!advanced) break;
                    }
                    const advanced = for (inner) |*counter| {
                        if (counter.next()) break true;
                    } else false;
                    if (!advanced) break;
                }
                if (!outer.next()) break;
            }
        }
        return false;
    }

    /// guarda o arranjo se a forma é nova
    fn keep(walk: *Walk, built: Arrangement, local_groups: []const usize, indoor: []const usize, members: []const []const usize, outdoor: []const usize, spots: []const Spot) !void {
        const memory = walk.memory;
        var arrangement = built;
        const groups = try memory.alloc(usize, walk.blocks.len);
        for (indoor, local_groups) |block, group| groups[block] = group;
        for (outdoor, spots) |block, spot| groups[block] = 100 + spot.host;
        const shape = try walk.seen.getOrPut(memory, try shapeKey(memory, groups, arrangement.blocks));
        if (shape.found_existing) return;
        const name = try familyName(memory, walk.blocks, members, outdoor, spots, arrangement.boxes);
        const family = try walk.family_index.getOrPut(memory, name);
        if (!family.found_existing) {
            family.value_ptr.* = walk.families.items.len;
            try walk.families.append(memory, name);
        }
        arrangement.family = family.value_ptr.*;
        try walk.arrangements.append(memory, arrangement);
    }

    /// um arranjo: os blocos no lugar dentro de cada volume, os volumes no lugar entre eles, os de fora encostados e as
    /// ligações. Nulo se as escolhas formam um ciclo, se um bloco de fora bate em alguma coisa ou se a elétrica fica
    /// longe do motor
    fn build(walk: *Walk, members: []const []const usize, inner: []const Counter, outer: Counter, outdoor: []const usize, spots: []const Spot) !?Arrangement {
        const memory = walk.memory;
        const blocks = walk.blocks;
        const clearance = walk.options.clearance;
        const placed = try memory.dupe(model.Block, blocks);
        const volumes = try memory.alloc(model.Volume, members.len);
        const volume_sizes = try memory.alloc([3]f64, members.len);
        const local = try memory.alloc([3]f64, blocks.len);
        for (members, inner, volumes, volume_sizes, 0..) |member, counter, *volume, *size, k| {
            const sizes = try memory.alloc([3]f64, member.len);
            for (member, sizes) |block, *item| item.* = .{ blocks[block].length, blocks[block].width, blocks[block].height };
            const corners = (try pack(memory, sizes, try counter.values(memory))) orelse return null;
            size.* = @splat(0);
            for (member, corners, sizes) |block, corner, item| {
                local[block] = corner;
                for (0..axes) |axis| size[axis] = @max(size[axis], corner[axis] + item[axis]);
            }
            for (0..axes) |axis| size[axis] += 2 * clearance;
            volume.* = .{ .name = try std.fmt.allocPrint(memory, "volume {d}", .{k + 1}), .clearance = clearance };
        }
        const corners = (try pack(memory, volume_sizes, try outer.values(memory))) orelse return null;
        var total_width: f64 = 0;
        for (corners, volume_sizes) |corner, size| total_width = @max(total_width, corner[1] + size[1]);
        // x para a frente e z para baixo: o nariz do conjunto em x = 0, o topo em z = 0, o meio da largura em y = 0
        const boxes = try memory.alloc(free_body.Box, members.len);
        for (boxes, corners, volume_sizes) |*box, corner, size| box.* = .{
            .center = .{ -(corner[0] + size[0] / 2), corner[1] + size[1] / 2 - total_width / 2, corner[2] + size[2] / 2 },
            .size = size,
        };
        for (members, corners, volumes) |member, corner, volume| for (member) |block| {
            placed[block].beside = "";
            placed[block].inside = volume.name;
            placed[block].x = -(corner[0] + clearance + local[block][0] + blocks[block].length / 2);
            placed[block].y = corner[1] + clearance + local[block][1] + blocks[block].width / 2 - total_width / 2;
            placed[block].z = corner[2] + clearance + local[block][2] + blocks[block].height / 2;
            placed[block].mirror = false;
        };
        // os de fora: na face do volume, sem bater em volume nem em outro de fora
        const outside_boxes = try memory.alloc(free_body.Box, outdoor.len);
        for (outdoor, spots, outside_boxes, 0..) |block, spot, *box, position| {
            const host = boxes[spot.host];
            const size = [3]f64{ blocks[block].length, blocks[block].width, blocks[block].height };
            var center = host.center;
            switch (spot.along) {
                .meio => {},
                .frente => center[0] = host.high(0) - size[0] / 2,
                .@"atrás" => center[0] = host.low(0) + size[0] / 2,
            }
            switch (spot.face) {
                .frente => center[0] += host.size[0] / 2 + size[0] / 2,
                .@"atrás" => center[0] -= host.size[0] / 2 + size[0] / 2,
                .direita => center[1] += host.size[1] / 2 + size[1] / 2,
                .esquerda => center[1] -= host.size[1] / 2 + size[1] / 2,
                .@"em cima" => center[2] -= host.size[2] / 2 + size[2] / 2,
                .embaixo => center[2] += host.size[2] / 2 + size[2] / 2,
            }
            box.* = .{ .center = center, .size = size };
            for (boxes) |other| if (box.crosses(other)) return null;
            for (outside_boxes[0..position]) |other| if (box.crosses(other)) return null;
            placed[block].beside = "";
            placed[block].inside = "";
            placed[block].x = center[0];
            placed[block].y = center[1];
            placed[block].z = center[2];
            placed[block].mirror = false;
        }
        // os cabos: a elétrica dentro do volume onde um motor está preso, ou do lado de fora dele
        var any_motor = false;
        for (blocks) |block| any_motor = any_motor or isMotor(block);
        if (any_motor) for (blocks, 0..) |block, index| if (isElectric(block)) {
            const volume = if (std.mem.indexOfScalar(usize, outdoor, index)) |position| spots[position].host else for (members, 0..) |member, k| {
                if (std.mem.indexOfScalar(usize, member, index) != null) break k;
            } else unreachable;
            const near = for (outdoor, spots) |other, spot| {
                if (isMotor(blocks[other]) and spot.host == volume) break true;
            } else false;
            if (!near) return null;
        };
        // nada solto: o volume que não encosta em nenhum ganha um tubo até o mais perto
        var links: std.ArrayList(model.Link) = .empty;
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
                for (0..axes) |axis| distance += (other.center[axis] - box.center[axis]) * (other.center[axis] - box.center[axis]);
                if (distance < best) {
                    best = distance;
                    nearest = j;
                }
            }
            try links.append(memory, .{ .name = try std.fmt.allocPrint(memory, "tubo {d}", .{links.items.len + 1}), .from = volumes[k].name, .to = volumes[nearest].name, .kind = .tubo });
        }
        return .{ .blocks = placed, .volumes = volumes, .links = links.items, .boxes = boxes, .family = 0 };
    }
};

/// as cores dos blocos sem cor própria, na ordem da lista
const palette = [_][]const u8{ "#2b6cb0", "#dd8a1e", "#c53030", "#2f855a", "#6b46c1", "#2c7a7b" };

fn blockColor(blocks: []const model.Block, index: usize) []const u8 {
    return if (blocks[index].color.len > 0) blocks[index].color else palette[index % palette.len];
}

/// um retângulo de uma caixa vista de lado (`vertical` = 2) ou de cima (`vertical` = 1), o nariz à esquerda
fn drawBox(writer: *std.Io.Writer, left: f64, top: f64, scale: f64, vertical: usize, center: [3]f64, size: [3]f64, fill: []const u8, outlined: bool) !void {
    try writer.print("<rect x=\"{d:.1}\" y=\"{d:.1}\" width=\"{d:.1}\" height=\"{d:.1}\" fill=\"{s}\"{s}/>\n", .{
        left - (center[0] + size[0] / 2) * scale, top + (center[vertical] - size[vertical] / 2) * scale, size[0] * scale, size[vertical] * scale, fill, if (outlined) " stroke=\"#4a5568\"" else "",
    });
}

/// o desenho de todos os `result.arrangements` (SVG), um quadro por arranjo em ordem de família, de lado em cima e de
/// cima embaixo: o volume em cinza, os blocos na cor deles, o tubo em traço; no topo, a legenda (cor e nome). Com
/// `captions` (um por arranjo), o quadro leva esse texto no lugar de "família N", e o título é `title`
pub fn writeSvg(writer: *std.Io.Writer, blocks: []const model.Block, result: Result, title: []const u8, captions: []const []const u8) !void {
    const columns = 10;
    const cell_width = 180.0;
    const view_height = 80.0;
    const cell_height = 30 + 2 * view_height;
    const header = 70.0;
    // a mesma escala em todos os quadros: o maior arranjo cabe
    var widest: f64 = 1e-6;
    for (result.arrangements) |arrangement| {
        var low: [3]f64 = @splat(std.math.inf(f64));
        var high: [3]f64 = @splat(-std.math.inf(f64));
        for (arrangement.blocks) |block| {
            const center = [3]f64{ block.x, block.y, block.z };
            const size = [3]f64{ block.length, block.width, block.height };
            for (0..axes) |axis| {
                low[axis] = @min(low[axis], center[axis] - size[axis] / 2);
                high[axis] = @max(high[axis], center[axis] + size[axis] / 2);
            }
        }
        widest = @max(widest, @max((high[0] - low[0]) / (cell_width - 30), 2 * @max(@max(-low[1], high[1]), high[2] - low[2]) / (view_height - 10)));
    }
    const scale = 1 / widest;
    const rows = (result.arrangements.len + columns - 1) / columns;
    try writer.print("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d}\" height=\"{d}\" font-family=\"sans-serif\">\n", .{ columns * cell_width, header + @as(f64, @floatFromInt(rows)) * cell_height });
    try writer.writeAll("<rect width=\"100%\" height=\"100%\" fill=\"white\"/>\n");
    if (title.len > 0) {
        try writer.print("<text x=\"16\" y=\"30\" font-size=\"22\" font-weight=\"bold\">{s}</text>\n", .{title});
    } else try writer.print("<text x=\"16\" y=\"30\" font-size=\"22\" font-weight=\"bold\">{d} arranjos, {d} famílias</text>\n", .{ result.arrangements.len, result.families.len });
    var legend_x: f64 = 16;
    for (blocks, 0..) |block, i| {
        try writer.print("<rect x=\"{d:.1}\" y=\"44\" width=\"14\" height=\"14\" fill=\"{s}\"/><text x=\"{d:.1}\" y=\"56\" font-size=\"14\">{s}</text>\n", .{ legend_x, blockColor(blocks, i), legend_x + 20, block.name });
        legend_x += 30 + 9 * @as(f64, @floatFromInt(block.name.len));
    }
    try writer.print("<rect x=\"{d:.1}\" y=\"44\" width=\"14\" height=\"14\" fill=\"#e2e8f0\" stroke=\"#4a5568\"/><text x=\"{d:.1}\" y=\"56\" font-size=\"14\">volume</text>\n", .{ legend_x, legend_x + 20 });
    legend_x += 90;
    try writer.print("<line x1=\"{d:.1}\" y1=\"51\" x2=\"{d:.1}\" y2=\"51\" stroke=\"#1a202c\" stroke-width=\"3\" stroke-dasharray=\"5 3\"/><text x=\"{d:.1}\" y=\"56\" font-size=\"14\">tubo</text>\n", .{ legend_x, legend_x + 16, legend_x + 22 });
    var slot: usize = 0;
    for (0..result.families.len) |family| for (result.arrangements, 0..) |arrangement, index| {
        if (arrangement.family != family) continue;
        const origin_x = @as(f64, @floatFromInt(slot % columns)) * cell_width;
        const origin_y = header + @as(f64, @floatFromInt(slot / columns)) * cell_height;
        slot += 1;
        if (captions.len == result.arrangements.len) {
            try writer.print("<text x=\"{d:.1}\" y=\"{d:.1}\" font-size=\"12\" fill=\"#4a5568\">{s}</text>\n", .{ origin_x + 10, origin_y + 16, captions[index] });
        } else try writer.print("<text x=\"{d:.1}\" y=\"{d:.1}\" font-size=\"12\" fill=\"#4a5568\">família {d}</text>\n", .{ origin_x + 10, origin_y + 16, family + 1 });
        const left = origin_x + 15;
        // de lado: o topo (z = 0) no alto do quadro; de cima: o meio (y = 0) no meio do quadro de baixo
        for ([_]usize{ 2, 1 }, [_]f64{ origin_y + 26, origin_y + 30 + view_height + view_height / 2 }) |vertical, top| {
            for (arrangement.links) |link| {
                var from: ?free_body.Box = null;
                var to: ?free_body.Box = null;
                for (arrangement.volumes, arrangement.boxes) |volume, box| {
                    if (std.mem.eql(u8, volume.name, link.from)) from = box;
                    if (std.mem.eql(u8, volume.name, link.to)) to = box;
                }
                if (from == null or to == null) continue;
                try writer.print("<line x1=\"{d:.1}\" y1=\"{d:.1}\" x2=\"{d:.1}\" y2=\"{d:.1}\" stroke=\"#1a202c\" stroke-width=\"3\" stroke-dasharray=\"5 3\"/>\n", .{
                    left - from.?.center[0] * scale, top + from.?.center[vertical] * scale, left - to.?.center[0] * scale, top + to.?.center[vertical] * scale,
                });
            }
            for (arrangement.boxes) |box| try drawBox(writer, left, top, scale, vertical, box.center, box.size, "#e2e8f0", true);
            for (arrangement.blocks, 0..) |block, i| try drawBox(writer, left, top, scale, vertical, .{ block.x, block.y, block.z }, .{ block.length, block.width, block.height }, blockColor(blocks, i), false);
        }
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

test "posição por par: à frente encosta atrás do outro, em cima encosta embaixo, e um ciclo não vale" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const sizes = [_][3]f64{ .{ 0.3, 0.1, 0.1 }, .{ 0.15, 0.08, 0.05 }, .{ 0.06, 0.05, 0.05 } };
    // a antes de b no eixo 0 (a à frente): b começa onde a acaba
    const ahead = (try pack(memory, sizes[0..2], &.{0})).?;
    try testing.expectEqual(0.3, ahead[1][0]);
    // b antes de a no eixo 2 (b em cima): a começa embaixo de b
    const above = (try pack(memory, sizes[0..2], &.{5})).?;
    try testing.expectEqual(0.05, above[0][2]);
    // pares (0,1), (0,2), (1,2) no eixo 0: 1 antes de 0, 0 antes de 2, 2 antes de 1, um ciclo
    try testing.expectEqual(null, try pack(memory, &sizes, &.{ 1, 0, 1 }));
}

const example_blocks = [_]model.Block{
    .{ .name = "carga", .length = 0.3, .width = 0.1, .height = 0.08, .mass = 2 },
    .{ .name = "elétrica", .kind = "elétrica", .length = 0.15, .width = 0.08, .height = 0.045, .mass = 0.7 },
    .{ .name = "motor", .kind = "motor", .length = 0.06, .width = 0.05, .height = 0.05, .mass = 0.3 },
};

/// confere que nenhum arranjo tem problema na fuselagem livre e que cada bloco de fora encosta num volume
fn expectValid(memory: std.mem.Allocator, result: Result) !void {
    for (result.arrangements) |arrangement| {
        const built = try free_body.build(memory, .{ .blocks = arrangement.blocks, .volumes = arrangement.volumes, .links = arrangement.links });
        if (built.problem) |problem| {
            std.debug.print("família {s}: {s}\n", .{ result.families[arrangement.family], try free_body.describe(memory, problem) });
            return error.TestUnexpectedResult;
        }
        for (arrangement.blocks) |block| {
            if (block.inside.len > 0) continue;
            const box: free_body.Box = .{ .center = .{ block.x, block.y, block.z }, .size = .{ block.length, block.width, block.height } };
            var held = false;
            for (arrangement.boxes) |volume| held = held or box.touches(volume);
            try testing.expect(held);
        }
    }
}

test "dois blocos dentro: juntos (frente, atrás, em cima, embaixo, ao lado) ou separados (os mesmos cinco)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const inside = [_]Placement{ .dentro, .dentro };
    // de lado só: 4 + 4; com o lado a lado (a esquerda é a direita espelhada): 5 + 5
    try testing.expectEqual(8, (try generate(memory, example_blocks[0..2], .{ .beside = false, .placements = &inside })).arrangements.len);
    const both = try generate(memory, example_blocks[0..2], .{ .placements = &inside });
    try testing.expectEqual(10, both.arrangements.len);
    try expectValid(memory, both);
}

test "o motor fica sempre fora: na frente ou atrás de um volume, nunca dentro" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    // carga num volume só, motor na frente ou atrás dele: 2
    const result = try generate(memory, &.{ example_blocks[0], example_blocks[2] }, .{});
    try testing.expectEqual(2, result.arrangements.len);
    for (result.arrangements) |arrangement| try testing.expectEqualStrings("", arrangement.blocks[1].inside);
    try expectValid(memory, result);
}

test "carga, elétrica (dentro ou fora, sempre junto do motor) e motor: sem sobreposição, nada solto, nada repetido" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const all = try generate(memory, &example_blocks, .{});
    var outside: usize = 0;
    for (all.arrangements) |arrangement| outside += @intFromBool(arrangement.blocks[1].inside.len == 0);
    try testing.expect(!all.truncated);
    try expectValid(memory, all);
    // a elétrica aparece dentro e fora
    try testing.expect(outside > 0 and outside < all.arrangements.len);
    // o desenho de todos, com -Dgraficos=<pasta>
    const directory = @import("test_options").plot_dir;
    if (directory.len > 0) {
        var out: std.Io.Writer.Allocating = .init(memory);
        try writeSvg(&out.writer, &example_blocks, all, "", &.{});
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
