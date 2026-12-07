//! A pontuação em blocos: a biblioteca de blocos da nota (grandezas e qualquer número do avião, números, contas,
//! funções, lógica, fórmula livre, termos, faixas, condições de voo válido e a nota) e a tradução entre o diagrama
//! (`core.blocks.Graph`) e o arquivo de pontuação (.toml) que `scoring.zig` compila. O desenho dos blocos fica no
//! fim do próprio .toml (`[desenho]` e `[[desenho_bloco]]`, que a conta não lê), para abrir de novo igual: um arquivo
//! só. Um .toml sem desenho (ou com a conta mudada à mão) abre como blocos de fórmula ligados aos termos (`fromToml`).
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
    return .{ .id = id, .label = label, .group = "Funções", .hidden = true, .inputs = &.{"x"}, .formulas = &.{function ++ "({0})"}, .precedence = 255 };
}

fn binary(comptime id: []const u8, comptime label: []const u8, comptime formula: []const u8, comptime precedence: u8) blocks.Kind {
    return .{ .id = id, .label = label, .group = "Contas", .hidden = true, .inputs = &.{ "a", "b" }, .formulas = &.{formula}, .precedence = precedence };
}

/// os blocos da pontuação
/// os nomes que não viram entrada da conta de um bloco Repetir: os de sempre e o contador `i`
const loop_reserved = reserved_names ++ [_][]const u8{"i"};

/// os nomes que não viram entrada de uma fórmula: as funções e as constantes da matemática
const reserved_names = blk: {
    var names: [scoring.functions.len + 2][]const u8 = undefined;
    for (scoring.functions, 0..) |function, k| names[k] = function.name;
    names[scoring.functions.len] = "pi";
    names[scoring.functions.len + 1] = "e";
    const frozen = names;
    break :blk frozen;
};

pub const library = blocks.Library{ .formula_kind = "formula", .formula_param = "texto", .pure = true, .kinds = &.{
    .{ .id = "grandeza", .label = "Grandeza", .group = "Avião", .hidden = true, .params = &.{.{ .name = "nome", .label = "grandeza do avaliador", .kind = .choice, .default = "mtow", .choices = &quantity_names }}, .formulas = &.{"{p:nome}"}, .precedence = 255 },
    .{ .id = "valor", .label = "Grandeza do avião", .group = "Avião", .help = "Um número do avião: escolha na lista, separada por componente (Asa, EH, EV, Fuselagem, Motor, Hélice, Bateria, Trem, Massas, Desempenho, Decolagem, Estabilidade). Digite para buscar pelo nome ou pelo caminho.", .params = &.{.{ .name = "caminho", .label = "grandeza", .kind = .path, .default = "mtow" }}, .formulas = &.{"{p:caminho}"}, .precedence = 255 },
    .{ .id = "constante", .label = "Constante", .group = "Números", .params = &.{.{ .name = "valor", .label = "valor", .default = "1" }}, .formulas = &.{"{p:valor}"} },
    .{ .id = "pi", .label = "π", .group = "Números", .hidden = true, .formulas = &.{"pi"}, .precedence = 255 },
    .{ .id = "euler", .label = "e", .group = "Números", .hidden = true, .formulas = &.{"e"}, .precedence = 255 },
    binary("soma", "Soma", "{0} + {1}", 2),
    binary("subtracao", "Subtração", "{0} - {1}", 2),
    binary("produto", "Produto", "{0} * {1}", 3),
    binary("divisao", "Divisão", "{0} / {1}", 3),
    binary("potencia", "Potência", "{0} ^ {1}", 5),
    binary("minimo", "Mínimo", "min({0}, {1})", 255),
    binary("maximo", "Máximo", "max({0}, {1})", 255),
    .{ .id = "negativo", .label = "Negativo", .group = "Contas", .hidden = true, .inputs = &.{"x"}, .formulas = &.{"-{0}"}, .precedence = 4 },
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
    .{ .id = "atan2", .label = "Arco tangente (y, x)", .group = "Funções", .hidden = true, .inputs = &.{ "y", "x" }, .formulas = &.{"atan2({0}, {1})"}, .precedence = 255 },
    unary("piso", "Arredondar para baixo", "floor"),
    unary("teto", "Arredondar para cima", "ceil"),
    .{ .id = "comparacao", .label = "Comparação", .group = "Lógica", .inputs = &.{ "a", "b" }, .params = &.{.{ .name = "op", .label = "a ? b (dá 1 ou 0)", .kind = .choice, .default = "<=", .choices = &.{ "<", "<=", ">", ">=", "==", "!=" } }}, .formulas = &.{"{0} {p:op} {1}"}, .precedence = 1 },
    .{ .id = "se", .label = "Se … então … senão", .group = "Lógica", .inputs = &.{ "se", "então", "senão" }, .formulas = &.{"se({0}, {1}, {2})"}, .precedence = 255 },
    .{ .id = "e", .label = "E (as duas)", .group = "Lógica", .help = "Dá 1 quando a e b são verdadeiras (diferentes de 0), senão 0.", .inputs = &.{ "a", "b" }, .formulas = &.{"min(({0}) != 0, ({1}) != 0)"}, .precedence = 255 },
    .{ .id = "ou", .label = "Ou (alguma)", .group = "Lógica", .help = "Dá 1 quando a ou b é verdadeira (diferente de 0), senão 0.", .inputs = &.{ "a", "b" }, .formulas = &.{"max(({0}) != 0, ({1}) != 0)"}, .precedence = 255 },
    .{ .id = "nao", .label = "Não", .group = "Lógica", .help = "Dá 1 quando a entrada é 0, senão 0.", .inputs = &.{"a"}, .formulas = &.{"({0}) == 0"}, .precedence = 1 },
    .{ .id = "entre", .label = "Entre", .group = "Lógica", .help = "Dá 1 quando mínimo ≤ x ≤ máximo, senão 0.", .inputs = &.{ "x", "mínimo", "máximo" }, .formulas = &.{"min(({0}) >= ({1}), ({0}) <= ({2}))"}, .precedence = 255 },
    .{ .id = "na_lista", .label = "Está na lista", .group = "Lógica", .help = "Dá 1 quando x é igual a um dos números da lista, senão 0.", .inputs = &.{"x"}, .params = &.{
        .{ .name = "lista", .label = "lista (separada por ;)", .default = "1; 2; 3" },
        .{ .name = "conta", .label = "", .kind = .hidden, .default = "0" },
    }, .formulas = &.{"{e:conta}"}, .precedence = 255 },
    .{ .id = "caso", .label = "Escolha (caso)", .group = "Lógica", .help = "Compara x com cada caso, em ordem: o primeiro igual dá o valor dele; nenhum igual dá o senão (switch case).", .inputs = &.{"x"}, .params = &.{
        .{ .name = "casos", .label = "casos de x (separados por ;)", .default = "1; 2; 3" },
        .{ .name = "valores", .label = "valor de cada caso (separados por ;)", .default = "10; 20; 30" },
        .{ .name = "senao", .label = "senão (nenhum caso)", .default = "0" },
        .{ .name = "conta", .label = "", .kind = .hidden, .default = "0" },
    }, .formulas = &.{"{e:conta}"}, .precedence = 255 },
    .{ .id = "repetir", .label = "Repetir (laço)", .group = "Lógica", .help = "A conta para i de um número até outro, juntando os resultados (soma, produto, menor ou maior): um laço for. Cada nome da conta, menos i, vira uma entrada.", .inputs_from_text = true, .reserved = &loop_reserved, .params = &.{
        .{ .name = "texto", .label = "conta de cada volta (use i: a * i)", .kind = .expression, .default = "a * i" },
        .{ .name = "de", .label = "i de", .default = "1" },
        .{ .name = "ate", .label = "i até", .default = "3" },
        .{ .name = "juntar", .label = "juntar as voltas por", .kind = .choice, .default = "soma", .choices = &.{ "soma", "produto", "menor", "maior" } },
        .{ .name = "conta", .label = "", .kind = .hidden, .default = "0" },
    }, .formulas = &.{"{e:conta}"}, .precedence = 255 },
    .{ .id = "formula", .label = "Fórmula", .group = "Fórmula", .inputs_from_text = true, .reserved = &reserved_names, .params = &.{.{ .name = "texto", .label = "fórmula (cada nome vira uma entrada: exp(a) + 100*sin(10*b + log(c)))", .kind = .expression, .default = "a + b" }}, .formulas = &.{"{e:texto}"} },
    .{ .id = "termo", .label = "Variável", .group = "Pontuação", .help = "Dá um nome à conta que chega: o nome vira uma variável da pontuação.", .inputs = &.{"valor"}, .params = &.{
        .{ .name = "nome", .label = "nome da variável", .kind = .text, .default = "termo" },
        .{ .name = "fonte", .label = "de onde vem (equação, regra)", .kind = .text, .default = "" },
    }, .formulas = &.{"{p:nome}"}, .precedence = 255 },
    .{ .id = "faixas", .label = "Faixas", .group = "Pontuação", .inputs = &.{"x"}, .params = &.{
        .{ .name = "limites", .label = "limites (x até cada um; separados por ;)", .default = "1; 4; 8" },
        .{ .name = "valores", .label = "valores de cada faixa (separados por ;)", .default = "250; 170; 110" },
        .{ .name = "fora", .label = "valor acima do último limite", .default = "0" },
        .{ .name = "conta", .label = "", .kind = .hidden, .default = "0" },
    }, .formulas = &.{"{e:conta}"}, .precedence = 255 },
    .{ .id = "condicao", .label = "Condição de voo válido", .group = "Pontuação", .help = "Ligada na Nota: se o valor não cumpre o limite, o voo não vale e a nota é 0.", .inputs = &.{"valor"}, .outputs = &.{"válido"}, .formulas = &.{"{0} {p:op} {p:limite}"}, .precedence = 1, .params = &.{
        .{ .name = "op", .label = "o valor tem de ser", .kind = .choice, .default = "<=", .choices = &.{ "<=", ">=", "=" } },
        .{ .name = "limite", .label = "limite", .default = "0" },
        .{ .name = "fonte", .label = "regra (de onde vem)", .kind = .text, .default = "" },
    } },
    .{ .id = "nota", .label = "Nota", .group = "Pontuação", .help = "A nota do voo. Cada condição de voo válido ligada aqui zera a nota quando não é cumprida.", .inputs = &.{"nota"}, .variadic = "válido se", .optional = &.{"válido se"}, .outputs = &.{}, .params = &.{
        .{ .name = "nome", .label = "nome da pontuação", .kind = .text, .default = "" },
        .{ .name = "fonte", .label = "fonte (regulamento, seção, página)", .kind = .text, .default = "" },
    } },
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
        if (isNode(graph, node, "na_lista")) {
            const list = try numbers(memory, graph.getParam(@intCast(node), "lista") orelse "");
            if (list.len == 0) return error.BadTier;
            var text: std.Io.Writer.Allocating = .init(memory);
            try text.writer.writeAll("max(");
            for (list, 0..) |item, k| try text.writer.print("{s}x == {d}", .{ if (k > 0) ", " else "", item });
            try text.writer.writeAll(", 0)");
            try graph.setParam(@intCast(node), "conta", text.written());
            continue;
        }
        if (isNode(graph, node, "caso")) {
            const cases = try numbers(memory, graph.getParam(@intCast(node), "casos") orelse "");
            const values = try numbers(memory, graph.getParam(@intCast(node), "valores") orelse "");
            const otherwise = try numbers(memory, graph.getParam(@intCast(node), "senao") orelse "0");
            if (cases.len != values.len or cases.len == 0 or otherwise.len != 1) return error.BadTier;
            var text: std.Io.Writer.Allocating = .init(memory);
            for (cases, values) |case, value| try text.writer.print("se(x == {d}, {d}, ", .{ case, value });
            try text.writer.print("{d}", .{otherwise[0]});
            for (cases) |_| try text.writer.writeByte(')');
            try graph.setParam(@intCast(node), "conta", text.written());
            continue;
        }
        if (isNode(graph, node, "repetir")) {
            try graph.setParam(@intCast(node), "conta", try unroll(memory, graph, @intCast(node)));
            continue;
        }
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

/// o laço do bloco Repetir aberto em conta: (a * 1) + (a * 2) + (a * 3), ou min/max das voltas (no máximo 1000)
fn unroll(memory: std.mem.Allocator, graph: *const Graph, node: u32) Error![]const u8 {
    const body = graph.getParam(node, "texto") orelse "0";
    const first = std.fmt.parseFloat(f64, std.mem.trim(u8, graph.getParam(node, "de") orelse "", " ")) catch return error.BadTier;
    const last = std.fmt.parseFloat(f64, std.mem.trim(u8, graph.getParam(node, "ate") orelse "", " ")) catch return error.BadTier;
    if (last < first or last - first > 1000) return error.BadTier;
    const join = graph.getParam(node, "juntar") orelse "soma";
    const between, const opening = if (std.mem.eql(u8, join, "produto")) .{ " * ", "" } else if (std.mem.eql(u8, join, "menor")) .{ ", ", "min(" } else if (std.mem.eql(u8, join, "maior")) .{ ", ", "max(" } else .{ " + ", "" };
    var text: std.Io.Writer.Allocating = .init(memory);
    try text.writer.writeAll(opening);
    var counter = first;
    while (counter <= last) : (counter += 1) {
        if (counter > first) try text.writer.writeAll(between);
        try text.writer.writeByte('(');
        // cada i solto (um nome inteiro, não um pedaço de outro) vira o número da volta
        var k: usize = 0;
        while (k < body.len) {
            const starts_name = std.ascii.isAlphabetic(body[k]) or body[k] == '_';
            if (!starts_name) {
                try text.writer.writeByte(body[k]);
                k += 1;
                continue;
            }
            var end = k;
            while (end < body.len and (std.ascii.isAlphanumeric(body[end]) or body[end] == '_' or body[end] == '.')) end += 1;
            if (std.mem.eql(u8, body[k..end], "i")) try text.writer.print("({d})", .{counter}) else try text.writer.writeAll(body[k..end]);
            k = end;
        }
        try text.writer.writeByte(')');
    }
    if (opening.len > 0) try text.writer.writeByte(')');
    return text.written();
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
        const source = graph.getParam(node, "fonte") orelse "";
        if (source.len > 0) try out.print("{s} = \"{s}\"    # {s}\n", .{ name, formula, source }) else try out.print("{s} = \"{s}\"\n", .{ name, formula });
    }
}

/// a saída de `node` chega na entrada de `target`
fn linkedTo(graph: *const Graph, node: u32, target: u32) bool {
    for (graph.links.items) |link| if (link.from == node and link.to == target) return true;
    return false;
}

/// liga na Nota as condições de voo válido que estão soltas (os desenhos de antes, em que toda condição valia sem
/// ligação; e as contas feitas do texto)
fn linkConditions(graph: *Graph) !void {
    var score: ?u32 = null;
    for (0..graph.nodes.items.len) |node| if (isNode(graph, node, "nota")) {
        score = @intCast(node);
    };
    const score_node = score orelse return;
    for (0..graph.nodes.items.len) |node| {
        if (!isNode(graph, node, "condicao")) continue;
        var used = false;
        for (graph.links.items) |link| used = used or link.from == node;
        if (!used) try graph.connect(@intCast(node), 0, score_node, 255);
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
    const own_name = graph.getParam(score_node, "nome") orelse "";
    const source = graph.getParam(score_node, "fonte") orelse "";
    try out.print("# feito no editor de blocos (o desenho dos blocos fica no fim deste arquivo)\nnome = \"{s}\"\n", .{if (own_name.len > 0) own_name else name});
    if (source.len > 0) try out.print("fonte = \"{s}\"\n", .{source});
    try writeInputs(out, try inputNames(memory, graph));
    try writeTerms(memory, out, graph, true);
    try out.print("\n[nota]\nexpressao = \"{s}\"\n", .{try inputOf(memory, graph, score_node)});
    for (0..graph.nodes.items.len) |node| {
        if (!isNode(graph, node, "condicao")) continue;
        const id: u32 = @intCast(node);
        if (!linkedTo(graph, id, score_node)) continue; // solta da Nota: não vale
        try out.print("\n[[validade]]\nexpressao = \"{s}\"\nop = \"{s}\"\nvalor = {s}\nfonte = \"{s}\"\n", .{
            try inputOf(memory, graph, id), graph.getParam(id, "op").?, graph.getParam(id, "limite").?, graph.getParam(id, "fonte").?,
        });
    }
    return text.toOwnedSlice();
}

/// o arquivo inteiro: a conta (`toToml`) e, no fim, o desenho dos blocos (onde cada um fica, os parâmetros e as
/// ligações), que a conta não lê. Um arquivo só guarda as duas coisas
pub fn toTomlWithDrawing(memory: std.mem.Allocator, graph: *Graph, name: []const u8) Error![]u8 {
    const account = try toToml(memory, graph, name);
    var text: std.Io.Writer.Allocating = .init(memory);
    const out = &text.writer;
    try out.writeAll(account);
    try out.writeAll("\n" ++ drawing_marker ++ "\n[desenho]\nligacoes = [");
    for (graph.links.items, 0..) |link, k| try out.print("{s}[{d}, {d}, {d}, {d}]", .{ if (k > 0) ", " else "", link.from, link.from_port, link.to, link.to_port });
    try out.writeAll("]\n");
    for (graph.nodes.items) |node| {
        const kind = &graph.library.kinds[node.kind];
        try out.print("\n[[desenho_bloco]]\ntipo = \"{s}\"\nx = {d}\ny = {d}\n", .{ kind.id, @round(node.x), @round(node.y) });
        for (kind.params, node.params) |definition, value| {
            try out.print("parametro_{s} = \"", .{definition.name});
            for (value) |char| {
                if (char == '"' or char == '\\') try out.writeByte('\\');
                try out.writeByte(if (char == '\n') ' ' else char);
            }
            try out.writeAll("\"\n");
        }
    }
    return text.toOwnedSlice();
}

/// a linha que separa a conta do desenho no arquivo
pub const drawing_marker = "# ---- o desenho do editor de blocos (onde cada bloco fica); a conta acima não depende dele";

/// um arquivo de pontuação aberto como blocos: com o desenho no fim, os blocos voltam como estavam (se a conta não
/// foi mudada à mão depois); sem ele, cada conta vira um bloco de fórmula
pub const Opened = struct {
    graph: Graph,
    /// o arquivo tinha desenho, mas a conta foi mudada fora do editor: os blocos foram refeitos da conta
    drawing_stale: bool = false,
};

/// abre um .toml de pontuação no editor (o desenho do fim, ou os blocos feitos da conta)
pub fn openToml(gpa: std.mem.Allocator, memory: std.mem.Allocator, text: []const u8) !Opened {
    const tree = try scoring.parseToml(memory, text);
    const drawn = tree.object.get("desenho_bloco") orelse return .{ .graph = try fromToml(gpa, memory, text) };
    if (drawn != .array) return .{ .graph = try fromToml(gpa, memory, text) };
    var graph = Graph.init(gpa, &library);
    errdefer graph.deinit();
    for (drawn.array.items) |item| {
        if (item != .object) return error.BadFile;
        const id = item.object.get("tipo") orelse return error.BadFile;
        if (id != .string) return error.BadFile;
        const node = try graph.add(id.string, coordinate(item.object.get("x")), coordinate(item.object.get("y")));
        var entries = item.object.iterator();
        while (entries.next()) |entry| {
            if (!std.mem.startsWith(u8, entry.key_ptr.*, "parametro_") or entry.value_ptr.* != .string) continue;
            graph.setParam(node, entry.key_ptr.*["parametro_".len..], entry.value_ptr.string) catch {};
        }
    }
    if (tree.object.get("desenho")) |drawing| if (drawing == .object) if (drawing.object.get("ligacoes")) |links| if (links == .array) for (links.array.items) |link| {
        if (link != .array or link.array.items.len != 4) return error.BadFile;
        var parts: [4]u32 = undefined;
        for (link.array.items, &parts) |part, *out| out.* = if (part == .float and part.float >= 0) @intFromFloat(part.float) else return error.BadFile;
        try graph.connect(parts[0], @intCast(parts[1]), parts[2], @intCast(parts[3]));
    };
    try linkConditions(&graph);
    // a conta do desenho tem de ser a do arquivo (alguém pode ter mudado a conta à mão)
    const name = if (tree.object.get("nome")) |value| if (value == .string) value.string else "" else "";
    const redone = toToml(memory, &graph, name) catch "";
    if (!sameAccount(redone, text)) {
        graph.deinit();
        return .{ .graph = try fromToml(gpa, memory, text), .drawing_stale = true };
    }
    return .{ .graph = graph };
}

fn coordinate(value: ?std.json.Value) f32 {
    return switch (value orelse return 0) {
        .float => |x| @floatCast(x),
        .integer => |x| @floatFromInt(x),
        else => 0,
    };
}

/// as duas contas são iguais, linha a linha, sem os comentários, as linhas vazias, o que o regulamento muda nas
/// etapas (`[[modulo]]`, que não tem bloco) e o desenho do fim
fn sameAccount(first: []const u8, second: []const u8) bool {
    var left: AccountLines = .{ .lines = std.mem.splitScalar(u8, first, '\n') };
    var right: AccountLines = .{ .lines = std.mem.splitScalar(u8, second, '\n') };
    while (true) {
        const a = left.next();
        const b = right.next();
        if (a == null or b == null) return a == null and b == null;
        if (!std.mem.eql(u8, a.?, b.?)) return false;
    }
}

const AccountLines = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    in_module: bool = false,

    fn next(account: *AccountLines) ?[]const u8 {
        while (account.lines.next()) |raw| {
            if (std.mem.startsWith(u8, raw, drawing_marker)) return null;
            const trimmed = std.mem.trim(u8, raw, " \t\r");
            if (std.mem.startsWith(u8, trimmed, "[")) account.in_module = std.mem.eql(u8, trimmed, "[[modulo]]");
            if (account.in_module) continue;
            if (accountPart(trimmed)) |line| return line;
        }
        return null;
    }
};

/// a linha sem o comentário do fim; null quando não sobra conta
fn accountPart(trimmed: []const u8) ?[]const u8 {
    var line = trimmed;
    // o comentário do fim da linha (a fonte de um termo) não é conta
    var quoted = false;
    for (line, 0..) |char, k| {
        if (char == '"') quoted = !quoted;
        if (char == '#' and !quoted) {
            line = std.mem.trim(u8, line[0..k], " \t");
            break;
        }
    }
    return if (line.len == 0) null else line;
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

/// uma saída de bloco
const Out = struct { node: u32, port: u8 = 0 };

/// o que o leitor de expressões precisa: o diagrama, os nomes já ligados (entradas e termos) e onde cada bloco foi
/// criado (para arrumar só os blocos novos de cada conta)
const Builder = struct {
    graph: *Graph,
    memory: std.mem.Allocator,
    names: std.StringHashMapUnmanaged(Out) = .empty,
    next_y: f32 = 0,
    input_row: f32 = 0,
    shape: Shape = .separated,

    fn block(builder: *Builder, id: []const u8) !u32 {
        return builder.graph.add(id, 0, 0);
    }

    fn input(builder: *Builder, name: []const u8) !Out {
        if (builder.names.get(name)) |known| return known;
        // as grandezas do avaliador e os caminhos vão no mesmo bloco (o catálogo único)
        const node = try builder.graph.add("valor", 0, builder.input_row * 100);
        try builder.graph.setParam(node, "caminho", name);
        builder.input_row += 1;
        try builder.names.put(builder.memory, name, .{ .node = node });
        return .{ .node = node };
    }

    /// a expressão num bloco de fórmula só, com uma entrada por nome ligada na grandeza ou no termo daquele nome
    /// (um nome sozinho liga direto; um número vira uma constante)
    fn compact(builder: *Builder, text: []const u8) !Out {
        const trimmed = std.mem.trim(u8, text, " ");
        if (builder.names.get(trimmed)) |known| return known;
        if (std.fmt.parseFloat(f64, trimmed)) |_| {
            const node = try builder.block("constante");
            try builder.graph.setParam(node, "valor", trimmed);
            return .{ .node = node };
        } else |_| {}
        // um se(…) inteiro fica à vista: o bloco Se com a Comparação e os dois ramos (cada um compacto de novo)
        if (ifParts(trimmed)) |parts| {
            const condition = if (comparisonParts(parts[0])) |compared| blk: {
                const left = try builder.compact(compared.left);
                const right = try builder.compact(compared.right);
                const out = try builder.join("comparacao", &.{ left, right });
                try builder.graph.setParam(out.node, "op", compared.op);
                break :blk out;
            } else try builder.compact(parts[0]);
            return builder.join("se", &.{ condition, try builder.compact(parts[1]), try builder.compact(parts[2]) });
        }
        const node = try builder.block("formula");
        try builder.graph.setParam(node, "texto", trimmed);
        for (builder.graph.inputsOf(node), 0..) |name, port| {
            const from = builder.names.get(name) orelse try builder.input(name);
            try builder.graph.connect(from.node, from.port, node, @intCast(port));
        }
        return .{ .node = node };
    }

    /// a expressão inteira em blocos (soma, produto, funções...), ligando os nomes às entradas e aos termos
    fn explode(builder: *Builder, text: []const u8) !Out {
        var reader: Reader = .{ .text = text, .builder = builder };
        const out = try reader.comparison();
        if (reader.peek() != 0) return error.BadExpression;
        return out;
    }

    fn join(builder: *Builder, id: []const u8, inputs: []const Out) !Out {
        const node = try builder.block(id);
        for (inputs, 0..) |from, port| try builder.graph.connect(from.node, from.port, node, @intCast(port));
        return .{ .node = node };
    }

    /// arruma em árvore os blocos criados desde `first`, da direita (`root`) para a esquerda
    fn arrange(builder: *Builder, root: u32, first: u32) void {
        _ = builder.place(root, first, 0);
    }

    fn place(builder: *Builder, node: u32, first: u32, depth: f32) f32 {
        const graph = builder.graph;
        if (node < first) return graph.nodes.items[node].y; // entrada ou termo de antes: fica onde está
        const kind = graph.kindOf(node);
        var total: f32 = 0;
        var count: f32 = 0;
        for (0..kind.inputs.len) |port| {
            const link = graph.source(node, @intCast(port)) orelse continue;
            if (link.from < first) continue;
            total += builder.place(link.from, first, depth + 1);
            count += 1;
        }
        const y = if (count > 0) total / count else blk: {
            const slot = builder.next_y;
            builder.next_y += 110;
            break :blk slot;
        };
        graph.nodes.items[node].x = -depth * 220;
        graph.nodes.items[node].y = @round(y / 10) * 10;
        return y;
    }
};

const Reader = struct {
    text: []const u8,
    at: usize = 0,
    builder: *Builder,

    fn peek(reader: *Reader) u8 {
        while (reader.at < reader.text.len and (reader.text[reader.at] == ' ' or reader.text[reader.at] == '\t')) reader.at += 1;
        return if (reader.at < reader.text.len) reader.text[reader.at] else 0;
    }

    fn comparison(reader: *Reader) anyerror!Out {
        const left = try reader.sum();
        _ = reader.peek();
        const rest = reader.text[reader.at..];
        const operators = [_]struct { []const u8, []const u8 }{
            .{ "<=", "<=" }, .{ ">=", ">=" }, .{ "==", "==" }, .{ "!=", "!=" }, .{ "≤", "<=" }, .{ "≥", ">=" }, .{ "≠", "!=" }, .{ "<", "<" }, .{ ">", ">" },
        };
        for (operators) |entry| if (std.mem.startsWith(u8, rest, entry[0])) {
            reader.at += entry[0].len;
            const right = try reader.sum();
            const out = try reader.builder.join("comparacao", &.{ left, right });
            try reader.builder.graph.setParam(out.node, "op", entry[1]);
            return out;
        };
        return left;
    }

    fn sum(reader: *Reader) anyerror!Out {
        var left = try reader.product();
        while (true) {
            const sign = reader.peek();
            if (sign != '+' and sign != '-') return left;
            reader.at += 1;
            const right = try reader.product();
            left = try reader.builder.join(if (sign == '+') "soma" else "subtracao", &.{ left, right });
        }
    }

    fn product(reader: *Reader) anyerror!Out {
        var left = try reader.signed();
        while (true) {
            const sign = reader.peek();
            if (sign != '*' and sign != '/') return left;
            reader.at += 1;
            const right = try reader.signed();
            left = try reader.builder.join(if (sign == '*') "produto" else "divisao", &.{ left, right });
        }
    }

    fn signed(reader: *Reader) anyerror!Out {
        const sign = reader.peek();
        if (sign == '-' or sign == '+') {
            reader.at += 1;
            const inner = try reader.signed();
            return if (sign == '-') reader.builder.join("negativo", &.{inner}) else inner;
        }
        return reader.power();
    }

    fn power(reader: *Reader) anyerror!Out {
        const base = try reader.atom();
        if (reader.peek() != '^') return base;
        reader.at += 1;
        const exponent = try reader.signed();
        return reader.builder.join("potencia", &.{ base, exponent });
    }

    fn atom(reader: *Reader) anyerror!Out {
        const first = reader.peek();
        if (first == '(') {
            reader.at += 1;
            const inner = try reader.comparison();
            if (reader.peek() != ')') return error.BadExpression;
            reader.at += 1;
            return inner;
        }
        const start = reader.at;
        if (std.ascii.isDigit(first) or first == '.') {
            while (reader.at < reader.text.len and (std.ascii.isDigit(reader.text[reader.at]) or reader.text[reader.at] == '.' or
                ((reader.text[reader.at] == 'e' or reader.text[reader.at] == 'E') and reader.at + 1 < reader.text.len and (std.ascii.isDigit(reader.text[reader.at + 1]) or reader.text[reader.at + 1] == '-'))))
            {
                if (reader.text[reader.at] == 'e' or reader.text[reader.at] == 'E') reader.at += 1;
                reader.at += 1;
            }
            const node = try reader.builder.block("constante");
            try reader.builder.graph.setParam(node, "valor", reader.text[start..reader.at]);
            return .{ .node = node };
        }
        if (!(std.ascii.isAlphabetic(first) or first == '_')) return error.BadExpression;
        while (reader.at < reader.text.len and (std.ascii.isAlphanumeric(reader.text[reader.at]) or reader.text[reader.at] == '_' or
            (reader.text[reader.at] == '.' and reader.at + 1 < reader.text.len and (std.ascii.isAlphanumeric(reader.text[reader.at + 1]) or reader.text[reader.at + 1] == '_')))) reader.at += 1;
        const name = reader.text[start..reader.at];
        if (reader.peek() == '(') {
            reader.at += 1;
            var arguments: std.ArrayList(Out) = .empty;
            while (true) {
                try arguments.append(reader.builder.memory, try reader.comparison());
                const next = reader.peek();
                reader.at += 1;
                if (next == ')') break;
                if (next != ',') return error.BadExpression;
            }
            const args = arguments.items;
            if (std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) {
                if (args.len < 2) return error.BadExpression;
                var out = args[0];
                for (args[1..]) |next| out = try reader.builder.join(if (name[1] == 'i') "minimo" else "maximo", &.{ out, next });
                return out;
            }
            if (std.mem.eql(u8, name, "se") or std.mem.eql(u8, name, "if")) {
                if (args.len != 3) return error.BadExpression;
                return reader.builder.join("se", args);
            }
            if (std.mem.eql(u8, name, "atan2")) {
                if (args.len != 2) return error.BadExpression;
                return reader.builder.join("atan2", args);
            }
            const unary_names = [_]struct { []const u8, []const u8 }{
                .{ "exp", "exp" },       .{ "abs", "modulo" },  .{ "log", "ln" },          .{ "ln", "ln" },
                .{ "log10", "log10" },   .{ "sqrt", "raiz" },   .{ "raiz", "raiz" },       .{ "sin", "seno" },
                .{ "sen", "seno" },      .{ "cos", "cosseno" }, .{ "tan", "tangente" },    .{ "asin", "arcoseno" },
                .{ "acos", "arcocosseno" }, .{ "atan", "arcotangente" }, .{ "floor", "piso" }, .{ "ceil", "teto" },
            };
            for (unary_names) |entry| if (std.mem.eql(u8, entry[0], name)) {
                if (args.len != 1) return error.BadExpression;
                return reader.builder.join(entry[1], args);
            };
            return error.BadExpression;
        }
        if (reader.builder.names.get(name)) |known| return known;
        if (std.mem.eql(u8, name, "pi")) return .{ .node = try reader.builder.block("pi") };
        if (std.mem.eql(u8, name, "e")) return .{ .node = try reader.builder.block("euler") };
        return reader.builder.input(name);
    }
};

/// os comentários de fim de linha do .toml (`nome = ... # comentário`), pelo nome
fn lineComments(memory: std.mem.Allocator, text: []const u8) !std.StringHashMapUnmanaged([]const u8) {
    var comments: std.StringHashMapUnmanaged([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var above: []const u8 = ""; // o comentário da linha de cima (vale para a tabela [faixas.nome] logo abaixo)
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, trimmed, "#")) {
            above = std.mem.trim(u8, trimmed[1..], " ");
            continue;
        }
        if (std.mem.startsWith(u8, trimmed, "[faixas.") and std.mem.endsWith(u8, trimmed, "]") and above.len > 0) {
            try comments.put(memory, trimmed["[faixas.".len .. trimmed.len - 1], above);
        }
        above = "";
        const equal = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const hash = std.mem.lastIndexOfScalar(u8, line, '#') orelse continue;
        if (hash < equal or std.mem.trim(u8, line, " ").len == 0 or line[0] == '#') continue;
        if (std.mem.count(u8, line[0..hash], "\"") % 2 != 0) continue; // o # dentro do texto
        try comments.put(memory, std.mem.trim(u8, line[0..equal], " \t"), std.mem.trim(u8, line[hash + 1 ..], " \t\r"));
    }
    return comments;
}

/// um .toml de pontuação aberto como blocos: cada conta vira os blocos dela (soma, produto, funções, faixas...),
/// ligados às entradas e aos termos de que dependem; os comentários de cada termo viram a fonte dele
pub fn fromToml(gpa: std.mem.Allocator, memory: std.mem.Allocator, text: []const u8) !Graph {
    return readToml(gpa, memory, text, .formulas);
}

/// cada conta separada em blocos de operação (soma, produto, seno...): o mapa grande
pub fn fromTomlSeparated(gpa: std.mem.Allocator, memory: std.mem.Allocator, text: []const u8) !Graph {
    return readToml(gpa, memory, text, .separated);
}

/// `se(a, b, c)` que ocupa o texto inteiro: os três pedaços (as vírgulas de dentro de parênteses não contam)
fn ifParts(text: []const u8) ?[3][]const u8 {
    if (!std.mem.startsWith(u8, text, "se(") or text[text.len - 1] != ')') return null;
    var parts: [3][]const u8 = undefined;
    var count: usize = 0;
    var depth: usize = 0;
    var start: usize = 3;
    for (text[3..], 3..) |char, at| switch (char) {
        '(' => depth += 1,
        ')' => {
            if (depth == 0) {
                if (at != text.len - 1 or count != 2) return null; // o parêntese do se fecha antes do fim
                parts[2] = std.mem.trim(u8, text[start..at], " ");
                return parts;
            }
            depth -= 1;
        },
        ',' => if (depth == 0) {
            if (count == 2) return null;
            parts[count] = std.mem.trim(u8, text[start..at], " ");
            count += 1;
            start = at + 1;
        },
        else => {},
    };
    return null;
}

/// `a <= b` (fora de parênteses): os dois lados e o sinal
fn comparisonParts(text: []const u8) ?struct { left: []const u8, right: []const u8, op: []const u8 } {
    var depth: usize = 0;
    for (text, 0..) |char, at| {
        switch (char) {
            '(' => depth += 1,
            ')' => depth -|= 1,
            '<', '>', '=', '!' => if (depth == 0) {
                const two = at + 1 < text.len and text[at + 1] == '=';
                const op = text[at .. at + @as(usize, if (two) 2 else 1)];
                if (std.mem.eql(u8, op, "=") or std.mem.eql(u8, op, "!")) return null;
                const left = std.mem.trim(u8, text[0..at], " ");
                const right = std.mem.trim(u8, text[at + op.len ..], " ");
                if (left.len == 0 or right.len == 0) return null;
                return .{ .left = left, .right = right, .op = op };
            },
            else => {},
        }
    }
    return null;
}

const Shape = enum { formulas, separated };

fn readToml(gpa: std.mem.Allocator, memory: std.mem.Allocator, text: []const u8, shape: Shape) !Graph {
    const tree = try scoring.parseToml(memory, text);
    const root = tree.object;
    const comments = try lineComments(memory, text);
    var graph = Graph.init(gpa, &library);
    errdefer graph.deinit();
    var builder: Builder = .{ .graph = &graph, .memory = memory };
    if (root.get("entradas")) |entries| if (entries == .array) for (entries.array.items) |entry| {
        if (entry == .string) _ = try builder.input(entry.string);
    };
    const inputs_end: u32 = @intCast(graph.nodes.items.len);
    // cada conta: os blocos dela e o bloco de destino (termo, nota, condição) na coluna da direita
    const Target = struct { id: []const u8, name: ?[]const u8 = null };
    builder.shape = shape;
    const add = struct {
        fn run(b: *Builder, expression: []const u8, target: Target) !u32 {
            const first: u32 = @intCast(b.graph.nodes.items.len);
            const out = if (b.shape == .separated) try b.explode(expression) else try b.compact(expression);
            const node = try b.block(target.id);
            try b.graph.connect(out.node, out.port, node, 0);
            if (target.name) |name| {
                try b.graph.setParam(node, "nome", name);
                try b.names.put(b.memory, name, .{ .node = node });
            }
            b.arrange(node, first);
            b.next_y += 30;
            return node;
        }
    }.run;
    if (root.get("constantes")) |constants| if (constants == .object) {
        var it = constants.object.iterator();
        while (it.next()) |entry| {
            const node = try add(&builder, try numberText(memory, entry.value_ptr.*), .{ .id = "termo", .name = entry.key_ptr.* });
            if (comments.get(entry.key_ptr.*)) |comment| try graph.setParam(node, "fonte", comment);
        }
    };
    if (root.get("faixas")) |tiers| if (tiers == .object) {
        var it = tiers.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .object) continue;
            const tier = entry.value_ptr.object;
            const source = if (tier.get("grandeza")) |value| if (value == .string) value.string else "0" else "0";
            const first: u32 = @intCast(graph.nodes.items.len);
            const out = if (shape == .separated) try builder.explode(source) else try builder.compact(source);
            const steps = try builder.join("faixas", &.{out});
            inline for (.{ "limites", "valores" }) |key| if (tier.get(key)) |list| if (list == .array) {
                var joined: std.Io.Writer.Allocating = .init(memory);
                for (list.array.items, 0..) |item, k| try joined.writer.print("{s}{s}", .{ if (k > 0) "; " else "", try numberText(memory, item) });
                try graph.setParam(steps.node, key, joined.written());
            };
            if (tier.get("fora")) |outside| try graph.setParam(steps.node, "fora", try numberText(memory, outside));
            const term = try builder.join("termo", &.{steps});
            try graph.setParam(term.node, "nome", entry.key_ptr.*);
            if (comments.get(entry.key_ptr.*)) |comment| try graph.setParam(term.node, "fonte", comment);
            try builder.names.put(memory, entry.key_ptr.*, term);
            builder.arrange(term.node, first);
            builder.next_y += 30;
        }
    };
    if (root.get("termos")) |terms| if (terms == .object) {
        var it = terms.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .string) continue;
            const node = try add(&builder, entry.value_ptr.string, .{ .id = "termo", .name = entry.key_ptr.* });
            if (comments.get(entry.key_ptr.*)) |comment| try graph.setParam(node, "fonte", comment);
        }
    };
    if (root.get("nota")) |score| if (score == .object) {
        const expression = if (score.object.get("expressao")) |value| if (value == .string) value.string else "0" else "0";
        const node = try add(&builder, expression, .{ .id = "nota" });
        if (root.get("nome")) |value| if (value == .string) try graph.setParam(node, "nome", value.string);
        if (root.get("fonte")) |value| if (value == .string) try graph.setParam(node, "fonte", value.string);
    };
    if (root.get("validade")) |list| if (list == .array) for (list.array.items) |item| {
        if (item != .object) continue;
        const expression = if (item.object.get("expressao")) |value| if (value == .string) value.string else "0" else "0";
        const condition = try add(&builder, expression, .{ .id = "condicao" });
        if (item.object.get("op")) |value| if (value == .string) try graph.setParam(condition, "op", if (std.mem.eql(u8, value.string, "≤")) "<=" else if (std.mem.eql(u8, value.string, "≥")) ">=" else value.string);
        if (item.object.get("valor")) |value| try graph.setParam(condition, "limite", try numberText(memory, value));
        if (item.object.get("fonte")) |value| if (value == .string) try graph.setParam(condition, "fonte", value.string);
    };
    // as contas ficaram com x ≤ 0 (o destino em 0): empurra para a direita das entradas
    var left: f32 = 0;
    for (graph.nodes.items[inputs_end..]) |node| left = @min(left, node.x);
    for (graph.nodes.items[inputs_end..]) |*node| node.x += 240 - left;
    try linkConditions(&graph);
    try core.blocks.arrange(&graph, memory, .{}); // em colunas, com o mínimo de ligações cruzadas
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
    try graph.connect(condition, 0, score, 255); // a condição vale porque está ligada na nota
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

test "lógica: e, ou, não, entre, está na lista, escolha (caso) e repetir (laço)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var graph = Graph.init(std.testing.allocator, &library);
    defer graph.deinit();
    const mass = try graph.add("grandeza", 0, 0); // mtow = 3
    const span = try graph.add("grandeza", 0, 100);
    try graph.setParam(span, "nome", "b"); // b = 2
    const choice = try graph.add("caso", 200, 0); // mtow 3 -> 30
    try graph.connect(mass, 0, choice, 0);
    const listed = try graph.add("na_lista", 200, 100); // b em {1, 2} -> 1
    try graph.setParam(listed, "lista", "1; 2");
    try graph.connect(span, 0, listed, 0);
    const low = try graph.add("constante", 0, 200);
    try graph.setParam(low, "valor", "2.5");
    const high = try graph.add("constante", 0, 300);
    try graph.setParam(high, "valor", "3.5");
    const inside = try graph.add("entre", 200, 200); // 2,5 <= 3 <= 3,5 -> 1
    try graph.connect(mass, 0, inside, 0);
    try graph.connect(low, 0, inside, 1);
    try graph.connect(high, 0, inside, 2);
    const both = try graph.add("e", 400, 100); // 1 e 1 -> 1
    try graph.connect(listed, 0, both, 0);
    try graph.connect(inside, 0, both, 1);
    const negated = try graph.add("nao", 500, 100); // -> 0
    try graph.connect(both, 0, negated, 0);
    const either = try graph.add("ou", 600, 100); // 0 ou 1 -> 1
    try graph.connect(negated, 0, either, 0);
    try graph.connect(both, 0, either, 1);
    const loop = try graph.add("repetir", 400, 0); // soma de a*i, i = 1..3, a = 30 -> 180
    try graph.setParam(loop, "texto", "a * i + c * 0");
    try graph.connect(choice, 0, loop, 0);
    try graph.connect(either, 0, loop, 1);
    const score = try graph.add("nota", 800, 0);
    try graph.connect(loop, 0, score, 0);
    const text = try toToml(memory, &graph, "lógica");
    const compiled = try scoring.compile(memory, text);
    var quantities = std.EnumArray(scoring.Quantity, f64).initFill(0);
    quantities.set(.mtow, 3);
    quantities.set(.b, 2);
    try std.testing.expectApproxEqRel(@as(f64, 180), compiled.evaluate(quantities, &.{}).score, 1e-12);
    var shown: [16]f64 = undefined;
    blockValues(memory, &graph, quantities, Sample{}, &shown);
    try std.testing.expectEqual(@as(f64, 1), shown[either]);
    try std.testing.expectEqual(@as(f64, 0), shown[negated]);
    // o mesmo laço juntando pelo maior: max(30, 60, 90)
    try graph.setParam(loop, "juntar", "maior");
    const greatest = try scoring.compile(memory, try toToml(memory, &graph, "lógica"));
    try std.testing.expectApproxEqRel(@as(f64, 90), greatest.evaluate(quantities, &.{}).score, 1e-12);
}

test "a conta e o desenho no mesmo arquivo: abre igual, e a conta mudada à mão refaz os blocos" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    for (scoring.bundled) |file| {
        var opened = try openToml(std.testing.allocator, memory, file.text);
        defer opened.graph.deinit();
        try std.testing.expect(!opened.drawing_stale);
        opened.graph.nodes.items[0].x = 1234; // mexer num bloco: o desenho guarda
        const text = try toTomlWithDrawing(memory, &opened.graph, file.name);
        const original = try scoring.compile(memory, file.text);
        const again = try scoring.compile(memory, text); // o desenho não atrapalha a conta
        try std.testing.expectEqual(original.validity.len, again.validity.len);
        var reopened = try openToml(std.testing.allocator, memory, text);
        defer reopened.graph.deinit();
        try std.testing.expect(!reopened.drawing_stale);
        try std.testing.expectEqual(opened.graph.nodes.items.len, reopened.graph.nodes.items.len);
        try std.testing.expectEqual(opened.graph.links.items.len, reopened.graph.links.items.len);
        try std.testing.expectEqual(@as(f32, 1234), reopened.graph.nodes.items[0].x);
        // a nota mudada no texto (fora do editor): os blocos saem da conta nova
        const note = std.mem.indexOf(u8, text, "[nota]\nexpressao = \"").? + "[nota]\nexpressao = \"".len;
        const changed = try std.mem.concat(memory, u8, &.{ text[0..note], "2 * ", text[note..] });
        var edited = try openToml(std.testing.allocator, memory, changed);
        defer edited.graph.deinit();
        try std.testing.expect(edited.drawing_stale);
    }
}

test "as pontuações que vêm junto abertas como blocos voltam a dar a mesma nota" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    for (scoring.bundled) |file| {
        const original = try scoring.compile(memory, file.text);
      for ([_]Shape{ .separated, .formulas }) |shape| {
        var graph = try readToml(std.testing.allocator, memory, file.text, shape);
        defer graph.deinit();
        // separado: nenhuma fórmula em texto; em fórmulas: menos blocos (os se() continuam blocos Se)
        if (shape == .separated) {
            for (graph.nodes.items) |node| try std.testing.expect(!std.mem.eql(u8, library.kinds[node.kind].id, "formula"));
        } else try std.testing.expect(graph.nodes.items.len < 70);
        const text = try toToml(memory, &graph, file.name);
        const again = try scoring.compile(memory, text);
        var quantities = std.EnumArray(scoring.Quantity, f64).initFill(0);
        quantities.set(.c_lapes, 0.6);
        quantities.set(.c_liq, 0.6);
        quantities.set(.cp, 8.0);
        quantities.set(.pv, 3.0);
        quantities.set(.m_bat, 0.3);
        quantities.set(.s_to, 3.0);
        quantities.set(.n_sup, 2.0);
        for ([_]f64{ 1.7, 1.86, 4.03, 4.2 }) |span| {
            quantities.set(.b, span);
            const before = original.evaluate(quantities, &.{});
            const after = again.evaluate(quantities, &.{});
            try std.testing.expectApproxEqRel(before.score, after.score, 1e-12);
            try std.testing.expectEqual(before.valid, after.valid);
        }
        try std.testing.expectEqual(original.validity.len, again.validity.len);
        try std.testing.expectEqualStrings(original.name, again.name);
        try std.testing.expectEqualStrings(original.source, again.source);
        try std.testing.expect(std.mem.indexOf(u8, text, "# (") != null or std.mem.indexOf(u8, text, "# N") != null);
      }
    }
}
