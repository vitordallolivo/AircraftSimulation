//! As variáveis e as restrições do problema numa planilha (`.xlsx`) ou num JSON, para editar fora e trazer de volta,
//! e as massas padrão por ano de projeto (a massa da asa por área, a do tubo, os sistemas...), uma coluna por ano.
//!
//!     Variáveis       chave | variável | unidade | grupo | tipo | livre | mínimo | máximo | opções | valor do avião
//!     Restrições      chave | grandeza | unidade | sinal | valor | tolerância | ligada   (e embaixo: ajuste | valor)
//!     Massas padrão   chave | grandeza | unidade | 2024 | 2025 | 2026 ...
//!     Equipamentos    equipamento | massa (kg) | quantidade | total (kg)
//!
//! A lista de equipamentos (servos, receptor, fiação...) fica no problema (`params.equipamentos`); a soma dela é a
//! massa dos sistemas do avião aberto.
//!
//! Ao trazer de volta, cada linha muda a variável ou a restrição da mesma chave (uma que o problema não tem entra);
//! as linhas de chave desconhecida ficam de fora. As massas de todos os anos ficam no problema
//! (`params["massas_padrão"]`), e as do ano do projeto (o do nome do problema, senão o último da planilha) vão para o
//! avião aberto.
const std = @import("std");
const design = @import("design");
const core = @import("aerosim");
const problem_mod = @import("problem.zig");
const inputs = @import("inputs.zig");
const link = @import("project_link.zig");

const registry = design.registry;
const store = design.store;
const xlsx = core.xlsx;
const xlsx_writer = core.xlsx_writer;
const Problem = problem_mod.Problem;
const Value = std.json.Value;

/// o formato do arquivo, pela extensão
pub const Format = enum {
    xlsx,
    json,

    /// o formato pelo nome do arquivo (`null`: nem planilha nem JSON)
    pub fn of(path: []const u8) ?Format {
        if (std.ascii.endsWithIgnoreCase(path, ".xlsx")) return .xlsx;
        if (std.ascii.endsWithIgnoreCase(path, ".json")) return .json;
        return null;
    }
};

/// as massas padrão: as entradas das regras que são massa (as que mudam de um ano de projeto para outro)
pub const standard_masses = [_][]const u8{ "rules.wing_density", "rules.tail_density", "rules.boom_density", "rules.fuselage_density", "rules.systems_mass", "rules.gear_mass" };

/// os ajustes das restrições que não são uma grandeza (a geometria e a estabilidade), na aba Restrições
const settings = [_]struct { section: []const u8, key: []const u8, kind: enum { toggle, number } }{
    .{ .section = "geometria", .key = "ligada", .kind = .toggle },
    .{ .section = "geometria", .key = "rotação", .kind = .number },
    .{ .section = "geometria", .key = "folga", .kind = .number },
    .{ .section = "geometria", .key = "folga_hélice", .kind = .number },
    .{ .section = "geometria", .key = "uma_peça", .kind = .toggle },
    .{ .section = "estabilidade", .key = "ligada", .kind = .toggle },
    .{ .section = "estabilidade", .key = "nível", .kind = .number },
};

/// o que entrou ao trazer um arquivo de volta
pub const Imported = struct { variables: usize = 0, constraints: usize = 0, years: usize = 0, year: []const u8 = "", equipment: usize = 0 };

/// um item da lista de equipamentos
pub const Equipment = struct { name: []const u8, mass: f64, count: f64 = 1 };

// ------------------------------------------------------------------ gravar

/// o arquivo com as variáveis, as restrições e as massas padrão do problema
pub fn exportBytes(memory: std.mem.Allocator, io: std.Io, problem: *const Problem, project: ?*store.Project, format: Format) ![]const u8 {
    return switch (format) {
        .xlsx => exportXlsx(memory, io, problem, project),
        .json => exportJson(memory, io, problem, project),
    };
}

fn exportXlsx(memory: std.mem.Allocator, io: std.Io, problem: *const Problem, project: ?*store.Project) ![]const u8 {
    var variables_sheet = xlsx_writer.Sheet{ .name = "Variáveis" };
    var constraints_sheet = xlsx_writer.Sheet{ .name = "Restrições" };
    var masses_sheet = xlsx_writer.Sheet{ .name = "Massas padrão" };
    var equipment_sheet = xlsx_writer.Sheet{ .name = "Equipamentos" };
    var buffer: [128]u8 = undefined;

    // as variáveis: todas as entradas do catálogo, com o que o problema diz de cada uma
    const variable_headers = [_][]const u8{ "chave", "variável", "unidade", "grupo", "tipo", "livre", "mínimo", "máximo", "opções (separadas por ;)", "valor do avião" };
    try title(memory, &variables_sheet, try text(memory, "Variáveis: {s}", .{problem.name}), variable_headers.len);
    try headers(memory, &variables_sheet, &variable_headers);
    var row: u32 = 4;
    for (&inputs.all) |*item| {
        const found = problem.variable(item.key);
        try variables_sheet.text(memory, row, 1, item.key, .boxed);
        try variables_sheet.text(memory, row, 2, item.label, .label);
        try variables_sheet.text(memory, row, 3, item.unit, .boxed);
        try variables_sheet.text(memory, row, 4, item.group.label(), .boxed);
        try variables_sheet.text(memory, row, 5, item.kind.label(), .boxed);
        try variables_sheet.text(memory, row, 6, if (found) |v| (if (v.free) "sim" else "não") else "não", .value);
        if (item.kind != .list) {
            try variables_sheet.number(memory, row, 7, if (found) |v| v.lower else item.lower, .value);
            try variables_sheet.number(memory, row, 8, if (found) |v| v.upper else item.upper, .value);
        }
        if (found) |v| if (v.options.len > 0) try variables_sheet.text(memory, row, 9, try std.mem.join(memory, "; ", v.options), .value);
        if (project) |opened| try variables_sheet.text(memory, row, 10, try memory.dupe(u8, link.valueText(&buffer, opened, item)), .boxed);
        row += 1;
    }
    for (variable_headers, 1..) |caption, column| try variables_sheet.width(memory, @intCast(column), @max(@as(f32, @floatFromInt(caption.len)) + 2, if (column == 2) @as(f32, 34) else 12));

    // as restrições: as do problema e as grandezas que faltam (desligadas)
    const constraint_headers = [_][]const u8{ "chave", "grandeza", "unidade", "sinal", "valor", "tolerância", "ligada" };
    try title(memory, &constraints_sheet, "Restrições", constraint_headers.len);
    try headers(memory, &constraints_sheet, &constraint_headers);
    row = 4;
    for (problem.constraints) |item| {
        try constraintRow(memory, &constraints_sheet, row, item);
        row += 1;
    }
    for (registry.quantities) |quantity| if (findConstraint(problem, quantity.key) == null) {
        try constraintRow(memory, &constraints_sheet, row, .{ .key = quantity.key, .active = false });
        row += 1;
    };
    row += 1;
    try constraints_sheet.text(memory, row, 1, "ajuste", .header);
    try constraints_sheet.text(memory, row, 2, "valor", .header);
    row += 1;
    for (settings) |setting| {
        try constraints_sheet.text(memory, row, 1, try text(memory, "{s}.{s}", .{ setting.section, setting.key }), .label);
        const section = problem.param(setting.section);
        const value = if (section) |found| (if (found == .object) found.object.get(setting.key) else null) else null;
        switch (setting.kind) {
            .toggle => try constraints_sheet.text(memory, row, 2, if (value) |found| (if (found == .bool and found.bool) "sim" else "não") else "", .value),
            .number => if (value) |found| if (numberOf(found)) |number| try constraints_sheet.number(memory, row, 2, number, .value),
        }
        row += 1;
    }
    for (constraint_headers, 1..) |caption, column| try constraints_sheet.width(memory, @intCast(column), @max(@as(f32, @floatFromInt(caption.len)) + 2, if (column == 2) @as(f32, 34) else 14));

    // as massas padrão: uma coluna por ano
    const years = try massYears(memory, io, problem, project);
    try title(memory, &masses_sheet, "Massas padrão por ano de projeto", 3 + years.len);
    try masses_sheet.text(memory, 3, 1, "chave", .header);
    try masses_sheet.text(memory, 3, 2, "grandeza", .header);
    try masses_sheet.text(memory, 3, 3, "unidade", .header);
    for (years, 0..) |year, k| try masses_sheet.text(memory, 3, @intCast(4 + k), year.name, .header);
    for (standard_masses, 0..) |key, i| {
        const item = inputs.find(key).?;
        const mass_row: u32 = @intCast(4 + i);
        try masses_sheet.text(memory, mass_row, 1, key, .boxed);
        try masses_sheet.text(memory, mass_row, 2, item.label, .label);
        try masses_sheet.text(memory, mass_row, 3, item.unit, .boxed);
        for (years, 0..) |year, k| if (year.values[i]) |value| try masses_sheet.number(memory, mass_row, @intCast(4 + k), value, .value);
    }
    try masses_sheet.width(memory, 1, 24);
    try masses_sheet.width(memory, 2, 34);

    // os equipamentos e a soma deles
    const listed = try equipmentOf(memory, problem);
    try title(memory, &equipment_sheet, "Equipamentos (a soma é a massa dos sistemas)", 4);
    try headers(memory, &equipment_sheet, &.{ "equipamento", "massa (kg)", "quantidade", "total (kg)" });
    var total: f64 = 0;
    for (listed, 0..) |item, i| {
        const item_row: u32 = @intCast(4 + i);
        try equipment_sheet.text(memory, item_row, 1, item.name, .label);
        try equipment_sheet.number(memory, item_row, 2, item.mass, .value);
        try equipment_sheet.number(memory, item_row, 3, item.count, .value);
        try equipment_sheet.number(memory, item_row, 4, item.mass * item.count, .number);
        total += item.mass * item.count;
    }
    try equipment_sheet.text(memory, @intCast(4 + listed.len), 1, "soma", .header);
    try equipment_sheet.number(memory, @intCast(4 + listed.len), 4, total, .orange_value);
    try equipment_sheet.width(memory, 1, 30);
    return xlsx_writer.write(memory, &.{ variables_sheet, constraints_sheet, masses_sheet, equipment_sheet });
}

fn constraintRow(memory: std.mem.Allocator, sheet: *xlsx_writer.Sheet, row: u32, item: problem_mod.Constraint) !void {
    const quantity = registry.quantity(item.key);
    try sheet.text(memory, row, 1, item.key, .boxed);
    try sheet.text(memory, row, 2, quantity.label, .label);
    try sheet.text(memory, row, 3, quantity.unit, .boxed);
    try sheet.text(memory, row, 4, item.comparison.symbol(), .value);
    try sheet.number(memory, row, 5, item.value, .value);
    try sheet.number(memory, row, 6, item.tolerance, .value);
    try sheet.text(memory, row, 7, if (item.active) "sim" else "não", .value);
}

fn title(memory: std.mem.Allocator, sheet: *xlsx_writer.Sheet, caption: []const u8, columns: usize) !void {
    try sheet.text(memory, 1, 1, caption, .title);
    try sheet.merge(memory, 1, 1, 1, @intCast(@max(columns, 2)), .title);
}

fn headers(memory: std.mem.Allocator, sheet: *xlsx_writer.Sheet, captions: []const []const u8) !void {
    for (captions, 1..) |caption, column| try sheet.text(memory, 3, @intCast(column), caption, .header);
}

/// o JSON: o mesmo formato do `.opt.json`, só com as variáveis, as restrições e os ajustes delas
fn exportJson(memory: std.mem.Allocator, io: std.Io, problem: *const Problem, project: ?*store.Project) ![]const u8 {
    var params: std.json.ObjectMap = .empty;
    for ([_][]const u8{ "geometria", "estabilidade", "equipamentos" }) |name| if (problem.param(name)) |value| try params.put(memory, name, value);
    try params.put(memory, "massas_padrão", try massesValue(memory, try massYears(memory, io, problem, project), yearOf(problem, io)));
    const subset: Problem = .{ .name = problem.name, .variables = problem.variables, .constraints = problem.constraints, .scoring = problem.scoring, .evaluator = problem.evaluator, .params = .{ .object = params } };
    return problem_mod.write(memory, &subset);
}

// ------------------------------------------------------------------ ler de volta

/// traz de volta um arquivo gravado por `exportBytes` (ou editado fora): muda o problema e, com as massas padrão,
/// o avião aberto
pub fn importBytes(memory: std.mem.Allocator, io: std.Io, problem: *Problem, project: ?*store.Project, bytes: []const u8, format: Format) !Imported {
    var imported: Imported = .{};
    switch (format) {
        .xlsx => {
            const book = try xlsx.Workbook.parse(memory, bytes);
            if (book.sheet("Variáveis")) |sheet| imported.variables = try readVariables(memory, problem, sheet);
            if (book.sheet("Restrições")) |sheet| imported.constraints = try readConstraints(memory, problem, sheet);
            if (book.sheet("Massas padrão")) |sheet| imported.years = try readMasses(memory, problem, sheet);
            if (book.sheet("Equipamentos")) |sheet| imported.equipment = try readEquipment(memory, problem, sheet);
        },
        .json => {
            const other = try problem_mod.parse(memory, bytes);
            for (other.variables) |item| {
                if (inputs.find(item.key) == null) continue;
                const target = problem.variable(item.key) orelse try appendVariable(memory, problem, inputs.find(item.key).?);
                target.free = item.free;
                target.lower = item.lower;
                target.upper = item.upper;
                target.options = item.options;
                imported.variables += 1;
            }
            for (other.constraints) |item| {
                const target = try constraintSlot(memory, problem, item.key);
                target.* = item;
                imported.constraints += 1;
            }
            for ([_][]const u8{ "geometria", "estabilidade", "massas_padrão", "equipamentos" }) |name| if (other.param(name)) |value| try putParam(memory, problem, name, value);
            imported.equipment = (try equipmentOf(memory, problem)).len;
            if (other.param("massas_padrão")) |value| if (value == .object) if (value.object.get("anos")) |years| if (years == .object) {
                imported.years = years.object.count();
            };
        },
    }
    if (imported.years > 0) imported.year = applyMasses(problem, project, io);
    _ = applyEquipment(problem, project);
    return imported;
}

/// a linha dos títulos (a que tem "chave" na coluna A) e a coluna de cada título
const Header = struct {
    row: u32,
    columns: [16][]const u8 = @splat(""),
    numbers: [16][32]u8 = undefined, // os títulos que são número (os anos)
    count: u32 = 0,

    /// acha a linha dos títulos e lê os títulos em `header` (que não muda de lugar: os títulos-número moram nele)
    fn find(sheet: xlsx.Sheet, header: *Header) bool {
        var row: u32 = 1;
        while (row <= @min(sheet.lastRow(), 20)) : (row += 1) {
            const first = sheet.at(row, 1) orelse continue;
            if (first != .text or !std.ascii.eqlIgnoreCase(std.mem.trim(u8, first.text, " "), "chave")) continue;
            header.* = .{ .row = row };
            var index: u32 = 1;
            while (index <= @min(sheet.lastColumn(), 16)) : (index += 1) {
                header.columns[index - 1] = if (sheet.at(row, index)) |cell| cellText(cell, &header.numbers[index - 1]) else "";
                header.count = index;
            }
            return true;
        }
        return false;
    }

    /// a coluna (de 1) cujo título começa com `name`
    fn column(header: Header, name: []const u8) ?u32 {
        for (header.columns[0..header.count], 1..) |caption, index| if (std.ascii.startsWithIgnoreCase(caption, name)) return @intCast(index);
        return null;
    }
};

fn readVariables(memory: std.mem.Allocator, problem: *Problem, sheet: xlsx.Sheet) !usize {
    var scratch: [32]u8 = undefined;
    var header: Header = undefined;
    if (!Header.find(sheet, &header)) return 0;
    const free_column = header.column("livre");
    const lower_column = header.column("mínimo");
    const upper_column = header.column("máximo");
    const options_column = header.column("opções");
    var count: usize = 0;
    var row = header.row + 1;
    while (row <= sheet.lastRow()) : (row += 1) {
        const key = if (sheet.at(row, 1)) |cell| std.mem.trim(u8, cellText(cell, &scratch), " ") else continue;
        const item = inputs.find(key) orelse continue;
        const variable = problem.variable(key) orelse try appendVariable(memory, problem, item);
        if (free_column) |column| if (sheet.at(row, column)) |cell| {
            variable.free = yes(cell);
        };
        if (item.kind != .list) {
            if (lower_column) |column| if (sheet.at(row, column)) |cell| if (cell.asNumber()) |number| {
                variable.lower = number;
            };
            if (upper_column) |column| if (sheet.at(row, column)) |cell| if (cell.asNumber()) |number| {
                variable.upper = number;
            };
        }
        if (options_column) |column| {
            var options: std.ArrayList([]const u8) = .empty;
            if (sheet.at(row, column)) |cell| {
                var parts = std.mem.tokenizeScalar(u8, cellText(cell, &scratch), ';');
                while (parts.next()) |part| {
                    const option = std.mem.trim(u8, part, " \t");
                    if (option.len > 0) try options.append(memory, try memory.dupe(u8, option));
                }
            }
            if (item.kind == .list) variable.options = options.items;
        }
        count += 1;
    }
    return count;
}

fn readConstraints(memory: std.mem.Allocator, problem: *Problem, sheet: xlsx.Sheet) !usize {
    var scratch: [32]u8 = undefined;
    var header: Header = undefined;
    if (!Header.find(sheet, &header)) return 0;
    const sign_column = header.column("sinal");
    const value_column = header.column("valor");
    const tolerance_column = header.column("tolerância");
    const active_column = header.column("ligada");
    var count: usize = 0;
    var row = header.row + 1;
    while (row <= sheet.lastRow()) : (row += 1) {
        const first = std.mem.trim(u8, if (sheet.at(row, 1)) |cell| cellText(cell, &scratch) else "", " ");
        if (std.ascii.eqlIgnoreCase(first, "ajuste")) return count + try readSettings(memory, problem, sheet, row + 1);
        if (first.len == 0) continue;
        if (!isQuantity(first)) continue;
        const target = try constraintSlot(memory, problem, first);
        if (sign_column) |column| if (sheet.at(row, column)) |cell| {
            target.comparison = comparisonOf(cellText(cell, &scratch));
        };
        if (value_column) |column| if (sheet.at(row, column)) |cell| if (cell.asNumber()) |number| {
            target.value = number;
        };
        if (tolerance_column) |column| if (sheet.at(row, column)) |cell| if (cell.asNumber()) |number| {
            target.tolerance = number;
        };
        if (active_column) |column| if (sheet.at(row, column)) |cell| {
            target.active = yes(cell);
        };
        count += 1;
    }
    return count;
}

/// as linhas "geometria.rotação | 12" embaixo das restrições
fn readSettings(memory: std.mem.Allocator, problem: *Problem, sheet: xlsx.Sheet, first_row: u32) !usize {
    var scratch: [32]u8 = undefined;
    var row = first_row;
    while (row <= sheet.lastRow()) : (row += 1) {
        const name = std.mem.trim(u8, if (sheet.at(row, 1)) |cell| cellText(cell, &scratch) else "", " ");
        const cell = sheet.at(row, 2) orelse continue;
        for (settings) |setting| {
            const dot = std.mem.indexOfScalar(u8, name, '.') orelse break;
            if (!std.mem.eql(u8, name[0..dot], setting.section) or !std.mem.eql(u8, name[dot + 1 ..], setting.key)) continue;
            const value: Value = switch (setting.kind) {
                .toggle => .{ .bool = yes(cell) },
                .number => .{ .float = cell.asNumber() orelse break },
            };
            try putIn(memory, problem, setting.section, setting.key, value);
        }
    }
    return 0;
}

fn readMasses(memory: std.mem.Allocator, problem: *Problem, sheet: xlsx.Sheet) !usize {
    var scratch: [32]u8 = undefined;
    var header: Header = undefined;
    if (!Header.find(sheet, &header)) return 0;
    const first_year = (header.column("unidade") orelse 3) + 1;
    var years: std.json.ObjectMap = .empty;
    var column = first_year;
    while (column <= header.count) : (column += 1) {
        const year = std.mem.trim(u8, header.columns[column - 1], " ");
        if (year.len == 0) continue;
        var values: std.json.ObjectMap = .empty;
        var row = header.row + 1;
        while (row <= sheet.lastRow()) : (row += 1) {
            const key = std.mem.trim(u8, if (sheet.at(row, 1)) |cell| cellText(cell, &scratch) else "", " ");
            if (inputs.find(key) == null) continue;
            const cell = sheet.at(row, column) orelse continue;
            const number = cell.asNumber() orelse continue;
            try values.put(memory, try memory.dupe(u8, key), .{ .float = number });
        }
        if (values.count() > 0) try years.put(memory, try memory.dupe(u8, year), .{ .object = values });
    }
    if (years.count() == 0) return 0;
    var masses: std.json.ObjectMap = .empty;
    try masses.put(memory, "anos", .{ .object = years });
    try putParam(memory, problem, "massas_padrão", .{ .object = masses });
    return years.count();
}

/// a aba Equipamentos: uma linha por item até a linha "soma"
fn readEquipment(memory: std.mem.Allocator, problem: *Problem, sheet: xlsx.Sheet) !usize {
    var scratch: [32]u8 = undefined;
    var items: std.ArrayList(Equipment) = .empty;
    var row: u32 = 1;
    var started = false;
    while (row <= sheet.lastRow()) : (row += 1) {
        const first = std.mem.trim(u8, if (sheet.at(row, 1)) |cell| cellText(cell, &scratch) else "", " ");
        if (!started) {
            started = std.ascii.eqlIgnoreCase(first, "equipamento");
            continue;
        }
        if (std.ascii.eqlIgnoreCase(first, "soma")) break;
        if (first.len == 0) continue;
        const mass = if (sheet.at(row, 2)) |cell| cell.asNumber() orelse continue else continue;
        const count = if (sheet.at(row, 3)) |cell| cell.asNumber() orelse 1 else 1;
        try items.append(memory, .{ .name = try memory.dupe(u8, first), .mass = mass, .count = count });
    }
    if (!started) return 0;
    try setEquipment(memory, problem, items.items);
    return items.items.len;
}

// ------------------------------------------------------------------ equipamentos

/// a lista de equipamentos do problema
pub fn equipmentOf(memory: std.mem.Allocator, problem: *const Problem) ![]Equipment {
    var items: std.ArrayList(Equipment) = .empty;
    const listed = problem.param("equipamentos") orelse return items.items;
    if (listed != .array) return items.items;
    for (listed.array.items) |entry| {
        if (entry != .object) continue;
        const name = if (entry.object.get("nome")) |value| (if (value == .string) value.string else "") else "";
        const mass = if (entry.object.get("massa")) |value| numberOf(value) orelse 0 else 0;
        const count = if (entry.object.get("quantidade")) |value| numberOf(value) orelse 1 else 1;
        try items.append(memory, .{ .name = name, .mass = mass, .count = count });
    }
    return items.items;
}

/// troca a lista de equipamentos do problema
pub fn setEquipment(memory: std.mem.Allocator, problem: *Problem, items: []const Equipment) !void {
    var list = try std.json.Array.initCapacity(memory, items.len);
    for (items) |item| {
        var entry: std.json.ObjectMap = .empty;
        try entry.put(memory, "nome", .{ .string = try memory.dupe(u8, item.name) });
        try entry.put(memory, "massa", .{ .float = item.mass });
        try entry.put(memory, "quantidade", .{ .float = item.count });
        list.appendAssumeCapacity(.{ .object = entry });
    }
    try putParam(memory, problem, "equipamentos", .{ .array = list });
}

/// a soma da lista (`null` sem lista)
pub fn equipmentTotal(memory: std.mem.Allocator, problem: *const Problem) ?f64 {
    const items = equipmentOf(memory, problem) catch return null;
    if (items.len == 0) return null;
    var total: f64 = 0;
    for (items) |item| total += item.mass * item.count;
    return total;
}

/// põe a soma da lista de equipamentos na massa dos sistemas do avião aberto; devolve a soma (`null` sem lista)
pub fn applyEquipment(problem: *const Problem, project: ?*store.Project) ?f64 {
    const opened = project orelse return null;
    var buffer: [16 << 10]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const total = equipmentTotal(fixed.allocator(), problem) orelse return null;
    store.setNumber(opened, opened.section("rules"), "systems_mass", total) catch return null;
    return total;
}

// ------------------------------------------------------------------ massas por ano

/// um ano de projeto e as massas dele (`null`: sem valor naquele ano)
const Year = struct { name: []const u8, values: [standard_masses.len]?f64 };

/// os anos que o problema guarda e, com o avião aberto, o ano do projeto com as massas dele
fn massYears(memory: std.mem.Allocator, io: std.Io, problem: *const Problem, project: ?*store.Project) ![]Year {
    var years: std.ArrayList(Year) = .empty;
    if (problem.param("massas_padrão")) |masses| if (masses == .object) if (masses.object.get("anos")) |stored| if (stored == .object) {
        var entries = stored.object.iterator();
        while (entries.next()) |entry| {
            var year: Year = .{ .name = entry.key_ptr.*, .values = @splat(null) };
            if (entry.value_ptr.* == .object) for (standard_masses, 0..) |key, i| {
                if (entry.value_ptr.object.get(key)) |value| year.values[i] = numberOf(value);
            };
            try years.append(memory, year);
        }
    };
    if (project) |opened| {
        const name = yearOf(problem, io);
        const index = for (years.items, 0..) |year, i| {
            if (std.mem.eql(u8, year.name, name)) break i;
        } else blk: {
            try years.append(memory, .{ .name = try memory.dupe(u8, name), .values = @splat(null) });
            break :blk years.items.len - 1;
        };
        for (standard_masses, 0..) |key, i| if (link.valueNumber(opened, inputs.find(key).?)) |value| {
            years.items[index].values[i] = value;
        };
    }
    std.mem.sort(Year, years.items, {}, struct {
        fn less(_: void, a: Year, b: Year) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.less);
    return years.items;
}

fn massesValue(memory: std.mem.Allocator, years: []const Year, chosen: []const u8) !Value {
    var stored: std.json.ObjectMap = .empty;
    for (years) |year| {
        var values: std.json.ObjectMap = .empty;
        for (standard_masses, year.values) |key, value| if (value) |number| try values.put(memory, key, .{ .float = number });
        try stored.put(memory, year.name, .{ .object = values });
    }
    var masses: std.json.ObjectMap = .empty;
    try masses.put(memory, "ano", .{ .string = chosen });
    try masses.put(memory, "anos", .{ .object = stored });
    return .{ .object = masses };
}

/// o ano do projeto: o primeiro 19xx ou 20xx do nome do problema, senão o ano de hoje
pub fn yearOf(problem: *const Problem, io: std.Io) []const u8 {
    const name = problem.name;
    var i: usize = 0;
    while (i + 4 <= name.len) : (i += 1) {
        const digits = name[i .. i + 4];
        const starts_word = i == 0 or !std.ascii.isDigit(name[i - 1]);
        const ends_word = i + 4 == name.len or !std.ascii.isDigit(name[i + 4]);
        if (starts_word and ends_word and (std.mem.startsWith(u8, digits, "19") or std.mem.startsWith(u8, digits, "20")) and std.ascii.isDigit(digits[2]) and std.ascii.isDigit(digits[3])) return digits;
    }
    const nanoseconds = std.Io.Clock.real.now(io).nanoseconds;
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(@divFloor(nanoseconds, std.time.ns_per_s), 0)) };
    const year = epoch.getEpochDay().calculateYearDay().year;
    const Static = struct {
        var buffer: [8]u8 = undefined;
    };
    return std.fmt.bufPrint(&Static.buffer, "{d}", .{year}) catch "2026";
}

/// põe no avião as massas do ano do projeto (ou do último ano guardado); devolve o ano usado ("" se nenhum)
pub fn applyMasses(problem: *Problem, project: ?*store.Project, io: std.Io) []const u8 {
    const opened = project orelse return "";
    const masses = problem.param("massas_padrão") orelse return "";
    if (masses != .object) return "";
    const stored = masses.object.get("anos") orelse return "";
    if (stored != .object or stored.object.count() == 0) return "";
    const wanted = yearOf(problem, io);
    var chosen: ?std.json.ObjectMap.Entry = null;
    var entries = stored.object.iterator();
    while (entries.next()) |entry| {
        if (std.mem.eql(u8, entry.key_ptr.*, wanted)) {
            chosen = entry;
            break;
        }
        if (chosen == null or std.mem.lessThan(u8, chosen.?.key_ptr.*, entry.key_ptr.*)) chosen = entry;
    }
    const year = chosen orelse return "";
    if (year.value_ptr.* != .object) return "";
    for (standard_masses) |key| {
        const value = year.value_ptr.object.get(key) orelse continue;
        const number = numberOf(value) orelse continue;
        const path = inputs.find(key).?.path;
        const dot = std.mem.indexOfScalar(u8, path, '.').?;
        store.setNumber(opened, opened.section(path[0..dot]), path[dot + 1 ..], number) catch return "";
    }
    return year.key_ptr.*;
}

// ------------------------------------------------------------------ pedaços

fn appendVariable(memory: std.mem.Allocator, problem: *Problem, item: *const inputs.Input) !*problem_mod.Variable {
    const grown = try memory.alloc(problem_mod.Variable, problem.variables.len + 1);
    @memcpy(grown[0..problem.variables.len], problem.variables);
    grown[problem.variables.len] = .{ .key = item.key, .kind = item.kind, .lower = item.lower, .upper = item.upper, .group = item.group.label() };
    problem.variables = grown;
    return &grown[grown.len - 1];
}

fn findConstraint(problem: *const Problem, key: []const u8) ?usize {
    for (problem.constraints, 0..) |item, i| if (std.mem.eql(u8, item.key, key)) return i;
    return null;
}

fn constraintSlot(memory: std.mem.Allocator, problem: *Problem, key: []const u8) !*problem_mod.Constraint {
    if (findConstraint(problem, key)) |index| return &problem.constraints[index];
    const grown = try memory.alloc(problem_mod.Constraint, problem.constraints.len + 1);
    @memcpy(grown[0..problem.constraints.len], problem.constraints);
    grown[problem.constraints.len] = .{ .key = try memory.dupe(u8, key) };
    problem.constraints = grown;
    return &grown[grown.len - 1];
}

fn isQuantity(key: []const u8) bool {
    for (registry.quantities) |quantity| if (std.mem.eql(u8, quantity.key, key)) return true;
    return false;
}

fn putParam(memory: std.mem.Allocator, problem: *Problem, name: []const u8, value: Value) !void {
    if (problem.params != .object) problem.params = .{ .object = .empty };
    try problem.params.object.put(memory, name, value);
}

fn putIn(memory: std.mem.Allocator, problem: *Problem, section: []const u8, key: []const u8, value: Value) !void {
    if (problem.params != .object) problem.params = .{ .object = .empty };
    const entry = try problem.params.object.getOrPut(memory, section);
    if (!entry.found_existing or entry.value_ptr.* != .object) entry.value_ptr.* = .{ .object = .empty };
    try entry.value_ptr.object.put(memory, key, value);
}

fn comparisonOf(sign: []const u8) problem_mod.Comparison {
    const trimmed = std.mem.trim(u8, sign, " ");
    if (std.mem.eql(u8, trimmed, "<=") or std.mem.eql(u8, trimmed, "<")) return .at_most;
    if (std.mem.eql(u8, trimmed, ">=") or std.mem.eql(u8, trimmed, ">")) return .at_least;
    return problem_mod.Comparison.fromSymbol(trimmed);
}

/// o texto da célula; um número vira texto em `buffer` ("2026")
fn cellText(cell: xlsx.Value, buffer: []u8) []const u8 {
    return switch (cell) {
        .text => |value| value,
        .boolean => |flag| if (flag) "sim" else "não",
        .number => |number| std.fmt.bufPrint(buffer, "{d}", .{number}) catch "",
    };
}

/// "sim", "s", "x", "1", "verdadeiro"... ou um número diferente de zero
fn yes(cell: xlsx.Value) bool {
    return switch (cell) {
        .boolean => |flag| flag,
        .number => |number| number != 0,
        .text => |value| blk: {
            const trimmed = std.mem.trim(u8, value, " ");
            for ([_][]const u8{ "sim", "s", "x", "1", "verdadeiro", "true", "yes" }) |word| if (std.ascii.eqlIgnoreCase(trimmed, word)) break :blk true;
            break :blk false;
        },
    };
}

fn numberOf(value: Value) ?f64 {
    return switch (value) {
        .float => |x| x,
        .integer => |x| @floatFromInt(x),
        else => null,
    };
}

fn text(memory: std.mem.Allocator, comptime format: []const u8, values: anytype) ![]const u8 {
    return std.fmt.allocPrint(memory, format, values);
}

test "variáveis e restrições vão para a planilha e voltam iguais" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const io = std.testing.io;
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.4, .upper = 1.85, .free = true, .group = "asa" },
        .{ .key = "power.motor", .kind = .list, .options = &.{ "A", "B" }, .free = true, .group = "propulsão" },
    };
    var constraints = [_]problem_mod.Constraint{.{ .key = "V_S", .value = 13 }};
    const params = try std.json.parseFromSliceLeaky(Value, memory,
        \\{"geometria":{"ligada":true,"rotação":12},"massas_padrão":{"anos":{"2025":{"rules.wing_density":1.2,"rules.systems_mass":0.4}}}}
    , .{});
    var problem: Problem = .{ .name = "Micro 2026", .variables = &variables, .constraints = &constraints, .params = params };
    const bytes = try exportBytes(memory, io, &problem, null, .xlsx);

    // um problema em branco recebe tudo de volta
    var blank: Problem = .{ .name = "Micro 2026" };
    const imported = try importBytes(memory, io, &blank, null, bytes, .xlsx);
    try std.testing.expect(imported.variables >= inputs.all.len);
    const span = blank.variable("wing.span").?;
    try std.testing.expect(span.free and span.lower == 1.4 and span.upper == 1.85);
    const motor = blank.variable("power.motor").?;
    try std.testing.expect(motor.free and motor.options.len == 2 and std.mem.eql(u8, motor.options[1], "B"));
    try std.testing.expect(!blank.variable("wing.area").?.free);
    const stall = blank.constraints[findConstraint(&blank, "V_S").?];
    try std.testing.expect(stall.active and stall.value == 13 and stall.comparison == .at_most);
    try std.testing.expect(!blank.constraints[findConstraint(&blank, "s_to").?].active);
    try std.testing.expectEqual(@as(f64, 12), numberOf(blank.param("geometria").?.object.get("rotação").?).?);
    try std.testing.expectEqual(@as(usize, 1), imported.years);
    try std.testing.expectEqual(@as(f64, 1.2), numberOf(blank.param("massas_padrão").?.object.get("anos").?.object.get("2025").?.object.get("rules.wing_density").?).?);

    // o JSON também
    const json = try exportBytes(memory, io, &problem, null, .json);
    var again: Problem = .{ .name = "Micro 2026" };
    _ = try importBytes(memory, io, &again, null, json, .json);
    try std.testing.expect(again.variable("wing.span").?.upper == 1.85 and again.constraints.len == 1);
}

test "a lista de equipamentos vai e volta e soma" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var problem: Problem = .{ .name = "x" };
    try setEquipment(memory, &problem, &.{ .{ .name = "servo 9 g", .mass = 0.009, .count = 4 }, .{ .name = "receptor", .mass = 0.012 } });
    try std.testing.expectApproxEqAbs(@as(f64, 0.048), equipmentTotal(memory, &problem).?, 1e-12);
    const bytes = try exportBytes(memory, std.testing.io, &problem, null, .xlsx);
    var blank: Problem = .{ .name = "x" };
    const imported = try importBytes(memory, std.testing.io, &blank, null, bytes, .xlsx);
    try std.testing.expectEqual(@as(usize, 2), imported.equipment);
    try std.testing.expectApproxEqAbs(@as(f64, 0.048), equipmentTotal(memory, &blank).?, 1e-12);
}

test "o ano do projeto sai do nome do problema" {
    var problem: Problem = .{ .name = "SAE BRASIL AeroDesign 2026 Micro" };
    try std.testing.expectEqualStrings("2026", yearOf(&problem, std.testing.io));
    problem.name = "micro_2025";
    try std.testing.expectEqualStrings("2025", yearOf(&problem, std.testing.io));
}
