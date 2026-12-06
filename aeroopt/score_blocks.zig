//! A pontuação em blocos: a biblioteca de blocos da nota (grandezas e qualquer número do avião, números, contas,
//! funções, lógica, fórmula livre, termos, faixas, condições de voo válido e a nota) e a tradução entre o diagrama
//! (`core.blocks.Graph`) e o arquivo de pontuação (.toml) que `scoring.zig` compila. O diagrama é gravado ao lado do
//! .toml (`<nome>.blocos.json`), com as posições, para abrir de novo igual; um .toml sem diagrama abre como blocos
//! de fórmula ligados aos termos (`fromToml`).
const std = @import("std");
const core = @import("aerosim");
const scoring = @import("scoring.zig");

const blocks = core.blocks;
const Graph = blocks.Graph;

const quantity_names = blk: {
    const fields = @typeInfo(scoring.Quantity).@"enum".fields;
    var names: [fields.len][]const u8 = undefined;
    for (fields, 0..) |field, k| names[k] = field.name;
    const frozen = names;
    break :blk frozen;
};

fn unary(comptime id: []const u8, comptime label: []const u8, comptime function: []const u8) blocks.Kind {
    return .{ .id = id, .label = label, .group = "Funções", .inputs = &.{"x"}, .formulas = &.{function ++ "({0})"} };
}

fn binary(comptime id: []const u8, comptime label: []const u8, comptime formula: []const u8) blocks.Kind {
    return .{ .id = id, .label = label, .group = "Contas", .inputs = &.{ "a", "b" }, .formulas = &.{formula} };
}

/// os blocos da pontuação
pub const library = blocks.Library{ .kinds = &.{
    .{ .id = "grandeza", .label = "Grandeza", .group = "Avião", .params = &.{.{ .name = "nome", .label = "grandeza do avaliador", .kind = .choice, .default = "mtow", .choices = &quantity_names }}, .formulas = &.{"{p:nome}"} },
    .{ .id = "valor", .label = "Valor do avião", .group = "Avião", .params = &.{.{ .name = "caminho", .label = "caminho no avião montado", .kind = .path, .default = "stall_speed" }}, .formulas = &.{"{p:caminho}"} },
    .{ .id = "constante", .label = "Constante", .group = "Números", .params = &.{.{ .name = "valor", .label = "valor", .default = "1" }}, .formulas = &.{"{p:valor}"} },
    .{ .id = "pi", .label = "π", .group = "Números", .formulas = &.{"pi"} },
    .{ .id = "euler", .label = "e", .group = "Números", .formulas = &.{"e"} },
    binary("soma", "Soma", "{0} + {1}"),
    binary("subtracao", "Subtração", "{0} - {1}"),
    binary("produto", "Produto", "{0} * {1}"),
    binary("divisao", "Divisão", "{0} / {1}"),
    binary("potencia", "Potência", "{0} ^ {1}"),
    binary("minimo", "Mínimo", "min({0}, {1})"),
    binary("maximo", "Máximo", "max({0}, {1})"),
    .{ .id = "negativo", .label = "Negativo", .group = "Contas", .inputs = &.{"x"}, .formulas = &.{"-{0}"} },
    unary("modulo", "Módulo", "abs"),
    unary("exp", "Exponencial", "exp"),
    unary("ln", "Logaritmo natural", "ln"),
    unary("log10", "Logaritmo decimal", "log10"),
    unary("raiz", "Raiz quadrada", "raiz"),
    unary("seno", "Seno", "sen"),
    unary("cosseno", "Cosseno", "cos"),
    unary("tangente", "Tangente", "tan"),
    unary("arcoseno", "Arco seno", "asin"),
    unary("arcocosseno", "Arco cosseno", "acos"),
    unary("arcotangente", "Arco tangente", "atan"),
    .{ .id = "atan2", .label = "Arco tangente (y, x)", .group = "Funções", .inputs = &.{ "y", "x" }, .formulas = &.{"atan2({0}, {1})"} },
    unary("piso", "Arredondar para baixo", "floor"),
    unary("teto", "Arredondar para cima", "ceil"),
    .{ .id = "comparacao", .label = "Comparação", .group = "Lógica", .inputs = &.{ "a", "b" }, .params = &.{.{ .name = "op", .label = "a ? b (dá 1 ou 0)", .kind = .choice, .default = "<=", .choices = &.{ "<", "<=", ">", ">=", "==", "!=" } }}, .formulas = &.{"{0} {p:op} {1}"} },
    .{ .id = "se", .label = "Se … então … senão", .group = "Lógica", .inputs = &.{ "se", "então", "senão" }, .formulas = &.{"se({0}, {1}, {2})"} },
    .{ .id = "formula", .label = "Fórmula", .group = "Fórmula", .inputs = &.{ "x1", "x2", "x3", "x4" }, .optional_inputs = true, .params = &.{.{ .name = "texto", .label = "fórmula (x1 a x4 são as entradas; vale qualquer nome de entrada ou termo)", .kind = .expression, .default = "x1 + x2" }}, .formulas = &.{"{e:texto}"} },
    .{ .id = "termo", .label = "Termo", .group = "Pontuação", .inputs = &.{"valor"}, .params = &.{.{ .name = "nome", .label = "nome do termo (vira uma variável)", .kind = .text, .default = "termo" }}, .formulas = &.{"{p:nome}"} },
    .{ .id = "faixas", .label = "Faixas", .group = "Pontuação", .inputs = &.{"x"}, .params = &.{
        .{ .name = "limites", .label = "limites (x até cada um; separados por ;)", .default = "1; 4; 8" },
        .{ .name = "valores", .label = "valores de cada faixa (separados por ;)", .default = "250; 170; 110" },
        .{ .name = "fora", .label = "valor acima do último limite", .default = "0" },
        .{ .name = "conta", .label = "", .kind = .hidden, .default = "0" },
    }, .formulas = &.{"{e:conta}"} },
    .{ .id = "condicao", .label = "Condição de voo válido", .group = "Pontuação", .inputs = &.{"valor"}, .outputs = &.{}, .params = &.{
        .{ .name = "op", .label = "o valor tem de ser", .kind = .choice, .default = "<=", .choices = &.{ "<=", ">=", "=" } },
        .{ .name = "limite", .label = "limite", .default = "0" },
        .{ .name = "fonte", .label = "regra (de onde vem)", .kind = .text, .default = "" },
    } },
    .{ .id = "nota", .label = "Nota", .group = "Pontuação", .inputs = &.{"nota"}, .outputs = &.{} },
} };

pub const Error = error{ NoScore, TwoScores, BadName, BadTier, OutOfMemory, WriteFailed } || blocks.Error;

fn isNode(graph: *const Graph, node: usize, id: []const u8) bool {
    return std.mem.eql(u8, graph.library.kinds[graph.nodes.items[node].kind].id, id);
}

fn numbers(memory: std.mem.Allocator, text: []const u8) ![]f64 {
    var out: std.ArrayList(f64) = .empty;
    var parts = std.mem.tokenizeAny(u8, text, "; \t");
    while (parts.next()) |part| {
        const dotted = try memory.dupe(u8, part);
        std.mem.replaceScalar(u8, dotted, ',', '.');
        try out.append(memory, std.fmt.parseFloat(f64, dotted) catch return error.BadTier);
    }
    return out.items;
}

/// refaz a conta escondida das faixas: `se(x <= l1, v1, se(x <= l2, v2, fora))` (NaN cai no `fora`, como no .toml)
pub fn refresh(graph: *Graph, memory: std.mem.Allocator) Error!void {
    for (0..graph.nodes.items.len) |node| {
        if (!isNode(graph, node, "faixas")) continue;
        const limits = try numbers(memory, graph.getParam(@intCast(node), "limites") orelse "");
        const values = try numbers(memory, graph.getParam(@intCast(node), "valores") orelse "");
        const outside = try numbers(memory, graph.getParam(@intCast(node), "fora") orelse "0");
        if (limits.len != values.len or limits.len == 0 or outside.len != 1) return error.BadTier;
        var text: std.Io.Writer.Allocating = .init(memory);
        for (limits, values) |limit, value| try text.writer.print("se(x <= {d}, {d}, ", .{ limit, value });
        try text.writer.print("{d}", .{outside[0]});
        for (limits) |_| try text.writer.writeByte(')');
        try graph.setParam(@intCast(node), "conta", text.written());
    }
}

fn numberText(memory: std.mem.Allocator, value: std.json.Value) ![]const u8 {
    return switch (value) {
        .float => |x| std.fmt.allocPrint(memory, "{d}", .{x}),
        .integer => |x| std.fmt.allocPrint(memory, "{d}", .{x}),
        .string => |x| x,
        else => "0",
    };
}

fn validName(name: []const u8) bool {
    if (name.len == 0 or !(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
    for (name) |char| if (!(std.ascii.isAlphanumeric(char) or char == '_')) return false;
    return !std.mem.eql(u8, name, "pi") and !std.mem.eql(u8, name, "e") and !std.mem.eql(u8, name, "nota");
}

fn formulaOf(memory: std.mem.Allocator, graph: *const Graph, node: u32, port: u8) Error![]const u8 {
    var text: std.Io.Writer.Allocating = .init(memory);
    try graph.formula(&text.writer, node, port);
    return text.written();
}

fn inputOf(memory: std.mem.Allocator, graph: *const Graph, node: u32) Error![]const u8 {
    const link = graph.source(node, 0) orelse return error.Unconnected;
    return formulaOf(memory, graph, link.from, link.from_port);
}

/// as entradas do diagrama (grandezas e caminhos, sem repetir), na ordem dos blocos
fn inputNames(memory: std.mem.Allocator, graph: *const Graph) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (graph.nodes.items, 0..) |node, index| {
        const id = graph.library.kinds[node.kind].id;
        const name = if (std.mem.eql(u8, id, "grandeza")) node.params[0] else if (std.mem.eql(u8, id, "valor")) node.params[0] else continue;
        _ = index;
        const known = for (names.items) |old| {
            if (std.mem.eql(u8, old, name)) break true;
        } else false;
        if (!known and name.len > 0) try names.append(memory, name);
    }
    return names.items;
}

fn writeInputs(out: *std.Io.Writer, names: []const []const u8) !void {
    try out.writeAll("entradas = [");
    for (names, 0..) |name, k| try out.print("{s}\"{s}\"", .{ if (k > 0) ", " else "", name });
    try out.writeAll("]\n");
}

/// os termos em ordem de cálculo (cada um depois dos que ele usa)
fn writeTerms(memory: std.mem.Allocator, out: *std.Io.Writer, graph: *const Graph, strict: bool) Error!void {
    const order_buffer = try memory.alloc(u32, graph.nodes.items.len);
    const sequence = try graph.order(order_buffer);
    var any = false;
    var seen: std.ArrayList([]const u8) = .empty;
    try seen.appendSlice(memory, try inputNames(memory, graph)); // um termo não pode ter o nome de uma entrada
    for (sequence) |node| {
        if (!isNode(graph, node, "termo")) continue;
        const name = graph.getParam(node, "nome") orelse "";
        if (!validName(name)) {
            if (strict) return error.BadName;
            continue;
        }
        for (seen.items) |old| if (std.mem.eql(u8, old, name)) return error.BadName;
        const formula = inputOf(memory, graph, node) catch |failure| {
            if (strict) return failure;
            continue;
        };
        try seen.append(memory, name);
        if (!any) try out.writeAll("\n[termos]\n");
        any = true;
        try out.print("{s} = \"{s}\"\n", .{ name, formula });
    }
}

/// o arquivo de pontuação (.toml) do diagrama; recusa nota faltando ou repetida, termo sem nome e bloco solto
pub fn toToml(memory: std.mem.Allocator, graph: *Graph, name: []const u8) Error![]u8 {
    try refresh(graph, memory);
    var score: ?u32 = null;
    for (0..graph.nodes.items.len) |node| if (isNode(graph, node, "nota")) {
        if (score != null) return error.TwoScores;
        score = @intCast(node);
    };
    const score_node = score orelse return error.NoScore;
    if (graph.check() != null) return error.Unconnected;
    var text: std.Io.Writer.Allocating = .init(memory);
    const out = &text.writer;
    try out.print("# feito no editor de blocos (o diagrama fica no .blocos.json ao lado)\nnome = \"{s}\"\n", .{name});
    try writeInputs(out, try inputNames(memory, graph));
    try writeTerms(memory, out, graph, true);
    try out.print("\n[nota]\nexpressao = \"{s}\"\n", .{try inputOf(memory, graph, score_node)});
    for (0..graph.nodes.items.len) |node| {
        if (!isNode(graph, node, "condicao")) continue;
        const id: u32 = @intCast(node);
        try out.print("\n[[validade]]\nexpressao = \"{s}\"\nop = \"{s}\"\nvalor = {s}\nfonte = \"{s}\"\n", .{
            try inputOf(memory, graph, id), graph.getParam(id, "op").?, graph.getParam(id, "limite").?, graph.getParam(id, "fonte").?,
        });
    }
    return text.toOwnedSlice();
}

/// o valor de cada bloco para um avião de amostra (NaN onde não dá para calcular): monta um .toml com os termos que
/// já fecham e a saída do bloco como nota
pub fn blockValues(memory: std.mem.Allocator, graph: *Graph, quantities: std.EnumArray(scoring.Quantity, f64), lookup: anytype, out: []f64) void {
    @memset(out, std.math.nan(f64));
    refresh(graph, memory) catch {};
    const names = inputNames(memory, graph) catch return;
    if (names.len == 0) return;
    var head: std.Io.Writer.Allocating = .init(memory);
    writeInputs(&head.writer, names) catch return;
    writeTerms(memory, &head.writer, graph, false) catch return;
    for (0..@min(graph.nodes.items.len, out.len)) |node| {
        const id: u32 = @intCast(node);
        const kind = graph.kindOf(id);
        const formula = if (kind.formulas.len > 0) formulaOf(memory, graph, id, 0) catch continue else inputOf(memory, graph, id) catch continue;
        const text = std.fmt.allocPrint(memory, "{s}\n[nota]\nexpressao = \"{s}\"\n", .{ head.written(), formula }) catch continue;
        const compiled = scoring.compile(memory, text) catch continue;
        const path_values = memory.alloc(f64, compiled.path_names.len) catch continue;
        for (compiled.path_names, path_values) |path, *value| value.* = lookup.value(path);
        out[node] = compiled.evaluate(quantities, path_values).score;
    }
}

/// um .toml de pontuação aberto como blocos: cada entrada, constante, faixa, termo, a nota e cada condição viram
/// blocos ligados (as contas ficam em blocos de fórmula, com os nomes dos termos)
pub fn fromToml(gpa: std.mem.Allocator, memory: std.mem.Allocator, text: []const u8) !Graph {
    const tree = try scoring.parseToml(memory, text);
    const root = tree.object;
    var graph = Graph.init(gpa, &library);
    errdefer graph.deinit();
    var row: f32 = 0;
    if (root.get("entradas")) |entries| if (entries == .array) for (entries.array.items) |entry| {
        if (entry != .string) continue;
        const node = try graph.add(if (scoring.Quantity.named(entry.string) != null) "grandeza" else "valor", 0, row * 100);
        try graph.setParam(node, if (scoring.Quantity.named(entry.string) != null) "nome" else "caminho", entry.string);
        row += 1;
    };
    row = 0;
    const formula_x: f32 = 260;
    const term_x: f32 = 520; // as faixas empurram o termo para term_x + 260
    if (root.get("constantes")) |constants| if (constants == .object) {
        var it = constants.object.iterator();
        while (it.next()) |entry| {
            const constant = try graph.add("constante", formula_x, row * 100);
            try graph.setParam(constant, "valor", try numberText(memory, entry.value_ptr.*));
            const term = try graph.add("termo", term_x, row * 100);
            try graph.setParam(term, "nome", entry.key_ptr.*);
            try graph.connect(constant, 0, term, 0);
            row += 1;
        }
    };
    if (root.get("faixas")) |tiers| if (tiers == .object) {
        var it = tiers.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .object) continue;
            const tier = entry.value_ptr.object;
            const source = try graph.add("formula", formula_x, row * 100);
            try graph.setParam(source, "texto", if (tier.get("grandeza")) |value| if (value == .string) value.string else "0" else "0");
            const steps = try graph.add("faixas", formula_x + 260, row * 100);
            inline for (.{ "limites", "valores" }) |key| if (tier.get(key)) |list| if (list == .array) {
                var joined: std.Io.Writer.Allocating = .init(memory);
                for (list.array.items, 0..) |item, k| try joined.writer.print("{s}{s}", .{ if (k > 0) "; " else "", try numberText(memory, item) });
                try graph.setParam(steps, key, joined.written());
            };
            if (tier.get("fora")) |outside| try graph.setParam(steps, "fora", try numberText(memory, outside));
            const term = try graph.add("termo", term_x + 260, row * 100);
            try graph.setParam(term, "nome", entry.key_ptr.*);
            try graph.connect(source, 0, steps, 0);
            try graph.connect(steps, 0, term, 0);
            row += 1.7;
        }
    };
    if (root.get("termos")) |terms| if (terms == .object) {
        var it = terms.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .string) continue;
            const source = try graph.add("formula", formula_x, row * 100);
            try graph.setParam(source, "texto", entry.value_ptr.string);
            const term = try graph.add("termo", term_x, row * 100);
            try graph.setParam(term, "nome", entry.key_ptr.*);
            try graph.connect(source, 0, term, 0);
            row += 1.7;
        }
    };
    if (root.get("nota")) |score| if (score == .object) {
        const source = try graph.add("formula", formula_x, row * 100);
        if (score.object.get("expressao")) |value| if (value == .string) try graph.setParam(source, "texto", value.string);
        const node = try graph.add("nota", term_x, row * 100);
        try graph.connect(source, 0, node, 0);
        row += 1.7;
    };
    if (root.get("validade")) |list| if (list == .array) for (list.array.items) |item| {
        if (item != .object) continue;
        const source = try graph.add("formula", formula_x, row * 100);
        if (item.object.get("expressao")) |value| if (value == .string) try graph.setParam(source, "texto", value.string);
        const condition = try graph.add("condicao", term_x, row * 100);
        if (item.object.get("op")) |value| if (value == .string) try graph.setParam(condition, "op", if (std.mem.eql(u8, value.string, "≤")) "<=" else if (std.mem.eql(u8, value.string, "≥")) ">=" else value.string);
        if (item.object.get("valor")) |value| try graph.setParam(condition, "limite", try numberText(memory, value));
        if (item.object.get("fonte")) |value| if (value == .string) try graph.setParam(condition, "fonte", value.string);
        try graph.connect(source, 0, condition, 0);
        row += 1.7;
    };
    return graph;
}

const Sample = struct {
    pub fn value(_: Sample, path: []const u8) f64 {
        return if (std.mem.eql(u8, path, "plane.surfaces.wing.x")) 0.25 else std.math.nan(f64);
    }
};

test "o diagrama vira um .toml que compila e dá a mesma nota" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var graph = Graph.init(std.testing.allocator, &library);
    defer graph.deinit();
    // nota = 4/3·π·(b + braço)³ + faixa de s_to; vale só com MTOW ≥ 2
    const span = try graph.add("grandeza", 0, 0);
    try graph.setParam(span, "nome", "b");
    const arm = try graph.add("valor", 0, 100);
    try graph.setParam(arm, "caminho", "plane.surfaces.wing.x");
    const run = try graph.add("grandeza", 0, 200);
    try graph.setParam(run, "nome", "s_to");
    const mtow = try graph.add("grandeza", 0, 300);
    const sum = try graph.add("soma", 200, 0);
    const sphere = try graph.add("formula", 400, 0);
    try graph.setParam(sphere, "texto", "4/3*pi*x1^3");
    const term = try graph.add("termo", 600, 0);
    try graph.setParam(term, "nome", "volume");
    const steps = try graph.add("faixas", 200, 200);
    const total = try graph.add("soma", 800, 0);
    const score = try graph.add("nota", 1000, 0);
    const condition = try graph.add("condicao", 200, 300);
    try graph.setParam(condition, "op", ">=");
    try graph.setParam(condition, "limite", "2");
    try graph.connect(span, 0, sum, 0);
    try graph.connect(arm, 0, sum, 1);
    try graph.connect(sum, 0, sphere, 0);
    try graph.connect(sphere, 0, term, 0);
    try graph.connect(run, 0, steps, 0);
    try graph.connect(term, 0, total, 0);
    try graph.connect(steps, 0, total, 1);
    try graph.connect(total, 0, score, 0);
    try graph.connect(mtow, 0, condition, 0);
    const text = try toToml(memory, &graph, "teste");
    const compiled = try scoring.compile(memory, text);
    var quantities = std.EnumArray(scoring.Quantity, f64).initFill(0);
    quantities.set(.b, 1.75);
    quantities.set(.s_to, 3);
    quantities.set(.mtow, 2.5);
    const expected = 4.0 / 3.0 * std.math.pi * 8.0 + 170.0;
    const result = compiled.evaluate(quantities, &.{0.25});
    try std.testing.expectApproxEqRel(expected, result.score, 1e-12);
    try std.testing.expect(result.valid);
    // o valor de cada bloco, para a tela
    var shown: [16]f64 = undefined;
    blockValues(memory, &graph, quantities, Sample{}, &shown);
    try std.testing.expectApproxEqRel(@as(f64, 2.0), shown[sum], 1e-12);
    try std.testing.expectApproxEqRel(@as(f64, 170.0), shown[steps], 1e-12);
    try std.testing.expectApproxEqRel(expected, shown[score], 1e-12);
    // sem nota não grava
    graph.remove(score);
    try std.testing.expectError(error.NoScore, toToml(memory, &graph, "teste"));
}

test "a Micro 2026 aberta como blocos volta a dar a mesma nota" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const original = try scoring.compile(memory, scoring.bundled[0].text);
    var graph = try fromToml(std.testing.allocator, memory, scoring.bundled[0].text);
    defer graph.deinit();
    const text = try toToml(memory, &graph, "Micro");
    const again = try scoring.compile(memory, text);
    var quantities = std.EnumArray(scoring.Quantity, f64).initFill(0);
    quantities.set(.c_lapes, 0.6);
    quantities.set(.c_liq, 0.6);
    quantities.set(.pv, 1.0);
    quantities.set(.m_bat, 0.3);
    quantities.set(.s_to, 3.0);
    quantities.set(.b, 1.86);
    const before = original.evaluate(quantities, &.{});
    const after = again.evaluate(quantities, &.{});
    try std.testing.expectApproxEqRel(before.score, after.score, 1e-12);
    try std.testing.expectEqual(before.valid, after.valid);
    try std.testing.expectEqual(original.validity.len, again.validity.len);
}
