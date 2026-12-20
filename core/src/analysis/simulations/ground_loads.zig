//! Cargas → Solo: as reações de cada roda nos casos de pouso e de rolagem (`core/src/loads/ground.zig`) e o fator de
//! carga do pouso pelo impacto do trem (`core/src/structures/gear.zig`, `landing`), com a altura de queda da
//! 14 CFR 23.725 ou a do usuário. As rodas saem do trem do avião (a mesma lista da simulação) e podem ser editadas; os
//! números de cada caso (n, frações de arrasto e de lateral, μ do freio) são do usuário. Os casos vão para a lista.
const std = @import("std");
const core = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const simulation = @import("contract");
const load_store = @import("../load_store.zig");
const common = @import("load_common.zig");

const ground = core.ground_loads;
const gear = core.structures.gear;
const text = common.text;

pub const GroundLoads = struct {
    pub const name: []const u8 = "ground_loads";
    pub const title: [:0]const u8 = "Solo";
    pub const area: []const u8 = "Cargas";
    pub const description: []const u8 = "Reações de cada roda no pouso e na rolagem, com o fator de pouso do impacto do trem; os casos vão para a lista.";
    pub const State = RunState;
    pub const specs = writeFields;
    pub const edit = editGrid;
    pub const start = startRun;
    pub const advance = advanceRun;
    pub const result = writeResult;
};

const group_drop = "Impacto";
const group_out = "Saída";
const drop_choices = [_][]const u8{ "FAR 23.725 (h = 0,0132 √(W/S))", "do usuário" };

// ------------------------------------------------------------------ as tabelas (vivem com a tela)

const Tables = struct {
    wheels: [ground.max_wheels]ground.Wheel = undefined,
    wheel_count: usize = 0,
    cases: [16]ground.Case = undefined,
    case_count: usize = 0,
    owner: u64 = 0,

    /// as rodas do trem do avião (em relação ao CG) e os casos da norma com os números zerados
    fn reset(table: *Tables, aircraft: *const simulation.Aircraft, center: [3]f64) void {
        var legs: [aircraft_model.aircraft.limits.gear_legs]aircraft_model.skeleton.Leg = undefined;
        const count = @min(aircraft_model.skeleton.gearLegs(aircraft.gear, &legs), ground.max_wheels);
        for (legs[0..count], table.wheels[0..count]) |leg, *wheel| wheel.* = .{
            .position = .{ leg.x - center[0], leg.y - center[1], leg.z - center[2] },
            .main = @intFromBool(@abs(leg.y) > 1e-9),
            .braked = @intFromBool(@abs(leg.y) > 1e-9),
        };
        table.wheel_count = count;
        const forms = [_]ground.Case{
            .{ .kind = .level_landing, .contact = .all },
            .{ .kind = .level_landing, .contact = .main_only },
            .{ .kind = .tail_down, .contact = .all },
            .{ .kind = .one_wheel, .contact = .one_main, .one_wheel_index = 1 },
            .{ .kind = .side_load, .contact = .main_only },
            .{ .kind = .braked_roll, .contact = .all },
            .{ .kind = .taxi, .contact = .all },
        };
        @memcpy(table.cases[0..forms.len], &forms);
        table.case_count = forms.len;
        table.owner = std.hash.Wyhash.hash(0, aircraft.name);
    }

    fn sync(table: *Tables, aircraft: *const simulation.Aircraft) void {
        if (table.owner != std.hash.Wyhash.hash(0, aircraft.name)) table.reset(aircraft, .{ 0, 0, 0 });
    }
};

/// o que o Solo guarda no documento aberto (`simulation.Workspace`) é o `Tables`
const contact_labels = [_][]const u8{ "todas", "só o principal", "só a auxiliar", "uma roda" };
const kind_labels = blk: {
    var out: [std.enums.values(ground.Kind).len][]const u8 = undefined;
    for (std.enums.values(ground.Kind), 0..) |value, i| out[i] = value.label();
    break :blk out;
};

const wheel_columns = [_]simulation.Column{
    .{ .key = "x", .label = "x do CG (m)", .help = "+ para a frente" },
    .{ .key = "y", .label = "y do CG (m)", .help = "+ para a direita" },
    .{ .key = "z", .label = "z do CG (m)", .help = "+ para baixo (o chão)" },
    .{ .key = "main", .label = "principal", .kind = .check },
    .{ .key = "braked", .label = "freio", .kind = .check },
};

const case_columns = [_]simulation.Column{
    .{ .key = "kind", .label = "caso", .kind = .choice, .choices = &kind_labels },
    .{ .key = "contact", .label = "rodas no chão", .kind = .choice, .choices = &contact_labels },
    .{ .key = "vertical", .label = "n vertical", .help = "pousos: 0 = o do impacto" },
    .{ .key = "drag", .label = "arrasto / vertical" },
    .{ .key = "brake", .label = "μ do freio" },
    .{ .key = "inboard", .label = "lateral para dentro (× W)" },
    .{ .key = "outboard", .label = "lateral para fora (× W)" },
    .{ .key = "wheel", .label = "roda (uma roda)", .help = "o número da linha da roda, de 1" },
};

fn wheelGrid(tables: *const Tables, memory: std.mem.Allocator) !simulation.Grid {
    const rows = try memory.alloc([]const simulation.Cell, tables.wheel_count);
    for (tables.wheels[0..tables.wheel_count], rows) |wheel, *row| {
        const cells = try memory.alloc(simulation.Cell, wheel_columns.len);
        cells[0] = .{ .number = wheel.position[0] };
        cells[1] = .{ .number = wheel.position[1] };
        cells[2] = .{ .number = wheel.position[2] };
        cells[3] = .{ .flag = wheel.main != 0 };
        cells[4] = .{ .flag = wheel.braked != 0 };
        row.* = cells;
    }
    return .{ .name = "wheels", .title = "Rodas", .columns = &wheel_columns, .rows = rows, .buttons = &.{
        .{ .operation = "add", .label = "+ roda" },
        .{ .operation = "delete", .label = "− roda" },
        .{ .operation = "reset", .label = "como no avião", .help = "as rodas do trem do avião, em relação ao CG" },
    } };
}

fn caseGrid(tables: *const Tables, memory: std.mem.Allocator) !simulation.Grid {
    const rows = try memory.alloc([]const simulation.Cell, tables.case_count);
    for (tables.cases[0..tables.case_count], rows) |case, *row| {
        const cells = try memory.alloc(simulation.Cell, case_columns.len);
        cells[0] = .{ .text = case.kind.label() };
        cells[1] = .{ .text = contact_labels[@intCast(@intFromEnum(case.contact))] };
        cells[2] = .{ .number = case.vertical_factor };
        cells[3] = .{ .number = case.drag_ratio };
        cells[4] = .{ .number = case.brake_friction };
        cells[5] = .{ .number = case.side_inboard };
        cells[6] = .{ .number = case.side_outboard };
        cells[7] = .{ .number = @floatFromInt(case.one_wheel_index + 1) };
        row.* = cells;
    }
    return .{ .name = "ground_cases", .title = "Casos de solo", .columns = &case_columns, .rows = rows, .buttons = &.{
        .{ .operation = "add", .label = "+ caso" },
        .{ .operation = "delete", .label = "− caso" },
    } };
}

fn flag(change: simulation.GridEdit) i32 {
    return @intFromBool(change.value == .bool and change.value.bool);
}

fn editGrid(workspace: *simulation.Workspace, aircraft: ?*const simulation.Aircraft, change: simulation.GridEdit) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    const tables = try workspace.tables(Tables);
    store.sync(aircraft);
    if (aircraft) |plane| tables.sync(plane);
    const operation = std.meta.stringToEnum(enum { set, add, delete, reset }, change.operation) orelse return;
    if (std.mem.eql(u8, change.grid, "wheels")) {
        switch (operation) {
            .add => if (tables.wheel_count < ground.max_wheels) {
                tables.wheels[tables.wheel_count] = if (change.row) |row| tables.wheels[@min(row, tables.wheel_count -| 1)] else .{};
                tables.wheel_count += 1;
            },
            .delete => if (change.row) |row| if (row < tables.wheel_count) {
                std.mem.copyForwards(ground.Wheel, tables.wheels[row .. tables.wheel_count - 1], tables.wheels[row + 1 .. tables.wheel_count]);
                tables.wheel_count -= 1;
            },
            .reset => if (aircraft) |plane| tables.reset(plane, .{ 0, 0, 0 }),
            .set => if (change.row) |row| if (row < tables.wheel_count) {
                const wheel = &tables.wheels[row];
                const column = std.meta.stringToEnum(enum { x, y, z, main, braked }, change.key) orelse return;
                switch (column) {
                    .main => wheel.main = flag(change),
                    .braked => wheel.braked = flag(change),
                    else => {
                        const value = change.number() orelse return;
                        wheel.position[@intFromEnum(column)] = value;
                    },
                }
            },
        }
    } else if (std.mem.eql(u8, change.grid, "ground_cases")) {
        switch (operation) {
            .add => if (tables.case_count < tables.cases.len) {
                tables.cases[tables.case_count] = if (change.row) |row| tables.cases[@min(row, tables.case_count -| 1)] else .{};
                tables.case_count += 1;
            },
            .delete => if (change.row) |row| if (row < tables.case_count) {
                std.mem.copyForwards(ground.Case, tables.cases[row .. tables.case_count - 1], tables.cases[row + 1 .. tables.case_count]);
                tables.case_count -= 1;
            },
            .reset => {},
            .set => if (change.row) |row| if (row < tables.case_count) {
                const case = &tables.cases[row];
                const column = std.meta.stringToEnum(enum { kind, contact, vertical, drag, brake, inboard, outboard, wheel }, change.key) orelse return;
                switch (column) {
                    .kind => case.kind = load_store.fromLabel(ground.Kind, change.text()) orelse case.kind,
                    .contact => for (contact_labels, 0..) |label, i| {
                        if (std.mem.eql(u8, label, change.text())) case.contact = @enumFromInt(@as(i32, @intCast(i)));
                    },
                    else => {
                        const value = change.number() orelse return;
                        switch (column) {
                            .vertical => case.vertical_factor = value,
                            .drag => case.drag_ratio = value,
                            .brake => case.brake_friction = value,
                            .inboard => case.side_inboard = value,
                            .outboard => case.side_outboard = value,
                            .wheel => case.one_wheel_index = @intFromFloat(@max(@round(value) - 1, 0)),
                            .kind, .contact => {},
                        }
                    },
                }
            },
        }
    }
}

// ------------------------------------------------------------------ campos

const plots = [_]simulation.Plot{
    .{ .key = "wheels", .title = "Reação das rodas", .xlabel = "caso", .ylabel = "$R$ (N)" },
};

fn writeFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    const tables = try workspace.tables(Tables);
    _ = values;
    store.sync(aircraft);
    if (aircraft) |plane| tables.sync(plane);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const leg = if (aircraft) |plane| plane.gear else aircraft_model.aircraft.Gear{};
    const params = [_]simulation.Param{
        .{ .key = "drop_mode", .label = "Altura de queda", .kind = .choice, .default = .{ .text = drop_choices[0] }, .choices = &drop_choices, .group = group_drop },
        .{ .key = "drop_h", .label = "altura do usuário", .default = .{ .number = 0.3 }, .minimum = 0, .maximum = 2, .unit = "m", .group = group_drop },
        .{ .key = "k_tire", .label = "rigidez do pneu", .default = .{ .number = 2 * leg.main_k * 10 }, .minimum = 1, .maximum = 1e8, .unit = "N/m", .group = group_drop },
        .{ .key = "k_leg", .label = "rigidez da perna", .default = .{ .number = 2 * leg.main_k }, .minimum = 1, .maximum = 1e8, .unit = "N/m", .group = group_drop, .help = "as duas pernas do principal juntas" },
        .{ .key = "zeta", .label = "amortecimento ζ", .default = .{ .number = 0.3 }, .minimum = 0, .maximum = 2, .group = group_drop },
        .{ .key = "stroke", .label = "curso", .default = .{ .number = 0.05 }, .minimum = 0.001, .maximum = 1, .unit = "m", .group = group_drop },
        .{ .key = "stopper", .label = "batente / rigidez", .default = .{ .number = 10 }, .minimum = 1, .maximum = 1000, .group = group_drop },
        .{ .key = "lift_ratio", .label = "sustentação / peso no toque", .default = .{ .number = 0 }, .minimum = 0, .maximum = 1, .group = group_drop },
        .{ .key = "drop_step", .label = "passo", .default = .{ .number = 5e-4 }, .minimum = 1e-6, .maximum = 0.01, .unit = "s", .group = group_drop },
        .{ .key = "drop_time", .label = "duração", .default = .{ .number = 0.5 }, .minimum = 0.05, .maximum = 5, .unit = "s", .group = group_drop },
        .{ .key = "safety", .label = "fator de segurança", .default = .{ .number = 1.5 }, .minimum = 1, .maximum = 5, .group = group_out, .shared = true },
        .{ .key = "send", .label = "Mandar para os casos", .kind = .bool, .default = .{ .toggle = true }, .group = group_out },
    };
    const grids = [_]simulation.Grid{ try wheelGrid(tables, memory), try caseGrid(tables, memory) };
    try simulation.writeSpecs(out, &params, &plots, GroundLoads.description, .{ .grids = &grids, .aircraft = aircraft });
}

// ------------------------------------------------------------------ a rodada

const Row = struct { case: ground.Case, result: ground.Result, ok: bool };

const RunState = struct {
    rows: []Row = &.{},
    wheels: []ground.Wheel = &.{},
    drop: gear.DropResult = .{},
    drop_height: f64 = 0,
    sink: f64 = 0,
    mass: f64 = 0,
    sent: usize = 0,
    send: bool = true,
};

fn startRun(run: *simulation.Run, state: *RunState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    const tables = try run.workspace.tables(Tables);
    const memory = run.memory();
    store.sync(run.aircraft);
    const plane = try common.build(run, .{});
    if (tables.owner != std.hash.Wyhash.hash(0, run.aircraft.name) or tables.wheel_count == 0) tables.reset(run.aircraft, .{ plane.center[0], plane.center[1], plane.center[2] });
    state.mass = plane.mass;
    state.send = values.toggle("send", true);
    state.drop_height = if (std.mem.eql(u8, values.text("drop_mode", drop_choices[0]), drop_choices[0])) ground.dropHeight(plane.wingLoading()) else values.number("drop_h", 0.3);
    state.sink = ground.sinkSpeed(state.drop_height);
    state.drop = gear.landing(.{
        .mass = plane.mass,
        .tire_stiffness = values.number("k_tire", 8e4),
        .leg_stiffness = values.number("k_leg", 8e3),
        .damping_ratio = values.number("zeta", 0.3),
        .stroke = values.number("stroke", 0.05),
        .stopper_ratio = values.number("stopper", 10),
        .lift_ratio = values.number("lift_ratio", 0),
        .sink_speed = state.sink,
        .step = values.number("drop_step", 5e-4),
        .duration = values.number("drop_time", 0.5),
    });
    state.wheels = try memory.dupe(ground.Wheel, tables.wheels[0..tables.wheel_count]);
    state.rows = try memory.alloc(Row, tables.case_count);
    const safety = values.number("safety", 1.5);
    var fresh: std.ArrayList(load_store.Case) = .empty;
    for (tables.cases[0..tables.case_count], state.rows) |case, *row| {
        var used = case;
        const landing = case.kind == .level_landing or case.kind == .tail_down or case.kind == .one_wheel;
        if (landing and used.vertical_factor == 0) used.vertical_factor = state.drop.peak_load_factor;
        const found = ground.solve(state.wheels, used, plane.mass) catch {
            row.* = .{ .case = used, .result = .{}, .ok = false };
            continue;
        };
        row.* = .{ .case = used, .result = found, .ok = true };
        try fresh.append(memory, ground.toCase(used, found, plane.mass, safety));
    }
    if (state.send) {
        store.publish(.ground, fresh.items) catch run.say("a lista de casos encheu", .{});
        state.sent = fresh.items.len;
    }
    run.progress = 1;
}

fn advanceRun(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    _ = run;
    _ = state;
    return true;
}

const colors = [_][]const u8{ "#1f4e8c", "#d95f02", "#2ca02c", "#9467bd", "#8c564b", "#e377c2", "#7f7f7f", "#bcbd22" };

fn writeResult(run: *simulation.Run, state: *RunState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    const figures = try simulation.Figures.init(memory, &plots);
    // uma série por roda: a vertical em cada caso (o número do caso no eixo x)
    for (state.wheels, 0..) |_, w| {
        const xs = try memory.alloc(f64, state.rows.len);
        const ys = try memory.alloc(f64, state.rows.len);
        for (state.rows, 0..) |row, i| {
            xs[i] = @floatFromInt(i + 1);
            ys[i] = if (row.ok) row.result.wheels[w].vertical else 0;
        }
        try figures.curve("wheels", .{ .name = try text(memory, "roda {d}", .{w + 1}), .x = xs, .y = ys, .color = colors[w % colors.len], .marker = "o", .line = true });
    }
    var summary: std.ArrayList([2][]const u8) = .empty;
    var checks: std.ArrayList(simulation.Check) = .empty;
    try summary.append(memory, .{ "altura de queda (m); V de descida (m/s)", try text(memory, "{d:.3}; {d:.2}", .{ state.drop_height, state.sink }) });
    try summary.append(memory, .{ "n de pouso (impacto); compressão (m)", try text(memory, "{d:.2}; {d:.4}", .{ state.drop.peak_load_factor, state.drop.max_compression }) });
    if (state.drop.bounced != 0) try checks.append(memory, .{ .status = .atencao, .item = "pouso", .value = "quicou", .why = "o trem devolveu a energia: falta amortecimento", .fix = "suba o ζ", .group = "impacto" });
    for (state.rows, 0..) |row, i| {
        const label = try text(memory, "{d}. {s}", .{ i + 1, row.case.kind.label() });
        if (!row.ok) {
            try checks.append(memory, .{ .status = .falha, .item = label, .value = "sem rodas no chão", .fix = "confira as rodas e o contato do caso", .group = "casos" });
            continue;
        }
        try summary.append(memory, .{ label, try text(memory, "n = ({d:.2}, {d:.2}, {d:.2}); M arfagem {d:.1} N·m", .{ row.result.load_factor[0], row.result.load_factor[1], row.result.load_factor[2], row.result.pitch_moment }) });
    }
    try checks.append(memory, .{ .status = .info, .item = "casos", .value = if (state.send) try text(memory, "{d} mandados para a lista", .{state.sent}) else "não mandados", .group = "saída" });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}
