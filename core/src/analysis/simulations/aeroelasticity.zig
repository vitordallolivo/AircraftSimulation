//! Cargas → Aeroelasticidade: divergência em torção, eficiência e reversão do aileron (`core/src/loads/aeroelastic.zig`)
//! e flutter p-k com Theodorsen (`core/src/loads/flutter.zig`) de uma superfície do avião. A geometria sai das faixas
//! do núcleo (a metade direita da superfície escolhida); a rigidez sai do componente de Estruturas (a seção e o
//! material de lá); a massa por metro, a corda do aileron e a densidade são do avião da Montagem. Campos só o que é
//! requisito da aeroelasticidade: o eixo elástico, o CG e o raio de giração da seção e a faixa de velocidades.
const std = @import("std");
const core = @import("aerosim");
const simulation = @import("contract");
const load_store = @import("../load_store.zig");
const common = @import("load_common.zig");
const aircraft_model = @import("aircraft_model");

const aeroelastic = core.aeroelastic;
const flutter = core.flutter;
const section = core.structures.section;
const text = common.text;

pub const Aeroelasticity = struct {
    pub const name: []const u8 = "aeroelasticity";
    pub const title: [:0]const u8 = "Aeroelasticidade";
    pub const area: []const u8 = "Cargas";
    pub const description: []const u8 = "Divergência, reversão do aileron e flutter (p-k com Theodorsen) de uma superfície, com a rigidez do componente de Estruturas.";
    pub const State = RunState;
    pub const specs = writeFields;
    pub const start = startRun;
    pub const advance = advanceRun;
    pub const result = writeResult;
};

const group_surface = "Superfície";
const group_stiffness = "Seção";
const group_flutter = "Flutter";

const plots = [_]simulation.Plot{
    .{ .key = "damping", .title = "Amortecimento", .xlabel = "$V$ (m/s)", .ylabel = "$\\zeta$" },
    .{ .key = "frequency", .title = "Frequência", .xlabel = "$V$ (m/s)", .ylabel = "$\\omega$ (rad/s)" },
    .{ .key = "effectiveness", .title = "Eficiência do aileron", .xlabel = "$V$ (m/s)", .ylabel = "$\\eta_{\\delta a}$" },
};

fn surfaceNames(memory: std.mem.Allocator, aircraft: ?*const simulation.Aircraft) ![]const []const u8 {
    const plane = aircraft orelse return &.{};
    var list: std.ArrayList([]const u8) = .empty;
    for (plane.surfaces) |surface| if (surface.enabled) try list.append(memory, surface.name);
    return list.items;
}

fn writeFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const surfaces = try surfaceNames(memory, aircraft);
    const components = try store.componentTitles(memory);
    const params = [_]simulation.Param{
        .{ .key = "surface", .label = "Superfície", .kind = .choice, .default = .{ .text = if (surfaces.len > 0) surfaces[0] else "" }, .choices = surfaces, .group = group_surface },
        .{ .key = "elastic_axis", .label = "eixo elástico", .default = .{ .number = 0.35 }, .minimum = 0, .maximum = 1, .unit = "× c", .group = group_surface, .help = "do bordo de ataque" },
        .{ .key = "cg_axis", .label = "CG da seção", .default = .{ .number = 0.45 }, .minimum = 0, .maximum = 1, .unit = "× c", .group = group_surface, .help = "do bordo de ataque" },
        .{ .key = "stiffness", .label = "Componente", .kind = .choice, .default = .{ .text = if (components.len > 0) components[0] else "" }, .choices = components, .group = group_stiffness, .help = "a longarina de Estruturas que dá EI e GJ (a seção e o material de lá)" },
        .{ .key = "gyration", .label = "raio de giração", .default = .{ .number = 0.25 }, .minimum = 0, .maximum = 1, .unit = "× c", .group = group_stiffness, .help = "em torno do CG da seção" },
        .{ .key = "elements", .label = "elementos da viga", .kind = .int, .default = .{ .number = 10 }, .minimum = 2, .maximum = flutter.max_elements, .group = group_flutter },
        .{ .key = "modes", .label = "modos", .kind = .int, .default = .{ .number = 4 }, .minimum = 1, .maximum = flutter.max_modes, .group = group_flutter },
        .{ .key = "V_from", .label = "V de", .default = .{ .number = 5 }, .minimum = 0.5, .maximum = 300, .unit = "m/s", .group = group_flutter },
        .{ .key = "V_to", .label = "V até", .default = .{ .number = 80 }, .minimum = 1, .maximum = 400, .unit = "m/s", .group = group_flutter },
        .{ .key = "V_steps", .label = "velocidades", .kind = .int, .default = .{ .number = 60 }, .minimum = 3, .maximum = 400, .group = group_flutter },
    };
    try simulation.writeSpecs(out, &params, &plots, Aeroelasticity.description, .{ .solvers = &.{.structures}, .aircraft = aircraft });
}

const RunState = struct {
    stations: []aeroelastic.Station = &.{},
    elements: []flutter.Element = &.{},
    statics: aeroelastic.Aeroelastic = .{},
    statics_ok: bool = false,
    found: flutter.FlutterResult = .{},
    modes: flutter.Modes = .{},
    speeds: []f64 = &.{},
    damping: [flutter.max_modes][]f64 = undefined,
    frequency: [flutter.max_modes][]f64 = undefined,
    effectiveness: []f64 = &.{},
    next: usize = 0,
    density: f64 = 0,
    bending: f64 = 0,
    torsion: f64 = 0,
    failed: bool = false,
};

/// EI e GJ: do componente escolhido (seção e material de Estruturas) ou dos campos
fn stiffnessOf(run: *simulation.Run, values: simulation.Values) ![2]f64 {
    const store = try run.workspace.tables(load_store.Store);
    const choice = values.text("stiffness", "");
    if (choice.len == 0) {
        run.fail("ponha a longarina da superfície em Estruturas → Componentes", .{});
        return error.Failed;
    }
    for (store.components.view()) |*component| {
        if (!std.mem.eql(u8, component.title(), choice)) continue;
        var materials_buffer: [load_store.max_materials]section.Material = undefined;
        const materials = store.materials.sectionMaterials(&materials_buffer);
        var parts_buffer: [3]section.SectionPart = undefined;
        const properties = section.properties(materials, component.parts(&parts_buffer)) catch {
            run.fail("o componente {s} não tem material ou seção válidos", .{component.title()});
            return error.Failed;
        };
        const shear_modulus = if (component.material < materials.len) materials[component.material].shear_modulus else 0;
        const torsion = switch (component.shape) {
            .tube => section.tubeTorsion(shear_modulus, component.outer, component.inner),
            .rod => section.tubeTorsion(shear_modulus, component.outer, 0),
            // caixão: a célula fechada das duas almas e das duas mesas (Bredt–Batho)
            .box => section.closedCellTorsion(materials, &.{
                .{ .material = @intCast(component.material), .length = component.outer, .thickness = component.inner },
                .{ .material = @intCast(component.material), .length = component.outer, .thickness = component.inner },
                .{ .material = @intCast(component.material), .length = component.width, .thickness = component.flange },
                .{ .material = @intCast(component.material), .length = component.width, .thickness = component.flange },
            }, component.width * component.outer) catch 0,
        };
        return .{ properties.bending, torsion };
    }
    run.fail("o componente {s} não está mais em Estruturas", .{choice});
    return error.Failed;
}

fn startRun(run: *simulation.Run, state: *RunState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    const memory = run.memory();
    store.sync(run.aircraft);
    const plane = try common.build(run);
    const params = &plane.instance.p;
    const wanted = values.text("surface", "");
    var owner: ?usize = null;
    for (run.aircraft.surfaces, 0..) |surface, i| if (std.mem.eql(u8, surface.name, wanted)) {
        owner = i;
    };
    const index = owner orelse {
        run.fail("escolha a superfície", .{});
        return error.Failed;
    };
    const stiffness = try stiffnessOf(run, values);
    state.bending = stiffness[0];
    state.torsion = stiffness[1];
    if (!(state.bending > 0) or !(state.torsion > 0)) {
        run.fail("o componente não dá EI e GJ: confira a seção e o material em Estruturas", .{});
        return error.Failed;
    }
    const axis = values.number("elastic_axis", 0.35);
    const cg_axis = values.number("cg_axis", 0.45);
    // do avião: a corda do aileron (a do comando de rolagem da superfície) e a massa por metro (a da superfície
    // espalhada na envergadura)
    const surface = run.aircraft.surfaces[index];
    var flap_chord: f64 = 0;
    for (surface.controls) |control| if (control.gains()[1] != 0) {
        flap_chord = control.chord_frac;
    };
    const flap = aeroelastic.flapDerivatives(flap_chord);
    const span = (if (surface.symmetric and !surface.vertical) @as(f64, 2) else 1) * aircraft_model.aircraft.semispan(&surface);
    if (!(surface.mass > 0) or !(span > 0)) {
        run.fail("a superfície {s} não tem massa na Montagem", .{surface.name});
        return error.Failed;
    }
    const mass_per_length = surface.mass / span;
    const gyration = values.number("gyration", 0.25);

    // as faixas da metade direita (ou da de cima, numa vertical), da raiz para a ponta
    var strips: std.ArrayList(aeroelastic.Station) = .empty;
    const count: usize = @intCast(params.n_surf);
    var root: f64 = std.math.inf(f64);
    for (params.surf[0..count]) |strip| {
        if (strip.owner != @as(i32, @intCast(index)) or strip.side < 0) continue;
        const along = if (strip.vertical != 0) -strip.r[2] else strip.r[1];
        root = @min(root, along - 0.5 * strip.S / @max(strip.c, 1e-12));
    }
    for (params.surf[0..count]) |strip| {
        if (strip.owner != @as(i32, @intCast(index)) or strip.side < 0) continue;
        if (strips.items.len >= aeroelastic.max_stations) break;
        const along = if (strip.vertical != 0) -strip.r[2] else strip.r[1];
        const aileron = strip.mix[1] != 0;
        try strips.append(memory, .{
            .position = along - root,
            .width = strip.S / @max(strip.c, 1e-12),
            .chord = strip.c,
            .lift_slope = strip.CLa,
            .offset = (axis - 0.25) * strip.c,
            .torsional_stiffness = state.torsion,
            .control_lift = if (aileron) flap.lift else 0,
            .control_moment = if (aileron) flap.moment else 0,
        });
    }
    std.mem.sort(aeroelastic.Station, strips.items, {}, struct {
        fn less(_: void, a: aeroelastic.Station, b: aeroelastic.Station) bool {
            return a.position < b.position;
        }
    }.less);
    state.stations = strips.items;
    if (state.stations.len == 0) {
        run.fail("a superfície não tem faixas no núcleo", .{});
        return error.Failed;
    }
    state.density = plane.density;
    if (aeroelastic.analyze(state.stations, state.density, 1e9)) |found| {
        state.statics = found;
        state.statics_ok = true;
    } else |_| {}

    // a viga do flutter: `elements` pedaços iguais da semienvergadura, com a corda média de cada pedaço
    const last = state.stations[state.stations.len - 1];
    const half_span = last.position + 0.5 * last.width;
    const element_count: usize = @intFromFloat(std.math.clamp(values.number("elements", 10), 2, flutter.max_elements));
    state.elements = try memory.alloc(flutter.Element, element_count);
    for (state.elements, 0..) |*element, e| {
        const start = half_span * @as(f64, @floatFromInt(e)) / @as(f64, @floatFromInt(element_count));
        const end = half_span * @as(f64, @floatFromInt(e + 1)) / @as(f64, @floatFromInt(element_count));
        const middle = 0.5 * (start + end);
        var chord = state.stations[0].chord;
        for (state.stations) |station| if (station.position <= middle) {
            chord = station.chord;
        };
        element.* = .{
            .start = start,
            .end = end,
            .bending_stiffness = state.bending,
            .torsional_stiffness = state.torsion,
            .mass = mass_per_length,
            .cg_offset = (cg_axis - axis) * chord,
            .gyration = gyration * chord,
            .chord = chord,
            .axis = 2 * axis - 1, // semicordas a partir do meio, + para trás
        };
    }
    const mode_count: usize = @intFromFloat(std.math.clamp(values.number("modes", 4), 1, flutter.max_modes));
    state.modes = flutter.modes(state.elements, mode_count) catch {
        run.fail("os modos da viga não saíram (massa por metro > 0?)", .{});
        return error.Failed;
    };
    const steps: usize = @intFromFloat(std.math.clamp(values.number("V_steps", 60), 3, 400));
    const first = values.number("V_from", 5);
    const final = @max(values.number("V_to", 80), first + 1);
    state.speeds = try memory.alloc(f64, steps);
    state.effectiveness = try memory.alloc(f64, steps);
    for (state.speeds, 0..) |*speed, i| speed.* = first + (final - first) * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(steps - 1));
    for (0..state.modes.count) |mode| {
        state.damping[mode] = try memory.alloc(f64, steps);
        state.frequency[mode] = try memory.alloc(f64, steps);
    }
}

/// uma velocidade por fatia: o p-k de todos os modos e a eficiência do aileron
fn advanceRun(run: *simulation.Run, state: *RunState) simulation.Error!bool {
    if (state.next >= state.speeds.len) return true;
    const i = state.next;
    const speed = state.speeds[i];
    var points: [flutter.max_modes]flutter.ModePoint = [_]flutter.ModePoint{.{}} ** flutter.max_modes;
    if (i > 0) for (0..state.modes.count) |mode| {
        points[mode].frequency = state.frequency[mode][i - 1];
    };
    flutter.pk(state.elements, &state.modes, state.density, speed, core.numerics.count(run.aircraft.numerics.flutter_iterations), points[0..state.modes.count]) catch {
        state.failed = true;
    };
    for (0..state.modes.count) |mode| {
        state.damping[mode][i] = points[mode].damping;
        state.frequency[mode][i] = points[mode].frequency;
    }
    state.effectiveness[i] = aeroelastic.rollEffectiveness(state.stations, 0.5 * state.density * speed * speed) catch std.math.nan(f64);
    // o flutter: o primeiro modo que passa de amortecido a não amortecido
    if (i > 0 and state.found.found == 0) for (0..state.modes.count) |mode| {
        const before = state.damping[mode][i - 1];
        const after = state.damping[mode][i];
        if (before > 0 and after <= 0) {
            const share = before / (before - after);
            state.found = .{ .speed = state.speeds[i - 1] + share * (speed - state.speeds[i - 1]), .frequency = state.frequency[mode][i - 1], .mode = @intCast(mode), .found = 1 };
            break;
        }
    };
    state.next += 1;
    run.progress = @floatCast(@as(f64, @floatFromInt(state.next)) / @as(f64, @floatFromInt(state.speeds.len)));
    run.say("V = {d:.1} m/s", .{speed});
    return state.next >= state.speeds.len;
}

const colors = [_][]const u8{ "#1f4e8c", "#d95f02", "#2ca02c", "#9467bd", "#8c564b", "#e377c2", "#7f7f7f", "#bcbd22" };

fn writeResult(run: *simulation.Run, state: *RunState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    const figures = try simulation.Figures.init(memory, &plots);
    const done = state.next;
    for (0..state.modes.count) |mode| {
        const label = try text(memory, "modo {d}", .{mode + 1});
        try figures.curve("damping", .{ .name = label, .x = state.speeds[0..done], .y = state.damping[mode][0..done], .color = colors[mode % colors.len] });
        try figures.curve("frequency", .{ .name = label, .x = state.speeds[0..done], .y = state.frequency[mode][0..done], .color = colors[mode % colors.len] });
    }
    try figures.guide("damping", .{ .name = "ζ = 0", .value = 0, .vertical = false, .color = "#888888", .dashed = true, .legend = false });
    try figures.curve("effectiveness", .{ .name = "aileron", .x = state.speeds[0..done], .y = state.effectiveness[0..done], .color = "#1f4e8c" });
    try figures.guide("effectiveness", .{ .name = "reversão", .value = 0, .vertical = false, .color = "#888888", .dashed = true, .legend = false });

    var summary: std.ArrayList([2][]const u8) = .empty;
    var checks: std.ArrayList(simulation.Check) = .empty;
    try summary.append(memory, .{ "EI, GJ (N·m²)", try text(memory, "{d:.1}, {d:.1}", .{ state.bending, state.torsion }) });
    for (0..state.modes.count) |mode| try summary.append(memory, .{ try text(memory, "modo {d} parado (Hz)", .{mode + 1}), try text(memory, "{d:.2}", .{state.modes.frequency[mode] / (2 * std.math.pi)}) });
    if (state.statics_ok) {
        try summary.append(memory, .{ "divergência (m/s)", try text(memory, "{d:.1}", .{state.statics.divergence_speed}) });
        try summary.append(memory, .{ "reversão do aileron (m/s)", if (std.math.isFinite(state.statics.reversal_speed)) try text(memory, "{d:.1}", .{state.statics.reversal_speed}) else "não há" });
    } else try checks.append(memory, .{ .status = .falha, .item = "divergência e reversão", .value = "não saíram", .why = "a matriz de flexibilidade ficou singular", .group = "estática" });
    if (state.found.found != 0) {
        try summary.append(memory, .{ "flutter (m/s); ω (rad/s)", try text(memory, "{d:.1}; {d:.1} (modo {d})", .{ state.found.speed, state.found.frequency, state.found.mode + 1 }) });
    } else try summary.append(memory, .{ "flutter", "não achado na faixa de V" });
    if (state.failed) try checks.append(memory, .{ .status = .atencao, .item = "p-k", .value = "não convergiu em alguma V", .fix = "suba as iterações do flutter no Refino", .group = "flutter" });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}
