//! QR code (ISO/IEC 18004:2015) para um texto curto, como o endereço da sala: modo byte, correção M e versões 1 a 10
//! (até 213 bytes), sem alocação. Escrito a partir da norma: dados (seção 7.4), Reed-Solomon em GF(256) com o
//! polinômio 0x11D (7.5), blocos e intercalação (7.6, tabela 9), módulos fixos (6.3), posição dos dados (7.7.3),
//! máscaras e penalidades (7.8), formato (7.9) e versão (7.10).
//!
//!   const code = try qr.encode("http://192.168.0.10:47800/aeroopt.html");
//!   for (0..code.size) |row| for (0..code.size) |column| if (code.dark(column, row)) ...
const std = @import("std");

/// maior versão aceita (57 × 57 módulos)
pub const max_version = 10;
/// lado em módulos da maior versão
pub const max_size = 17 + 4 * max_version;

pub const Error = error{
    /// o texto não cabe na versão 10 com correção M
    TooLong,
};

/// os blocos da correção M de cada versão (tabela 9): códigos de correção por bloco e, nos dois grupos, quantos
/// blocos e quantos bytes de dados em cada um
const Blocks = struct { ec: u8, count1: u8, data1: u8, count2: u8 = 0, data2: u8 = 0 };
const blocks_m = [max_version]Blocks{
    .{ .ec = 10, .count1 = 1, .data1 = 16 },
    .{ .ec = 16, .count1 = 1, .data1 = 28 },
    .{ .ec = 26, .count1 = 1, .data1 = 44 },
    .{ .ec = 18, .count1 = 2, .data1 = 32 },
    .{ .ec = 24, .count1 = 2, .data1 = 43 },
    .{ .ec = 16, .count1 = 4, .data1 = 27 },
    .{ .ec = 18, .count1 = 4, .data1 = 31 },
    .{ .ec = 22, .count1 = 2, .data1 = 38, .count2 = 2, .data2 = 39 },
    .{ .ec = 22, .count1 = 3, .data1 = 36, .count2 = 2, .data2 = 37 },
    .{ .ec = 26, .count1 = 4, .data1 = 43, .count2 = 1, .data2 = 44 },
};
/// centros dos padrões de alinhamento (anexo E), da versão 2 em diante
const alignment = [max_version][]const u8{
    &.{},          &.{ 6, 18 },     &.{ 6, 22 },     &.{ 6, 26 },     &.{ 6, 30 },
    &.{ 6, 34 },   &.{ 6, 22, 38 }, &.{ 6, 24, 42 }, &.{ 6, 26, 46 }, &.{ 6, 28, 50 },
};
const max_codewords = 346;

/// um QR code pronto: `dark(coluna, linha)` diz se o módulo é escuro. Deixar 4 módulos claros em volta ao desenhar
pub const Qr = struct {
    version: u8 = 1,
    size: u8 = 21,
    mask: u3 = 0,
    modules: [max_size * max_size]bool = @splat(false),
    /// módulos que não recebem dados (localizadores, alinhamento, formato...)
    fixed: [max_size * max_size]bool = @splat(false),

    /// verdadeiro se o módulo (coluna, linha) é escuro
    pub fn dark(code: *const Qr, column: usize, row: usize) bool {
        return code.modules[row * max_size + column];
    }

    fn set(code: *Qr, column: usize, row: usize, value: bool) void {
        code.modules[row * max_size + column] = value;
        code.fixed[row * max_size + column] = true;
    }
};

/// o menor QR code (versão 1 a 10, correção M, modo byte) que leva `text`
pub fn encode(text: []const u8) Error!Qr {
    const version: u8 = for (1..max_version + 1) |candidate| {
        const count_bits: usize = if (candidate < 10) 8 else 16;
        if (4 + count_bits + 8 * text.len <= 8 * dataCapacity(@intCast(candidate))) break @intCast(candidate);
    } else return error.TooLong;

    var data: [max_codewords]u8 = undefined;
    const data_length = dataCapacity(version);
    writeData(text, version, data[0..data_length]);
    var codewords: [max_codewords]u8 = undefined;
    const total = interleave(version, data[0..data_length], &codewords);

    var code: Qr = .{ .version = version, .size = 17 + 4 * version };
    drawFixed(&code);
    placeData(&code, codewords[0..total]);

    // a máscara de menor penalidade (7.8.3)
    var best: Qr = undefined;
    var best_penalty: u32 = std.math.maxInt(u32);
    for (0..8) |mask_index| {
        var masked = code;
        masked.mask = @intCast(mask_index);
        applyMask(&masked);
        drawFormat(&masked);
        const score = penalty(&masked);
        if (score < best_penalty) {
            best_penalty = score;
            best = masked;
        }
    }
    return best;
}

fn dataCapacity(version: u8) usize {
    const blocks = blocks_m[version - 1];
    return @as(usize, blocks.count1) * blocks.data1 + @as(usize, blocks.count2) * blocks.data2;
}

/// modo byte (0100), o tamanho, os bytes, o fim (até 4 zeros) e o enchimento 0xEC 0x11 (7.4.10)
fn writeData(text: []const u8, version: u8, out: []u8) void {
    @memset(out, 0);
    var bit: usize = 0;
    const Bits = struct {
        fn put(buffer: []u8, position: *usize, value: u32, count: u5) void {
            var index: u5 = count;
            while (index > 0) {
                index -= 1;
                if ((value >> index) & 1 != 0) buffer[position.* / 8] |= @as(u8, 0x80) >> @intCast(position.* % 8);
                position.* += 1;
            }
        }
    };
    Bits.put(out, &bit, 0b0100, 4);
    Bits.put(out, &bit, @intCast(text.len), if (version < 10) 8 else 16);
    for (text) |byte| Bits.put(out, &bit, byte, 8);
    bit = @min(bit + 4, out.len * 8);
    var index = (bit + 7) / 8;
    var pad: u8 = 0xEC;
    while (index < out.len) : (index += 1) {
        out[index] = pad;
        pad ^= 0xEC ^ 0x11;
    }
}

/// divide em blocos, calcula a correção de cada um e intercala (7.6); devolve quantos bytes
fn interleave(version: u8, data: []const u8, out: []u8) usize {
    const blocks = blocks_m[version - 1];
    const block_count = @as(usize, blocks.count1) + blocks.count2;
    var starts: [8]usize = undefined;
    var lengths: [8]usize = undefined;
    var corrections: [8][32]u8 = undefined;
    var start: usize = 0;
    for (0..block_count) |block| {
        lengths[block] = if (block < blocks.count1) blocks.data1 else blocks.data2;
        starts[block] = start;
        reedSolomon(data[start..][0..lengths[block]], corrections[block][0..blocks.ec]);
        start += lengths[block];
    }
    var position: usize = 0;
    const longest = @max(blocks.data1, blocks.data2);
    for (0..longest) |index| for (0..block_count) |block| if (index < lengths[block]) {
        out[position] = data[starts[block] + index];
        position += 1;
    };
    for (0..blocks.ec) |index| for (0..block_count) |block| {
        out[position] = corrections[block][index];
        position += 1;
    };
    return position;
}

/// multiplicação em GF(256) com o polinômio x⁸ + x⁴ + x³ + x² + 1 (0x11D)
fn multiply(left: u8, right: u8) u8 {
    var result: u8 = 0;
    var bit: u4 = 8;
    while (bit > 0) {
        bit -= 1;
        result = (result << 1) ^ (if (result & 0x80 != 0) @as(u8, 0x1D) else 0);
        if ((right >> @intCast(bit)) & 1 != 0) result ^= left;
    }
    return result;
}

/// os `out.len` códigos de correção de `data`: o resto da divisão pelo polinômio gerador (x − α⁰)…(x − αⁿ⁻¹)
fn reedSolomon(data: []const u8, out: []u8) void {
    var generator: [32]u8 = @splat(0);
    const degree = out.len;
    generator[degree - 1] = 1;
    var root: u8 = 1;
    for (0..degree) |_| {
        for (0..degree) |index| {
            generator[index] = multiply(generator[index], root);
            if (index + 1 < degree) generator[index] ^= generator[index + 1];
        }
        root = multiply(root, 0x02);
    }
    @memset(out, 0);
    for (data) |byte| {
        const factor = byte ^ out[0];
        std.mem.copyForwards(u8, out[0 .. degree - 1], out[1..degree]);
        out[degree - 1] = 0;
        for (0..degree) |index| out[index] ^= multiply(generator[index], factor);
    }
}

/// localizadores, separadores, linhas de tempo, alinhamento, módulo escuro e as áreas de formato e versão (6.3)
fn drawFixed(code: *Qr) void {
    const size = code.size;
    for (0..size) |index| {
        code.set(6, index, index % 2 == 0);
        code.set(index, 6, index % 2 == 0);
    }
    const Finder = struct {
        fn draw(target: *Qr, center_x: isize, center_y: isize) void {
            var dy: isize = -4;
            while (dy <= 4) : (dy += 1) {
                var dx: isize = -4;
                while (dx <= 4) : (dx += 1) {
                    const x = center_x + dx;
                    const y = center_y + dy;
                    if (x < 0 or y < 0 or x >= target.size or y >= target.size) continue;
                    const distance = @max(@abs(dx), @abs(dy));
                    target.set(@intCast(x), @intCast(y), distance != 2 and distance != 4);
                }
            }
        }
    };
    Finder.draw(code, 3, 3);
    Finder.draw(code, @as(isize, size) - 4, 3);
    Finder.draw(code, 3, @as(isize, size) - 4);

    const centers = alignment[code.version - 1];
    for (centers, 0..) |center_y, row_index| for (centers, 0..) |center_x, column_index| {
        const last = centers.len - 1;
        // os três cantos dos localizadores ficam sem alinhamento
        if ((row_index == 0 and column_index == 0) or (row_index == 0 and column_index == last) or (row_index == last and column_index == 0)) continue;
        for (0..5) |dy| for (0..5) |dx| {
            const distance = @max(@abs(@as(isize, @intCast(dx)) - 2), @abs(@as(isize, @intCast(dy)) - 2));
            code.set(center_x - 2 + dx, center_y - 2 + dy, distance != 1);
        };
    };

    // reserva o formato (escrito depois da máscara) e escreve a versão (7 em diante)
    drawFormatBits(code, 0);
    if (code.version >= 7) {
        var remainder: u32 = code.version;
        for (0..12) |_| remainder = (remainder << 1) ^ ((remainder >> 11) * 0x1F25);
        const bits = @as(u32, code.version) << 12 | remainder;
        for (0..18) |index| {
            const value = (bits >> @intCast(index)) & 1 != 0;
            const along = size - 11 + index % 3;
            const across = index / 3;
            code.set(along, across, value);
            code.set(across, along, value);
        }
    }
}

/// os 15 bits do formato: correção M (00) e a máscara, com BCH(15, 5) e o XOR 0x5412 (7.9)
pub fn formatBits(mask: u3) u15 {
    const data: u32 = mask;
    var remainder = data;
    for (0..10) |_| remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537);
    return @intCast((data << 10 | remainder) ^ 0x5412);
}

fn drawFormat(code: *Qr) void {
    drawFormatBits(code, formatBits(code.mask));
}

fn drawFormatBits(code: *Qr, bits: u15) void {
    const size = code.size;
    const Bit = struct {
        fn at(value: u15, index: usize) bool {
            return (value >> @intCast(index)) & 1 != 0;
        }
    };
    for (0..6) |index| code.set(8, index, Bit.at(bits, index));
    code.set(8, 7, Bit.at(bits, 6));
    code.set(8, 8, Bit.at(bits, 7));
    code.set(7, 8, Bit.at(bits, 8));
    for (9..15) |index| code.set(14 - index, 8, Bit.at(bits, index));
    for (0..8) |index| code.set(size - 1 - index, 8, Bit.at(bits, index));
    for (8..15) |index| code.set(8, size - 15 + index, Bit.at(bits, index));
    code.set(8, size - 8, true);
}

/// os bits em zigue-zague, de baixo para cima, duas colunas por vez, pulando a coluna 6 (7.7.3)
fn placeData(code: *Qr, codewords: []const u8) void {
    const size: usize = code.size;
    var bit: usize = 0;
    var right: isize = @as(isize, @intCast(size)) - 1;
    while (right >= 1) : (right -= 2) {
        if (right == 6) right = 5;
        for (0..size) |step| for (0..2) |offset| {
            const column: usize = @as(usize, @intCast(right)) - offset;
            const upward = @mod(@divTrunc(right + 1, 2), 2) == 0;
            const row = if (upward) size - 1 - step else step;
            if (code.fixed[row * max_size + column]) continue;
            if (bit < codewords.len * 8) code.modules[row * max_size + column] = (codewords[bit / 8] >> @intCast(7 - bit % 8)) & 1 != 0;
            bit += 1;
        };
    }
}

fn applyMask(code: *Qr) void {
    for (0..code.size) |row| for (0..code.size) |column| {
        if (code.fixed[row * max_size + column]) continue;
        const x = column;
        const y = row;
        const flip = switch (code.mask) {
            0 => (x + y) % 2 == 0,
            1 => y % 2 == 0,
            2 => x % 3 == 0,
            3 => (x + y) % 3 == 0,
            4 => (x / 3 + y / 2) % 2 == 0,
            5 => x * y % 2 + x * y % 3 == 0,
            6 => (x * y % 2 + x * y % 3) % 2 == 0,
            7 => ((x + y) % 2 + x * y % 3) % 2 == 0,
        };
        if (flip) code.modules[row * max_size + column] = !code.modules[row * max_size + column];
    };
}

/// as quatro penalidades da norma (7.8.3.1): sequências de 5 ou mais, blocos 2 × 2, o padrão 1:1:3:1:1 com 4 claros
/// e a proporção de escuros
fn penalty(code: *const Qr) u32 {
    const size: usize = code.size;
    var total: u32 = 0;
    var dark_count: u32 = 0;
    for (0..2) |direction| for (0..size) |line| {
        var run: u32 = 0;
        var previous = false;
        var window: u11 = 0;
        for (0..size) |position| {
            const value = if (direction == 0) code.dark(position, line) else code.dark(line, position);
            if (position > 0 and value == previous) run += 1 else {
                if (run >= 5) total += 3 + run - 5;
                run = 1;
            }
            previous = value;
            window = (window << 1) | @intFromBool(value);
            if (position >= 10 and (window == 0b10111010000 or window == 0b00001011101)) total += 40;
        }
        if (run >= 5) total += 3 + run - 5;
    };
    for (0..size) |row| for (0..size) |column| {
        if (code.dark(column, row)) dark_count += 1;
        if (row + 1 < size and column + 1 < size) {
            const value = code.dark(column, row);
            if (value == code.dark(column + 1, row) and value == code.dark(column, row + 1) and value == code.dark(column + 1, row + 1)) total += 3;
        }
    };
    const area: u32 = @intCast(size * size);
    const deviation = @abs(@as(i64, dark_count) * 20 - @as(i64, area) * 10);
    const steps = std.math.divCeil(u64, deviation, area) catch 0;
    total += @intCast(10 * (steps -| 1));
    return total;
}

test "QR: a correção de Reed-Solomon e o formato batem com os exemplos da norma" {
    // ISO/IEC 18004:2015, anexo I: "01234567" na versão 1-M
    const data = [_]u8{ 0x10, 0x20, 0x0C, 0x56, 0x61, 0x80, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11 };
    var correction: [10]u8 = undefined;
    reedSolomon(&data, &correction);
    try std.testing.expectEqualSlices(u8, &.{ 0xA5, 0x24, 0xD4, 0xC1, 0xED, 0x36, 0xC7, 0x87, 0x2C, 0x55 }, &correction);
    // tabela C.1: correção M, máscara 5 → 100000011001110
    try std.testing.expectEqual(@as(u15, 0b100000011001110), formatBits(5));
}

test "QR: o endereço da sala cabe e os localizadores ficam nos três cantos" {
    const code = try encode("http://192.168.0.10:47800/aeroopt.html#sala=Otimiza%C3%A7%C3%A3o");
    try std.testing.expectEqual(@as(u8, 5), code.version);
    try std.testing.expectEqual(@as(u8, 37), code.size);
    for ([_][2]usize{ .{ 0, 0 }, .{ code.size - 7, 0 }, .{ 0, code.size - 7 } }) |corner| {
        try std.testing.expect(code.dark(corner[0], corner[1]));
        try std.testing.expect(!code.dark(corner[0] + 1, corner[1] + 1));
        try std.testing.expect(code.dark(corner[0] + 3, corner[1] + 3));
    }
    try std.testing.expectError(error.TooLong, encode(&@as([214]u8, @splat('a'))));
    _ = try encode(&@as([213]u8, @splat('a')));
}
