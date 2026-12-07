//! A pontuação do aeroopt: um arquivo `.toml` por regulamento (`aeroopt/pontuacao`), traduzido para o programa de
//! pilha que o núcleo executa (`core.optim.expr`). O arquivo declara as entradas (grandezas que o avaliador entrega,
//! em SI), as constantes, as faixas (degraus, como o fator de decolagem), os termos em ordem, a expressão da nota e
//! as condições de voo válido. As expressões aceitam números, os nomes já definidos, + − × / ^, e min, max, exp,
//! abs; nada mais. Aqui só se traduz: a conta é do núcleo.
//!
//! As entradas ocupam as primeiras vagas, e cada constante, faixa, termo, nota e condição ganha a sua, na ordem do
//! arquivo (como o `aeroopt/scoring.py` de antes, então um arquivo dá o mesmo programa).
//!
//! O leitor de TOML entende só o que os arquivos de pontuação usam: `chave = valor` (texto entre aspas, número ou
//! lista), `[tabela]`, `[tabela.sub]`, `[[lista]]` e os comentários com `#`.
const std = @import("std");
const core = @import("aerosim");
const aircraft_values = @import("../evaluate/aircraft_values.zig");

const expr = core.optim.expr;
const types = core.optim.types;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;

/// os arquivos que vêm com o programa (o navegador não tem a pasta)
pub const bundled = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "sae_br_2026_micro", .text = @embedFile("../pontuacao/sae_br_2026_micro.toml") },
    .{ .name = "sae_br_2026_regular", .text = @embedFile("../pontuacao/sae_br_2026_regular.toml") },
};

/// as grandezas que o avaliador entrega para a nota (SI)
pub const Quantity = enum {
    mtow,
    pv,
    cp,
    ee,
    c_lapes,
    c_liq,
    m_bat,
    s_to,
    b,
    n_sup,

    /// a grandeza com este nome (`null`: o avaliador não entrega)
    pub fn named(name: []const u8) ?Quantity {
        return std.meta.stringToEnum(Quantity, name);
    }
};

/// uma entrada da nota: uma grandeza do avaliador ou um número do avião montado pelo caminho
/// (`aircraft_values.zig`; o índice é o de `Scoring.path_names`)
pub const Input = union(enum) {
    quantity: Quantity,
    path: usize,
};

/// uma condição de voo válido
pub const Validity = struct {
    slot: usize,
    comparison: Comparison,
    value: f64,
    text: []const u8, // a expressão, para o motivo
    source: []const u8, // de onde vem (a regra do regulamento)
};

pub const Comparison = enum {
    at_most,
    at_least,
    equal,

    /// a comparação pelo símbolo do arquivo
    pub fn fromSymbol(sign: []const u8) ?Comparison {
        if (std.mem.eql(u8, sign, "≤") or std.mem.eql(u8, sign, "<=")) return .at_most;
        if (std.mem.eql(u8, sign, "≥") or std.mem.eql(u8, sign, ">=")) return .at_least;
        if (std.mem.eql(u8, sign, "=")) return .equal;
        return null;
    }

    /// verdadeiro quando `value` cumpre o limite
    pub fn holds(comparison: Comparison, value: f64, limit: f64) bool {
        return switch (comparison) {
            .at_most => value <= limit,
            .at_least => value >= limit,
            .equal => @abs(value - limit) <= 1e-9 * @max(1, @abs(limit)),
        };
    }
};

/// o que o regulamento muda nas etapas (`[[modulo]]` do arquivo): uma restrição do avião (`grandeza`, uma chave do
/// registro: "s_to" é a pista do MTOW e a distância do obstáculo no 6GDL, "b" a envergadura...) ou um número das
/// condições e das regras do projeto (`campo`, "requirements.obstacle_h" é a altura do obstáculo do 6GDL)
pub const Module = struct {
    quantity: []const u8 = "",
    field: []const u8 = "",
    comparison: Comparison = .at_most,
    value: f64 = 0,
    source: []const u8 = "",
};

/// a pontuação pronta: o programa e onde ficam a nota, os termos e as condições
pub const Scoring = struct {
    name: []const u8 = "",
    source: []const u8 = "",
    program: types.Program = .{},
    slot_names: []const []const u8 = &.{},
    inputs: []const Input = &.{},
    path_names: []const []const u8 = &.{}, // os caminhos dos números do avião que a nota lê (o avaliador entrega na ordem)
    score_slot: usize = 0,
    terms: []const usize = &.{}, // as vagas dos termos (os fatores da nota)
    validity: []const Validity = &.{},
    modules: []const Module = &.{}, // o que o regulamento muda nas etapas

    /// o resultado de um avião
    pub const Result = struct {
        score: f64,
        valid: bool,
        broken: usize, // quantas condições de voo válido falharam
        first_broken: ?usize, // a primeira que falhou
        slots: [types.max_slots]f64,
    };

    /// a nota de um avião: `values` dá cada grandeza do avaliador e `path_values` os números de `path_names`
    pub fn evaluate(scoring: *const Scoring, values: std.EnumArray(Quantity, f64), path_values: []const f64) Result {
        var slots: [types.max_slots]f64 = @splat(std.math.nan(f64));
        for (scoring.inputs, 0..) |input, k| slots[k] = switch (input) {
            .quantity => |quantity| values.get(quantity),
            .path => |index| if (index < path_values.len) path_values[index] else std.math.nan(f64),
        };
        expr.run(&scoring.program, &slots);
        var broken: usize = 0;
        var first: ?usize = null;
        for (scoring.validity, 0..) |condition, k| {
            if (condition.comparison.holds(slots[condition.slot], condition.value)) continue;
            broken += 1;
            if (first == null) first = k;
        }
        return .{ .score = slots[scoring.score_slot], .valid = broken == 0, .broken = broken, .first_broken = first, .slots = slots };
    }
};

pub const Error = error{
    CannotRead,
    BadToml,
    NoInputs,
    UnknownInput,
    NoScore,
    BadExpression,
    UnknownName,
    RepeatedName,
    BadTier,
    BadComparison,
    TooBig,
    OutOfMemory,
};

/// "MTOW" ou "EE": maximizar uma grandeza só
pub fn objective(memory: std.mem.Allocator, quantity: Quantity) Error!Scoring {
    var program: types.Program = .{ .n_inputs = 1, .n_slots = 2, .n_ops = 2 };
    program.ops[0] = @intFromEnum(types.Op.load);
    program.args[0] = 0;
    program.ops[1] = @intFromEnum(types.Op.store);
    program.args[1] = 1;
    const names = try memory.dupe([]const u8, &.{ @tagName(quantity), "nota" });
    return .{ .name = try std.fmt.allocPrint(memory, "maximizar {s}", .{@tagName(quantity)}), .program = program, .slot_names = names, .inputs = try memory.dupe(Input, &.{.{ .quantity = quantity }}), .score_slot = 1 };
}

/// a pontuação do problema: "MTOW" e "EE" são objetivos simples; senão, o nome de um arquivo (sem `.toml`) em
/// `aeroopt/pontuacao` ou um caminho
pub fn load(memory: std.mem.Allocator, io: std.Io, spec: []const u8) Error!Scoring {
    return loadWith(memory, io, spec, .{});
}

/// uma grandeza criada pelo usuário: um nome e a conta (com os nomes do catálogo e as outras criadas antes dela)
pub const Extra = struct { name: []const u8, text: []const u8 };

/// uma restrição sobre uma grandeza criada pelo usuário: entra como mais uma condição de voo válido
pub const Rule = struct { name: []const u8, comparison: Comparison, value: f64 };

/// o que o problema acrescenta a qualquer pontuação: as grandezas criadas e as restrições sobre elas
pub const Additions = struct {
    quantities: []const Extra = &.{},
    rules: []const Rule = &.{},
};

/// `load` com as grandezas criadas pelo usuário: a pontuação pode usar o nome delas como entrada
pub fn loadWith(memory: std.mem.Allocator, io: std.Io, spec: []const u8, additions: Additions) Error!Scoring {
    const plain = additions.quantities.len == 0 and additions.rules.len == 0;
    // os objetivos simples viram um arquivo de uma linha, para receber as grandezas criadas
    inline for (.{ .{ "MTOW", Quantity.mtow }, .{ "EE", Quantity.ee } }) |pair| if (std.ascii.eqlIgnoreCase(spec, pair[0])) {
        if (plain) return objective(memory, pair[1]);
        const text = "entradas = [\"" ++ @tagName(pair[1]) ++ "\"]\n[nota]\nexpressao = \"" ++ @tagName(pair[1]) ++ "\"\n";
        return compileWith(memory, text, additions);
    };
    const text = try sourceText(memory, io, spec) orelse return error.CannotRead;
    return compileWith(memory, text, additions);
}

/// um texto de pontuação dado de fora, pelo nome com que o problema chama (quem ajuda numa sala recebe do mestre os
/// mesmos textos que ele usou, e não depende dos arquivos da própria máquina)
pub const Provided = struct { name: []const u8, text: []const u8 };

/// os textos dados de fora; vêm antes dos arquivos
pub var provided: []const Provided = &.{};

/// o texto da pontuação `spec`: o dado de fora, o arquivo (`spec.toml`, `pontuacao/`, `aeroopt/pontuacao/`) ou o que
/// vem dentro do programa; nulo se nenhum
pub fn sourceText(memory: std.mem.Allocator, io: std.Io, spec: []const u8) error{OutOfMemory}!?[]const u8 {
    for (provided) |item| if (std.mem.eql(u8, item.name, spec)) return item.text;
    const stem = if (std.mem.endsWith(u8, spec, ".toml")) spec[0 .. spec.len - 5] else spec;
    const candidates = [_][]const u8{ "{s}.toml", "pontuacao/{s}.toml", "aeroopt/pontuacao/{s}.toml" };
    inline for (candidates) |pattern| {
        const path = try std.fmt.allocPrint(memory, pattern, .{stem});
        if (std.Io.Dir.cwd().readFileAlloc(io, path, memory, .limited(1 << 20))) |text| return text else |_| {}
    }
    const base = std.fs.path.stem(stem);
    for (bundled) |file| if (std.mem.eql(u8, file.name, base)) return file.text;
    return null;
}

// ------------------------------------------------------------------ o leitor de TOML (o pedaço que se usa)

/// lê o texto em uma árvore (as tabelas guardam a ordem do arquivo)
pub fn parseToml(memory: std.mem.Allocator, text: []const u8) Error!Value {
    var root: ObjectMap = .empty;
    var current: *ObjectMap = &root;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "[[")) {
            if (!std.mem.endsWith(u8, line, "]]")) return error.BadToml;
            const name = std.mem.trim(u8, line[2 .. line.len - 2], " ");
            const gop = try root.getOrPut(memory, try memory.dupe(u8, name));
            if (!gop.found_existing) gop.value_ptr.* = .{ .array = std.json.Array.init(memory) };
            if (gop.value_ptr.* != .array) return error.BadToml;
            try gop.value_ptr.array.append(.{ .object = .empty });
            current = &gop.value_ptr.array.items[gop.value_ptr.array.items.len - 1].object;
        } else if (line[0] == '[') {
            if (line[line.len - 1] != ']') return error.BadToml;
            current = &root;
            var parts = std.mem.splitScalar(u8, line[1 .. line.len - 1], '.');
            while (parts.next()) |part| {
                const name = std.mem.trim(u8, part, " ");
                const gop = try current.getOrPut(memory, try memory.dupe(u8, name));
                if (!gop.found_existing) gop.value_ptr.* = .{ .object = .empty };
                if (gop.value_ptr.* != .object) return error.BadToml;
                current = &gop.value_ptr.object;
            }
        } else {
            const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.BadToml;
            const key = std.mem.trim(u8, line[0..equals], " \t");
            var reader: ValueReader = .{ .text = std.mem.trim(u8, line[equals + 1 ..], " \t"), .memory = memory };
            const value = try reader.value();
            try current.put(memory, try memory.dupe(u8, key), value);
        }
    }
    return .{ .object = root };
}

/// a linha sem o comentário (um `#` fora das aspas)
fn stripComment(line: []const u8) []const u8 {
    var quoted = false;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        if (line[i] == '\\' and quoted) {
            i += 1;
        } else if (line[i] == '"') {
            quoted = !quoted;
        } else if (line[i] == '#' and !quoted) return line[0..i];
    }
    return line;
}

const ValueReader = struct {
    text: []const u8,
    at: usize = 0,
    memory: std.mem.Allocator,

    fn skipSpace(reader: *ValueReader) void {
        while (reader.at < reader.text.len and (reader.text[reader.at] == ' ' or reader.text[reader.at] == '\t')) reader.at += 1;
    }

    fn value(reader: *ValueReader) Error!Value {
        reader.skipSpace();
        if (reader.at >= reader.text.len) return error.BadToml;
        switch (reader.text[reader.at]) {
            '"' => {
                reader.at += 1;
                var out: std.ArrayList(u8) = .empty;
                while (reader.at < reader.text.len and reader.text[reader.at] != '"') : (reader.at += 1) {
                    if (reader.text[reader.at] == '\\' and reader.at + 1 < reader.text.len) reader.at += 1;
                    try out.append(reader.memory, reader.text[reader.at]);
                }
                if (reader.at >= reader.text.len) return error.BadToml;
                reader.at += 1;
                return .{ .string = out.items };
            },
            '[' => {
                reader.at += 1;
                var list = std.json.Array.init(reader.memory);
                while (true) {
                    reader.skipSpace();
                    if (reader.at >= reader.text.len) return error.BadToml;
                    if (reader.text[reader.at] == ']') {
                        reader.at += 1;
                        return .{ .array = list };
                    }
                    try list.append(try reader.value());
                    reader.skipSpace();
                    if (reader.at < reader.text.len and reader.text[reader.at] == ',') reader.at += 1;
                }
            },
            else => {
                const start = reader.at;
                while (reader.at < reader.text.len and reader.text[reader.at] != ',' and reader.text[reader.at] != ']' and reader.text[reader.at] != ' ') reader.at += 1;
                const word = reader.text[start..reader.at];
                if (std.mem.eql(u8, word, "true")) return .{ .bool = true };
                if (std.mem.eql(u8, word, "false")) return .{ .bool = false };
                const number = std.fmt.parseFloat(f64, word) catch return error.BadToml;
                return .{ .float = number };
            },
        }
    }
};

// ------------------------------------------------------------------ o tradutor para o programa do núcleo

const Compiler = struct {
    memory: std.mem.Allocator,
    program: types.Program = .{},
    slots: std.ArrayList([]const u8) = .empty,
    depth: i32 = 0,
    too_big: bool = false,

    fn emit(compiler: *Compiler, op: types.Op, arg: usize, push: i32) void {
        const n: usize = @intCast(compiler.program.n_ops);
        if (n == types.max_ops) {
            compiler.too_big = true;
            return;
        }
        compiler.program.ops[n] = @intFromEnum(op);
        compiler.program.args[n] = @intCast(arg);
        compiler.program.n_ops += 1;
        compiler.depth += push;
        if (compiler.depth > types.max_stack) compiler.too_big = true;
    }

    fn slot(compiler: *Compiler, name: []const u8) Error!usize {
        if (compiler.find(name) != null) return error.RepeatedName;
        if (compiler.slots.items.len == types.max_slots) return error.TooBig;
        try compiler.slots.append(compiler.memory, try compiler.memory.dupe(u8, name));
        return compiler.slots.items.len - 1;
    }

    fn find(compiler: *const Compiler, name: []const u8) ?usize {
        for (compiler.slots.items, 0..) |known, k| if (std.mem.eql(u8, known, name)) return k;
        return null;
    }

    fn constant(compiler: *Compiler, number: f64) Error!usize {
        const n: usize = @intCast(compiler.program.n_consts);
        for (compiler.program.consts[0..n], 0..) |known, k| if (known == number) return k;
        if (n == types.max_consts) return error.TooBig;
        compiler.program.consts[n] = number;
        compiler.program.n_consts += 1;
        return n;
    }

    fn store(compiler: *Compiler, name: []const u8) Error!usize {
        const index = try compiler.slot(name);
        compiler.emit(.store, index, -1);
        return index;
    }

    /// traduz uma expressão do arquivo (o resultado fica no topo da pilha)
    fn expression(compiler: *Compiler, text: []const u8) Error!void {
        var parser: Parser = .{ .text = text, .compiler = compiler };
        try parser.comparison();
        parser.skipSpace();
        if (parser.at != text.len) return error.BadExpression;
    }
};

/// expressão = soma; soma = produto (± produto)*; produto = sinal (× ou / sinal)*; sinal = (−|+) sinal | potência;
/// potência = átomo (^ sinal)?; átomo = número | nome | função(argumentos) | (soma). O `^` pega antes do sinal da
/// esquerda (−x^2 = −(x^2)), como o `**` do Python que o arquivo usava
const Parser = struct {
    text: []const u8,
    at: usize = 0,
    compiler: *Compiler,

    fn skipSpace(parser: *Parser) void {
        while (parser.at < parser.text.len and (parser.text[parser.at] == ' ' or parser.text[parser.at] == '\t')) parser.at += 1;
    }

    fn peek(parser: *Parser) u8 {
        parser.skipSpace();
        return if (parser.at < parser.text.len) parser.text[parser.at] else 0;
    }

    /// soma (< ≤ > ≥ == != soma)?: a comparação dá 1 ou 0 (para o `se` e para multiplicar um termo)
    fn comparison(parser: *Parser) Error!void {
        try parser.sum();
        parser.skipSpace();
        const rest = parser.text[parser.at..];
        const operators = [_]struct { []const u8, types.Op }{
            .{ "<=", .less_equal }, .{ ">=", .greater_equal }, .{ "==", .equal }, .{ "!=", .not_equal },
            .{ "≤", .less_equal },  .{ "≥", .greater_equal }, .{ "≠", .not_equal }, .{ "<", .less },
            .{ ">", .greater },
        };
        for (operators) |entry| if (std.mem.startsWith(u8, rest, entry[0])) {
            parser.at += entry[0].len;
            try parser.sum();
            parser.compiler.emit(entry[1], 0, -1);
            return;
        };
    }

    fn sum(parser: *Parser) Error!void {
        try parser.product();
        while (true) {
            const sign = parser.peek();
            if (sign != '+' and sign != '-') return;
            parser.at += 1;
            try parser.product();
            parser.compiler.emit(if (sign == '+') .add else .sub, 0, -1);
        }
    }

    fn product(parser: *Parser) Error!void {
        try parser.signed();
        while (true) {
            const sign = parser.peek();
            if (sign != '*' and sign != '/') return;
            parser.at += 1;
            try parser.signed();
            parser.compiler.emit(if (sign == '*') .mul else .div, 0, -1);
        }
    }

    fn signed(parser: *Parser) Error!void {
        const sign = parser.peek();
        if (sign == '-' or sign == '+') {
            parser.at += 1;
            try parser.signed();
            if (sign == '-') parser.compiler.emit(.neg, 0, 0);
            return;
        }
        try parser.power();
    }

    fn power(parser: *Parser) Error!void {
        try parser.atom();
        if (parser.peek() == '^') {
            parser.at += 1;
            try parser.signed();
            parser.compiler.emit(.pow, 0, -1);
        }
    }

    fn atom(parser: *Parser) Error!void {
        const first = parser.peek();
        if (first == '(') {
            parser.at += 1;
            try parser.comparison();
            if (parser.peek() != ')') return error.BadExpression;
            parser.at += 1;
            return;
        }
        const start = parser.at;
        if (std.ascii.isDigit(first) or first == '.') {
            while (parser.at < parser.text.len and (std.ascii.isDigit(parser.text[parser.at]) or parser.text[parser.at] == '.' or
                ((parser.text[parser.at] == 'e' or parser.text[parser.at] == 'E') and parser.at + 1 < parser.text.len and (std.ascii.isDigit(parser.text[parser.at + 1]) or parser.text[parser.at + 1] == '-'))))
            {
                if (parser.text[parser.at] == 'e' or parser.text[parser.at] == 'E') parser.at += 1;
                parser.at += 1;
            }
            const number = std.fmt.parseFloat(f64, parser.text[start..parser.at]) catch return error.BadExpression;
            parser.compiler.emit(.@"const", try parser.compiler.constant(number), 1);
            return;
        }
        if (!(std.ascii.isAlphabetic(first) or first == '_')) return error.BadExpression;
        // um nome pode ter pontos (o caminho de um número do avião: plane.surfaces.wing.x)
        while (parser.at < parser.text.len and (std.ascii.isAlphanumeric(parser.text[parser.at]) or parser.text[parser.at] == '_' or
            (parser.text[parser.at] == '.' and parser.at + 1 < parser.text.len and (std.ascii.isAlphanumeric(parser.text[parser.at + 1]) or parser.text[parser.at + 1] == '_')))) parser.at += 1;
        const name = parser.text[start..parser.at];
        if (parser.peek() == '(') {
            parser.at += 1;
            const function = findFunction(name) orelse return error.BadExpression;
            var count: usize = 0;
            while (true) {
                try parser.comparison();
                count += 1;
                // mín e máx aceitam quantos argumentos vierem: cada um a mais é mais um mín/máx com o de antes
                if (function.arity == 0 and count > 1) parser.compiler.emit(function.op, 0, -1);
                const next = parser.peek();
                parser.at += 1;
                if (next == ')') break;
                if (next != ',') return error.BadExpression;
            }
            switch (function.arity) {
                0 => if (count < 2) return error.BadExpression,
                1 => {
                    if (count != 1) return error.BadExpression;
                    parser.compiler.emit(function.op, 0, 0);
                },
                2 => {
                    if (count != 2) return error.BadExpression;
                    parser.compiler.emit(function.op, 0, -1);
                },
                else => {
                    if (count != 3) return error.BadExpression;
                    parser.compiler.emit(function.op, 0, -2);
                },
            }
            return;
        }
        const index = parser.compiler.find(name) orelse {
            // as constantes da matemática, se o arquivo não tem um nome igual
            const known = [_]struct { []const u8, f64 }{ .{ "pi", std.math.pi }, .{ "e", std.math.e } };
            for (known) |entry| if (std.mem.eql(u8, entry[0], name)) {
                parser.compiler.emit(.@"const", try parser.compiler.constant(entry[1]), 1);
                return;
            };
            return error.UnknownName;
        };
        parser.compiler.emit(.load, index, 1);
    }
};

/// verdadeiro se `name` é uma das grandezas criadas pelo usuário
fn isExtra(extras: []const Extra, name: []const u8) bool {
    for (extras) |extra| if (std.mem.eql(u8, extra.name, name)) return true;
    return false;
}

/// uma função que a expressão aceita: `arity` 0 = mín/máx (dois ou mais argumentos), 1, 2 ou 3 (o `se`)
const Function = struct { name: []const u8, op: types.Op, arity: u8 };

/// as funções, com os nomes em inglês e em português; ângulos em radianos
pub const functions = [_]Function{
    .{ .name = "min", .op = .min, .arity = 0 },     .{ .name = "max", .op = .max, .arity = 0 },
    .{ .name = "exp", .op = .exp, .arity = 1 },     .{ .name = "abs", .op = .abs, .arity = 1 },
    .{ .name = "log", .op = .log, .arity = 1 },     .{ .name = "ln", .op = .log, .arity = 1 },
    .{ .name = "log10", .op = .log10, .arity = 1 }, .{ .name = "sqrt", .op = .sqrt, .arity = 1 },
    .{ .name = "raiz", .op = .sqrt, .arity = 1 },   .{ .name = "sin", .op = .sin, .arity = 1 },
    .{ .name = "sen", .op = .sin, .arity = 1 },     .{ .name = "cos", .op = .cos, .arity = 1 },
    .{ .name = "tan", .op = .tan, .arity = 1 },     .{ .name = "asin", .op = .asin, .arity = 1 },
    .{ .name = "acos", .op = .acos, .arity = 1 },   .{ .name = "atan", .op = .atan, .arity = 1 },
    .{ .name = "atan2", .op = .atan2, .arity = 2 }, .{ .name = "floor", .op = .floor, .arity = 1 },
    .{ .name = "ceil", .op = .ceil, .arity = 1 },   .{ .name = "se", .op = .select, .arity = 3 },
    .{ .name = "if", .op = .select, .arity = 3 },
};

fn findFunction(name: []const u8) ?Function {
    for (functions) |function| if (std.mem.eql(u8, function.name, name)) return function;
    return null;
}

fn textOf(object: ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    return if (value == .string) value.string else null;
}

fn numberOf(value: Value) ?f64 {
    return switch (value) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        else => null,
    };
}

/// traduz o texto de um arquivo de pontuação
pub fn compile(memory: std.mem.Allocator, text: []const u8) Error!Scoring {
    return compileWith(memory, text, .{});
}

/// os nomes que uma conta lê (sem as funções e os números), na ordem, sem repetir
pub fn namesIn(memory: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    while (at < text.len) {
        const first = text[at];
        if (std.ascii.isDigit(first) or first == '.') {
            while (at < text.len and (std.ascii.isAlphanumeric(text[at]) or text[at] == '.')) at += 1;
            continue;
        }
        if (!(std.ascii.isAlphabetic(first) or first == '_')) {
            at += 1;
            continue;
        }
        const start = at;
        while (at < text.len and (std.ascii.isAlphanumeric(text[at]) or text[at] == '_' or
            (text[at] == '.' and at + 1 < text.len and (std.ascii.isAlphanumeric(text[at + 1]) or text[at + 1] == '_')))) at += 1;
        const name = text[start..at];
        var after = at;
        while (after < text.len and text[after] == ' ') after += 1;
        if (after < text.len and text[after] == '(') continue; // uma função
        const seen = for (names.items) |known| {
            if (std.mem.eql(u8, known, name)) break true;
        } else false;
        if (!seen) try names.append(memory, name);
    }
    return names.items;
}

/// `compile` com as grandezas criadas pelo usuário (`extras`): cada uma vira um termo calculado antes dos do arquivo,
/// e o que elas leem entra nas entradas; uma entrada do arquivo com o nome de uma delas não é lida do avaliador
pub fn compileWith(memory: std.mem.Allocator, text: []const u8, additions: Additions) Error!Scoring {
    const extras = additions.quantities;
    const tree = try parseToml(memory, text);
    const root = tree.object;
    var compiler: Compiler = .{ .memory = memory };
    // as entradas
    const entries = root.get("entradas") orelse return error.NoInputs;
    if (entries != .array or entries.array.items.len == 0) return error.NoInputs;
    var quantities: std.ArrayList(Input) = .empty;
    var paths: std.ArrayList([]const u8) = .empty;
    for (entries.array.items) |entry| {
        if (entry != .string) return error.NoInputs;
        if (isExtra(extras, entry.string)) continue; // calculada aqui (abaixo), não vem do avaliador
        if (Quantity.named(entry.string)) |quantity| {
            try quantities.append(memory, .{ .quantity = quantity });
        } else if (aircraft_values.valid(entry.string)) {
            try quantities.append(memory, .{ .path = paths.items.len });
            try paths.append(memory, try memory.dupe(u8, entry.string));
        } else return error.UnknownInput;
        _ = try compiler.slot(entry.string);
    }
    // o que as grandezas do usuário leem (e o arquivo não lê) também é entrada
    for (extras) |extra| for (try namesIn(memory, extra.text)) |name| {
        if (compiler.find(name) != null or isExtra(extras, name)) continue;
        if (Quantity.named(name)) |quantity| {
            try quantities.append(memory, .{ .quantity = quantity });
        } else if (aircraft_values.valid(name)) {
            try quantities.append(memory, .{ .path = paths.items.len });
            try paths.append(memory, try memory.dupe(u8, name));
        } else continue; // pi, e ou um nome que não existe (a conta acusa)
        _ = try compiler.slot(name);
    };
    compiler.program.n_inputs = @intCast(quantities.items.len);
    // as grandezas do usuário, na ordem (uma pode ler as de antes)
    for (extras) |extra| {
        try compiler.expression(extra.text);
        _ = try compiler.store(extra.name);
    }
    // as constantes
    if (root.get("constantes")) |constants| if (constants == .object) {
        var it = constants.object.iterator();
        while (it.next()) |entry| {
            const number = numberOf(entry.value_ptr.*) orelse return error.BadToml;
            compiler.emit(.@"const", try compiler.constant(number), 1);
            _ = try compiler.store(entry.key_ptr.*);
        }
    };
    // as faixas
    if (root.get("faixas")) |tiers| if (tiers == .object) {
        var it = tiers.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .object) return error.BadTier;
            const tier_object = entry.value_ptr.object;
            const limits = tier_object.get("limites") orelse return error.BadTier;
            const values = tier_object.get("valores") orelse return error.BadTier;
            if (limits != .array or values != .array or limits.array.items.len != values.array.items.len or limits.array.items.len == 0) return error.BadTier;
            if (limits.array.items.len > types.max_steps) return error.TooBig;
            const index: usize = @intCast(compiler.program.n_tiers);
            if (index == types.max_tiers) return error.TooBig;
            var tier: types.Tier = .{ .n = @intCast(limits.array.items.len), .outside = if (tier_object.get("fora")) |outside| numberOf(outside) orelse 0 else 0 };
            for (limits.array.items, values.array.items, 0..) |limit, value, k| {
                tier.limits[k] = numberOf(limit) orelse return error.BadTier;
                tier.values[k] = numberOf(value) orelse return error.BadTier;
                if (k > 0 and tier.limits[k] < tier.limits[k - 1]) return error.BadTier;
            }
            compiler.program.tiers[index] = tier;
            compiler.program.n_tiers += 1;
            try compiler.expression(textOf(tier_object, "grandeza") orelse return error.BadTier);
            compiler.emit(.tier, index, 0);
            _ = try compiler.store(entry.key_ptr.*);
        }
    };
    // os termos
    var terms: std.ArrayList(usize) = .empty;
    if (root.get("termos")) |list| if (list == .object) {
        var it = list.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .string) return error.BadExpression;
            try compiler.expression(entry.value_ptr.string);
            try terms.append(memory, try compiler.store(entry.key_ptr.*));
        }
    };
    // a nota
    const score = root.get("nota") orelse return error.NoScore;
    if (score != .object) return error.NoScore;
    try compiler.expression(textOf(score.object, "expressao") orelse return error.NoScore);
    const score_slot = try compiler.store("nota");
    // as condições de voo válido
    var validity: std.ArrayList(Validity) = .empty;
    if (root.get("validade")) |list| if (list == .array) for (list.array.items, 0..) |item, k| {
        if (item != .object) return error.BadToml;
        const text_expression = textOf(item.object, "expressao") orelse return error.BadExpression;
        try compiler.expression(text_expression);
        const name = try std.fmt.allocPrint(memory, "validade_{d}", .{k + 1});
        try validity.append(memory, .{
            .slot = try compiler.store(name),
            .comparison = Comparison.fromSymbol(textOf(item.object, "op") orelse "") orelse return error.BadComparison,
            .value = if (item.object.get("valor")) |limit| numberOf(limit) orelse return error.BadToml else return error.BadToml,
            .text = text_expression,
            .source = textOf(item.object, "fonte") orelse "",
        });
    };
    // as restrições do problema sobre as grandezas criadas: mais condições de voo válido
    for (additions.rules, 0..) |rule, k| {
        try compiler.expression(rule.name);
        const name = try std.fmt.allocPrint(memory, "restrição_{d}", .{k + 1});
        try validity.append(memory, .{ .slot = try compiler.store(name), .comparison = rule.comparison, .value = rule.value, .text = rule.name, .source = try std.fmt.allocPrint(memory, "restrição: {s}", .{rule.name}) });
    }
    // o que o regulamento muda nas etapas
    var modules: std.ArrayList(Module) = .empty;
    if (root.get("modulo")) |list| if (list == .array) for (list.array.items) |item| {
        if (item != .object) return error.BadToml;
        const quantity = textOf(item.object, "grandeza") orelse "";
        const field = textOf(item.object, "campo") orelse "";
        if ((quantity.len == 0) == (field.len == 0)) return error.BadToml; // um dos dois
        try modules.append(memory, .{
            .quantity = quantity,
            .field = field,
            .comparison = if (textOf(item.object, "op")) |sign| Comparison.fromSymbol(sign) orelse return error.BadComparison else .at_most,
            .value = if (item.object.get("valor")) |limit| numberOf(limit) orelse return error.BadToml else return error.BadToml,
            .source = textOf(item.object, "fonte") orelse "",
        });
    };
    if (compiler.too_big) return error.TooBig;
    compiler.program.n_slots = @intCast(compiler.slots.items.len);
    if (expr.check(&compiler.program) != .ok) return error.BadExpression;
    return .{
        .name = textOf(root, "nome") orelse "",
        .source = textOf(root, "fonte") orelse "",
        .program = compiler.program,
        .slot_names = compiler.slots.items,
        .inputs = quantities.items,
        .path_names = paths.items,
        .score_slot = score_slot,
        .terms = terms.items,
        .validity = validity.items,
        .modules = modules.items,
    };
}

/// o texto das seções `[[modulo]]` de um arquivo de pontuação, como estão (o editor de blocos não as desenha e as
/// leva junto ao gravar)
pub fn modulesText(memory: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var inside = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, trimmed, "[")) inside = std.mem.eql(u8, trimmed, "[[modulo]]");
        if (std.mem.startsWith(u8, trimmed, "# ---- o desenho")) inside = false;
        if (!inside) continue;
        if (std.mem.eql(u8, trimmed, "[[modulo]]")) try out.append(memory, '\n');
        try out.appendSlice(memory, line);
        try out.append(memory, '\n');
    }
    return out.items;
}

test "a nota da Micro 2026 de um avião, conferida à mão" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const scoring = try compile(arena.allocator(), bundled[0].text);
    try std.testing.expectEqual(@as(usize, 5), scoring.inputs.len);
    var values = std.EnumArray(Quantity, f64).initFill(0);
    values.set(.cp, 1.2); // metade de água (0,6 kg: uma garrafa de 1 L), metade de LAPES
    values.set(.pv, 1.0);
    values.set(.m_bat, 0.3);
    values.set(.s_to, 3.0);
    values.set(.b, 1.8);
    const result = scoring.evaluate(values, &.{});
    // à mão (eq. 9.1 a 9.4): CP_M = 2 · 0,6 = 1,2; EE = 1,2; F_Bat com P_Bat = 300 g; F_Dec = 170 (3 m entre 1 e 4 m);
    // F_PV = 1,05 e F_PQ = 1; PD = 0 (b = 1800 mm)
    const battery_factor = 0.85 / (0.85 + @exp((300.0 - 298.0) / 37.7 - 4.8));
    const expected = 1.05 * battery_factor * 170.0 * std.math.pow(f64, 1.2, 0.08) * (0.095 / (0.1 + @exp(-1.2)) + 0.4);
    try std.testing.expectApproxEqRel(expected, result.score, 1e-12);
    try std.testing.expect(result.valid);
    // a envergadura 60 mm acima do limite: o voo não vale (NC[9.6.0.1]) e perde 0,4 por mm acima de 1800
    values.set(.b, 1.86);
    const wide = scoring.evaluate(values, &.{});
    try std.testing.expect(!wide.valid);
    try std.testing.expectApproxEqAbs(expected - 0.4 * 60.0, wide.score, 1e-9);
    // pouca carga: a água não fica abaixo de uma garrafa de 500 mL (0,15 kg); com 0,2 kg, o LAPES leva 0,05 e
    // CP_M = 2 · 0,05; sem carga para a garrafa, o voo não vale (9.3: as duas cargas no mesmo voo)
    values.set(.b, 1.8);
    values.set(.cp, 0.2);
    const light = scoring.evaluate(values, &.{});
    const light_cp: f64 = 2 * 0.05;
    const light_expected = 1.05 * battery_factor * 170.0 * std.math.pow(f64, light_cp, 0.08) * (0.095 / (0.1 + @exp(-light_cp)) + 0.4);
    try std.testing.expectApproxEqRel(light_expected, light.score, 1e-9);
    values.set(.cp, 0.1);
    try std.testing.expect(!scoring.evaluate(values, &.{}).valid);
    // muita carga: a água para em 4,5 kg (três garrafas de 2 L) e o resto vai no LAPES; CP_M = 2 · 4,5
    values.set(.cp, 12);
    values.set(.pv, 3);
    const heavy = scoring.evaluate(values, &.{});
    const heavy_expected = 1.05 * battery_factor * 170.0 * std.math.pow(f64, 9.0, 0.08) * (0.095 / (0.1 + @exp(-3.0)) + 0.4);
    try std.testing.expectApproxEqRel(heavy_expected, heavy.score, 1e-9);
}

test "a Regular 2026 compila e o MTOW é um objetivo simples" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const regular = try compile(arena.allocator(), bundled[1].text);
    try std.testing.expectEqual(@as(usize, 1), regular.validity.len);
    // N acima de 3 conta como 3 (7.7.4): a mesma nota com 3 e com 4 superfícies
    var surfaces = std.EnumArray(Quantity, f64).initFill(0);
    surfaces.set(.cp, 8);
    surfaces.set(.pv, 4);
    surfaces.set(.s_to, 40);
    surfaces.set(.b, 3);
    surfaces.set(.n_sup, 3);
    const three = regular.evaluate(surfaces, &.{}).score;
    surfaces.set(.n_sup, 4);
    try std.testing.expectEqual(three, regular.evaluate(surfaces, &.{}).score);
    const simple = try objective(arena.allocator(), .mtow);
    var values = std.EnumArray(Quantity, f64).initFill(0);
    values.set(.mtow, 7.5);
    try std.testing.expectEqual(@as(f64, 7.5), simple.evaluate(values, &.{}).score);
}

test "qualquer álgebra: trigonometria, log, raiz, comparação e se" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\entradas = ["b", "mtow"]
        \\[termos]
        \\angulo = "atan2(1, 1)"
        \\onda = "sen(pi / 6) + cos(0) + tan(angulo)"
        \\escala = "log(e ^ 2) + log10(1000) + raiz(16)"
        \\grande = "se(b >= 1.8, 100, se(b < 1, 0, 50))"
        \\mista = "(mtow > 2) * 10 + min(3, 1, 2) + max(floor(2.7), ceil(2.1))"
        \\[nota]
        \\expressao = "onda + escala + grande + mista"
    ;
    const scoring = try compile(arena.allocator(), text);
    var values = std.EnumArray(Quantity, f64).initFill(0);
    values.set(.b, 1.5);
    values.set(.mtow, 2.5);
    // onda = 0,5 + 1 + 1 = 2,5; escala = 2 + 3 + 4 = 9; grande = 50 (1 ≤ b < 1,8); mista = 10 + 1 + 3 = 14
    try std.testing.expectApproxEqAbs(@as(f64, 2.5 + 9 + 50 + 14), scoring.evaluate(values, &.{}).score, 1e-12);
    values.set(.b, 2.0);
    values.set(.mtow, 1.0);
    try std.testing.expectApproxEqAbs(@as(f64, 2.5 + 9 + 100 + 4), scoring.evaluate(values, &.{}).score, 1e-12);
}

test "entradas pelo caminho do avião montado: campo, papel e índice" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\entradas = ["mtow", "plane.surfaces.wing.x", "plane.surfaces.1.z"]
        \\[termos]
        \\braco = "plane.surfaces.wing.x * 10 + se(plane.surfaces.1.z > 0, 1, 0)"
        \\[nota]
        \\expressao = "mtow + braco"
    ;
    const scoring = try compile(arena.allocator(), text);
    try std.testing.expectEqual(@as(usize, 2), scoring.path_names.len);
    try std.testing.expectEqualStrings("plane.surfaces.wing.x", scoring.path_names[0]);
    var values = std.EnumArray(Quantity, f64).initFill(0);
    values.set(.mtow, 3.0);
    try std.testing.expectApproxEqAbs(@as(f64, 3 + 2.5 + 1), scoring.evaluate(values, &.{ 0.25, 0.1 }).score, 1e-12);
    try std.testing.expectError(error.UnknownInput, compile(arena.allocator(), "entradas = [\"plane.nada\"]\n[nota]\nexpressao = \"1\"\n"));
}

test "expressões erradas são recusadas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    try std.testing.expectError(error.UnknownName, compile(memory, "entradas = [\"b\"]\n[nota]\nexpressao = \"b + x\"\n"));
    try std.testing.expectError(error.BadExpression, compile(memory, "entradas = [\"b\"]\n[nota]\nexpressao = \"seno(b)\"\n"));
    try std.testing.expectError(error.BadExpression, compile(memory, "entradas = [\"b\"]\n[nota]\nexpressao = \"se(b > 1, 2)\"\n"));
    try std.testing.expectError(error.UnknownInput, compile(memory, "entradas = [\"altura\"]\n[nota]\nexpressao = \"1\"\n"));
}

test "o regulamento muda as etapas: a pista, o obstáculo e a envergadura" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const regular = try compile(arena.allocator(), bundled[1].text);
    var runway = false;
    var obstacle = false;
    for (regular.modules) |item| {
        if (std.mem.eql(u8, item.quantity, "s_to")) runway = item.value == 55 and item.comparison == .at_most;
        if (std.mem.eql(u8, item.field, "requirements.obstacle_h")) obstacle = item.value == 0.9;
    }
    try std.testing.expect(runway and obstacle);
    const kept = try modulesText(arena.allocator(), bundled[1].text);
    try std.testing.expect(std.mem.indexOf(u8, kept, "requirements.obstacle_h") != null and std.mem.indexOf(u8, kept, "[nota]") == null);
}

test "grandezas criadas pelo usuário: viram termos, puxam as entradas delas e as restrições viram condições" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const extras = [_]Extra{
        .{ .name = "sobra", .text = "mtow - pv" },
        .{ .name = "sobra_dobro", .text = "2 * sobra" },
    };
    const rules = [_]Rule{.{ .name = "sobra", .comparison = .at_least, .value = 1 }};
    // a nota lê a grandeza criada pelo nome, como uma entrada
    const text = "entradas = [\"sobra_dobro\"]\n[nota]\nexpressao = \"sobra_dobro\"\n";
    const scoring = try compileWith(memory, text, .{ .quantities = &extras, .rules = &rules });
    var values = std.EnumArray(Quantity, f64).initFill(0);
    values.set(.mtow, 3);
    values.set(.pv, 1.5);
    const good = scoring.evaluate(values, &.{});
    try std.testing.expectEqual(@as(f64, 3), good.score);
    try std.testing.expect(good.valid);
    values.set(.pv, 2.5); // sobra 0,5 < 1: a restrição falha
    const bad = scoring.evaluate(values, &.{});
    try std.testing.expect(!bad.valid);
    try std.testing.expectEqualStrings("restrição: sobra", scoring.validity[bad.first_broken.?].source);
    // os objetivos simples também recebem as grandezas
    const simple = try loadWith(memory, std.testing.io, "MTOW", .{ .quantities = &extras, .rules = &rules });
    try std.testing.expect(!simple.evaluate(values, &.{}).valid);
    try std.testing.expectEqual(@as(usize, 2), (try namesIn(memory, "max(mtow, 2) + built.wing.span * pi")).len - 1);
}
