//! Cargas → Casos de carga: a lista única de casos que as outras subabas mandam (V-n, Voo dinâmico, Solo) e que o
//! usuário também escreve à mão. A tabela é a lista de `manager/load_store.zig`; a rodada só mostra os casos no plano
//! V × n e diz qual é o de maior n positivo, de maior n negativo e de maior rajada.
const std = @import("std");
const core = @import("aerosim");
const simulation = @import("contract");
const load_store = @import("../load_store.zig");

const deg = 180.0 / std.math.pi;
const rad = std.math.pi / 180.0;

pub const LoadCases = struct {
    pub const name: []const u8 = "load_cases";
    pub const title: [:0]const u8 = "Casos de carga";
    pub const area: []const u8 = "Cargas";
    pub const description: []const u8 = "A lista de casos de carga do avião: os que o V-n, o Voo dinâmico e o Solo mandam e os escritos à mão. Estruturas carrega os componentes com estes casos.";
    pub const State = RunState;
    pub const specs = writeFields;
    pub const edit = editGrid;
    pub const start = startRun;
    pub const advance = advanceRun;
    pub const result = writeResult;
};

const RunState = struct {
    list: []const load_store.Case = &.{},
};

const Column = enum { name, source, enabled, speed, load_factor, ultimate, alpha, beta, elevator, aileron, rudder, roll_rate, yaw_rate, gust_up, gust_side, mass, density };

/// no máximo 16 colunas (a tabela da tela); a taxa de guinada e a densidade do caso ficam fora da tabela
const columns = [_]simulation.Column{
    .{ .key = "name", .label = "caso", .kind = .text },
    .{ .key = "source", .label = "origem", .kind = .label },
    .{ .key = "enabled", .label = "usar", .kind = .check },
    .{ .key = "speed", .label = "V (m/s)" },
    .{ .key = "load_factor", .label = "n" },
    .{ .key = "ultimate", .label = "n último" },
    .{ .key = "alpha", .label = "α (°)", .help = "vazio: da trimagem no n do caso" },
    .{ .key = "beta", .label = "β (°)" },
    .{ .key = "elevator", .label = "δe (°)" },
    .{ .key = "aileron", .label = "δa (°)" },
    .{ .key = "rudder", .label = "δr (°)" },
    .{ .key = "roll_rate", .label = "p (°/s)" },
    .{ .key = "gust_up", .label = "rajada vertical (m/s)" },
    .{ .key = "gust_side", .label = "rajada lateral (m/s)" },
    .{ .key = "mass", .label = "massa (kg)", .help = "0: a do avião" },
};

fn caseGrid(store: *const load_store.Store, memory: std.mem.Allocator) !simulation.Grid {
    const list = store.cases();
    const rows = try memory.alloc([]const simulation.Cell, list.len);
    for (list, rows) |*case, *row| {
        const cells = try memory.alloc(simulation.Cell, columns.len);
        cells[0] = .{ .text = try memory.dupe(u8, case.title()) };
        cells[1] = .{ .text = case.source.label() };
        cells[2] = .{ .flag = case.enabled != 0 };
        cells[3] = .{ .number = case.speed };
        cells[4] = .{ .number = case.load_factor };
        cells[5] = .{ .number = case.ultimate };
        cells[6] = if (case.imposedAlpha()) .{ .number = case.alpha * deg } else .{ .text = "" };
        cells[7] = .{ .number = case.beta * deg };
        cells[8] = .{ .number = case.elevator * deg };
        cells[9] = .{ .number = case.aileron * deg };
        cells[10] = .{ .number = case.rudder * deg };
        cells[11] = .{ .number = case.roll_rate * deg };
        cells[12] = .{ .number = case.gust_up };
        cells[13] = .{ .number = case.gust_side };
        cells[14] = .{ .number = case.mass };
        row.* = cells;
    }
    return .{
        .name = "cases",
        .title = "Casos",
        .columns = &columns,
        .rows = rows,
        .buttons = &.{
            .{ .operation = "add", .label = "+ caso", .help = "um caso manual novo no fim" },
            .{ .operation = "duplicate", .label = "duplicar", .help = "copia o selecionado como manual" },
            .{ .operation = "delete", .label = "− caso", .help = "apaga o selecionado" },
            .{ .operation = "clear_manual", .label = "limpar manuais" },
        },
    };
}

fn writeFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const grids = [_]simulation.Grid{try caseGrid(store, memory)};
    const plots = [_]simulation.Plot{
        .{ .key = "cases", .title = "Casos de carga", .xlabel = "$V$ (m/s)", .ylabel = "$n$" },
    };
    try simulation.writeSpecs(out, &.{}, &plots, LoadCases.description, .{ .grids = &grids, .aircraft = aircraft });
}

fn setCell(case: *load_store.Case, key: []const u8, change: simulation.GridEdit) void {
    const column = std.meta.stringToEnum(Column, key) orelse return;
    if (column == .name) return case.rename(change.text());
    if (column == .enabled) {
        case.enabled = if (change.value == .bool and change.value.bool) 1 else 0;
        return;
    }
    if (column == .alpha and change.text().len == 0 and change.value == .string) {
        case.alpha = std.math.nan(f64);
        return;
    }
    const value = change.number() orelse return;
    // um caso que vinha de uma subaba e foi mexido à mão vira manual (a subaba não o troca mais)
    case.source = .manual;
    switch (column) {
        .speed => case.speed = value,
        .load_factor => case.load_factor = value,
        .ultimate => case.ultimate = value,
        .alpha => case.alpha = value * rad,
        .beta => case.beta = value * rad,
        .elevator => case.elevator = value * rad,
        .aileron => case.aileron = value * rad,
        .rudder => case.rudder = value * rad,
        .roll_rate => case.roll_rate = value * rad,
        .yaw_rate => case.yaw_rate = value * rad,
        .gust_up => case.gust_up = value,
        .gust_side => case.gust_side = value,
        .mass => case.mass = value,
        .density => case.density = value,
        .name, .source, .enabled => {},
    }
}

fn editGrid(workspace: *simulation.Workspace, aircraft: ?*const simulation.Aircraft, change: simulation.GridEdit) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    store.sync(aircraft);
    if (!std.mem.eql(u8, change.grid, "cases")) return;
    const list = store.editableCases();
    const operation = std.meta.stringToEnum(enum { set, add, duplicate, delete, clear_manual }, change.operation) orelse return;
    switch (operation) {
        .add => {
            const fresh = list.add(.{}) catch return;
            fresh.rename("caso manual");
        },
        .duplicate => if (change.row) |row| {
            list.duplicate(row) catch return;
            list.slice()[list.count - 1].source = .manual;
        },
        .delete => if (change.row) |row| list.remove(row),
        .clear_manual => list.clearSource(.manual),
        .set => if (change.row) |row| {
            if (row < list.count) setCell(&list.slice()[row], change.key, change);
        },
    }
    store.touched();
}

fn startRun(run: *simulation.Run, state: *RunState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    _ = values;
    store.sync(run.aircraft);
    state.list = try run.memory().dupe(load_store.Case, store.cases());
    run.progress = 1;
}

fn advanceRun(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    _ = run;
    _ = state;
    return true;
}

const source_colors = [_][]const u8{ "#555555", "#1f4e8c", "#d95f02", "#2ca02c", "#9467bd" };

fn writeResult(run: *simulation.Run, state: *RunState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    const plots = [_]simulation.Plot{.{ .key = "cases", .title = "Casos de carga", .xlabel = "$V$ (m/s)", .ylabel = "$n$" }};
    const figures = try simulation.Figures.init(memory, &plots);
    for (std.enums.values(load_store.Source), 0..) |source, k| {
        var xs: std.ArrayList(f64) = .empty;
        var ys: std.ArrayList(f64) = .empty;
        for (state.list) |case| if (case.source == source and case.enabled != 0) {
            try xs.append(memory, case.speed);
            try ys.append(memory, case.load_factor);
        };
        if (xs.items.len == 0) continue;
        try figures.curve("cases", .{ .name = source.label(), .x = xs.items, .y = ys.items, .color = source_colors[k % source_colors.len], .marker = "o", .size = 8 });
    }
    var summary: std.ArrayList([2][]const u8) = .empty;
    var top: ?usize = null;
    var bottom: ?usize = null;
    var gust: ?usize = null;
    for (state.list, 0..) |case, i| {
        if (case.enabled == 0) continue;
        if (top == null or case.load_factor > state.list[top.?].load_factor) top = i;
        if (bottom == null or case.load_factor < state.list[bottom.?].load_factor) bottom = i;
        if (@abs(case.gust_up) > 0 and (gust == null or @abs(case.gust_up) > @abs(state.list[gust.?].gust_up))) gust = i;
    }
    try summary.append(memory, .{ "casos ligados", try std.fmt.allocPrint(memory, "{d} de {d}", .{ countEnabled(state.list), state.list.len }) });
    if (top) |i| try summary.append(memory, .{ "maior n", try std.fmt.allocPrint(memory, "{s}: n = {d:.2} em {d:.1} m/s", .{ state.list[i].title(), state.list[i].load_factor, state.list[i].speed }) });
    if (bottom) |i| try summary.append(memory, .{ "menor n", try std.fmt.allocPrint(memory, "{s}: n = {d:.2} em {d:.1} m/s", .{ state.list[i].title(), state.list[i].load_factor, state.list[i].speed }) });
    if (gust) |i| try summary.append(memory, .{ "maior rajada", try std.fmt.allocPrint(memory, "{s}: {d:.2} m/s", .{ state.list[i].title(), state.list[i].gust_up }) });
    var checks: std.ArrayList(simulation.Check) = .empty;
    if (state.list.len == 0) try checks.append(memory, .{ .status = .info, .item = "lista vazia", .value = "nenhum caso", .fix = "rode o V-n, o Voo dinâmico ou o Solo, ou ponha um caso à mão" });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}

fn countEnabled(list: []const load_store.Case) usize {
    var count: usize = 0;
    for (list) |case| count += @intFromBool(case.enabled != 0);
    return count;
}
