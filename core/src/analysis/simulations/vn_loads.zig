//! Cargas → V-n: o diagrama de manobra e de rajada do avião aberto pelo núcleo (`core/src/loads/vn.zig`), com o fator
//! de alívio escolhido (`core/src/loads/cases.zig`, `Alleviation`). Os números da norma (n, V_C, V_D, rajadas, fator
//! de segurança) são do usuário; a forma do diagrama é a da 14 CFR 23.333/23.335/23.341. O C_L máximo, o mínimo e a
//! inclinação saem de uma varredura do avião inteiro no núcleo (campos da varredura), ou do usuário. Os casos do
//! diagrama vão para a lista de casos.
const std = @import("std");
const core = @import("aerosim");
const simulation = @import("contract");
const load_store = @import("../load_store.zig");
const common = @import("load_common.zig");
const aircraft_model = @import("aircraft_model");

const cases_mod = core.load_cases;
const text = common.text;

pub const VnLoads = struct {
    pub const name: []const u8 = "vn_loads";
    pub const title: [:0]const u8 = "V-n";
    pub const area: []const u8 = "Cargas";
    pub const description: []const u8 = "Diagrama V-n de manobra e de rajada com a norma do usuário; os casos dos cantos vão para a lista de casos.";
    pub const State = RunState;
    pub const specs = writeFields;
    pub const start = startRun;
    pub const advance = advanceRun;
    pub const result = writeResult;
};

const group_norm = "Norma";
const group_plane = "Avião";
const group_sweep = "Curva C_L do avião";
const group_out = "Saída";

const alleviation_labels = blk: {
    var out: [std.enums.values(cases_mod.Alleviation).len][]const u8 = undefined;
    for (std.enums.values(cases_mod.Alleviation), 0..) |value, i| out[i] = value.label();
    break :blk out;
};

const RunState = struct {
    norm: core.vn.VnNorm = .{},
    aircraft: core.vn.VnAircraft = .{},
    found: core.vn.VnResult = .{},
    method: cases_mod.Alleviation = .pratt,
    factor: f64 = 0,
    mass: f64 = 0,
    area: f64 = 0,
    speeds: []f64 = &.{},
    upper: []f64 = &.{},
    lower: []f64 = &.{},
    cases: []cases_mod.Case = &.{},
    sent: bool = false,
};

const plots = [_]simulation.Plot{
    .{ .key = "vn", .title = "Diagrama V-n", .xlabel = "$V$ (m/s)", .ylabel = "$n$" },
};

fn writeFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    const known = common.Known.of(aircraft);
    const params = [_]simulation.Param{
        .{ .key = "n_max", .label = "n máximo", .default = .{ .number = 0 }, .minimum = 0, .maximum = 20, .group = group_norm, .shared = true },
        .{ .key = "n_min", .label = "n mínimo", .default = .{ .number = 0 }, .minimum = -10, .maximum = 0, .group = group_norm , .shared = true },
        .{ .key = "V_C", .label = "V_C (cruzeiro)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 150, .unit = "m/s", .group = group_norm , .shared = true },
        .{ .key = "V_D", .label = "V_D (mergulho)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 200, .unit = "m/s", .group = group_norm , .shared = true },
        .{ .key = "gust_C", .label = "rajada em V_C", .default = .{ .number = 0 }, .minimum = 0, .maximum = 30, .unit = "m/s", .group = group_norm, .shared = true },
        .{ .key = "gust_D", .label = "rajada em V_D", .default = .{ .number = 0 }, .minimum = 0, .maximum = 30, .unit = "m/s", .group = group_norm, .shared = true },
        .{ .key = "safety", .label = "fator de segurança", .default = .{ .number = 1.5 }, .minimum = 1, .maximum = 5, .group = group_norm , .shared = true },
        .{ .key = "alleviation", .label = "Alívio da rajada", .kind = .choice, .default = .{ .text = alleviation_labels[0] }, .choices = &alleviation_labels, .group = group_norm },
        .{ .key = "mass", .label = "massa", .default = .{ .number = known.mass }, .minimum = 0, .maximum = 500, .unit = "kg", .group = group_plane, .help = "a do avião aberto (Montagem); 0: a do núcleo na rodada" },
        .{ .key = "rho", .label = "ρ", .default = .{ .number = known.density }, .minimum = 0, .maximum = 1.5, .unit = "kg/m³", .group = group_plane, .help = "a do ambiente do avião" },
        .{ .key = "CLmax", .label = "C_L máximo (0: da curva)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 5, .group = group_sweep, .help = "0: o máximo da curva C_L × α do avião inteiro, varrida com os campos abaixo" },
        .{ .key = "CLmin", .label = "C_L mínimo (0: da curva)", .default = .{ .number = 0 }, .minimum = -5, .maximum = 0, .group = group_sweep, .help = "0: o mínimo da curva" },
        .{ .key = "CLa", .label = "C_Lα (0: da curva)", .default = .{ .number = 0 }, .minimum = 0, .maximum = 10, .unit = "/rad", .group = group_sweep, .help = "0: a reta da curva entre os dois α de C_Lα" },
        .{ .key = "points", .label = "pontos da curva", .kind = .int, .default = .{ .number = 200 }, .minimum = 20, .maximum = 2000, .group = group_out },
        .{ .key = "send", .label = "Mandar para os casos", .kind = .bool, .default = .{ .toggle = true }, .group = group_out },
    };
    const sweep = common.sweepParams(group_sweep);
    try simulation.writeSpecs(out, &(params ++ sweep), &plots, VnLoads.description, .{ .aircraft = aircraft });
}

fn startRun(run: *simulation.Run, state: *RunState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    const memory = run.memory();
    store.sync(run.aircraft);
    const plane = try common.build(run, common.sweepFrom(values));
    const mass_field = values.number("mass", 0);
    state.mass = if (mass_field > 0) mass_field else plane.mass;
    state.area = plane.area;
    const density_field = values.number("rho", 0);
    const pick = struct {
        fn f(field: f64, fallback: f64) f64 {
            return if (field != 0) field else fallback;
        }
    }.f;
    state.aircraft = .{
        .wing_loading = state.mass * common.gravity / plane.area,
        .lift_max = pick(values.number("CLmax", 0), plane.lift_max),
        .lift_min = pick(values.number("CLmin", 0), plane.lift_min),
        .lift_slope = pick(values.number("CLa", 0), plane.lift_slope),
        .mean_chord = plane.chord,
        .density = if (density_field > 0) density_field else plane.density,
    };
    state.norm = .{
        .n_max = values.number("n_max", 0),
        .n_min = values.number("n_min", 0),
        .cruise_speed = values.number("V_C", 0),
        .dive_speed = values.number("V_D", 0),
        .cruise_gust = values.number("gust_C", 0),
        .dive_gust = values.number("gust_D", 0),
        .safety_factor = values.number("safety", 1.5),
    };
    state.method = load_store.fromLabel(cases_mod.Alleviation, values.text("alleviation", alleviation_labels[0])) orelse .pratt;
    state.found = core.vn.diagram(state.norm, state.aircraft) catch |err| {
        switch (err) {
            error.NoNorm => run.fail("preencha a norma: n máximo, V_C e V_D (V_D ≥ V_C)", .{}),
            error.NoAircraft => run.fail("o avião não deu C_L máximo, C_Lα ou a corda (preencha os campos do grupo Avião)", .{}),
        }
        return error.Failed;
    };
    state.factor = cases_mod.alleviationFactor(state.method, state.aircraft, state.mass, state.area);

    // a curva: de 0 a 1,05 V_D
    const points: usize = @intFromFloat(std.math.clamp(values.number("points", 200), 20, 2000));
    state.speeds = try memory.alloc(f64, points);
    state.upper = try memory.alloc(f64, points);
    state.lower = try memory.alloc(f64, points);
    for (state.speeds, 0..) |*speed, i| speed.* = 1.05 * state.norm.dive_speed * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(points - 1));
    core.vn.envelope(state.norm, state.aircraft, state.speeds, state.upper, state.lower);

    var buffer: [core.vn.max_cases]cases_mod.Case = undefined;
    const count = cases_mod.fromVn(state.found, state.norm, state.aircraft, state.method, state.mass, state.area, &buffer);
    state.cases = try memory.dupe(cases_mod.Case, buffer[0..count]);
    if (values.toggle("send", true)) {
        store.publish(.vn, state.cases) catch {
            run.fail("a lista de casos está cheia ({d})", .{cases_mod.max_cases});
            return error.Failed;
        };
        state.sent = true;
    }
    run.progress = 1;
}

fn advanceRun(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    _ = run;
    _ = state;
    return true;
}

fn writeResult(run: *simulation.Run, state: *RunState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    const figures = try simulation.Figures.init(memory, &plots);
    try figures.curve("vn", .{ .name = "envelope +", .x = state.speeds, .y = state.upper, .color = "#1f4e8c", .width = 2 });
    try figures.curve("vn", .{ .name = "envelope −", .x = state.speeds, .y = state.lower, .color = "#1f4e8c", .width = 2, .legend = false });
    var xs = try memory.alloc(f64, state.cases.len);
    var ys = try memory.alloc(f64, state.cases.len);
    for (state.cases, 0..) |case, i| {
        xs[i] = case.speed;
        ys[i] = case.load_factor;
    }
    try figures.curve("vn", .{ .name = "casos", .x = xs, .y = ys, .color = "#d95f02", .marker = "o", .size = 9 });
    try figures.guide("vn", .{ .name = "$V_A$", .value = state.found.maneuver_speed, .vertical = true, .color = "#888888", .dashed = true });
    try figures.guide("vn", .{ .name = "$V_C$", .value = state.norm.cruise_speed, .vertical = true, .color = "#888888", .dashed = true, .legend = false });
    try figures.guide("vn", .{ .name = "$V_D$", .value = state.norm.dive_speed, .vertical = true, .color = "#888888", .dashed = true, .legend = false });

    var summary: std.ArrayList([2][]const u8) = .empty;
    try summary.append(memory, .{ "V_S, V_A (m/s)", try text(memory, "{d:.2}, {d:.2}", .{ state.found.stall_speed, state.found.maneuver_speed }) });
    try summary.append(memory, .{ "W/S (N/m²), massa (kg)", try text(memory, "{d:.1}, {d:.2}", .{ state.aircraft.wing_loading, state.mass }) });
    try summary.append(memory, .{ "C_L máx, mín, C_Lα (/rad)", try text(memory, "{d:.3}, {d:.3}, {d:.3}", .{ state.aircraft.lift_max, state.aircraft.lift_min, state.aircraft.lift_slope }) });
    try summary.append(memory, .{ "μ_g; fator de alívio", try text(memory, "{d:.3}; {d:.3} ({s})", .{ state.found.mass_ratio, state.factor, state.method.label() }) });
    for (state.cases) |*case| try summary.append(memory, .{ try memory.dupe(u8, case.title()), try text(memory, "n = {d:.3}, n último = {d:.3}", .{ case.load_factor, case.ultimate }) });
    var checks: std.ArrayList(simulation.Check) = .empty;
    try checks.append(memory, .{ .status = .info, .item = "casos", .value = if (state.sent) try text(memory, "{d} mandados para a lista", .{state.cases.len}) else "não mandados", .group = "saída" });
    if (state.method == .rosa) try checks.append(memory, .{ .status = .atencao, .item = "fator de Rosa", .value = "a conferir no livro", .why = "as unidades de K = 0,5 (m/S)^0,25 não foram confirmadas", .group = "norma" });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}
