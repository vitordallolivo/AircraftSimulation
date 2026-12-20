//! Cargas → Voo dinâmico: as manobras da norma (profundor, aileron, leme) e as rajadas voadas no 6GDL do núcleo
//! (`core/src/loads/maneuver.zig`), uma por fatia para a tela não parar. De cada voo saem os picos (n, α, β, p, q, r)
//! e os casos de carga, que vão para a lista. É o V-n "otimizado" do relatório: o n que o avião de fato atinge com
//! os comandos e a rajada, em vez do n do diagrama.
//!
//! As manobras saem da norma (`core/src/loads/cases.zig`, `normManeuvers`) com os números dos campos, ou da tabela
//! (que o usuário edita). O rolamento em V_C e V_D usa a taxa do rolamento em V_A: o voo em V_C sai com o aileron
//! máximo, mede a taxa e voa de novo com a deflexão escalada (`scaledRollAmplitude`).
const std = @import("std");
const core = @import("aerosim");
const simulation = @import("contract");
const load_store = @import("../load_store.zig");
const common = @import("load_common.zig");
const aircraft_model = @import("aircraft_model");

const cases_mod = core.load_cases;
const maneuver = core.maneuver;
const text = common.text;
const rad = std.math.pi / 180.0;
const deg = 180.0 / std.math.pi;
const max_maneuvers = 32;
const slice_seconds = 0.5;

pub const DynamicLoads = struct {
    pub const name: []const u8 = "dynamic_loads";
    pub const title: [:0]const u8 = "Voo dinâmico";
    pub const area: []const u8 = "Cargas";
    pub const description: []const u8 = "Manobras da norma e rajadas voadas no 6GDL: o n, as taxas e os ângulos que o avião atinge viram casos de carga.";
    pub const State = RunState;
    pub const specs = writeFields;
    pub const edit = editGrid;
    pub const start = startRun;
    pub const advance = advanceRun;
    pub const result = writeResult;
};

const group_norm = "Norma";
const group_gust = "Rajadas";
const group_time = "Tempo da entrada";
const group_out = "Saída";
const origin_choices = [_][]const u8{ "da norma (campos)", "da tabela" };

// ------------------------------------------------------------------ a tabela das manobras (vive com a tela)

const Table = struct {
    items: [max_maneuvers]cases_mod.Maneuver = undefined,
    count: usize = 0,

    fn slice(table: *Table) []cases_mod.Maneuver {
        return table.items[0..table.count];
    }
};

/// o que o Voo dinâmico guarda no documento aberto (`simulation.Workspace`): a tabela das manobras
pub const Tables = struct { maneuvers: Table = .{} };

const kind_labels = blk: {
    var out: [std.enums.values(cases_mod.ManeuverKind).len][]const u8 = undefined;
    for (std.enums.values(cases_mod.ManeuverKind), 0..) |value, i| out[i] = value.label();
    break :blk out;
};

const Column = enum { name, kind, speed, amplitude, start, rise, hold, span, gust_length, load_factor };

const columns = [_]simulation.Column{
    .{ .key = "name", .label = "manobra", .kind = .text },
    .{ .key = "kind", .label = "entrada", .kind = .choice, .choices = &kind_labels },
    .{ .key = "speed", .label = "V (m/s)" },
    .{ .key = "amplitude", .label = "amplitude (° ou m/s)", .help = "comandos em graus (− profundor cabra); rajada em m/s" },
    .{ .key = "start", .label = "começa (s)" },
    .{ .key = "rise", .label = "rampa (s)", .help = "0: degrau" },
    .{ .key = "hold", .label = "fica (s)" },
    .{ .key = "span", .label = "voo (s)" },
    .{ .key = "gust_length", .label = "rajada (s)", .help = "duração da rajada 1 − cos" },
    .{ .key = "load_factor", .label = "n mínimo do caso", .help = "rolamento: ⅔ n máximo" },
};

fn isGust(kind: cases_mod.ManeuverKind) bool {
    return kind == .gust_vertical or kind == .gust_lateral;
}

fn maneuverGrid(maneuver_table: *Table, memory: std.mem.Allocator) !simulation.Grid {
    const rows = try memory.alloc([]const simulation.Cell, maneuver_table.count);
    for (maneuver_table.slice(), rows) |*item, *row| {
        const cells = try memory.alloc(simulation.Cell, columns.len);
        cells[0] = .{ .text = try memory.dupe(u8, item.title()) };
        cells[1] = .{ .text = item.kind.label() };
        cells[2] = .{ .number = item.speed };
        cells[3] = .{ .number = if (isGust(item.kind)) item.amplitude else item.amplitude * deg };
        cells[4] = .{ .number = item.start };
        cells[5] = .{ .number = item.rise };
        cells[6] = .{ .number = item.hold };
        cells[7] = .{ .number = item.span };
        cells[8] = .{ .number = item.gust_length };
        cells[9] = .{ .number = item.load_factor };
        row.* = cells;
    }
    return .{
        .name = "maneuvers",
        .title = "Manobras",
        .columns = &columns,
        .rows = rows,
        .buttons = &.{
            .{ .operation = "add", .label = "+ manobra", .help = "copia a selecionada" },
            .{ .operation = "delete", .label = "− manobra" },
        },
    };
}

fn editGrid(workspace: *simulation.Workspace, aircraft: ?*const simulation.Aircraft, change: simulation.GridEdit) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    const maneuver_table = &(try workspace.tables(Tables)).maneuvers;
    store.sync(aircraft);
    if (!std.mem.eql(u8, change.grid, "maneuvers")) return;
    const operation = std.meta.stringToEnum(enum { set, add, delete }, change.operation) orelse return;
    switch (operation) {
        .add => {
            if (maneuver_table.count >= max_maneuvers) return;
            const copy: cases_mod.Maneuver = if (change.row) |row| (if (row < maneuver_table.count) maneuver_table.items[row] else .{}) else .{};
            maneuver_table.items[maneuver_table.count] = copy;
            if (change.row == null) maneuver_table.items[maneuver_table.count].rename("manobra nova");
            maneuver_table.count += 1;
        },
        .delete => if (change.row) |row| if (row < maneuver_table.count) {
            std.mem.copyForwards(cases_mod.Maneuver, maneuver_table.items[row .. maneuver_table.count - 1], maneuver_table.items[row + 1 .. maneuver_table.count]);
            maneuver_table.count -= 1;
        },
        .set => if (change.row) |row| if (row < maneuver_table.count) {
            const item = &maneuver_table.items[row];
            const column = std.meta.stringToEnum(Column, change.key) orelse return;
            switch (column) {
                .name => item.rename(change.text()),
                .kind => item.kind = load_store.fromLabel(cases_mod.ManeuverKind, change.text()) orelse item.kind,
                else => {
                    const value = change.number() orelse return;
                    switch (column) {
                        .speed => item.speed = value,
                        .amplitude => item.amplitude = if (isGust(item.kind)) value else value * rad,
                        .start => item.start = value,
                        .rise => item.rise = value,
                        .hold => item.hold = value,
                        .span => item.span = value,
                        .gust_length => item.gust_length = value,
                        .load_factor => item.load_factor = value,
                        .name, .kind => {},
                    }
                },
            }
        },
    }
}

// ------------------------------------------------------------------ campos

const plots = [_]simulation.Plot{
    .{ .key = "n", .title = "Fator de carga", .xlabel = "$t$ (s)", .ylabel = "$n$" },
    .{ .key = "rates", .title = "Taxas angulares", .xlabel = "$t$ (s)", .ylabel = "$p, q, r$ (°/s)" },
    .{ .key = "angles", .title = "Ângulos aerodinâmicos", .xlabel = "$t$ (s)", .ylabel = "$\\alpha, \\beta$ (°)" },
    .{ .key = "vn", .title = "V-n dinâmico", .xlabel = "$V$ (m/s)", .ylabel = "$n$" },
};

fn writeFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const params = [_]simulation.Param{
        .{ .key = "origin", .label = "Manobras", .kind = .choice, .default = .{ .text = origin_choices[0] }, .choices = &origin_choices, .help = "da norma: refaz a tabela com os campos; da tabela: voa o que está nela" },
        .{ .key = "V_C", .label = "V_C (cruzeiro)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 150, .unit = "m/s", .group = group_norm, .shared = true },
        .{ .key = "V_D", .label = "V_D (mergulho)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 200, .unit = "m/s", .group = group_norm, .shared = true },
        .{ .key = "n_max", .label = "n máximo", .default = .{ .number = 0 }, .minimum = 0, .maximum = 20, .group = group_norm, .shared = true },
        .{ .key = "roll_fraction", .label = "fração de n no rolamento", .default = .{ .number = 2.0 / 3.0 }, .minimum = 0, .maximum = 1, .group = group_norm },
        .{ .key = "dive_roll_fraction", .label = "fração da taxa em V_D", .default = .{ .number = 1.0 / 3.0 }, .minimum = 0, .maximum = 1, .group = group_norm },
        .{ .key = "safety", .label = "fator de segurança", .default = .{ .number = 1.5 }, .minimum = 1, .maximum = 5, .group = group_norm, .shared = true },
        .{ .key = "gust_C", .label = "rajada em V_C", .default = .{ .number = 0 }, .minimum = 0, .maximum = 30, .unit = "m/s", .group = group_gust, .help = "0: sem rajada vertical em V_C", .shared = true },
        .{ .key = "gust_D", .label = "rajada em V_D", .default = .{ .number = 0 }, .minimum = 0, .maximum = 30, .unit = "m/s", .group = group_gust, .shared = true },
        .{ .key = "gust_lateral", .label = "rajada lateral em V_C", .default = .{ .number = 0 }, .minimum = 0, .maximum = 30, .unit = "m/s", .group = group_gust },
        .{ .key = "gust_T", .label = "duração da rajada", .default = .{ .number = 0.5 }, .minimum = 0.05, .maximum = 10, .unit = "s", .group = group_gust },
        .{ .key = "t_start", .label = "começa em", .default = .{ .number = 1 }, .minimum = 0, .maximum = 20, .unit = "s", .group = group_time },
        .{ .key = "t_rise", .label = "rampa", .default = .{ .number = 0.1 }, .minimum = 0, .maximum = 5, .unit = "s", .group = group_time },
        .{ .key = "t_hold", .label = "fica", .default = .{ .number = 1 }, .minimum = 0, .maximum = 20, .unit = "s", .group = group_time },
        .{ .key = "t_span", .label = "voo", .default = .{ .number = 5 }, .minimum = 1, .maximum = 60, .unit = "s", .group = group_time },
        .{ .key = "liquid_free", .label = "líquido livre nos tanques", .kind = .bool, .default = .{ .toggle = true }, .group = group_out },
        .{ .key = "send", .label = "Mandar para os casos", .kind = .bool, .default = .{ .toggle = true }, .group = group_out },
    };
    const grids = [_]simulation.Grid{try maneuverGrid(&(try workspace.tables(Tables)).maneuvers, memory)};
    try simulation.writeSpecs(out, &params, &plots, DynamicLoads.description, .{ .grids = &grids, .solvers = &.{ .trim, .stall_guard }, .aircraft = aircraft });
}

// ------------------------------------------------------------------ a rodada

const Flight = struct {
    item: cases_mod.Maneuver,
    instance: *core.runner.Instance = undefined,
    log: []core.types.LogRow = &.{},
    rows: usize = 0,
    trim: maneuver.Trim = .{},
    started: bool = false,
    done: bool = false,
    failed: bool = false,
    found: cases_mod.Peaks = .{},
};

const RunState = struct {
    flights: []Flight = &.{},
    current: usize = 0,
    roll_reference: f64 = 0, // a taxa de rolamento do voo em V_A (rad/s)
    dive_speed: f64 = 0,
    dive_roll_fraction: f64 = 1.0 / 3.0,
    second_pass: bool = false, // os rolamentos em V_C e V_D voam de novo com o aileron escalado
    mass: f64 = 0,
    density: f64 = 0,
    safety: f64 = 1.5,
    send: bool = true,
    cases: []cases_mod.Case = &.{},
};

/// do avião da Montagem para as manobras da norma: V_A e o curso de cada comando (rad)
const FromAircraft = struct { maneuver_speed: f64, aileron: f64, elevator: f64, rudder: f64 };

/// V_A = V_S·√n_max (14 CFR 23.335(c)), com V_S do C_L máximo do avião (a sonda da Estabilidade); os cursos do arquivo
/// ou, sem curso, o estol da superfície (`features.controlLimit`, o mesmo do AeroDrive)
fn fromAircraft(run: *simulation.Run, values: simulation.Values) !FromAircraft {
    const plane = try common.build(run);
    const curve = common.liftCurve(run, plane, values.number("V_C", 0));
    const stall_speed = @sqrt(2 * plane.wingLoading() / (plane.density * curve.max));
    const features = aircraft_model.features;
    return .{
        .maneuver_speed = stall_speed * @sqrt(@max(values.number("n_max", 0), 0)),
        .aileron = features.controlLimit(run.aircraft, .aileron) orelse 0,
        .elevator = features.controlLimit(run.aircraft, .elevator) orelse 0,
        .rudder = features.controlLimit(run.aircraft, .rudder) orelse 0,
    };
}

fn fromNorm(maneuver_table: *Table, values: simulation.Values, plane: FromAircraft) void {
    var buffer: [max_maneuvers]cases_mod.Maneuver = undefined;
    const inputs: cases_mod.NormInputs = .{
        .maneuver_speed = plane.maneuver_speed,
        .cruise_speed = values.number("V_C", 0),
        .dive_speed = values.number("V_D", 0),
        .n_max = values.number("n_max", 0),
        .roll_fraction = values.number("roll_fraction", 2.0 / 3.0),
        .dive_roll_fraction = values.number("dive_roll_fraction", 1.0 / 3.0),
        .aileron_max = plane.aileron,
        .elevator_max = plane.elevator,
        .rudder_max = plane.rudder,
        .safety_factor = values.number("safety", 1.5),
    };
    var count = cases_mod.normManeuvers(inputs, &buffer);
    const gusts = [_]struct { name: []const u8, kind: cases_mod.ManeuverKind, speed: f64, size: f64 }{
        .{ .name = "Rajada + em V_C", .kind = .gust_vertical, .speed = inputs.cruise_speed, .size = values.number("gust_C", 0) },
        .{ .name = "Rajada − em V_C", .kind = .gust_vertical, .speed = inputs.cruise_speed, .size = -values.number("gust_C", 0) },
        .{ .name = "Rajada + em V_D", .kind = .gust_vertical, .speed = inputs.dive_speed, .size = values.number("gust_D", 0) },
        .{ .name = "Rajada − em V_D", .kind = .gust_vertical, .speed = inputs.dive_speed, .size = -values.number("gust_D", 0) },
        .{ .name = "Rajada lateral em V_C", .kind = .gust_lateral, .speed = inputs.cruise_speed, .size = values.number("gust_lateral", 0) },
    };
    for (gusts) |gust| {
        if (count >= buffer.len or gust.size == 0 or !(gust.speed > 0)) continue;
        buffer[count] = .{ .kind = gust.kind, .speed = gust.speed, .amplitude = gust.size, .gust_length = values.number("gust_T", 0.5) };
        buffer[count].rename(gust.name);
        count += 1;
    }
    for (buffer[0..count]) |*item| {
        item.start = values.number("t_start", 1);
        item.rise = values.number("t_rise", 0.1);
        if (item.kind != .rudder_step) item.hold = values.number("t_hold", 1);
        item.span = values.number("t_span", 5);
    }
    @memcpy(maneuver_table.items[0..count], buffer[0..count]);
    maneuver_table.count = count;
}

fn startRun(run: *simulation.Run, state: *RunState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    const maneuver_table = &(try run.workspace.tables(Tables)).maneuvers;
    const memory = run.memory();
    store.sync(run.aircraft);
    if (std.mem.eql(u8, values.text("origin", origin_choices[0]), origin_choices[0])) fromNorm(maneuver_table, values, try fromAircraft(run, values));
    if (maneuver_table.count == 0) {
        run.fail("nenhuma manobra: preencha a norma (n máximo, V_C e V_D), ou ponha manobras na tabela", .{});
        return error.Failed;
    }
    state.flights = try memory.alloc(Flight, maneuver_table.count);
    const liquid_free = values.toggle("liquid_free", true);
    for (maneuver_table.slice(), state.flights) |item, *flight| {
        flight.* = .{ .item = item };
        flight.item.liquid_free = @intFromBool(liquid_free);
    }
    state.dive_speed = values.number("V_D", 0);
    state.dive_roll_fraction = values.number("dive_roll_fraction", 1.0 / 3.0);
    state.safety = values.number("safety", 1.5);
    state.send = values.toggle("send", true);
    const first = try common.freshInstance(run);
    state.mass = core.trim.Ctx.init(&first.p, &first.r.f).m;
    state.density = run.aircraft.environment.rho;
}

/// prepara o voo (a instância, o registro e o equilíbrio)
fn begin(run: *simulation.Run, flight: *Flight) !void {
    flight.instance = try common.freshInstance(run);
    const rows = @as(usize, @intFromFloat(@ceil(flight.item.span / flight.instance.p.dtlog))) + 64;
    flight.log = try run.memory().alloc(core.types.LogRow, rows);
    flight.rows = 0;
    flight.trim = maneuver.begin(flight.instance, flight.item) catch {
        flight.failed = true;
        flight.done = true;
        return;
    };
    flight.started = true;
}

fn isRoll(flight: *const Flight) bool {
    return flight.item.kind == .aileron_step;
}

fn advanceRun(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    if (state.current >= state.flights.len) {
        // os rolamentos fora de V_A voam de novo com a deflexão que dá a taxa pedida
        if (!state.second_pass and state.roll_reference > 0) {
            state.second_pass = true;
            var again = false;
            var first_roll = true;
            for (state.flights) |*flight| {
                if (!isRoll(flight)) continue;
                if (first_roll) {
                    first_roll = false;
                    continue;
                }
                const at_dive = state.dive_speed > 0 and flight.item.speed >= state.dive_speed - 1e-6;
                const target = state.roll_reference * (if (at_dive) state.dive_roll_fraction else 1.0);
                flight.item.target_roll_rate = target;
                flight.item.amplitude = cases_mod.scaledRollAmplitude(target, flight.found.roll_rate_max, flight.item.amplitude);
                flight.* = .{ .item = flight.item };
                again = true;
            }
            if (again) {
                state.current = 0;
                return false;
            }
        }
        try finish(run, state);
        return true;
    }
    const flight = &state.flights[state.current];
    if (flight.done) {
        state.current += 1;
        return false;
    }
    if (!flight.started) try begin(run, flight);
    if (!flight.failed) {
        flight.done = maneuver.advance(flight.instance, flight.item, flight.trim, flight.log, &flight.rows, slice_seconds) catch true;
    }
    run.say("{s}: t = {d:.1} s de {d:.0}", .{ flight.item.title(), if (flight.started) flight.instance.r.t else 0, flight.item.span });
    run.progress = @floatCast(@as(f64, @floatFromInt(state.current)) / @as(f64, @floatFromInt(state.flights.len)));
    if (flight.done) {
        var scratch = try run.memory().alloc(cases_mod.Sample, flight.rows);
        const list = maneuver.samples(flight.log[0..flight.rows], scratch[0..]);
        flight.found = cases_mod.peaks(list, if (flight.item.kind == .rudder_return) 0 else flight.item.start);
        if (isRoll(flight) and state.roll_reference == 0 and !state.second_pass) state.roll_reference = flight.found.roll_rate_max;
        state.current += 1;
    }
    return false;
}

fn finish(run: *simulation.Run, state: *RunState) !void {
    const store = try run.workspace.tables(load_store.Store);
    const memory = run.memory();
    var out: std.ArrayList(cases_mod.Case) = .empty;
    for (state.flights) |*flight| {
        if (flight.failed or flight.rows == 0) continue;
        var buffer: [2]cases_mod.Case = undefined;
        const scratch = try memory.alloc(cases_mod.Sample, flight.rows);
        const count = maneuver.toCases(flight.item, flight.log[0..flight.rows], scratch, state.mass, state.density, state.safety, &buffer);
        try out.appendSlice(memory, buffer[0..count]);
    }
    state.cases = out.items;
    if (state.send) store.publish(.dynamic, state.cases) catch run.say("a lista de casos encheu", .{});
}

const colors = [_][]const u8{ "#1f4e8c", "#d95f02", "#2ca02c", "#9467bd", "#8c564b", "#e377c2", "#7f7f7f", "#bcbd22", "#17becf" };

fn writeResult(run: *simulation.Run, state: *RunState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    const figures = try simulation.Figures.init(memory, &plots);
    var summary: std.ArrayList([2][]const u8) = .empty;
    var checks: std.ArrayList(simulation.Check) = .empty;
    for (state.flights, 0..) |*flight, k| {
        const color = colors[k % colors.len];
        const label = try memory.dupe(u8, flight.item.title());
        if (flight.failed) {
            try checks.append(memory, .{ .status = .falha, .item = label, .value = "não voou", .why = "o equilíbrio de partida não fechou nessa velocidade", .group = "voos" });
            continue;
        }
        const rows = flight.log[0..flight.rows];
        const time = try memory.alloc(f64, rows.len);
        const load = try memory.alloc(f64, rows.len);
        const roll = try memory.alloc(f64, rows.len);
        const pitch = try memory.alloc(f64, rows.len);
        const yaw = try memory.alloc(f64, rows.len);
        const alpha = try memory.alloc(f64, rows.len);
        const beta = try memory.alloc(f64, rows.len);
        for (rows, 0..) |row, i| {
            time[i] = row.t;
            load[i] = row.nz;
            roll[i] = row.p * deg;
            pitch[i] = row.q * deg;
            yaw[i] = row.r * deg;
            alpha[i] = row.alpha * deg;
            beta[i] = row.beta * deg;
        }
        try figures.curve("n", .{ .name = label, .x = time, .y = load, .color = color });
        try figures.curve("rates", .{ .name = try text(memory, "{s}: p", .{label}), .x = time, .y = roll, .color = color });
        try figures.curve("rates", .{ .name = try text(memory, "{s}: q", .{label}), .x = time, .y = pitch, .color = color, .dashed = true, .legend = false });
        try figures.curve("rates", .{ .name = try text(memory, "{s}: r", .{label}), .x = time, .y = yaw, .color = color, .marker = "", .width = 1, .legend = false });
        try figures.curve("angles", .{ .name = try text(memory, "{s}: α", .{label}), .x = time, .y = alpha, .color = color });
        try figures.curve("angles", .{ .name = try text(memory, "{s}: β", .{label}), .x = time, .y = beta, .color = color, .dashed = true, .legend = false });
        try summary.append(memory, .{ label, try text(memory, "n de {d:.2} a {d:.2}; p máx {d:.0}°/s; β máx {d:.1}°", .{ flight.found.n_min, flight.found.n_max, flight.found.roll_rate_max * deg, flight.found.beta_max * deg }) });
    }
    if (state.cases.len > 0) {
        const xs = try memory.alloc(f64, state.cases.len);
        const ys = try memory.alloc(f64, state.cases.len);
        for (state.cases, 0..) |case, i| {
            xs[i] = case.speed;
            ys[i] = case.load_factor;
        }
        try figures.curve("vn", .{ .name = "picos do voo", .x = xs, .y = ys, .color = "#d95f02", .marker = "o", .size = 9 });
    }
    try checks.append(memory, .{ .status = .info, .item = "casos", .value = if (state.send) try text(memory, "{d} mandados para a lista", .{state.cases.len}) else "não mandados", .group = "saída" });
    if (state.roll_reference > 0) try summary.append(memory, .{ "taxa de rolamento em V_A", try text(memory, "{d:.1} °/s", .{state.roll_reference * deg}) });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}
