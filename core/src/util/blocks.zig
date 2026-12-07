//! Diagrama de blocos ligados, sem tela: o modelo que o editor de blocos da interface mostra e mexe. Serve para
//! qualquer biblioteca de blocos (a pontuação do aeroopt, o fluxo da otimização): quem usa diz quais tipos de
//! bloco existem (`Library`) e este arquivo cuida do resto: pôr e tirar blocos, ligar uma saída a uma entrada
//! (recusando ciclos), achar a ordem de cálculo, conferir o que falta ligar, gravar e abrir em JSON.
//!
//! Os blocos de conta escrevem a fórmula da saída a partir das entradas (`Kind.formulas`): `({0} + {1})`, com
//! `{0}` a entrada 0 e `{p:nome}` o parâmetro `nome`. `{e:nome}` é um parâmetro que já é uma fórmula: nele, os
//! nomes das entradas (`a`, `b`...) são trocados pelo que está ligado nelas. Assim um diagrama vira texto de conta,
//! que o compilador de expressões de quem usa (por exemplo `aeroopt/scoring/scoring.zig`) entende.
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
    /// fora da paleta: o bloco só existe para abrir os desenhos antigos (ex.: um que outro bloco substituiu)
    hidden: bool = false,
    /// uma frase sobre o que o bloco faz (a tela mostra ao selecionar)
    help: []const u8 = "",
    /// o que o bloco precisa para rodar ("asa", "controle", "avião montado"...): cada um vem de um bloco antes dele
    /// (`provides`) ou do que quem usa diz que existe (o contexto, ex.: o que o avião do projeto tem)
    requires: []const []const u8 = &.{},
    /// o que o bloco entrega aos blocos depois dele
    provides: []const []const u8 = &.{},
    inputs: []const []const u8 = &.{},
    outputs: []const []const u8 = &.{"y"},
    params: []const ParamDef = &.{},
    /// uma por saída; vazio quando o bloco não é de conta
    formulas: []const []const u8 = &.{},
    /// pode ficar com entradas soltas (ex.: um bloco de etapa opcional)
    optional_inputs: bool = false,
    /// as entradas saem do texto do parâmetro de fórmula (`{e:...}`): cada nome solto vira uma entrada, com o
    /// próprio nome (`exp(a) + 100*sin(10*b + log(c))` tem as entradas a, b e c). `reserved` são os nomes que não
    /// viram entrada (as funções, pi, e)
    inputs_from_text: bool = false,
    reserved: []const []const u8 = &.{},
    /// entradas que crescem: com um nome aqui ("variável"), o bloco tem, depois das entradas fixas (`inputs`), uma
    /// entrada para cada ligação mais uma livre no fim ("variável 1", "variável 2"... e "+ variável"). Basta uma ligada
    variadic: []const u8 = "",
    /// as entradas fixas que podem ficar soltas (ex.: o ponto de partida de uma busca que é a primeira)
    optional: []const []const u8 = &.{},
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
    /// o bloco de fórmula livre (o que `Graph.collapse` cria) e o parâmetro do texto dele; vazio: a biblioteca não tem
    formula_kind: []const u8 = "",
    formula_param: []const u8 = "",
    /// os blocos são contas puras (a saída só depende das entradas e dos parâmetros): dois iguais podem virar um
    /// (`Graph.reduce`). Falso numa biblioteca de etapas, em que dois blocos iguais rodam duas vezes de propósito
    pure: bool = false,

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
    /// as entradas deste bloco, quando saem do texto (`Kind.inputs_from_text`) ou crescem (`Kind.variadic`)
    ports: []const []const u8 = &.{},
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

    /// os nomes das entradas do bloco (as do tipo, ou as tiradas do texto da fórmula)
    pub fn inputsOf(graph: *const Graph, node: u32) []const []const u8 {
        const kind = graph.kindOf(node);
        return if (kind.inputs_from_text or kind.variadic.len > 0) graph.nodes.items[node].ports else kind.inputs;
    }

    /// põe um bloco do tipo `id` em (x, y), com os parâmetros padrão; devolve o índice dele
    pub fn add(graph: *Graph, id: []const u8, x: f32, y: f32) Error!u32 {
        const kind_index = graph.library.find(id) orelse return error.UnknownKind;
        const kind = &graph.library.kinds[kind_index];
        const params = try graph.memory().alloc([]const u8, kind.params.len);
        for (kind.params, params) |definition, *value| value.* = definition.default;
        try graph.nodes.append(graph.memory(), .{ .kind = kind_index, .x = x, .y = y, .params = params });
        const node: u32 = @intCast(graph.nodes.items.len - 1);
        try graph.refreshPorts(node);
        return node;
    }

    /// troca o texto do parâmetro `name` do bloco `node`
    pub fn setParam(graph: *Graph, node: u32, name: []const u8, value: []const u8) Error!void {
        const k = graph.kindOf(node).param(name) orelse return error.BadPort;
        graph.nodes.items[node].params[k] = try graph.memory().dupe(u8, value);
        if (graph.kindOf(node).params[k].kind == .expression) try graph.refreshPorts(node);
    }

    /// refaz as entradas de um bloco de fórmula a partir do texto; as ligações seguem pelo nome (a que perdeu o
    /// nome sai)
    fn refreshPorts(graph: *Graph, node: u32) Error!void {
        const kind = graph.kindOf(node);
        if (kind.variadic.len > 0) return graph.renumber(node);
        if (!kind.inputs_from_text) return;
        const old = graph.nodes.items[node].ports;
        var names: std.ArrayList([]const u8) = .empty;
        for (kind.params, graph.nodes.items[node].params) |definition, value| {
            if (definition.kind == .expression) try freeNames(graph.memory(), value, kind.reserved, &names);
        }
        graph.nodes.items[node].ports = names.items;
        var k: usize = 0;
        while (k < graph.links.items.len) {
            const link = &graph.links.items[k];
            if (link.to != node) {
                k += 1;
                continue;
            }
            const name = if (link.to_port < old.len) old[link.to_port] else "";
            const new_port: ?usize = for (names.items, 0..) |candidate, port| {
                if (std.mem.eql(u8, candidate, name)) break port;
            } else null;
            if (new_port) |port| {
                link.to_port = @intCast(port);
                k += 1;
            } else _ = graph.links.orderedRemove(k);
        }
    }

    /// as entradas que crescem (`Kind.variadic`): as ligações descem para 0, 1, 2... na ordem em que estavam, e o
    /// bloco fica com uma entrada livre no fim
    fn renumber(graph: *Graph, node: u32) Error!void {
        const kind = graph.kindOf(node);
        const fixed = kind.inputs.len;
        var connected: usize = 0;
        var port: usize = fixed;
        while (port < fixed + graph.links.items.len + 1) : (port += 1) {
            for (graph.links.items) |*link| if (link.to == node and link.to_port == port) {
                link.to_port = @intCast(fixed + connected);
                connected += 1;
                break;
            };
        }
        const names = try graph.memory().alloc([]const u8, fixed + connected + 1);
        @memcpy(names[0..fixed], kind.inputs);
        for (names[fixed..], 1..) |*name, number_of_port| name.* = try std.fmt.allocPrint(graph.memory(), "{s} {d}", .{ kind.variadic, number_of_port });
        // a livre do fim diz que é para ligar mais uma (não é uma entrada esquecida)
        names[names.len - 1] = try std.fmt.allocPrint(graph.memory(), "+ {s}", .{kind.variadic});
        graph.nodes.items[node].ports = names;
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
        for (0..graph.nodes.items.len) |index| if (graph.kindOf(@intCast(index)).variadic.len > 0) graph.renumber(@intCast(index)) catch {};
    }

    /// "Reduzir": junta os blocos repetidos (o mesmo tipo, os mesmos parâmetros e as mesmas ligações de entrada) num
    /// só, e quem usava a cópia passa a usar o que fica. Repete até não sobrar repetido (juntar dois pode deixar
    /// iguais os blocos de depois). Só numa biblioteca `pure`; devolve quantos blocos saíram
    pub fn reduce(graph: *Graph) u32 {
        if (!graph.library.pure) return 0;
        var removed: u32 = 0;
        search: while (true) {
            for (0..graph.nodes.items.len) |first| for (first + 1..graph.nodes.items.len) |second| {
                if (!graph.same(@intCast(first), @intCast(second))) continue;
                for (graph.links.items) |*link| if (link.from == second) {
                    link.from = @intCast(first);
                };
                graph.remove(@intCast(second));
                removed += 1;
                continue :search;
            };
            return removed;
        }
    }

    /// os dois blocos dão a mesma conta: o mesmo tipo (com saída), os mesmos parâmetros, as mesmas entradas
    fn same(graph: *const Graph, first: u32, second: u32) bool {
        const left = graph.nodes.items[first];
        const right = graph.nodes.items[second];
        if (left.kind != right.kind or graph.kindOf(first).outputs.len == 0) return false;
        for (left.params, right.params) |a, b| if (!std.mem.eql(u8, a, b)) return false;
        const ports = graph.inputsOf(first);
        if (ports.len != graph.inputsOf(second).len) return false;
        for (ports, graph.inputsOf(second), 0..) |a, b, port| {
            if (!std.mem.eql(u8, a, b)) return false;
            const from_left = graph.source(first, @intCast(port));
            const from_right = graph.source(second, @intCast(port));
            if ((from_left == null) != (from_right == null)) return false;
            if (from_left) |link| if (link.from != from_right.?.from or link.from_port != from_right.?.from_port) return false;
        }
        return true;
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
        const variadic = graph.kindOf(to).variadic.len > 0;
        // nas entradas que crescem, uma porta além das que existem vai para a livre (é como `load` religa)
        const port: u8 = if (variadic and to_port >= graph.kindOf(to).inputs.len) @intCast(@min(to_port, graph.inputsOf(to).len - 1)) else to_port;
        if (from_port >= graph.kindOf(from).outputs.len or port >= graph.inputsOf(to).len) return error.BadPort;
        if (graph.reaches(to, from)) return error.Cycle;
        graph.disconnect(to, port);
        try graph.links.append(graph.memory(), .{ .from = from, .from_port = from_port, .to = to, .to_port = port });
        if (variadic) try graph.renumber(to);
    }

    /// solta a entrada `port` do bloco `node`
    pub fn disconnect(graph: *Graph, node: u32, port: u8) void {
        for (graph.links.items, 0..) |link, k| if (link.to == node and link.to_port == port) {
            _ = graph.links.orderedRemove(k);
            break;
        };
        if (graph.kindOf(node).variadic.len > 0) graph.renumber(node) catch {};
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
            const ports = graph.inputsOf(@intCast(index)).len;
            // nas entradas que crescem, a última é a livre: basta uma ligada (a primeira delas), ou nenhuma quando
            // elas estão em `optional`
            const needed = if (kind.variadic.len > 0) @min(ports, kind.inputs.len + @intFromBool(!contains(kind.optional, kind.variadic))) else ports;
            for (0..needed) |port| {
                if (port < kind.inputs.len and contains(kind.optional, kind.inputs[port])) continue;
                if (graph.source(@intCast(index), @intCast(port)) == null) return .{ .node = @intCast(index), .port = @intCast(port), .what = .unconnected };
            }
        }
        return null;
    }

    /// os requisitos do bloco `node` que nem os blocos antes dele (seguindo as ligações para trás) nem `context`
    /// entregam; devolve o pedaço de `out` usado
    pub fn missing(graph: *const Graph, node: u32, context: []const []const u8, out: [][]const u8) [][]const u8 {
        var count: usize = 0;
        for (graph.kindOf(node).requires) |need| {
            if (count == out.len) break;
            if (contains(context, need) or graph.providedBefore(node, need, 0)) continue;
            out[count] = need;
            count += 1;
        }
        return out[0..count];
    }

    /// verdadeiro se algum bloco antes de `node` entrega `need`
    fn providedBefore(graph: *const Graph, node: u32, need: []const u8, depth: usize) bool {
        if (depth > graph.nodes.items.len) return false; // o diagrama não tem ciclo, mas sem confiar nisso
        for (graph.links.items) |link| {
            if (link.to != node) continue;
            if (contains(graph.kindOf(link.from).provides, need)) return true;
            if (graph.providedBefore(link.from, need, depth + 1)) return true;
        }
        return false;
    }

    /// o primeiro bloco com um requisito faltando (o bloco e o que falta), ou null
    pub fn firstMissing(graph: *const Graph, context: []const []const u8) ?struct { node: u32, need: []const u8 } {
        var found: [1][]const u8 = undefined;
        for (0..graph.nodes.items.len) |index| {
            const needs = graph.missing(@intCast(index), context, &found);
            if (needs.len > 0) return .{ .node = @intCast(index), .need = needs[0] };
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
        const inputs = graph.inputsOf(node);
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

    /// junta numa fórmula só a conta que chega no bloco `node` (a saída 0): os blocos de conta de antes dele somem
    /// (os que mais ninguém usa) e entra um bloco `formula_id` com o texto da conta, ligado aos blocos de nome de que
    /// ela depende (os blocos sem entrada que dão um nome, e os que dão um nome a uma conta, como um termo).
    /// Devolve o bloco novo
    pub fn collapse(graph: *Graph, node: u32, formula_id: []const u8, param_name: []const u8) Error!u32 {
        const kind = graph.kindOf(node);
        if (kind.formulas.len == 0) return error.BadPort;
        var text: std.Io.Writer.Allocating = .init(graph.memory());
        // o próprio bloco de destino entra na conta; as fontes que dão nome ficam
        try graph.formula(&text.writer, node, 0);
        // quem fica: os blocos que dão nome (e tudo antes deles); quem sai: o resto da árvore, se só ela usa
        const count = graph.nodes.items.len;
        const inside = try graph.arena.child_allocator.alloc(bool, count);
        defer graph.arena.child_allocator.free(inside);
        @memset(inside, false);
        var named: std.ArrayList(struct { name: []const u8, node: u32 }) = .empty;
        try graph.gather(node, inside, &named);
        // um bloco de dentro que alimenta alguém de fora não pode sair: a conta fica com ele por nome? não, ele
        // continua lá para o de fora, e a fórmula repete a conta (não muda o resultado)
        const joined = try graph.add(formula_id, graph.nodes.items[node].x, graph.nodes.items[node].y);
        try graph.setParam(joined, param_name, text.written());
        for (graph.inputsOf(joined), 0..) |port_name, port| {
            for (named.items) |entry| if (std.mem.eql(u8, entry.name, port_name)) {
                try graph.connect(entry.node, 0, joined, @intCast(port));
                break;
            };
        }
        // quem lia o bloco passa a ler a fórmula
        for (graph.links.items) |*link| if (link.from == node and link.from_port == 0) {
            link.from = joined;
        };
        // tira os blocos de dentro que mais ninguém (de fora) usa, do último para o primeiro
        var index = count;
        while (index > 0) {
            index -= 1;
            if (!inside[index]) continue;
            const used_outside = for (graph.links.items) |link| {
                if (link.from == index and link.to < count and !inside[link.to]) break true;
            } else false;
            if (used_outside) continue;
            graph.remove(@intCast(index));
        }
        return @intCast(graph.nodes.items.len - 1); // a fórmula é a última (os que saíram vinham antes dela)
    }

    /// marca a árvore de conta que chega em `node`, parando nos blocos que dão um nome (eles vão para `named`)
    fn gather(graph: *Graph, node: u32, inside: []bool, named: anytype) Error!void {
        if (inside[node]) return;
        inside[node] = true;
        for (0..graph.inputsOf(node).len) |port| {
            const link = graph.source(node, @intCast(port)) orelse continue;
            if (graph.givesName(link.from)) {
                var buffer: [512]u8 = undefined;
                var writer = std.Io.Writer.fixed(&buffer);
                graph.formula(&writer, link.from, link.from_port) catch continue;
                const name = try graph.arena.allocator().dupe(u8, writer.buffered());
                const known = for (named.items) |entry| {
                    if (entry.node == link.from) break true;
                } else false;
                if (!known) try named.append(graph.arena.allocator(), .{ .name = name, .node = link.from });
                continue;
            }
            try graph.gather(link.from, inside, named);
        }
    }

    /// o bloco dá um nome (e não uma conta): a fórmula dele é só um parâmetro e o texto é um nome, não um número
    fn givesName(graph: *const Graph, node: u32) bool {
        const kind = graph.kindOf(node);
        if (kind.formulas.len == 0) return false;
        const template = kind.formulas[0];
        if (!std.mem.startsWith(u8, template, "{p:") or template[template.len - 1] != '}' or std.mem.indexOfScalar(u8, template[1..], '{') != null) return false;
        const value = graph.getParam(node, template[3 .. template.len - 1]) orelse return false;
        return value.len > 0 and isNameStart(value[0]) and isAtom(value);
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

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, name)) return true;
    return false;
}

/// os nomes soltos de uma fórmula, na ordem em que aparecem e sem repetir (não entram números, chamadas de função
/// e os nomes de `reserved`)
pub fn freeNames(memory: std.mem.Allocator, text: []const u8, reserved: []const []const u8, out: *std.ArrayList([]const u8)) !void {
    var k: usize = 0;
    while (k < text.len) {
        if (std.ascii.isDigit(text[k]) or (text[k] == '.' and k + 1 < text.len and std.ascii.isDigit(text[k + 1]))) {
            // um número inteiro, com o expoente (1e-5)
            while (k < text.len and (std.ascii.isDigit(text[k]) or text[k] == '.' or ((text[k] == 'e' or text[k] == 'E') and k + 1 < text.len and (std.ascii.isDigit(text[k + 1]) or text[k + 1] == '-' or text[k + 1] == '+')))) {
                if (text[k] == 'e' or text[k] == 'E') k += 1;
                k += 1;
            }
            continue;
        }
        if (!isNameStart(text[k])) {
            k += 1;
            continue;
        }
        var end = k;
        while (end < text.len and (std.ascii.isAlphanumeric(text[end]) or text[end] == '_' or (text[end] == '.' and end + 1 < text.len and (std.ascii.isAlphanumeric(text[end + 1]) or text[end + 1] == '_')))) end += 1;
        const name = text[k..end];
        k = end;
        var after = end;
        while (after < text.len and text[after] == ' ') after += 1;
        if (after < text.len and text[after] == '(') continue; // uma função
        const skip = for (reserved) |word| {
            if (std.mem.eql(u8, word, name)) break true;
        } else for (out.items) |old| {
            if (std.mem.eql(u8, old, name)) break true;
        } else false;
        if (!skip) try out.append(memory, try memory.dupe(u8, name));
    }
}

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

/// os tamanhos de um bloco na tela, para arrumar o desenho (os mesmos do editor)
pub const Layout = struct {
    width: f32 = 180,
    header: f32 = 26,
    port: f32 = 22,
    footer: f32 = 22,
    /// a folga entre duas colunas e entre dois blocos da mesma coluna
    gap_x: f32 = 90,
    gap_y: f32 = 28,

    /// a altura do bloco `node` (título, uma linha por entrada ou saída, rodapé com o valor)
    pub fn height(layout: Layout, graph: *const Graph, node: u32) f32 {
        const rows: f32 = @floatFromInt(@max(@max(graph.inputsOf(node).len, graph.kindOf(node).outputs.len), 1));
        return layout.header + rows * layout.port + layout.footer;
    }

    fn portY(layout: Layout, port: u8) f32 {
        return layout.header + (@as(f32, @floatFromInt(port)) + 0.5) * layout.port;
    }
};

/// Arruma o desenho em colunas, da esquerda (o que entra) para a direita (o resultado), com o mínimo de ligações
/// cruzadas (desenho em camadas, de Sugiyama, Tagawa e Toda, 1981): (1) cada bloco vai para uma coluna, logo antes
/// de quem usa a saída dele; (2) uma ligação que pula colunas ganha pontos de passagem, um por coluna, que reservam
/// o caminho dela (uma saída usada longe divide os mesmos pontos, como um barramento); (3) a ordem em cada coluna sai
/// da média das posições dos vizinhos (baricentro), ida e volta várias vezes; (4) a altura de cada bloco fica o mais
/// perto possível da porta que o liga, sem encostar no vizinho (mínimos quadrados com ordem, por blocos adjacentes).
pub fn arrange(graph: *Graph, scratch: std.mem.Allocator, layout: Layout) !void {
    const count = graph.nodes.items.len;
    if (count == 0) return;
    var arena_state = std.heap.ArenaAllocator.init(scratch);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // ordem topológica (Kahn); o que sobra num ciclo entra no fim, e as ligações para trás não contam
    const rank = try arena.alloc(usize, count);
    const topo = try arena.alloc(u32, count);
    {
        const indegree = try arena.alloc(u32, count);
        @memset(indegree, 0);
        for (graph.links.items) |link| if (link.from != link.to) {
            indegree[link.to] += 1;
        };
        var placed = try arena.alloc(bool, count);
        @memset(placed, false);
        var filled: usize = 0;
        // as fontes na ordem da altura de agora, para começar perto do desenho que já existe
        var sources: std.ArrayList(u32) = .empty;
        for (0..count) |node| if (indegree[node] == 0) try sources.append(arena, @intCast(node));
        var head: usize = 0;
        while (filled < count) {
            if (head == sources.items.len) { // ciclo: solta o primeiro que falta
                for (0..count) |node| if (!placed[node]) {
                    try sources.append(arena, @intCast(node));
                    break;
                };
            }
            const node = sources.items[head];
            head += 1;
            if (placed[node]) continue;
            placed[node] = true;
            topo[filled] = node;
            rank[node] = filled;
            filled += 1;
            for (graph.links.items) |link| if (link.from == node and link.from != link.to and !placed[link.to]) {
                indegree[link.to] -|= 1;
                if (indegree[link.to] == 0) try sources.append(arena, link.to);
            };
        }
    }
    const forward = struct {
        fn is(ranks: []const usize, link: Link) bool {
            return ranks[link.from] < ranks[link.to];
        }
    }.is;

    // (1) colunas: o caminho mais longo desde as entradas, depois cada bloco empurrado para logo antes de quem o usa
    const column = try arena.alloc(i32, count);
    @memset(column, 0);
    for (topo) |node| for (graph.links.items) |link| if (link.from == node and forward(rank, link)) {
        column[link.to] = @max(column[link.to], column[node] + 1);
    };
    var reverse_at = count;
    while (reverse_at > 0) {
        reverse_at -= 1;
        const node = topo[reverse_at];
        var nearest: ?i32 = null;
        for (graph.links.items) |link| if (link.from == node and forward(rank, link)) {
            nearest = @min(nearest orelse column[link.to], column[link.to]);
        };
        if (nearest) |next| column[node] = @max(column[node], next - 1);
    }
    var columns: usize = 0;
    for (column) |value| columns = @max(columns, @as(usize, @intCast(value)) + 1);

    // (2) os itens: os blocos e os pontos de passagem; cada trecho liga dois itens de colunas vizinhas
    const Item = struct { column: usize, height: f32, y: f32 = 0, key: f32 = 0, place: usize = 0 };
    const Segment = struct { from: usize, from_y: f32, to: usize, to_y: f32 };
    var items: std.ArrayList(Item) = .empty;
    for (0..count) |node| try items.append(arena, .{
        .column = @intCast(column[node]),
        .height = layout.height(graph, @intCast(node)),
        .y = graph.nodes.items[node].y,
    });
    var segments: std.ArrayList(Segment) = .empty;
    // um barramento por saída: os pontos de passagem dela, um por coluna, criados quando alguém longe precisa
    var buses: std.AutoHashMapUnmanaged(u64, std.ArrayList(usize)) = .empty;
    for (graph.links.items) |link| {
        if (!forward(rank, link)) continue;
        const start: usize = @intCast(column[link.from]);
        const end: usize = @intCast(column[link.to]);
        const out_y = layout.portY(link.from_port);
        const in_y = layout.portY(link.to_port);
        if (end == start + 1) {
            try segments.append(arena, .{ .from = link.from, .from_y = out_y, .to = link.to, .to_y = in_y });
            continue;
        }
        const entry = try buses.getOrPut(arena, (@as(u64, link.from) << 8) | link.from_port);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        const bus = entry.value_ptr;
        while (bus.items.len < end - start - 1) { // estende o barramento até a coluna antes do destino
            const point = items.items.len;
            try items.append(arena, .{ .column = start + 1 + bus.items.len, .height = 0, .y = graph.nodes.items[link.from].y + out_y });
            if (bus.items.len == 0)
                try segments.append(arena, .{ .from = link.from, .from_y = out_y, .to = point, .to_y = 0 })
            else
                try segments.append(arena, .{ .from = bus.items[bus.items.len - 1], .from_y = 0, .to = point, .to_y = 0 });
            try bus.append(arena, point);
        }
        try segments.append(arena, .{ .from = bus.items[end - start - 2], .from_y = 0, .to = link.to, .to_y = in_y });
    }

    // (3) a ordem em cada coluna: começa pela altura de agora e segue a média das posições dos vizinhos
    const lists = try arena.alloc(std.ArrayList(usize), columns);
    for (lists) |*list| list.* = .empty;
    for (items.items, 0..) |item, index| try lists[item.column].append(arena, index);
    const all = items.items;
    const by = struct {
        fn key(context: []const Item, left: usize, right: usize) bool {
            return context[left].key < context[right].key;
        }
    };
    for (lists) |list| {
        for (list.items) |index| all[index].key = all[index].y;
        std.mem.sort(usize, list.items, all, by.key);
        for (list.items, 0..) |index, place| all[index].place = place;
    }
    const sums = try arena.alloc(f32, all.len);
    const weights = try arena.alloc(f32, all.len);
    for (0..24) |sweep| {
        const down = sweep % 2 == 0;
        var step: usize = 0;
        while (step < columns) : (step += 1) {
            const current = if (down) step else columns - 1 - step;
            @memset(sums, 0);
            @memset(weights, 0);
            for (segments.items) |segment| {
                const mine, const other, const offset = if (down) .{ segment.to, segment.from, segment.from_y } else .{ segment.from, segment.to, segment.to_y };
                if (all[mine].column != current) continue;
                sums[mine] += @as(f32, @floatFromInt(all[other].place)) + offset / 1000;
                weights[mine] += 1;
            }
            const list = lists[current].items;
            for (list) |index| all[index].key = if (weights[index] > 0) sums[index] / weights[index] else @floatFromInt(all[index].place);
            std.mem.sort(usize, list, all, by.key);
            for (list, 0..) |index, place| all[index].place = place;
        }
    }

    // (4) as alturas: cada item perto de onde os vizinhos o puxam, na ordem da coluna e sem encostar
    for (lists) |list| {
        var y: f32 = 0;
        for (list.items) |index| {
            all[index].y = y;
            y += all[index].height + layout.gap_y;
        }
    }
    const wanted = try arena.alloc(f32, all.len);
    for (0..30) |pass| {
        const down = pass % 2 == 0;
        @memset(sums, 0);
        @memset(weights, 0);
        for (segments.items) |segment| {
            // o item puxado fica com a porta na altura da porta do outro lado
            if (down) {
                sums[segment.to] += all[segment.from].y + segment.from_y - segment.to_y;
                weights[segment.to] += 1;
            } else {
                sums[segment.from] += all[segment.to].y + segment.to_y - segment.from_y;
                weights[segment.from] += 1;
            }
        }
        for (all, 0..) |item, index| wanted[index] = if (weights[index] > 0) sums[index] / weights[index] else item.y;
        for (lists) |list| try settle(arena, all, list.items, wanted, layout.gap_y);
    }

    var top: f32 = std.math.floatMax(f32);
    for (all[0..count]) |item| top = @min(top, item.y);
    for (graph.nodes.items, all[0..count]) |*node, item| {
        node.x = @as(f32, @floatFromInt(item.column)) * (layout.width + layout.gap_x);
        node.y = @round((item.y - top) / 2) * 2;
    }
}

/// As alturas de uma coluna o mais perto de `wanted`, na ordem dada e com `gap` entre um e outro: tirando o espaço
/// que os de cima ocupam, sobra uma sequência que só pode crescer, e a melhor (mínimos quadrados) junta os vizinhos
/// fora de ordem num bloco com a média deles (regressão isotônica, por blocos adjacentes).
fn settle(arena: std.mem.Allocator, all: anytype, list: []const usize, wanted: []const f32, gap: f32) !void {
    if (list.len == 0) return;
    const Pool = struct { sum: f32, size: f32 };
    var pools: std.ArrayList(Pool) = .empty;
    var offsets = try arena.alloc(f32, list.len);
    var offset: f32 = 0;
    for (list, 0..) |index, place| {
        offsets[place] = offset;
        offset += all[index].height + gap;
        try pools.append(arena, .{ .sum = wanted[index] - offsets[place], .size = 1 });
        while (pools.items.len > 1) {
            const last = pools.items[pools.items.len - 1];
            const before = &pools.items[pools.items.len - 2];
            if (before.sum / before.size <= last.sum / last.size) break;
            before.sum += last.sum;
            before.size += last.size;
            _ = pools.pop();
        }
    }
    var place: usize = 0;
    for (pools.items) |pool| {
        const level = pool.sum / pool.size;
        var left = pool.size;
        while (left > 0) : (left -= 1) {
            all[list[place]].y = level + offsets[place];
            place += 1;
        }
    }
}

const test_library = Library{ .kinds = &.{
    .{ .id = "nome", .label = "Nome", .params = &.{.{ .name = "nome", .label = "nome", .kind = .text, .default = "a" }}, .formulas = &.{"{p:nome}"}, .precedence = 255 },
    .{ .id = "livre", .label = "Fórmula livre", .inputs_from_text = true, .reserved = &.{ "pi", "e" }, .params = &.{.{ .name = "texto", .label = "fórmula", .kind = .expression, .default = "a" }}, .formulas = &.{"{e:texto}"} },
    .{ .id = "produto", .label = "Produto", .inputs = &.{ "a", "b" }, .formulas = &.{"{0} * {1}"}, .precedence = 3 },
    .{ .id = "constante", .label = "Constante", .params = &.{.{ .name = "valor", .label = "valor", .default = "1" }}, .formulas = &.{"{p:valor}"} },
    .{ .id = "soma", .label = "Soma", .inputs = &.{ "a", "b" }, .formulas = &.{"{0} + {1}"} },
    .{ .id = "seno", .label = "Seno", .inputs = &.{"a"}, .formulas = &.{"sin({0})"} },
    .{ .id = "formula", .label = "Fórmula", .inputs = &.{ "a", "b" }, .params = &.{.{ .name = "texto", .label = "fórmula", .kind = .expression, .default = "a * b" }}, .formulas = &.{"{e:texto}"} },
    .{ .id = "nota", .label = "Nota", .inputs = &.{"a"}, .outputs = &.{} },
    .{ .id = "busca", .label = "Busca", .variadic = "variável", .outputs = &.{"candidatos"} },
    .{ .id = "refino", .label = "Refino", .inputs = &.{"partida"}, .optional = &.{"partida"}, .variadic = "variável", .outputs = &.{"candidatos"} },
    .{ .id = "montar", .label = "Montar", .inputs = &.{"a"}, .provides = &.{"avião montado"} },
    .{ .id = "decolar", .label = "Decolar", .inputs = &.{"a"}, .requires = &.{ "avião montado", "asa", "controle" } },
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

test "a fórmula tira as entradas do texto e a conta inteira vira uma fórmula só" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var names: std.ArrayList([]const u8) = .empty;
    try freeNames(arena.allocator(), "exp(a)+100*sin(10*b+log(c)) + 1e-5*a + pi + plane.surfaces.wing.x", &.{"pi"}, &names);
    try std.testing.expectEqual(@as(usize, 4), names.items.len);
    try std.testing.expectEqualStrings("c", names.items[2]);
    try std.testing.expectEqualStrings("plane.surfaces.wing.x", names.items[3]);

    var graph = Graph.init(std.testing.allocator, &test_library);
    defer graph.deinit();
    const a = try graph.add("nome", 0, 0);
    try graph.setParam(a, "nome", "massa");
    const b = try graph.add("nome", 0, 100);
    try graph.setParam(b, "nome", "envergadura");
    const two = try graph.add("constante", 0, 200);
    try graph.setParam(two, "valor", "2");
    const product = try graph.add("produto", 200, 0);
    const sine = try graph.add("seno", 400, 0);
    const sum = try graph.add("soma", 600, 0);
    const end = try graph.add("nota", 800, 0);
    try graph.connect(a, 0, product, 0);
    try graph.connect(two, 0, product, 1);
    try graph.connect(product, 0, sine, 0);
    try graph.connect(sine, 0, sum, 0);
    try graph.connect(b, 0, sum, 1);
    try graph.connect(sum, 0, end, 0);
    var before: [128]u8 = undefined;
    const text_before = try formulaText(&graph, sum, &before);
    // junta produto, seno e soma: sobram os dois nomes, a nota e a fórmula (a constante entra no texto)
    const formula = try graph.collapse(sum, "livre", "texto");
    try std.testing.expectEqual(@as(usize, 4), graph.nodes.items.len);
    try std.testing.expectEqualStrings("(sin((massa * 2))) + envergadura", graph.getParam(formula, "texto").?); // aqui os blocos de teste não dizem a força (parênteses sempre)
    try std.testing.expectEqual(@as(usize, 2), graph.inputsOf(formula).len);
    try std.testing.expect(graph.check() == null);
    var after: [128]u8 = undefined;
    try std.testing.expectEqualStrings(text_before, try formulaText(&graph, formula, &after));
    // mudar o texto muda as entradas; a ligação que continua com o nome fica
    try graph.setParam(formula, "texto", "envergadura ^ 2 + c");
    try std.testing.expectEqual(@as(usize, 2), graph.inputsOf(formula).len);
    try std.testing.expect(graph.source(formula, 0) != null); // envergadura
    try std.testing.expect(graph.source(formula, 1) == null); // c, nova
}

test "as entradas que crescem: uma por ligação e uma livre no fim" {
    var graph = Graph.init(std.testing.allocator, &test_library);
    defer graph.deinit();
    const busca = try graph.add("busca", 300, 0);
    try std.testing.expectEqual(@as(usize, 1), graph.inputsOf(busca).len);
    try std.testing.expectEqual(Problem{ .node = busca, .port = 0, .what = .unconnected }, graph.check().?);
    const a = try graph.add("constante", 0, 0);
    const b = try graph.add("constante", 0, 50);
    const c = try graph.add("constante", 0, 100);
    try graph.connect(a, 0, busca, 0);
    try graph.connect(b, 0, busca, 1);
    try graph.connect(c, 0, busca, 9); // além das que existem: vai para a livre
    try std.testing.expectEqual(@as(usize, 4), graph.inputsOf(busca).len);
    try std.testing.expectEqualStrings("+ variável", graph.inputsOf(busca)[3]);
    try std.testing.expect(graph.check() == null);
    graph.disconnect(busca, 1); // b sai; c desce para a entrada 2
    try std.testing.expectEqual(@as(usize, 3), graph.inputsOf(busca).len);
    try std.testing.expectEqual(c, graph.source(busca, 1).?.from);
    graph.remove(a); // a sai; c vira a entrada 1 e os índices descem
    try std.testing.expectEqual(@as(usize, 2), graph.inputsOf(busca).len);
    try std.testing.expectEqual(c - 1, graph.source(busca - 0, 0).?.from);
    var buffer: [2048]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try graph.save(&writer);
    var again = try Graph.load(std.testing.allocator, &test_library, writer.buffered());
    defer again.deinit();
    try std.testing.expectEqual(@as(usize, 2), again.inputsOf(busca).len);
}

test "os requisitos vêm dos blocos antes ou do contexto" {
    var graph = Graph.init(std.testing.allocator, &test_library);
    defer graph.deinit();
    const start = try graph.add("constante", 0, 0);
    const build = try graph.add("montar", 100, 0);
    const takeoff = try graph.add("decolar", 200, 0);
    try graph.connect(start, 0, takeoff, 0);
    var out: [4][]const u8 = undefined;
    // sem montar antes e sem nada no contexto: faltam os três
    try std.testing.expectEqual(@as(usize, 3), graph.missing(takeoff, &.{}, &out).len);
    try graph.connect(start, 0, build, 0);
    try graph.connect(build, 0, takeoff, 0);
    const still = graph.missing(takeoff, &.{"asa"}, &out);
    try std.testing.expectEqual(@as(usize, 1), still.len);
    try std.testing.expectEqualStrings("controle", still[0]);
    try std.testing.expectEqual(takeoff, graph.firstMissing(&.{"asa"}).?.node);
    try std.testing.expect(graph.firstMissing(&.{ "asa", "controle" }) == null);
}

test "entradas fixas antes das que crescem, e a fixa opcional pode ficar solta" {
    var graph = Graph.init(std.testing.allocator, &test_library);
    defer graph.deinit();
    const refine = try graph.add("refino", 300, 0);
    try std.testing.expectEqual(@as(usize, 2), graph.inputsOf(refine).len);
    try std.testing.expectEqualStrings("partida", graph.inputsOf(refine)[0]);
    const a = try graph.add("constante", 0, 0);
    const b = try graph.add("constante", 0, 50);
    try std.testing.expectEqual(Problem{ .node = refine, .port = 1, .what = .unconnected }, graph.check().?);
    try graph.connect(a, 0, refine, 1);
    try std.testing.expect(graph.check() == null); // a partida é opcional
    try graph.connect(b, 0, refine, 0);
    try std.testing.expectEqual(@as(usize, 3), graph.inputsOf(refine).len);
    graph.disconnect(refine, 1);
    try std.testing.expectEqual(@as(usize, 2), graph.inputsOf(refine).len);
    try std.testing.expectEqual(b, graph.source(refine, 0).?.from); // a fixa não se mexe
}

test "reduzir junta os blocos repetidos e quem usava a cópia passa a usar o que fica" {
    const pure_library = Library{ .kinds = test_library.kinds, .pure = true };
    var graph = Graph.init(std.testing.allocator, &pure_library);
    defer graph.deinit();
    const a = try graph.add("nome", 0, 0);
    const half_one = try graph.add("livre", 200, 0);
    try graph.setParam(half_one, "texto", "a / 2");
    const half_two = try graph.add("livre", 200, 100);
    try graph.setParam(half_two, "texto", "a / 2");
    const a_again = try graph.add("nome", 0, 200); // outro "a" igual: some, e as duas metades ficam iguais
    try graph.connect(a, 0, half_one, 0);
    try graph.connect(a_again, 0, half_two, 0);
    const sum = try graph.add("livre", 400, 0);
    try graph.setParam(sum, "texto", "x + y");
    try graph.connect(half_one, 0, sum, 0);
    try graph.connect(half_two, 0, sum, 1);
    try std.testing.expectEqual(@as(u32, 2), graph.reduce());
    try std.testing.expectEqual(@as(usize, 3), graph.nodes.items.len);
    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer text.deinit();
    try graph.formula(&text.writer, @intCast(graph.nodes.items.len - 1), 0);
    try std.testing.expectEqualStrings("(a / 2) + (a / 2)", text.written());
    // numa biblioteca de etapas (não pura), nada junta
    var steps = Graph.init(std.testing.allocator, &test_library);
    defer steps.deinit();
    _ = try steps.add("nome", 0, 0);
    _ = try steps.add("nome", 0, 100);
    try std.testing.expectEqual(@as(u32, 0), steps.reduce());
}

test "arrumar: entradas à esquerda, resultado à direita, sem blocos encostados" {
    var graph = Graph.init(std.testing.allocator, &test_library);
    defer graph.deinit();
    const a = try graph.add("nome", 500, 500);
    const b = try graph.add("nome", -300, 20);
    const sum = try graph.add("livre", 0, 0);
    try graph.setParam(sum, "texto", "a + b");
    try graph.connect(a, 0, sum, 0);
    try graph.connect(b, 0, sum, 1);
    try arrange(&graph, std.testing.allocator, .{});
    const nodes = graph.nodes.items;
    try std.testing.expect(nodes[a].x < nodes[sum].x and nodes[a].x == nodes[b].x);
    const layout: Layout = .{};
    const upper, const lower = if (nodes[a].y < nodes[b].y) .{ a, b } else .{ b, a };
    try std.testing.expect(nodes[upper].y + layout.height(&graph, upper) + layout.gap_y <= nodes[lower].y + 1);
}
