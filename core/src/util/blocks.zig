//! Diagrama de blocos ligados, sem tela: o modelo que o editor de blocos da interface mostra e mexe. Serve para
//! qualquer biblioteca de blocos (a pontuação do aeroopt, o fluxo da otimização): quem usa diz quais tipos de
//! bloco existem (`Library`) e este arquivo cuida do resto: pôr e tirar blocos, ligar uma saída a uma entrada
//! (recusando ciclos), achar a ordem de cálculo, conferir o que falta ligar, gravar e abrir em JSON.
//!
//! Os blocos de conta escrevem a fórmula da saída a partir das entradas (`Kind.formulas`): `({0} + {1})`, com
//! `{0}` a entrada 0 e `{p:nome}` o parâmetro `nome`. `{e:nome}` é um parâmetro que já é uma fórmula: nele, os
//! nomes das entradas (`a`, `b`...) são trocados pelo que está ligado nelas. Assim um diagrama vira texto de conta,
//! que o compilador de expressões de quem usa (por exemplo `aeroopt/scoring.zig`) entende.
const std = @import("std");

/// um parâmetro de um tipo de bloco (o valor sempre é guardado como texto)
pub const ParamDef = struct {
    name: []const u8,
    label: []const u8,
    kind: Type = .number,
    default: []const u8 = "",
    /// as opções, quando `kind` é `.choice`
    choices: []const []const u8 = &.{},

    /// `hidden`: guardado e usado nas fórmulas, mas a tela não mostra (quem usa preenche)
    pub const Type = enum { number, text, choice, expression, path, hidden };
};

/// um tipo de bloco: o que entra, o que sai, os parâmetros e as fórmulas das saídas
pub const Kind = struct {
    id: []const u8,
    label: []const u8,
    /// a gaveta da paleta onde o bloco aparece
    group: []const u8 = "",
    inputs: []const []const u8 = &.{},
    outputs: []const []const u8 = &.{"y"},
    params: []const ParamDef = &.{},
    /// uma por saída; vazio quando o bloco não é de conta
    formulas: []const []const u8 = &.{},
    /// pode ficar com entradas soltas (ex.: um bloco de etapa opcional)
    optional_inputs: bool = false,
    /// a força da operação da fórmula, para pôr parênteses só onde precisa: 0 = desconhecida (a saída vai sempre entre
    /// parênteses), 1 comparação, 2 soma, 3 produto, 4 sinal, 5 potência, 255 = um nome ou uma chamada `f(...)` (o que
    /// entra nela já está separado pelos parênteses da chamada)
    precedence: u8 = 0,

    /// o índice do parâmetro `name`
    pub fn param(kind: *const Kind, name: []const u8) ?usize {
        for (kind.params, 0..) |definition, k| if (std.mem.eql(u8, definition.name, name)) return k;
        return null;
    }
};

/// os tipos de bloco que um editor oferece
pub const Library = struct {
    kinds: []const Kind,

    /// o tipo com esse id
    pub fn find(library: *const Library, id: []const u8) ?usize {
        for (library.kinds, 0..) |kind, k| if (std.mem.eql(u8, kind.id, id)) return k;
        return null;
    }
};

pub const Node = struct {
    kind: usize,
    x: f32,
    y: f32,
    /// um texto por parâmetro do tipo
    params: [][]const u8,
};

/// a saída `from_port` do bloco `from` ligada na entrada `to_port` do bloco `to`
pub const Link = struct { from: u32, from_port: u8, to: u32, to_port: u8 };

pub const Error = error{ UnknownKind, BadPort, Cycle, Unconnected, BadFile, OutOfMemory, WriteFailed };

/// o que está errado no diagrama (para a tela marcar o bloco)
pub const Problem = struct {
    node: u32,
    port: u8 = 0,
    what: enum { unconnected, cycle },
};

pub const Graph = struct {
    arena: std.heap.ArenaAllocator,
    library: *const Library,
    nodes: std.ArrayList(Node) = .empty,
    links: std.ArrayList(Link) = .empty,

    /// diagrama vazio (os textos ficam numa arena própria até o `deinit`)
    pub fn init(gpa: std.mem.Allocator, library: *const Library) Graph {
        return .{ .arena = .init(gpa), .library = library };
    }

    pub fn deinit(graph: *Graph) void {
        graph.arena.deinit();
    }

    fn memory(graph: *Graph) std.mem.Allocator {
        return graph.arena.allocator();
    }

    /// o tipo do bloco `node`
    pub fn kindOf(graph: *const Graph, node: u32) *const Kind {
        return &graph.library.kinds[graph.nodes.items[node].kind];
    }

    /// põe um bloco do tipo `id` em (x, y), com os parâmetros padrão; devolve o índice dele
    pub fn add(graph: *Graph, id: []const u8, x: f32, y: f32) Error!u32 {
        const kind_index = graph.library.find(id) orelse return error.UnknownKind;
        const kind = &graph.library.kinds[kind_index];
        const params = try graph.memory().alloc([]const u8, kind.params.len);
        for (kind.params, params) |definition, *value| value.* = definition.default;
        try graph.nodes.append(graph.memory(), .{ .kind = kind_index, .x = x, .y = y, .params = params });
        return @intCast(graph.nodes.items.len - 1);
    }

    /// troca o texto do parâmetro `name` do bloco `node`
    pub fn setParam(graph: *Graph, node: u32, name: []const u8, value: []const u8) Error!void {
        const k = graph.kindOf(node).param(name) orelse return error.BadPort;
        graph.nodes.items[node].params[k] = try graph.memory().dupe(u8, value);
    }

    /// o texto do parâmetro `name` do bloco `node`
    pub fn getParam(graph: *const Graph, node: u32, name: []const u8) ?[]const u8 {
        const k = graph.kindOf(node).param(name) orelse return null;
        return graph.nodes.items[node].params[k];
    }

    /// tira o bloco e as ligações dele; os blocos depois dele descem um índice
    pub fn remove(graph: *Graph, node: u32) void {
        var k: usize = 0;
        while (k < graph.links.items.len) {
            const link = graph.links.items[k];
            if (link.from == node or link.to == node) {
                _ = graph.links.orderedRemove(k);
                continue;
            }
            if (link.from > node) graph.links.items[k].from -= 1;
            if (link.to > node) graph.links.items[k].to -= 1;
            k += 1;
        }
        _ = graph.nodes.orderedRemove(node);
    }

    /// o que está ligado na entrada `port` do bloco `node`
    pub fn source(graph: *const Graph, node: u32, port: u8) ?Link {
        for (graph.links.items) |link| if (link.to == node and link.to_port == port) return link;
        return null;
    }

    /// verdadeiro se, seguindo as ligações a partir de `start`, se chega em `target`
    fn reaches(graph: *const Graph, start: u32, target: u32) bool {
        if (start == target) return true;
        for (graph.links.items) |link| if (link.from == start and graph.reaches(link.to, target)) return true;
        return false;
    }

    /// liga a saída `from_port` de `from` na entrada `to_port` de `to`; o que estava nessa entrada sai.
    /// Recusa a ligação que fecharia um ciclo
    pub fn connect(graph: *Graph, from: u32, from_port: u8, to: u32, to_port: u8) Error!void {
        if (from >= graph.nodes.items.len or to >= graph.nodes.items.len) return error.BadPort;
        if (from_port >= graph.kindOf(from).outputs.len or to_port >= graph.kindOf(to).inputs.len) return error.BadPort;
        if (graph.reaches(to, from)) return error.Cycle;
        graph.disconnect(to, to_port);
        try graph.links.append(graph.memory(), .{ .from = from, .from_port = from_port, .to = to, .to_port = to_port });
    }

    /// solta a entrada `port` do bloco `node`
    pub fn disconnect(graph: *Graph, node: u32, port: u8) void {
        for (graph.links.items, 0..) |link, k| if (link.to == node and link.to_port == port) {
            _ = graph.links.orderedRemove(k);
            return;
        };
    }

    /// a ordem de cálculo: cada bloco depois de todos os que alimentam ele. `out` tem de caber todos os blocos
    pub fn order(graph: *const Graph, out: []u32) Error![]u32 {
        var count: usize = 0;
        const placed = try graph.arena.child_allocator.alloc(bool, graph.nodes.items.len);
        defer graph.arena.child_allocator.free(placed);
        @memset(placed, false);
        while (count < graph.nodes.items.len) {
            var progress = false;
            for (0..graph.nodes.items.len) |node| {
                if (placed[node]) continue;
                const ready = for (graph.links.items) |link| {
                    if (link.to == node and !placed[link.from]) break false;
                } else true;
                if (!ready) continue;
                placed[node] = true;
                out[count] = @intCast(node);
                count += 1;
                progress = true;
            }
            if (!progress) return error.Cycle;
        }
        return out[0..count];
    }

    /// o primeiro problema do diagrama (entrada solta), ou null se dá para calcular
    pub fn check(graph: *const Graph) ?Problem {
        for (graph.nodes.items, 0..) |node, index| {
            const kind = &graph.library.kinds[node.kind];
            if (kind.optional_inputs) continue;
            for (0..kind.inputs.len) |port| {
                if (graph.source(@intCast(index), @intCast(port)) == null) return .{ .node = @intCast(index), .port = @intCast(port), .what = .unconnected };
            }
        }
        return null;
    }

    /// a fórmula, em texto, da saída `port` do bloco `node` (a conta de tudo o que chega nele)
    pub fn formula(graph: *const Graph, writer: *std.Io.Writer, node: u32, port: u8) Error!void {
        const kind = graph.kindOf(node);
        if (port >= kind.formulas.len) return error.BadPort;
        const template = kind.formulas[port];
        var k: usize = 0;
        while (k < template.len) {
            if (template[k] != '{') {
                try writer.writeByte(template[k]);
                k += 1;
                continue;
            }
            const end = std.mem.indexOfScalarPos(u8, template, k, '}') orelse return error.BadFile;
            const key = template[k + 1 .. end];
            k = end + 1;
            if (std.fmt.parseInt(u8, key, 10)) |input| {
                try graph.inputFormula(writer, node, input, wrapRule(kind, input));
            } else |_| if (key.len > 2 and key[1] == ':') {
                const value = graph.getParam(node, key[2..]) orelse return error.BadPort;
                if (key[0] == 'e') try graph.expression(writer, node, value) else try writer.writeAll(value);
            } else return error.BadFile;
        }
    }

    /// a regra dos parênteses de uma entrada: a força mínima que ela pode ter sem parênteses (0: nunca precisa)
    fn wrapRule(kind: *const Kind, input: u8) u8 {
        return switch (kind.precedence) {
            255 => 0,
            0 => 255,
            // à direita de − e /, e à esquerda de ^, a mesma força também precisa (a − (b − c), (a ^ b) ^ c)
            else => |own| if ((own == 5 and input == 0) or (own != 5 and input > 0)) own + 1 else own,
        };
    }

    fn inputFormula(graph: *const Graph, writer: *std.Io.Writer, node: u32, input: u8, minimum: u8) Error!void {
        const link = graph.source(node, input) orelse return error.Unconnected;
        if (minimum == 0 or graph.kindOf(link.from).precedence >= minimum and graph.kindOf(link.from).precedence != 0) {
            return graph.formula(writer, link.from, link.from_port);
        }
        // um nome ou um número sozinho vai sem parênteses (a fórmula fica legível); o resto vai entre parênteses
        var buffer: [4096]u8 = undefined;
        var inner = std.Io.Writer.fixed(&buffer);
        if (graph.formula(&inner, link.from, link.from_port)) {
            const text = inner.buffered();
            if (isAtom(text)) return writer.writeAll(text);
            try writer.writeByte('(');
            try writer.writeAll(text);
            return writer.writeByte(')');
        } else |failure| if (failure != error.WriteFailed) return failure;
        try writer.writeByte('(');
        try graph.formula(writer, link.from, link.from_port);
        try writer.writeByte(')');
    }

    /// escreve `text`, trocando cada nome de entrada do bloco pela fórmula ligada nela
    fn expression(graph: *const Graph, writer: *std.Io.Writer, node: u32, text: []const u8) Error!void {
        const inputs = graph.kindOf(node).inputs;
        var k: usize = 0;
        while (k < text.len) {
            if (!isNameStart(text[k])) {
                try writer.writeByte(text[k]);
                k += 1;
                continue;
            }
            var end = k;
            while (end < text.len and (isNameStart(text[end]) or std.ascii.isDigit(text[end]) or text[end] == '.')) end += 1;
            const name = text[k..end];
            const input: ?usize = for (inputs, 0..) |input_name, port| {
                if (std.mem.eql(u8, input_name, name)) break port;
            } else null;
            if (input) |port| try graph.inputFormula(writer, node, @intCast(port), 255) else try writer.writeAll(name);
            k = end;
        }
    }

    /// grava o diagrama em JSON: os blocos (tipo, posição, parâmetros pelo nome) e as ligações
    pub fn save(graph: *const Graph, writer: *std.Io.Writer) Error!void {
        var json: std.json.Stringify = .{ .writer = writer, .options = .{ .whitespace = .indent_2 } };
        json.beginObject() catch return error.WriteFailed;
        json.objectField("blocos") catch return error.WriteFailed;
        json.beginArray() catch return error.WriteFailed;
        for (graph.nodes.items) |node| {
            const kind = &graph.library.kinds[node.kind];
            json.beginObject() catch return error.WriteFailed;
            json.objectField("tipo") catch return error.WriteFailed;
            json.write(kind.id) catch return error.WriteFailed;
            json.objectField("x") catch return error.WriteFailed;
            json.write(node.x) catch return error.WriteFailed;
            json.objectField("y") catch return error.WriteFailed;
            json.write(node.y) catch return error.WriteFailed;
            json.objectField("parametros") catch return error.WriteFailed;
            json.beginObject() catch return error.WriteFailed;
            for (kind.params, node.params) |definition, value| {
                json.objectField(definition.name) catch return error.WriteFailed;
                json.write(value) catch return error.WriteFailed;
            }
            json.endObject() catch return error.WriteFailed;
            json.endObject() catch return error.WriteFailed;
        }
        json.endArray() catch return error.WriteFailed;
        json.objectField("ligacoes") catch return error.WriteFailed;
        json.beginArray() catch return error.WriteFailed;
        for (graph.links.items) |link| {
            json.write([4]u32{ link.from, link.from_port, link.to, link.to_port }) catch return error.WriteFailed;
        }
        json.endArray() catch return error.WriteFailed;
        json.endObject() catch return error.WriteFailed;
    }

    /// abre um diagrama gravado por `save` (parâmetro que o tipo não tem mais é ignorado; o que falta fica no padrão)
    pub fn load(gpa: std.mem.Allocator, library: *const Library, text: []const u8) Error!Graph {
        var graph = Graph.init(gpa, library);
        errdefer graph.deinit();
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, graph.memory(), text, .{}) catch return error.BadFile;
        if (parsed != .object) return error.BadFile;
        const nodes = parsed.object.get("blocos") orelse return error.BadFile;
        if (nodes != .array) return error.BadFile;
        for (nodes.array.items) |item| {
            if (item != .object) return error.BadFile;
            const id = item.object.get("tipo") orelse return error.BadFile;
            if (id != .string) return error.BadFile;
            const node = try graph.add(id.string, number(item.object.get("x")), number(item.object.get("y")));
            if (item.object.get("parametros")) |params| if (params == .object) {
                var entries = params.object.iterator();
                while (entries.next()) |entry| if (entry.value_ptr.* == .string) {
                    graph.setParam(node, entry.key_ptr.*, entry.value_ptr.string) catch {};
                };
            };
        }
        if (parsed.object.get("ligacoes")) |links| if (links == .array) for (links.array.items) |item| {
            if (item != .array or item.array.items.len != 4) return error.BadFile;
            var parts: [4]u32 = undefined;
            for (item.array.items, &parts) |part, *out| out.* = if (part == .integer and part.integer >= 0) @intCast(part.integer) else return error.BadFile;
            try graph.connect(parts[0], @intCast(parts[1]), parts[2], @intCast(parts[3]));
        };
        return graph;
    }
};

/// um nome (com pontos) ou um número sem sinal
fn isAtom(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |char| if (!(std.ascii.isAlphanumeric(char) or char == '_' or char == '.')) return false;
    return true;
}

fn isNameStart(char: u8) bool {
    return std.ascii.isAlphabetic(char) or char == '_';
}

fn number(value: ?std.json.Value) f32 {
    const json_value = value orelse return 0;
    return switch (json_value) {
        .integer => |integer| @floatFromInt(integer),
        .float => |float| @floatCast(float),
        else => 0,
    };
}

const test_library = Library{ .kinds = &.{
    .{ .id = "constante", .label = "Constante", .params = &.{.{ .name = "valor", .label = "valor", .default = "1" }}, .formulas = &.{"{p:valor}"} },
    .{ .id = "soma", .label = "Soma", .inputs = &.{ "a", "b" }, .formulas = &.{"{0} + {1}"} },
    .{ .id = "seno", .label = "Seno", .inputs = &.{"a"}, .formulas = &.{"sin({0})"} },
    .{ .id = "formula", .label = "Fórmula", .inputs = &.{ "a", "b" }, .params = &.{.{ .name = "texto", .label = "fórmula", .kind = .expression, .default = "a * b" }}, .formulas = &.{"{e:texto}"} },
    .{ .id = "nota", .label = "Nota", .inputs = &.{"a"}, .outputs = &.{} },
} };

fn formulaText(graph: *const Graph, node: u32, buffer: []u8) ![]const u8 {
    var writer = std.Io.Writer.fixed(buffer);
    try graph.formula(&writer, node, 0);
    return writer.buffered();
}

test "liga, escreve a fórmula, acha a ordem e recusa ciclo" {
    var graph = Graph.init(std.testing.allocator, &test_library);
    defer graph.deinit();
    const raio = try graph.add("constante", 0, 0);
    try graph.setParam(raio, "valor", "2");
    const meio = try graph.add("constante", 0, 50);
    try graph.setParam(meio, "valor", "0.5");
    const soma = try graph.add("soma", 100, 0);
    const seno = try graph.add("seno", 200, 0);
    const formula_node = try graph.add("formula", 300, 0);
    try graph.setParam(formula_node, "texto", "4/3*pi*a^3 + b");
    const nota = try graph.add("nota", 400, 0);
    try std.testing.expectEqual(Problem{ .node = soma, .port = 0, .what = .unconnected }, graph.check().?);
    try graph.connect(raio, 0, soma, 0);
    try graph.connect(meio, 0, soma, 1);
    try graph.connect(soma, 0, seno, 0);
    try graph.connect(raio, 0, formula_node, 0);
    try graph.connect(seno, 0, formula_node, 1);
    try graph.connect(formula_node, 0, nota, 0);
    try std.testing.expect(graph.check() == null);
    var buffer: [256]u8 = undefined;
    try std.testing.expectEqualStrings("4/3*pi*2^3 + (sin((2 + 0.5)))", try formulaText(&graph, formula_node, &buffer));
    // ligar a saída da fórmula de volta na soma fecharia um ciclo
    try std.testing.expectError(error.Cycle, graph.connect(formula_node, 0, soma, 0));
    var order_buffer: [8]u32 = undefined;
    const sequence = try graph.order(&order_buffer);
    try std.testing.expectEqual(@as(usize, 6), sequence.len);
    try std.testing.expectEqual(nota, sequence[5]);
    // tirar o seno solta a entrada b da fórmula e renumera
    graph.remove(seno);
    try std.testing.expectEqual(Problem{ .node = formula_node - 1, .port = 1, .what = .unconnected }, graph.check().?);
}

test "grava e abre o mesmo diagrama" {
    var graph = Graph.init(std.testing.allocator, &test_library);
    defer graph.deinit();
    const a = try graph.add("constante", 10, 20);
    try graph.setParam(a, "valor", "3");
    const s = try graph.add("seno", 40, 20);
    try graph.connect(a, 0, s, 0);
    var buffer: [1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try graph.save(&writer);
    var back = try Graph.load(std.testing.allocator, &test_library, writer.buffered());
    defer back.deinit();
    try std.testing.expectEqual(@as(usize, 2), back.nodes.items.len);
    try std.testing.expectEqual(@as(f32, 20), back.nodes.items[0].y);
    var text: [64]u8 = undefined;
    try std.testing.expectEqualStrings("sin(3)", try formulaText(&back, 1, &text));
    try std.testing.expectError(error.BadFile, Graph.load(std.testing.allocator, &test_library, "{\"blocos\": 3}"));
    try std.testing.expectError(error.UnknownKind, Graph.load(std.testing.allocator, &test_library, "{\"blocos\": [{\"tipo\": \"nada\"}]}"));
}
