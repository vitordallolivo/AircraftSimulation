//! Como uma fórmula escrita é lida, sem calcular nada: as partes do texto (números, nomes, funções, operadores,
//! parênteses) para a tela pintar cada uma de uma cor, e a árvore da conta (o que é feito primeiro) para mostrar
//! como o texto foi entendido. A gramática é a das fórmulas das pontuações (`aeroopt/scoring/scoring.zig`):
//!
//!     comparação = soma ((< ≤ > ≥ == != ≠) soma)?
//!     soma = produto ((+ −) produto)*;  produto = sinal ((* /) sinal)*;  sinal = (− +) sinal | potência
//!     potência = átomo (^ sinal)?;  átomo = número | nome | função(comparação, ...) | (comparação)
//!
//! O `^` pega antes do sinal da esquerda (−x^2 = −(x^2)). Um nome pode ter pontos (um caminho do avião). Quem usa
//! diz quais nomes são funções (`functions`); um nome seguido de "(" que não está na lista é um erro.
const std = @import("std");

/// o tipo de uma parte do texto
pub const TokenKind = enum { number, name, function, operator, open, close, comma, space, unknown };

/// uma parte do texto: `text[start..end]`
pub const Token = struct { kind: TokenKind, start: usize, end: usize };

/// as partes de `text`, na ordem (cabem até `out.len`)
pub fn tokenize(text: []const u8, functions: []const []const u8, out: []Token) []Token {
    var count: usize = 0;
    var at: usize = 0;
    while (at < text.len and count < out.len) {
        const start = at;
        const char = text[at];
        var kind: TokenKind = .unknown;
        if (char == ' ' or char == '\t') {
            while (at < text.len and (text[at] == ' ' or text[at] == '\t')) at += 1;
            kind = .space;
        } else if (std.ascii.isDigit(char) or (char == '.' and at + 1 < text.len and std.ascii.isDigit(text[at + 1]))) {
            at = numberEnd(text, at);
            kind = .number;
        } else if (std.ascii.isAlphabetic(char) or char == '_') {
            at = nameEnd(text, at);
            var after = at;
            while (after < text.len and text[after] == ' ') after += 1;
            const called = after < text.len and text[after] == '(';
            kind = if (called and contains(functions, text[start..at])) .function else .name;
        } else if (char == '(') {
            at += 1;
            kind = .open;
        } else if (char == ')') {
            at += 1;
            kind = .close;
        } else if (char == ',') {
            at += 1;
            kind = .comma;
        } else if (operatorLength(text[at..])) |length| {
            at += length;
            kind = .operator;
        } else {
            at += std.unicode.utf8ByteSequenceLength(char) catch 1;
            at = @min(at, text.len);
        }
        out[count] = .{ .kind = kind, .start = start, .end = at };
        count += 1;
    }
    return out[0..count];
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, name)) return true;
    return false;
}

fn numberEnd(text: []const u8, from: usize) usize {
    var at = from;
    while (at < text.len) {
        const char = text[at];
        if (std.ascii.isDigit(char) or char == '.') {
            at += 1;
        } else if ((char == 'e' or char == 'E') and at + 1 < text.len and (std.ascii.isDigit(text[at + 1]) or text[at + 1] == '-' or text[at + 1] == '+')) {
            at += 2;
        } else break;
    }
    return at;
}

fn nameEnd(text: []const u8, from: usize) usize {
    var at = from;
    while (at < text.len and (std.ascii.isAlphanumeric(text[at]) or text[at] == '_' or
        (text[at] == '.' and at + 1 < text.len and (std.ascii.isAlphanumeric(text[at + 1]) or text[at + 1] == '_')))) at += 1;
    return at;
}

const operators = [_][]const u8{ "<=", ">=", "==", "!=", "≤", "≥", "≠", "<", ">", "+", "-", "*", "/", "^" };

fn operatorLength(rest: []const u8) ?usize {
    for (operators) |operator| if (std.mem.startsWith(u8, rest, operator)) return operator.len;
    return null;
}

/// um nó da árvore da conta
pub const Node = struct {
    pub const Kind = enum { number, name, call, operation, sign };
    kind: Kind,
    /// o número, o nome, a função ou o operador, como está no texto
    text: []const u8,
    /// os filhos, em `Reading.children[first .. first + count]`
    first: usize = 0,
    count: usize = 0,
};

pub const max_nodes = 160;

/// o que deu errado ao ler, e onde (o índice no texto)
pub const Fault = struct {
    at: usize,
    what: enum { unexpected, missing_close, missing_value, unknown_function, extra_text, too_long },

    /// a frase para a tela
    pub fn describe(fault: Fault) []const u8 {
        return switch (fault.what) {
            .unexpected => "aqui não pode vir isto",
            .missing_close => "falta fechar um parêntese",
            .missing_value => "falta um número ou um nome",
            .unknown_function => "função desconhecida",
            .extra_text => "sobra texto depois da conta",
            .too_long => "fórmula longa demais para mostrar",
        };
    }
};

/// a fórmula lida: a árvore (a raiz é `root`) ou o erro
pub const Reading = struct {
    nodes: [max_nodes]Node = undefined,
    node_count: usize = 0,
    children: [max_nodes]usize = undefined,
    child_count: usize = 0,
    root: usize = 0,
    fault: ?Fault = null,

    /// os filhos do nó `index`
    pub fn childrenOf(reading: *const Reading, index: usize) []const usize {
        const node = reading.nodes[index];
        return reading.children[node.first .. node.first + node.count];
    }

    /// a conta em passos, na ordem em que é feita: uma linha por operação ou função, e o resultado de um passo
    /// entra no seguinte como "[n]" (ex.: "1: b - 4.0", "2: max([1], 0)"). Um número ou nome sozinho não é passo
    pub fn writeSteps(reading: *const Reading, writer: *std.Io.Writer) std.Io.Writer.Error!usize {
        if (reading.fault != null or reading.node_count == 0) return 0;
        var numbers: [max_nodes]usize = @splat(0);
        var count: usize = 0;
        try reading.writeStep(writer, reading.root, &numbers, &count);
        if (count == 0) try writer.print("{s}\n", .{reading.nodes[reading.root].text});
        return count;
    }

    fn writeStep(reading: *const Reading, writer: *std.Io.Writer, index: usize, numbers: *[max_nodes]usize, count: *usize) std.Io.Writer.Error!void {
        const node = reading.nodes[index];
        if (node.kind == .number or node.kind == .name) return;
        const children = reading.childrenOf(index);
        for (children) |child| try reading.writeStep(writer, child, numbers, count);
        count.* += 1;
        numbers[index] = count.*;
        try writer.print("{d}: ", .{count.*});
        switch (node.kind) {
            .call => {
                try writer.print("{s}(", .{node.text});
                for (children, 0..) |child, k| {
                    if (k > 0) try writer.writeAll(", ");
                    try reading.writeOperand(writer, child, numbers);
                }
                try writer.writeAll(")");
            },
            .sign => {
                try writer.writeAll(node.text);
                try reading.writeOperand(writer, children[0], numbers);
            },
            .operation => {
                try reading.writeOperand(writer, children[0], numbers);
                try writer.print(" {s} ", .{node.text});
                try reading.writeOperand(writer, children[1], numbers);
            },
            .number, .name => unreachable,
        }
        try writer.writeAll("\n");
    }

    fn writeOperand(reading: *const Reading, writer: *std.Io.Writer, index: usize, numbers: *const [max_nodes]usize) std.Io.Writer.Error!void {
        const node = reading.nodes[index];
        if (node.kind == .number or node.kind == .name) return writer.writeAll(node.text);
        try writer.print("[{d}]", .{numbers[index]});
    }

    /// a conta com todos os parênteses de cada passo (a raiz sem parênteses por fora)
    pub fn writeGrouped(reading: *const Reading, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (reading.fault != null or reading.node_count == 0) return;
        try reading.writeNode(writer, reading.root, false);
    }

    fn writeNode(reading: *const Reading, writer: *std.Io.Writer, index: usize, wrap: bool) std.Io.Writer.Error!void {
        const node = reading.nodes[index];
        const children = reading.childrenOf(index);
        switch (node.kind) {
            .number, .name => try writer.writeAll(node.text),
            .call => {
                try writer.print("{s}(", .{node.text});
                for (children, 0..) |child, k| {
                    if (k > 0) try writer.writeAll(", ");
                    try reading.writeNode(writer, child, false);
                }
                try writer.writeAll(")");
            },
            .sign => {
                if (wrap) try writer.writeAll("(");
                try writer.writeAll(node.text);
                try reading.writeNode(writer, children[0], true);
                if (wrap) try writer.writeAll(")");
            },
            .operation => {
                if (wrap) try writer.writeAll("(");
                try reading.writeNode(writer, children[0], true);
                try writer.print(" {s} ", .{node.text});
                try reading.writeNode(writer, children[1], true);
                if (wrap) try writer.writeAll(")");
            },
        }
    }
};

/// lê `text`; `functions` são os nomes que podem ser chamados com "("
pub fn read(text: []const u8, functions: []const []const u8) Reading {
    var parser: Parser = .{ .text = text, .functions = functions, .reading = .{} };
    const root = parser.comparison() catch |failure| {
        if (parser.reading.fault == null) parser.reading.fault = .{ .at = parser.at, .what = if (failure == error.TooLong) .too_long else .unexpected };
        return parser.reading;
    };
    parser.skipSpace();
    if (parser.at < text.len) {
        parser.reading.fault = .{ .at = parser.at, .what = if (text[parser.at] == ')') .unexpected else .extra_text };
        return parser.reading;
    }
    parser.reading.root = root;
    return parser.reading;
}

const ParseError = error{ Bad, TooLong };

const Parser = struct {
    text: []const u8,
    functions: []const []const u8,
    at: usize = 0,
    reading: Reading,

    fn skipSpace(parser: *Parser) void {
        while (parser.at < parser.text.len and (parser.text[parser.at] == ' ' or parser.text[parser.at] == '\t')) parser.at += 1;
    }

    fn rest(parser: *Parser) []const u8 {
        parser.skipSpace();
        return parser.text[parser.at..];
    }

    fn fail(parser: *Parser, what: @FieldType(Fault, "what")) ParseError {
        if (parser.reading.fault == null) parser.reading.fault = .{ .at = parser.at, .what = what };
        return error.Bad;
    }

    fn node(parser: *Parser, kind: Node.Kind, text: []const u8, children: []const usize) ParseError!usize {
        const reading = &parser.reading;
        if (reading.node_count == max_nodes or reading.child_count + children.len > max_nodes) return error.TooLong;
        @memcpy(reading.children[reading.child_count..][0..children.len], children);
        reading.nodes[reading.node_count] = .{ .kind = kind, .text = text, .first = reading.child_count, .count = children.len };
        reading.child_count += children.len;
        reading.node_count += 1;
        return reading.node_count - 1;
    }

    fn comparison(parser: *Parser) ParseError!usize {
        const left = try parser.sum();
        const after = parser.rest();
        for (operators[0..9]) |operator| if (std.mem.startsWith(u8, after, operator)) {
            parser.at += operator.len;
            const right = try parser.sum();
            return parser.node(.operation, operator, &.{ left, right });
        };
        return left;
    }

    fn sum(parser: *Parser) ParseError!usize {
        var left = try parser.product();
        while (true) {
            const after = parser.rest();
            if (after.len == 0 or (after[0] != '+' and after[0] != '-')) return left;
            const operator = after[0..1];
            parser.at += 1;
            left = try parser.node(.operation, operator, &.{ left, try parser.product() });
        }
    }

    fn product(parser: *Parser) ParseError!usize {
        var left = try parser.signed();
        while (true) {
            const after = parser.rest();
            if (after.len == 0 or (after[0] != '*' and after[0] != '/')) return left;
            const operator = after[0..1];
            parser.at += 1;
            left = try parser.node(.operation, operator, &.{ left, try parser.signed() });
        }
    }

    fn signed(parser: *Parser) ParseError!usize {
        const after = parser.rest();
        if (after.len > 0 and (after[0] == '-' or after[0] == '+')) {
            const operator = after[0..1];
            parser.at += 1;
            return parser.node(.sign, operator, &.{try parser.signed()});
        }
        return parser.power();
    }

    fn power(parser: *Parser) ParseError!usize {
        const base = try parser.atom();
        const after = parser.rest();
        if (after.len > 0 and after[0] == '^') {
            parser.at += 1;
            return parser.node(.operation, "^", &.{ base, try parser.signed() });
        }
        return base;
    }

    fn atom(parser: *Parser) ParseError!usize {
        const after = parser.rest();
        if (after.len == 0) return parser.fail(.missing_value);
        const start = parser.at;
        const first = after[0];
        if (first == '(') {
            parser.at += 1;
            const inside = try parser.comparison();
            const close = parser.rest();
            if (close.len == 0 or close[0] != ')') return parser.fail(if (close.len == 0) .missing_close else .unexpected);
            parser.at += 1;
            return inside;
        }
        if (std.ascii.isDigit(first) or first == '.') {
            parser.at = numberEnd(parser.text, parser.at);
            _ = std.fmt.parseFloat(f64, parser.text[start..parser.at]) catch {
                parser.at = start;
                return parser.fail(.unexpected);
            };
            return parser.node(.number, parser.text[start..parser.at], &.{});
        }
        if (!(std.ascii.isAlphabetic(first) or first == '_')) return parser.fail(if (first == ')' or first == ',' or operatorLength(after) != null) .missing_value else .unexpected);
        parser.at = nameEnd(parser.text, parser.at);
        const name = parser.text[start..parser.at];
        const open = parser.rest();
        if (open.len == 0 or open[0] != '(') return parser.node(.name, name, &.{});
        if (!contains(parser.functions, name)) {
            parser.at = start;
            return parser.fail(.unknown_function);
        }
        parser.at += 1;
        var arguments: [16]usize = undefined;
        var count: usize = 0;
        while (true) {
            if (count == arguments.len) return error.TooLong;
            arguments[count] = try parser.comparison();
            count += 1;
            const next = parser.rest();
            if (next.len == 0) return parser.fail(.missing_close);
            parser.at += 1;
            if (next[0] == ')') break;
            if (next[0] != ',') {
                parser.at -= 1;
                return parser.fail(.unexpected);
            }
        }
        return parser.node(.call, name, arguments[0..count]);
    }
};

// ---------------------------------------------------------------------- testes

const test_functions = [_][]const u8{ "exp", "sin", "log", "max", "se" };

fn grouped(text: []const u8, buffer: []u8) ![]const u8 {
    const reading = read(text, &test_functions);
    if (reading.fault) |fault| return fault.describe();
    var writer = std.Io.Writer.fixed(buffer);
    try reading.writeGrouped(&writer);
    return writer.buffered();
}

test "a fórmula lida com os parênteses de cada passo" {
    var buffer: [256]u8 = undefined;
    try std.testing.expectEqualStrings("(exp(a) / 1000) + (100 * sin((10 * b) + log(c)))", try grouped("exp(a)/1000+100*sin(10*b+log(c))", &buffer));
    try std.testing.expectEqualStrings("-(x ^ 2)", try grouped("-x^2", &buffer));
    try std.testing.expectEqualStrings("(a - b) - c", try grouped("a - b - c", &buffer));
    try std.testing.expectEqualStrings("se(m > 2, 1, 0)", try grouped("se(m > 2, 1, 0)", &buffer));
    try std.testing.expectEqualStrings("plane.wing.span * 2.5e-1", try grouped("plane.wing.span*2.5e-1", &buffer));
}

test "a conta em passos" {
    var buffer: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    const reading = read("se(max(b - 4.0, 0) <= 0.05, 0, 20)", &test_functions);
    try std.testing.expectEqual(@as(usize, 4), try reading.writeSteps(&writer));
    try std.testing.expectEqualStrings("1: b - 4.0\n2: max([1], 0)\n3: [2] <= 0.05\n4: se([3], 0, 20)\n", writer.buffered());
}

test "os erros dizem o que falta e onde" {
    try std.testing.expectEqual(Fault{ .at = 6, .what = .missing_close }, read("exp(a ", &test_functions).fault.?);
    try std.testing.expectEqual(Fault{ .at = 3, .what = .missing_value }, read("a +", &test_functions).fault.?);
    try std.testing.expectEqual(Fault{ .at = 0, .what = .unknown_function }, read("foo(1)", &test_functions).fault.?);
    try std.testing.expectEqual(Fault{ .at = 2, .what = .extra_text }, read("a b", &test_functions).fault.?);
    try std.testing.expect(read("", &test_functions).fault != null);
}

test "as partes do texto para pintar" {
    var tokens: [32]Token = undefined;
    const found = tokenize("exp(mtow)+2*b", &test_functions, &tokens);
    const expected = [_]TokenKind{ .function, .open, .name, .close, .operator, .number, .operator, .name };
    try std.testing.expectEqual(expected.len, found.len);
    for (expected, found) |kind, token| try std.testing.expectEqual(kind, token.kind);
}
