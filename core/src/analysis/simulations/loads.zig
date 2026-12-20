//! Cargas em Zig (o par de `loads.py`): a carga aerodinâmica ao longo de cada superfície num ponto de voo (V, fator
//! de carga, α), com e sem a hélice, em gráficos ao longo da envergadura. O ponto sai do núcleo uma vez: a trimagem
//! (`core/src/sim/trim.zig`), se o α não foi imposto, e a rotação de equilíbrio de cada hélice. Cada método de carga do
//! núcleo (as faixas da simulação ou a linha sustentadora, `core/src/loads/llt.zig`) calcula nesse mesmo ponto, com
//! cada superfície refinada sozinha, como no Python (`aerosim/aero/span_loads.py`).
//!
//! O VLM do AeroSandbox é um método de fora: roda pelo adaptador em Python (`wings.externalLoads`), só quando é
//! escolhido, no `advance` (fora da linha da tela), no mesmo ponto de voo; sem esteira de hélice e sem a vista 3D.
const std = @import("std");
const core = @import("aerosim");
const aircraft_model = @import("aircraft_model");
const simulation = @import("contract");
const alert_rules = @import("../alerts.zig");
const wings = @import("wings.zig");
const load_store = @import("../load_store.zig");

const params_mod = aircraft_model.params;
const model = aircraft_model.aircraft;
const LoadMethod = wings.LoadMethod;
const vec = core.vec;
const rad = std.math.pi / 180.0;
const deg = 180.0 / std.math.pi;
const g0 = core.constants.gravity;
const max_panels = core.limits.max_surfaces;

/// a análise, com a interface de `simulation.check`
pub const Loads = struct {
    pub const name: []const u8 = "loads";
    pub const title: [:0]const u8 = "Cargas";
    pub const area: []const u8 = "Cargas";
    pub const description: []const u8 = "Carga aerodinâmica ao longo de cada superfície num ponto de voo (V, n, α), com e sem a hélice do conjunto motopropulsor do avião: sustentação por metro, α e velocidade locais. O VLM do AeroSandbox roda quando escolhido, se a biblioteca dele estiver instalada.";
    pub const State = RunState;
    pub const specs = writeFields;
    pub const start = startRun;
    pub const advance = advanceRun;
    pub const result = writeResult;
    pub const alerts = runAlerts;
};

const propeller_choices = [_][]const u8{ "com hélice", "sem hélice", "comparar com e sem" };
const alpha_choices = [_][]const u8{ "da trimagem", "imposto" };
const colors = [_][]const u8{ "#1f4e8c", "#d95f02", "#2ca02c", "#9467bd" }; // um por (método, hélice), na ordem em que rodam

/// os papéis que têm gráfico
const Role = enum {
    wing,
    htail,
    vtail,

    fn label(role: Role) []const u8 {
        return switch (role) {
            .wing => "asa",
            .htail => "EH",
            .vtail => "EV",
        };
    }

    fn of(role_name: []const u8) ?Role {
        return std.meta.stringToEnum(Role, role_name);
    }
};

/// os campos ao longo da envergadura
const Field = enum {
    L,
    alpha_ef,
    V_rel,

    fn title(field: Field) []const u8 {
        return switch (field) {
            .L => "sustentação por metro",
            .alpha_ef => "α efetivo",
            .V_rel => "velocidade local / V",
        };
    }

    fn unit(field: Field) []const u8 {
        return switch (field) {
            .L => "L' (N/m)",
            .alpha_ef => "α (°)",
            .V_rel => "V/V∞",
        };
    }
};

/// a carga de uma superfície, em ordem ao longo da envergadura (`SurfaceLoad` do Python)
const SurfaceLoad = struct {
    name: []const u8,
    role: Role,
    position: []f64, // y (ou a altura, na deriva)
    fields: std.EnumArray(Field, []f64),
    lift: f64, // N
    drag: f64, // N
    panels: []core.types.PanelState, // as faixas na mesma ordem, para a vista 3D
};

/// uma rodada: um método, com ou sem hélice
const Case = struct {
    label: []const u8,
    propellers: bool,
    method: LoadMethod = .llt,
    surfaces: []SurfaceLoad,
};

/// o estado de uma hélice no ponto de voo
const Propeller = struct { name: []const u8, rpm: f64, thrust: f64, torque: f64, advance: f64 };

const RunState = struct {
    airspeed: f64 = 12,
    load_factor: f64 = 1,
    imposed: bool = false,
    alpha: f64 = 0, // °
    elevator: f64 = 0, // °
    vlm_span: f64 = wings.vlm_span_default, // o refino do VLM do AeroSandbox (campos "vlm_span" e "vlm_chord")
    vlm_chord: f64 = wings.vlm_chord_default,
    weight: f64 = 0,
    trim_ok: bool = true,
    propellers: []Propeller = &.{},
    cases: []Case = &.{},
    methods: []const LoadMethod = &.{},
    slipstream: bool = false,
    /// as rodadas de um método de fora, feitas no `advance` (índices em `cases`)
    pending: []const usize = &.{},
    pending_done: usize = 0,
    /// as nervuras pedidas (m a partir da raiz) e o nome do caso usado
    ribs: []const f64 = &.{},
    case_name: []const u8 = "",
};

const manual_point = "ponto dos campos";

fn writeFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const case_choices = try store.caseTitles(arena.allocator(), manual_point);
    const case_params = [_]simulation.Param{
        .{ .key = "case", .label = "Caso de carga", .kind = .choice, .default = .{ .text = manual_point }, .choices = case_choices, .help = "um caso da lista (Casos de carga) dá V, n e α; ou o ponto dos campos abaixo" },
        .{ .key = "ribs", .label = "Nervuras", .kind = .floats, .default = .{ .text = "" }, .unit = "m", .help = "posições a partir da raiz de cada semiasa; vazio: sem carga por nervura" },
    };
    const params = case_params ++ [_]simulation.Param{
        .{ .key = "V", .label = "Velocidade", .default = .{ .number = 12 }, .minimum = 2, .maximum = 80, .unit = "m/s" },
        .{ .key = "n", .label = "Fator de carga da trimagem", .default = .{ .number = 1 }, .minimum = 0.2, .maximum = 10, .help = "1: voo nivelado; > 1: curva coordenada com esse n" },
        .{ .key = "alpha_mode", .label = "α", .kind = .choice, .default = .{ .text = alpha_choices[0] }, .choices = &alpha_choices },
        .{ .key = "alpha", .label = "α imposto", .default = .{ .number = 4 }, .minimum = -15, .maximum = 25, .unit = "°", .help = "só vale com α = imposto (profundor 0)" },
        .{ .key = "helice", .label = "Hélice", .kind = .choice, .default = .{ .text = propeller_choices[2] }, .choices = &propeller_choices, .help = "com: a esteira e a tração das hélices entram nas superfícies (modificador de esteira do avião); sem: as superfícies não veem a hélice" },
        .{ .key = "method", .label = "Método", .kind = .choice, .default = .{ .text = wings.method_titles[0] }, .choices = &wings.method_titles, .help = "o VLM do AeroSandbox é um método de fora: roda se a biblioteca dele estiver instalada" },
        .{ .key = "compare", .label = "Comparar com", .kind = .choice, .default = .{ .text = wings.none }, .choices = &wings.compare_titles, .help = "outro método no mesmo ponto de voo (mesmo α e profundor), sobreposto nos gráficos" },
        .{ .key = "vlm_span", .label = "faixas por lado", .kind = .int, .default = .{ .number = wings.vlm_span_default }, .minimum = 1, .maximum = 200, .group = simulation.refine_group ++ ": VLM", .help = "refino do VLM do AeroSandbox nas cargas: faixas em cada lado da maior superfície" },
        .{ .key = "vlm_chord", .label = "painéis na corda", .kind = .int, .default = .{ .number = wings.vlm_chord_default }, .minimum = 1, .maximum = 40, .group = simulation.refine_group ++ ": VLM", .help = "refino do VLM do AeroSandbox nas cargas: painéis ao longo da corda" },
    };
    // um gráfico por papel que o avião tem e por campo
    var buffer: [std.enums.values(Role).len * std.enums.values(Field).len]simulation.Plot = undefined;
    var count: usize = 0;
    var keys: [buffer.len][24]u8 = undefined;
    var titles: [buffer.len][64]u8 = undefined;
    var buffer_extra: [effort_plots.len]simulation.Plot = undefined;
    var count_extra: usize = 0;
    for (std.enums.values(Role)) |role| {
        if (aircraft) |plane| {
            const present = for (plane.surfaces) |surface| {
                if (surface.enabled and Role.of(surface.role) == role) break true;
            } else false;
            if (!present) continue;
        }
        for (std.enums.values(Field)) |field| {
            buffer[count] = .{
                .key = std.fmt.bufPrint(&keys[count], "{s}_{s}", .{ @tagName(field), @tagName(role) }) catch unreachable,
                .title = std.fmt.bufPrint(&titles[count], "{s}: {s}", .{ role.label(), field.title() }) catch unreachable,
                .xlabel = if (role == .vtail) "altura (m)" else "y (m)",
                .ylabel = field.unit(),
            };
            count += 1;
        }
    }
    for (effort_plots) |plot| {
        buffer_extra[count_extra] = plot;
        count_extra += 1;
    }
    var all_plots: [buffer.len + effort_plots.len]simulation.Plot = undefined;
    @memcpy(all_plots[0..count], buffer[0..count]);
    @memcpy(all_plots[count .. count + count_extra], buffer_extra[0..count_extra]);
    try simulation.writeSpecs(out, &params, all_plots[0 .. count + count_extra], Loads.description, .{ .solvers = &.{ .trim, .lifting_line, .control_moment, .structures }, .aircraft = aircraft });
}

/// os esforços de cada superfície (metade direita, da raiz para a ponta) e a carga por nervura
const effort_plots = [_]simulation.Plot{
    .{ .key = "shear", .title = "Cortante", .xlabel = "$y$ da raiz (m)", .ylabel = "$V$ (N)" },
    .{ .key = "bending", .title = "Fletor", .xlabel = "$y$ da raiz (m)", .ylabel = "$M$ (N·m)" },
    .{ .key = "ribs", .title = "Carga por nervura", .xlabel = "$y$ da raiz (m)", .ylabel = "$F$ (N)" },
};

/// o aviso da linha sustentadora (o método, a comparação) numa asa curta (`alerts.shortWing`)
fn runAlerts(memory: std.mem.Allocator, aircraft: *const simulation.Aircraft, values: simulation.Values) simulation.Error![]const []const u8 {
    var methods: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "method", "compare" }) |key| if (LoadMethod.fromTitle(values.text(key, wings.none))) |method| {
        if (method == .llt or method == .llt_gh or method == .llt_nl) try methods.append(memory, method.title());
    };
    if (methods.items.len == 0) return &.{};
    const warning = (try alert_rules.shortWing(memory, aircraft, methods.items[0], null)) orelse return &.{};
    return memory.dupe([]const u8, &.{warning});
}

/// a velocidade do ar no corpo a V, α (rad), sem derrapagem
fn relativeWind(airspeed: f64, alpha: f64) vec.V3 {
    return .{ airspeed * @cos(alpha), 0, airspeed * @sin(alpha) };
}

/// as cargas de cada superfície num ponto, por um método do núcleo: cada superfície refinada sozinha e o avião sem
/// refino para o resto (`CoreLoadMethod.strips` do Python)
fn strips(run: *simulation.Run, state: *const RunState, method: LoadMethod, propellers: bool) ![]SurfaceLoad {
    const memory = run.memory();
    const aircraft = run.aircraft;
    const lifting_line = method != .faixas;
    const wind = relativeWind(state.airspeed, state.alpha * rad);
    var thrusts: [core.limits.max_props]f64 = undefined;
    var torques: [core.limits.max_props]f64 = undefined;
    for (state.propellers, 0..) |propeller, i| {
        thrusts[i] = if (propellers) propeller.thrust else 0;
        torques[i] = if (propellers) propeller.torque else 0;
    }
    const done = try memory.alloc(bool, aircraft.surfaces.len);
    @memset(done, false);
    var out: std.ArrayList(SurfaceLoad) = .empty;
    const instance = try memory.create(core.runner.Instance);
    var jobs: std.ArrayList(?usize) = .empty;
    for (aircraft.surfaces, 0..) |surface, i| if (surface.enabled) try jobs.append(memory, i);
    try jobs.append(memory, null);
    for (jobs.items) |job| {
        instance.* = .{};
        const plane = if (job) |index| try wings.fitted(memory, aircraft.*, index, lifting_line, &instance.p) else aircraft.*;
        instance.* = .{};
        try wings.configure(run, instance, &plane, method);
        const params = &instance.p;
        const panel_count: usize = @intCast(params.n_surf);
        const prop_count: usize = @intCast(params.n_prop);
        var env = if (prop_count > 0) core.modifiers.envFrom(params, wind, vec.zero, thrusts[0..prop_count], torques[0..prop_count]) else core.modifiers.Env.none;
        env.no_interference = lifting_line;
        var panels: [max_panels]core.types.PanelState = undefined;
        const center = core.trim.Ctx.init(params, &instance.r.f).rcg;
        const controls = vec.V3{ state.elevator * rad, 0, 0 };
        _ = core.aero.computeTrace(params, wind, vec.zero, center, 50.0, controls, &env, panels[0..panel_count]);
        if (lifting_line) _ = core.llt.apply(params, wind, controls, panels[0..panel_count]);
        for (aircraft.surfaces, 0..) |surface, k| {
            if (!surface.enabled or done[k]) continue;
            if (job != null and job.? != k) continue;
            const role = Role.of(surface.role) orelse continue;
            var rows: std.ArrayList(usize) = .empty;
            for (params.surf[0..panel_count], panels[0..panel_count], 0..) |panel, state_of, i| {
                if (panel.owner == @as(i32, @intCast(k)) and state_of.group != .none) try rows.append(memory, i);
            }
            if (rows.items.len == 0) continue;
            const vertical = surface.vertical;
            const position = try memory.alloc(f64, rows.items.len);
            std.mem.sort(usize, rows.items, panels[0..panel_count], struct {
                fn less(all: []const core.types.PanelState, a: usize, b: usize) bool {
                    return all[a].r[1] < all[b].r[1];
                }
            }.less);
            if (vertical) std.mem.sort(usize, rows.items, panels[0..panel_count], struct {
                fn less(all: []const core.types.PanelState, a: usize, b: usize) bool {
                    return -all[a].r[2] < -all[b].r[2];
                }
            }.less);
            var fields = std.EnumArray(Field, []f64).initUndefined();
            for (std.enums.values(Field)) |field| fields.set(field, try memory.alloc(f64, rows.items.len));
            var lift: f64 = 0;
            var drag: f64 = 0;
            const kept = try memory.alloc(core.types.PanelState, rows.items.len);
            for (rows.items, 0..) |i, j| {
                const panel = panels[i];
                kept[j] = panel;
                const width = panel.S / @max(panel.c, 1e-12);
                position[j] = if (vertical) -panel.r[2] else panel.r[1];
                fields.getPtr(.L).*[j] = panel.L / width;
                fields.getPtr(.alpha_ef).*[j] = panel.alpha * deg;
                fields.getPtr(.V_rel).*[j] = panel.V / state.airspeed;
                lift += panel.L;
                drag += panel.D;
            }
            try out.append(memory, .{ .name = surface.name, .role = role, .position = position, .fields = fields, .lift = lift, .drag = drag, .panels = kept });
            done[k] = true;
        }
    }
    return out.items;
}

fn startRun(run: *simulation.Run, state: *RunState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    const memory = run.memory();
    const aircraft = run.aircraft;
    state.airspeed = values.number("V", 12);
    state.load_factor = values.number("n", 1);
    state.imposed = std.mem.eql(u8, values.text("alpha_mode", alpha_choices[0]), alpha_choices[1]);
    state.vlm_span = @max(values.number("vlm_span", wings.vlm_span_default), 1);
    state.vlm_chord = @max(values.number("vlm_chord", wings.vlm_chord_default), 1);
    store.sync(aircraft);
    var rib_buffer: [64]f64 = undefined;
    state.ribs = try memory.dupe(f64, values.numbers("ribs", &rib_buffer, &.{}));
    const chosen = values.text("case", manual_point);
    if (!std.mem.eql(u8, chosen, manual_point)) if (store.findCase(chosen)) |case| {
        state.case_name = try memory.dupe(u8, chosen);
        if (case.speed > 0) state.airspeed = case.speed;
        state.load_factor = case.load_factor;
        state.imposed = case.imposedAlpha();
    };

    // o ponto de voo: a trimagem e as hélices (`prepare` do Python)
    const instance = try memory.create(core.runner.Instance);
    instance.* = .{};
    var diagnosis: model.Diag = .{};
    params_mod.fill(aircraft, &instance.p, &diagnosis) catch |err| {
        run.fail("o avião não montou no núcleo: {s} ({s})", .{ diagnosis.text(), @errorName(err) });
        return err;
    };
    core.runner.configure(instance) catch |err| {
        run.fail("o núcleo recusou a configuração ({s})", .{@errorName(err)});
        return err;
    };
    const params = &instance.p;
    const context = core.trim.Ctx.init(params, &instance.r.f);
    state.weight = context.m * g0;
    var throttle: f64 = 1.0;
    if (state.imposed) {
        state.alpha = if (state.case_name.len > 0) (store.findCase(state.case_name).?.alpha * deg) else values.number("alpha", 4);
        state.elevator = 0;
    } else {
        const kind: core.types.TrimKind = if (@abs(state.load_factor - 1) < 1e-9) .level else .turn;
        const point = core.trim.solve(context, kind, state.airspeed, state.load_factor, null);
        state.trim_ok = point.ok != 0;
        state.alpha = point.alpha * deg;
        state.elevator = point.de * deg;
        throttle = point.thr;
    }
    const wind = relativeWind(state.airspeed, state.alpha * rad);
    const prop_count: usize = @intCast(params.n_prop);
    state.propellers = try memory.alloc(Propeller, prop_count);
    var unit_index: usize = 0;
    for (aircraft.propulsion) |unit| {
        if (!unit.enabled or unit_index >= prop_count) continue;
        const prop_unit = &params.prop[unit_index];
        const rotation = core.propulsion.equilibriumRps(params, prop_unit, wind, throttle);
        const output = core.propulsion.unit(params, prop_unit, core.propulsion.axis(params, prop_unit), wind, vec.zero, rotation, throttle, 0);
        state.propellers[unit_index] = .{ .name = unit.name, .rpm = rotation * 60, .thrust = output.T, .torque = output.Q, .advance = output.J };
        unit_index += 1;
    }
    if (aircraft.modifiers) |list| for (list) |modifier| {
        if (modifier.enabled and std.mem.indexOf(u8, modifier.kind, "esteira") != null) state.slipstream = true;
    };
    run.progress = 0.1;

    const main = LoadMethod.fromTitle(values.text("method", wings.method_titles[0])) orelse .llt;
    var methods: std.ArrayList(LoadMethod) = .empty;
    try methods.append(memory, main);
    if (LoadMethod.fromTitle(values.text("compare", wings.none))) |other| if (other != main) try methods.append(memory, other);
    state.methods = methods.items;
    const choice = values.text("helice", propeller_choices[2]);
    const with_list = [_]bool{true};
    const without_list = [_]bool{false};
    const both_list = [_]bool{ true, false };
    const options: []const bool = if (std.mem.eql(u8, choice, propeller_choices[0])) &with_list else if (std.mem.eql(u8, choice, propeller_choices[1])) &without_list else &both_list;
    var cases: std.ArrayList(Case) = .empty;
    var pending: std.ArrayList(usize) = .empty;
    for (options) |propellers| for (methods.items) |method| {
        const label = try std.fmt.allocPrint(memory, "{s}{s}{s}", .{ if (propellers) "com hélice" else "sem hélice", if (methods.items.len > 1) " · " else "", if (methods.items.len > 1) method.title() else "" });
        if (!method.inCore()) {
            try pending.append(memory, cases.items.len);
            try cases.append(memory, .{ .label = label, .propellers = propellers, .method = method, .surfaces = &.{} });
            continue;
        }
        try cases.append(memory, .{ .label = label, .propellers = propellers, .method = method, .surfaces = try strips(run, state, method, propellers and prop_count > 0) });
        run.progress = 0.1 + 0.9 * @as(f32, @floatFromInt(cases.items.len)) / @as(f32, @floatFromInt(options.len * methods.items.len));
    };
    state.cases = cases.items;
    state.pending = pending.items;
    // a sustentação ao longo de cada superfície vai para Estruturas (a Verificação carrega as longarinas com ela):
    // a do primeiro método do núcleo, com a parte do n·W que cada superfície leva
    if (cases.items.len > 0 and cases.items[0].surfaces.len > 0) {
        const total = state.weight * state.load_factor;
        for (cases.items[0].surfaces) |surface| {
            const lift = surface.fields.get(.L);
            var first: usize = 0;
            const index = for (aircraft.surfaces, 0..) |plane_surface, k| {
                if (std.mem.eql(u8, plane_surface.name, surface.name)) break k;
            } else null;
            const symmetric = if (index) |k| aircraft.surfaces[k].symmetric and !aircraft.surfaces[k].vertical else false;
            // a metade direita (y ≥ 0) numa superfície simétrica, medida da raiz
            if (symmetric) while (first < surface.position.len and surface.position[first] < 0) : (first += 1) {};
            if (first == surface.position.len) continue;
            const root = surface.position[first];
            const positions = try memory.alloc(f64, surface.position.len - first);
            for (positions, surface.position[first..]) |*out, position| out.* = position - root;
            store.publishSpan(surface.name, positions, lift[first..], if (total > 0) surface.lift / total else 0);
        }
    }
    run.progress = if (pending.items.len > 0) 0.5 else 1;
}

/// as cargas do núcleo saem inteiras no começo; as de um método de fora, uma rodada por fatia
fn advanceRun(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    if (state.pending_done >= state.pending.len) return true;
    const case = &state.cases[state.pending[state.pending_done]];
    run.say("{s}", .{case.method.title()});
    case.surfaces = try externalStrips(run, state, case.method);
    state.pending_done += 1;
    run.progress = 0.5 + 0.5 * @as(f32, @floatFromInt(state.pending_done)) / @as(f32, @floatFromInt(state.pending.len));
    return state.pending_done >= state.pending.len;
}

/// as cargas de um método de fora no ponto da rodada (sem a esteira das hélices e sem a vista 3D)
fn externalStrips(run: *simulation.Run, state: *const RunState, method: LoadMethod) ![]SurfaceLoad {
    const memory = run.memory();
    const surfaces = try wings.externalLoads(run, run.aircraft, method, .{ .airspeed = state.airspeed, .alpha = state.alpha, .elevator = state.elevator, .density = run.aircraft.environment.rho, .span_strips = state.vlm_span, .chord_panels = state.vlm_chord });
    var out: std.ArrayList(SurfaceLoad) = .empty;
    for (surfaces) |surface| {
        const role = Role.of(surface.role) orelse continue;
        const order = try memory.alloc(usize, surface.position.len);
        for (order, 0..) |*index, i| index.* = i;
        std.mem.sort(usize, order, surface.position, struct {
            fn less(position: []const f64, a: usize, b: usize) bool {
                return position[a] < position[b];
            }
        }.less);
        const position = try memory.alloc(f64, order.len);
        var fields = std.EnumArray(Field, []f64).initUndefined();
        for (std.enums.values(Field)) |field| fields.set(field, try memory.alloc(f64, order.len));
        for (order, 0..) |i, j| {
            position[j] = surface.position[i];
            fields.getPtr(.L).*[j] = surface.lift_per_span[i];
            fields.getPtr(.alpha_ef).*[j] = surface.alpha[i];
            fields.getPtr(.V_rel).*[j] = 1; // o VLM não vê a esteira: a velocidade local é a do voo
        }
        try out.append(memory, .{ .name = surface.name, .role = role, .position = position, .fields = fields, .lift = surface.lift, .drag = surface.drag, .panels = &.{} });
    }
    return out.items;
}

fn text(memory: std.mem.Allocator, comptime format: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(memory, format, args);
}

fn writeResult(run: *simulation.Run, state: *RunState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    var summary: std.ArrayList([2][]const u8) = .empty;
    var checks: std.ArrayList(simulation.Check) = .empty;
    const group = "ponto de voo";
    // os gráficos: os mesmos de `specs` para este avião
    var plot_list: std.ArrayList(simulation.Plot) = .empty;
    for (std.enums.values(Role)) |role| {
        const present = for (run.aircraft.surfaces) |surface| {
            if (surface.enabled and Role.of(surface.role) == role) break true;
        } else false;
        if (!present) continue;
        for (std.enums.values(Field)) |field| try plot_list.append(memory, .{
            .key = try text(memory, "{s}_{s}", .{ @tagName(field), @tagName(role) }),
            .title = try text(memory, "{s}: {s}", .{ role.label(), field.title() }),
            .xlabel = if (role == .vtail) "altura (m)" else "y (m)",
            .ylabel = field.unit(),
        });
    }
    try plot_list.appendSlice(memory, &effort_plots);
    const figures = try simulation.Figures.init(memory, plot_list.items);
    if (state.cases.len > 0) try writeEfforts(memory, state, state.cases[0], figures);
    for (state.cases, 0..) |case, k| {
        const color = colors[k % colors.len];
        const prefix = try text(memory, "[{s}] ", .{case.label});
        const required = state.weight * (if (state.imposed) 1.0 else state.load_factor);
        var lift: f64 = 0;
        for (case.surfaces) |surface| {
            lift += surface.lift;
            for (std.enums.values(Field)) |field| {
                const key = try text(memory, "{s}_{s}", .{ @tagName(field), @tagName(surface.role) });
                try figures.curve(key, .{ .name = try text(memory, "{s}: {s}", .{ case.label, surface.name }), .x = surface.position, .y = surface.fields.get(field), .color = color, .width = 2, .dashed = !case.propellers });
            }
        }
        try summary.append(memory, .{ try text(memory, "{s}α (°), profundor (°)", .{prefix}), try text(memory, "{d:.3}, {d:.3}", .{ state.alpha, state.elevator }) });
        try summary.append(memory, .{ try text(memory, "{s}sustentação das superfícies (N); n·peso (N)", .{prefix}), try text(memory, "{d:.2}, {d:.2}", .{ lift, required }) });
        for (case.surfaces) |surface| try summary.append(memory, .{ try text(memory, "{s}{s}: sustentação (N), arrasto (N)", .{ prefix, surface.name }), try text(memory, "{d:.2}, {d:.3}", .{ surface.lift, surface.drag }) });
        for (state.propellers) |propeller| try summary.append(memory, .{ try text(memory, "{s}{s}: rpm, T (N), J", .{ prefix, propeller.name }), try text(memory, "{d:.0}, {d:.2}, {d:.3}", .{ propeller.rpm, propeller.thrust, propeller.advance }) });
        if (!state.imposed) {
            if (k == 0) try checks.append(memory, .{
                .status = if (state.trim_ok) .ok else .falha,
                .item = try text(memory, "trimagem {s}", .{case.label}),
                .value = try text(memory, "α = {d:.2}°, δe = {d:.2}°", .{ state.alpha, state.elevator }),
                .criterion = "converge",
                .why = if (state.trim_ok) "" else "o ponto pedido está fora do envelope (V baixa demais para o n?)",
                .fix = if (state.trim_ok) "" else "suba a velocidade ou baixe o fator de carga",
                .group = group,
            });
            if (required > 0) try checks.append(memory, .{ .status = .info, .item = try text(memory, "soma das cargas × n·peso {s}", .{case.label}), .value = try text(memory, "{s}{d:.1} %", .{ if (lift >= required) "+" else "", 100 * (lift - required) / required }), .why = "α e profundor vêm da trimagem do núcleo; cada método redistribui a carga do seu jeito, então a soma difere um pouco do peso", .group = group });
        }
    }
    if (state.propellers.len == 0) {
        try checks.append(memory, .{ .status = .info, .item = "hélice", .value = "o avião não tem motor ligado", .why = "as cargas saem sem hélice", .group = group });
    } else if (!state.slipstream) {
        try checks.append(memory, .{ .status = .info, .item = "esteira da hélice nas superfícies", .value = "modificador de esteira desligado", .why = "com hélice, só a tração e o torque mudam a trimagem; as superfícies não veem a esteira", .fix = "ligue 'esteira.disco' em Configuração → Modificadores", .group = group });
    }
    try summary.append(memory, .{ "métodos", "núcleo (core/src/loads/llt.zig e core/src/physics/aero.zig)" });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    if (state.cases.len > 0) {
        const view = try loadsView(memory, run.aircraft, state, state.cases[0]);
        try simulation.writeLoads(out, .{ .key = "v3d", .title = "Vista 3D da carga", .xlabel = "", .ylabel = "" }, view, plot_list.items.len == 0);
    }
    try simulation.endResult(out);
}

/// cortante, fletor e carga por nervura de cada superfície do primeiro caso, na metade direita (ou de cima), da raiz
/// para a ponta, só com a sustentação (sem o alívio de inércia): `core/src/loads/internal.zig`
fn writeEfforts(memory: std.mem.Allocator, state: *const RunState, case: Case, figures: simulation.Figures) !void {
    for (case.surfaces, 0..) |surface, k| {
        if (surface.panels.len == 0) continue;
        var positions: std.ArrayList(f64) = .empty;
        var lifts: std.ArrayList(f64) = .empty;
        const root = blk: {
            var lowest: f64 = std.math.inf(f64);
            for (surface.position) |position| if (position >= -1e-9) {
                lowest = @min(lowest, position);
            };
            break :blk lowest;
        };
        for (surface.position, surface.panels) |position, panel| if (position >= -1e-9) {
            try positions.append(memory, position - root);
            try lifts.append(memory, panel.L);
        };
        if (positions.items.len < 2) continue;
        const count = positions.items.len;
        const masses = try memory.alloc(f64, count);
        @memset(masses, 0);
        const shear = try memory.alloc(f64, count);
        const bending = try memory.alloc(f64, count);
        const torsion = try memory.alloc(f64, count);
        core.internal_loads.efforts(positions.items, lifts.items, masses, &.{}, state.load_factor, shear, bending, torsion) catch continue;
        const color = colors[k % colors.len];
        try figures.curve("shear", .{ .name = surface.name, .x = positions.items, .y = shear, .color = color });
        try figures.curve("bending", .{ .name = surface.name, .x = positions.items, .y = bending, .color = color });
        if (state.ribs.len > 0) {
            const rib_loads = try memory.alloc(f64, state.ribs.len);
            core.internal_loads.ribLoads(positions.items, lifts.items, masses, state.load_factor, state.ribs, rib_loads) catch continue;
            try figures.curve("ribs", .{ .name = surface.name, .x = state.ribs, .y = rib_loads, .color = color, .marker = "o", .line = true });
        }
    }
}

// ------------------------------------------------------------------ a vista 3D

fn dot(a: [3]f64, b: [3]f64) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn scaled(a: [3]f64, factor: f64) [3]f64 {
    return .{ a[0] * factor, a[1] * factor, a[2] * factor };
}

fn minus(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn plus(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

fn normalized(a: [3]f64) [3]f64 {
    return scaled(a, 1 / @max(@sqrt(dot(a, a)), 1e-12));
}

fn cross(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

/// os campos da vista, na ordem de `CAMPOS` do Python (`aerosim/interfaces/loads.py`)
const ViewField = enum { carga, L, alpha_ef, V_rel, cl, cd, q, D };
const view_labels = std.EnumArray(ViewField, struct { []const u8, bool }).init(.{
    .carga = .{ "carga alar local (sustentação por área) (N/m²)", true },
    .L = .{ "sustentação por metro de envergadura (N/m)", true },
    .alpha_ef = .{ "ângulo de ataque efetivo (°)", true },
    .V_rel = .{ "velocidade local / V∞", false },
    .cl = .{ "c_l local", true },
    .cd = .{ "c_d local", false },
    .q = .{ "pressão dinâmica local (Pa)", false },
    .D = .{ "arrasto por metro de envergadura (N/m)", false },
});

/// a malha das faixas (uma face por faixa: bordo de ataque a 25 % da corda à frente do centro, bordo de fuga a 75 %
/// atrás, ± meia largura na envergadura), os campos por face, as setas e o resto do avião (`to_result` do Python)
fn loadsView(memory: std.mem.Allocator, aircraft: *const simulation.Aircraft, state: *const RunState, case: Case) !simulation.LoadsView {
    var count: usize = 0;
    for (case.surfaces) |surface| count += surface.panels.len;
    const vertices = try memory.alloc(f64, count * 12);
    const triangles = try memory.alloc(u32, count * 6);
    const face = try memory.alloc(u32, count * 2);
    var values = std.EnumArray(ViewField, []f64).initUndefined();
    for (std.enums.values(ViewField)) |field| values.set(field, try memory.alloc(f64, count));
    var layers: [4][2][]f64 = undefined;
    for (&layers) |*layer| for (layer) |*list| {
        list.* = try memory.alloc(f64, count * 3);
    };
    const density = aircraft.environment.rho;
    var index: usize = 0;
    for (case.surfaces) |surface| for (surface.panels) |panel| {
        const width = panel.S / @max(panel.c, 1e-12);
        const leading = plus(panel.r, scaled(panel.ex, 0.25 * panel.c));
        const trailing = minus(panel.r, scaled(panel.ex, 0.75 * panel.c));
        const side = scaled(panel.ey, 0.5 * width);
        const corners = [4][3]f64{ minus(leading, side), plus(leading, side), plus(trailing, side), minus(trailing, side) };
        for (corners, 0..) |corner, c| @memcpy(vertices[(index * 4 + c) * 3 ..][0..3], &corner);
        const first: u32 = @intCast(index * 4);
        @memcpy(triangles[index * 3 ..][0..3], &[3]u32{ first, first + 1, first + 2 });
        @memcpy(triangles[(count + index) * 3 ..][0..3], &[3]u32{ first, first + 2, first + 3 });
        face[index] = @intCast(index);
        face[count + index] = @intCast(index);
        const lift_per_meter = panel.L / width;
        values.getPtr(.carga).*[index] = lift_per_meter / @max(panel.c, 1e-12);
        values.getPtr(.L).*[index] = lift_per_meter;
        values.getPtr(.alpha_ef).*[index] = panel.alpha * deg;
        values.getPtr(.V_rel).*[index] = panel.V / state.airspeed;
        values.getPtr(.cl).*[index] = panel.CL;
        values.getPtr(.cd).*[index] = panel.CD;
        values.getPtr(.q).*[index] = 0.5 * density * panel.V * panel.V;
        values.getPtr(.D).*[index] = panel.D / width;
        // a força por metro e as partes dela: perpendicular ao vento local (no plano do perfil) e normal à superfície
        const force = scaled(panel.F, 1 / width);
        const in_plane = minus(panel.v, scaled(panel.ey, dot(panel.v, panel.ey)));
        const along = normalized(in_plane);
        const lift = minus(force, scaled(along, dot(force, along)));
        const normal_direction = normalized(cross(panel.ex, panel.ey));
        const normal = scaled(normal_direction, dot(force, normal_direction));
        const arrows = [4][3]f64{ force, lift, normal, panel.vind };
        for (&layers, arrows) |*layer, arrow| {
            @memcpy(layer[0][index * 3 ..][0..3], &panel.r);
            @memcpy(layer[1][index * 3 ..][0..3], &arrow);
        }
        index += 1;
    };
    const fields = try memory.alloc(simulation.LoadsField, std.enums.values(ViewField).len);
    for (std.enums.values(ViewField), fields) |field, *out| out.* = .{ .name = @tagName(field), .label = view_labels.get(field)[0], .signed = view_labels.get(field)[1], .values = values.get(field) };
    const names = [4][]const u8{ "força total", "sustentação (⟂ ao vento local)", "força normal à superfície", "velocidade induzida" };
    const units = [4][]const u8{ "N/m", "N/m", "N/m", "m/s" };
    const colors_rgba = [4][4]f64{ .{ 0.05, 0.15, 0.45, 1 }, .{ 0.05, 0.45, 0.15, 1 }, .{ 0.45, 0.05, 0.40, 1 }, .{ 0.85, 0.35, 0.05, 1 } };
    const vectors = try memory.alloc(simulation.LoadsVectors, 4);
    for (vectors, 0..) |*layer, k| layer.* = .{ .name = names[k], .unit = units[k], .color = colors_rgba[k], .origins = layers[k][0], .vectors = layers[k][1] };

    // o resto do avião, sem as superfícies (o método já as desenha)
    // o resto do avião em transparência e as superfícies do desenho (com espessura), cada vértice destas com a face
    // do método mais perto, como a `LoadView` da GUI PyQt
    var rest: std.ArrayList(simulation.LoadsMesh) = .empty;
    var surfaces: std.ArrayList(simulation.LoadsMesh) = .empty;
    var diagnosis: model.Diag = .{};
    if (aircraft_model.skeleton.build(memory, aircraft, &diagnosis)) |built| {
        for (built.pieces) |piece| {
            const flat = try memory.alloc(f64, piece.mesh.v.len * 3);
            for (piece.mesh.v, 0..) |point, k| @memcpy(flat[k * 3 ..][0..3], &point);
            const faces = try memory.alloc(u32, piece.mesh.f.len * 3);
            for (piece.mesh.f, 0..) |triangle, k| @memcpy(faces[k * 3 ..][0..3], &triangle);
            switch (piece.color) {
                .wing, .htail, .vtail, .control, .device => {
                    const nearest = try memory.alloc(u32, piece.mesh.v.len);
                    for (piece.mesh.v, nearest) |point, *face_index| face_index.* = nearestFace(case, point);
                    try surfaces.append(memory, .{ .kind = @tagName(piece.color), .vertices = flat, .faces = faces, .nearest = nearest });
                },
                else => try rest.append(memory, .{ .kind = @tagName(piece.color), .vertices = flat, .faces = faces }),
            }
        }
    } else |_| {}
    const alpha = state.alpha / deg;
    const wind: [3]f64 = .{ -@cos(alpha), 0, -@sin(alpha) }; // para onde o ar vai, nos eixos do corpo (sem derrapagem)
    const wind_label = try std.fmt.allocPrint(memory, "vento relativo ({d} m/s, α = {d:.1}°)", .{ state.airspeed, state.alpha });

    var info: std.ArrayList(u8) = .empty;
    try info.print(memory, "V = {d} m/s, n = {d}, α = {d:.2}°{s}, δe = {d:.1}°", .{ state.airspeed, state.load_factor, state.alpha, if (state.imposed) "" else " (trimagem)", state.elevator });
    for (state.propellers, 0..) |propeller, k| try info.print(memory, "{s}{s} {d:.0} rpm {d:.1} N", .{ if (k == 0) "; " else ", ", propeller.name, propeller.rpm, propeller.thrust });
    try info.print(memory, " · {s}", .{case.label});
    return .{ .vertices = vertices, .triangles = triangles, .face = face, .fields = fields, .vectors = vectors, .rest = rest.items, .surfaces = surfaces.items, .wind = wind, .wind_label = wind_label, .info = info.items };
}

/// a face do método (faixa) mais perto de um ponto: a distância fora do retângulo da faixa (envergadura e corda)
/// mais um quarto da distância na normal, para um vértice do perfil grosso cair na faixa certa (`nearest_face` de
/// `aerosim/gui/widgets/load_view.py`)
fn nearestFace(case: Case, point: [3]f64) u32 {
    var best: u32 = 0;
    var best_distance = std.math.inf(f64);
    var index: u32 = 0;
    for (case.surfaces) |surface| for (surface.panels) |panel| {
        const half_width = 0.5 * panel.S / @max(panel.c, 1e-12);
        const center = minus(panel.r, scaled(panel.ex, 0.25 * panel.c));
        const offset = minus(point, center);
        const along_span = @max(@abs(dot(offset, panel.ey)) - half_width, 0);
        const along_chord = @max(@abs(dot(offset, panel.ex)) - 0.5 * panel.c, 0);
        const along_normal = dot(offset, cross(panel.ex, panel.ey));
        const distance = along_span * along_span + along_chord * along_chord + 0.25 * along_normal * along_normal;
        if (distance < best_distance) {
            best_distance = distance;
            best = index;
        }
        index += 1;
    };
    return best;
}

const testing = std.testing;

test "Cargas: a trimagem e a sustentação de cada superfície batem com o Python" {
    const gpa = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "../data/aircraft/Convencional_original.aero", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    var diagnosis: model.Diag = .{};
    var loaded = try model.parse(gpa, bytes, &diagnosis);
    defer loaded.deinit();
    const registered = simulation.register(Loads);
    var workspace = simulation.Workspace.init(gpa);
    defer workspace.deinit();
    var run = simulation.Run{ .arena = .init(gpa), .aircraft = &loaded.ac, .workspace = &workspace };
    defer run.arena.deinit();
    try registered.start(&run, simulation.Values.fromRequest(run.memory(), "\"values\": {\"helice\": \"com hélice\"}"));
    const state: *RunState = @ptrCast(@alignCast(run.state.?));
    try testing.expectApproxEqAbs(expected_alpha, state.alpha, 1e-6);
    try testing.expectApproxEqAbs(expected_wing_lift, state.cases[0].surfaces[0].lift, 1e-4);
    var written: std.Io.Writer.Allocating = .init(gpa);
    defer written.deinit();
    try registered.result(&run, &written.writer);
}

// os números do Python (`loads.py`, Convencional_original, com hélice, linha sustentadora de Phillips e Snyder)
const expected_alpha: f64 = 11.766679580876728;
const expected_wing_lift: f64 = 122.12604134553246;
