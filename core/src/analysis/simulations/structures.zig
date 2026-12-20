//! Estruturas: as quatro subabas (Materiais, Componentes, Verificação e Trem de pouso). Os materiais e os componentes
//! moram em `manager/load_store.zig`, junto com a lista de casos de Cargas; a Verificação carrega cada componente com
//! os casos ligados e o Trem de pouso carrega a treliça do trem com um caso de solo.
//!
//! - Materiais: os números de cada material (sempre do usuário; nenhum material vem pronto).
//! - Componentes: longarinas e tubos, com a seção (`core/src/structures/section.zig`), o material e o apoio.
//! - Verificação: a viga de elementos finitos (`core/src/structures/beam.zig`) com a sustentação do caso repartida ao
//!   longo do componente e o alívio da massa dele; a tensão de flexão nas fibras extremas e a margem pelo critério
//!   escolhido (`core/src/structures/failure.zig`).
//! - Trem de pouso: a treliça de tubos como pórtico 3D (`core/src/structures/gear.zig`, `solveFrame`).
const std = @import("std");
const core = @import("aerosim");
const simulation = @import("contract");
const load_store = @import("../load_store.zig");
const common = @import("load_common.zig");

const section = core.structures.section;
const beam = core.structures.beam;
const failure = core.structures.failure;
const gear = core.structures.gear;
const text = common.text;

fn noAdvance(run: *simulation.Run, state: anytype) simulation.Error!bool {
    _ = run;
    _ = state;
    return true;
}

fn flag(change: simulation.GridEdit) bool {
    return change.value == .bool and change.value.bool;
}

// ================================================================== Materiais

pub const Materials = struct {
    pub const name: []const u8 = "materials";
    pub const title: [:0]const u8 = "Materiais";
    pub const area: []const u8 = "Estruturas";
    pub const description: []const u8 = "Os materiais do avião, com os números do usuário: isotrópicos e lâminas de compósito.";
    pub const State = MaterialsState;
    pub const specs = materialFields;
    pub const edit = materialEdit;
    pub const start = materialStart;
    pub const advance = materialAdvance;
    pub const result = materialResult;
};

const material_kind_labels = blk: {
    var out: [std.enums.values(load_store.MaterialKind).len][]const u8 = undefined;
    for (std.enums.values(load_store.MaterialKind), 0..) |value, i| out[i] = value.label();
    break :blk out;
};

const MaterialColumn = enum { name, kind, modulus, shear_modulus, poisson, density, tension, compression, shear, modulus_2, tension_2, compression_2, thickness, interaction };

const material_columns = [_]simulation.Column{
    .{ .key = "name", .label = "material", .kind = .text },
    .{ .key = "kind", .label = "tipo", .kind = .choice, .choices = &material_kind_labels },
    .{ .key = "modulus", .label = "E ou E1 (GPa)" },
    .{ .key = "shear_modulus", .label = "G ou G12 (GPa)" },
    .{ .key = "poisson", .label = "ν" },
    .{ .key = "density", .label = "ρ (kg/m³)" },
    .{ .key = "tension", .label = "tração ou Xt (MPa)" },
    .{ .key = "compression", .label = "compressão ou Xc (MPa)" },
    .{ .key = "shear", .label = "cisalhamento ou S (MPa)" },
    .{ .key = "modulus_2", .label = "E2 (GPa)", .help = "só lâmina" },
    .{ .key = "tension_2", .label = "Yt (MPa)", .help = "só lâmina" },
    .{ .key = "compression_2", .label = "Yc (MPa)", .help = "só lâmina" },
    .{ .key = "thickness", .label = "espessura da camada (mm)", .help = "só lâmina" },
    .{ .key = "interaction", .label = "f* de Tsai-Wu", .help = "só lâmina; −0,5 é o comum" },
};

const giga = 1e9;
const mega = 1e6;

fn materialGrid(store: *const load_store.Store, memory: std.mem.Allocator) !simulation.Grid {
    const rows = try memory.alloc([]const simulation.Cell, store.materials.count);
    for (store.materials.view(), rows) |*material, *row| {
        const cells = try memory.alloc(simulation.Cell, material_columns.len);
        const ply = material.kind == .ply;
        const iso = material.isotropic;
        const lam = material.ply;
        cells[0] = .{ .text = try memory.dupe(u8, material.title()) };
        cells[1] = .{ .text = material.kind.label() };
        cells[2] = .{ .number = (if (ply) lam.modulus_1 else iso.modulus) / giga };
        cells[3] = .{ .number = (if (ply) lam.shear_modulus else iso.shear_modulus) / giga };
        cells[4] = .{ .number = if (ply) lam.poisson else iso.poisson };
        cells[5] = .{ .number = if (ply) lam.density else iso.density };
        cells[6] = .{ .number = (if (ply) lam.strength.tension_1 else iso.tension) / mega };
        cells[7] = .{ .number = (if (ply) lam.strength.compression_1 else iso.compression) / mega };
        cells[8] = .{ .number = (if (ply) lam.strength.shear else iso.shear) / mega };
        cells[9] = if (ply) .{ .number = lam.modulus_2 / giga } else .{ .text = "" };
        cells[10] = if (ply) .{ .number = lam.strength.tension_2 / mega } else .{ .text = "" };
        cells[11] = if (ply) .{ .number = lam.strength.compression_2 / mega } else .{ .text = "" };
        cells[12] = if (ply) .{ .number = lam.thickness * 1e3 } else .{ .text = "" };
        cells[13] = if (ply) .{ .number = lam.strength.interaction } else .{ .text = "" };
        row.* = cells;
    }
    return .{ .name = "materials", .title = "Materiais", .columns = &material_columns, .rows = rows, .buttons = &.{
        .{ .operation = "add", .label = "+ material", .help = "copia o selecionado" },
        .{ .operation = "delete", .label = "− material" },
    } };
}

fn materialEdit(workspace: *simulation.Workspace, aircraft: ?*const simulation.Aircraft, change: simulation.GridEdit) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    store.sync(aircraft);
    if (!std.mem.eql(u8, change.grid, "materials")) return;
    const operation = std.meta.stringToEnum(enum { set, add, delete }, change.operation) orelse return;
    switch (operation) {
        .add => _ = store.materials.add(change.row),
        .delete => if (change.row) |row| store.materials.remove(row),
        .set => if (change.row) |row| if (row < store.materials.count) {
            const material = &store.materials.slice()[row];
            const column = std.meta.stringToEnum(MaterialColumn, change.key) orelse return;
            switch (column) {
                .name => material.rename(change.text()),
                .kind => material.kind = load_store.fromLabel(load_store.MaterialKind, change.text()) orelse material.kind,
                else => {
                    const value = change.number() orelse return;
                    const iso = &material.isotropic;
                    const lam = &material.ply;
                    switch (column) {
                        .modulus => {
                            iso.modulus = value * giga;
                            lam.modulus_1 = value * giga;
                        },
                        .shear_modulus => {
                            iso.shear_modulus = value * giga;
                            lam.shear_modulus = value * giga;
                        },
                        .poisson => {
                            iso.poisson = value;
                            lam.poisson = value;
                        },
                        .density => {
                            iso.density = value;
                            lam.density = value;
                        },
                        .tension => {
                            iso.tension = value * mega;
                            lam.strength.tension_1 = value * mega;
                        },
                        .compression => {
                            iso.compression = value * mega;
                            lam.strength.compression_1 = value * mega;
                        },
                        .shear => {
                            iso.shear = value * mega;
                            lam.strength.shear = value * mega;
                        },
                        .modulus_2 => lam.modulus_2 = value * giga,
                        .tension_2 => lam.strength.tension_2 = value * mega,
                        .compression_2 => lam.strength.compression_2 = value * mega,
                        .thickness => lam.thickness = value * 1e-3,
                        .interaction => lam.strength.interaction = value,
                        .name, .kind => {},
                    }
                },
            }
        },
    }
    store.materialsTouched();
}

const material_plots = [_]simulation.Plot{.{ .key = "specific", .title = "Rigidez e resistência", .xlabel = "$E/\\rho$ (MN·m/kg)", .ylabel = "$\\sigma_t/\\rho$ (kN·m/kg)" }};

fn materialFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const grids = [_]simulation.Grid{try materialGrid(store, arena.allocator())};
    try simulation.writeSpecs(out, &.{}, &material_plots, Materials.description, .{ .grids = &grids, .aircraft = aircraft });
}

const MaterialsState = struct { list: []const load_store.Material = &.{} };

fn materialStart(run: *simulation.Run, state: *MaterialsState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    _ = values;
    store.sync(run.aircraft);
    state.list = try run.memory().dupe(load_store.Material, store.materials.view());
    run.progress = 1;
}

fn materialAdvance(run: *simulation.Run, state: *MaterialsState) simulation.Error!bool {
    return noAdvance(run, state);
}

const colors = [_][]const u8{ "#1f4e8c", "#d95f02", "#2ca02c", "#9467bd", "#8c564b", "#e377c2", "#7f7f7f", "#bcbd22", "#17becf" };

fn materialResult(run: *simulation.Run, state: *MaterialsState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    const figures = try simulation.Figures.init(memory, &material_plots);
    var summary: std.ArrayList([2][]const u8) = .empty;
    var checks: std.ArrayList(simulation.Check) = .empty;
    for (state.list, 0..) |*material, k| {
        const strength = material.strength();
        const modulus = if (material.kind == .ply) material.ply.modulus_1 else material.isotropic.modulus;
        const density = if (material.kind == .ply) material.ply.density else material.isotropic.density;
        const label = try memory.dupe(u8, material.title());
        if (!(modulus > 0) or !(density > 0) or !(strength.tension_1 > 0)) {
            try checks.append(memory, .{ .status = .atencao, .item = label, .value = "incompleto", .why = "faltam E, ρ ou a resistência à tração", .group = "materiais" });
            continue;
        }
        const x = try memory.dupe(f64, &.{modulus / density / 1e6});
        const y = try memory.dupe(f64, &.{strength.tension_1 / density / 1e3});
        try figures.curve("specific", .{ .name = label, .x = x, .y = y, .color = colors[k % colors.len], .marker = "o", .size = 10 });
        try summary.append(memory, .{ label, try text(memory, "E = {d:.1} GPa, σt = {d:.0} MPa, ρ = {d:.0} kg/m³", .{ modulus / giga, strength.tension_1 / mega, density }) });
    }
    if (state.list.len == 0) try checks.append(memory, .{ .status = .info, .item = "materiais", .value = "nenhum", .fix = "ponha os materiais do ensaio ou da ficha técnica", .group = "materiais" });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}

// ================================================================== Componentes

pub const Components = struct {
    pub const name: []const u8 = "components";
    pub const title: [:0]const u8 = "Componentes";
    pub const area: []const u8 = "Estruturas";
    pub const description: []const u8 = "Longarinas e tubos: a superfície que carregam, a seção, o material e o apoio.";
    pub const State = ComponentsState;
    pub const specs = componentFields;
    pub const edit = componentEdit;
    pub const start = componentStart;
    pub const advance = componentAdvance;
    pub const result = componentResult;
};

const shape_labels = blk: {
    var out: [std.enums.values(load_store.Shape).len][]const u8 = undefined;
    for (std.enums.values(load_store.Shape), 0..) |value, i| out[i] = value.label();
    break :blk out;
};
const support_labels = blk: {
    var out: [std.enums.values(load_store.Support).len][]const u8 = undefined;
    for (std.enums.values(load_store.Support), 0..) |value, i| out[i] = value.label();
    break :blk out;
};

const ComponentColumn = enum { name, surface, shape, material, support, length, outer, inner, width, flange, elements };

fn componentColumns(store: *const load_store.Store, memory: std.mem.Allocator, aircraft: ?*const simulation.Aircraft) ![]const simulation.Column {
    var surfaces: std.ArrayList([]const u8) = .empty;
    try surfaces.append(memory, "");
    if (aircraft) |plane| for (plane.surfaces) |surface| if (surface.enabled) try surfaces.append(memory, surface.name);
    const materials = try store.materialTitles(memory);
    return memory.dupe(simulation.Column, &.{
        .{ .key = "name", .label = "componente", .kind = .text },
        .{ .key = "surface", .label = "superfície", .kind = .choice, .choices = surfaces.items, .help = "de onde vem a carga" },
        .{ .key = "shape", .label = "seção", .kind = .choice, .choices = &shape_labels },
        .{ .key = "material", .label = "material", .kind = .choice, .choices = materials },
        .{ .key = "support", .label = "apoio", .kind = .choice, .choices = &support_labels },
        .{ .key = "length", .label = "comprimento (m)" },
        .{ .key = "outer", .label = "D externo ou altura (mm)" },
        .{ .key = "inner", .label = "D interno ou alma (mm)" },
        .{ .key = "width", .label = "largura da mesa (mm)", .help = "só caixão" },
        .{ .key = "flange", .label = "espessura da mesa (mm)", .help = "só caixão" },
        .{ .key = "elements", .label = "elementos" },
    });
}

fn componentGrid(store: *const load_store.Store, memory: std.mem.Allocator, aircraft: ?*const simulation.Aircraft) !simulation.Grid {
    const rows = try memory.alloc([]const simulation.Cell, store.components.count);
    for (store.components.view(), rows) |*component, *row| {
        const cells = try memory.alloc(simulation.Cell, 11);
        const material_name = if (component.material < store.materials.count) store.materials.view()[component.material].title() else "";
        cells[0] = .{ .text = try memory.dupe(u8, component.title()) };
        cells[1] = .{ .text = try memory.dupe(u8, component.surfaceName()) };
        cells[2] = .{ .text = component.shape.label() };
        cells[3] = .{ .text = try memory.dupe(u8, material_name) };
        cells[4] = .{ .text = component.support.label() };
        cells[5] = .{ .number = component.length };
        cells[6] = .{ .number = component.outer * 1e3 };
        cells[7] = .{ .number = component.inner * 1e3 };
        cells[8] = .{ .number = component.width * 1e3 };
        cells[9] = .{ .number = component.flange * 1e3 };
        cells[10] = .{ .number = @floatFromInt(component.elements) };
        row.* = cells;
    }
    return .{ .name = "components", .title = "Componentes", .columns = try componentColumns(store, memory, aircraft), .rows = rows, .buttons = &.{
        .{ .operation = "add", .label = "+ componente", .help = "copia o selecionado" },
        .{ .operation = "delete", .label = "− componente" },
        .{ .operation = "reset", .label = "como no avião", .help = "uma longarina por superfície do avião, do tamanho da semienvergadura" },
    } };
}

fn componentEdit(workspace: *simulation.Workspace, aircraft: ?*const simulation.Aircraft, change: simulation.GridEdit) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    store.sync(aircraft);
    if (!std.mem.eql(u8, change.grid, "components")) return;
    const operation = std.meta.stringToEnum(enum { set, add, delete, reset }, change.operation) orelse return;
    switch (operation) {
        .add => _ = store.components.add(change.row),
        .reset => if (aircraft) |plane| store.components.fromAircraft(plane),
        .delete => if (change.row) |row| store.components.remove(row),
        .set => if (change.row) |row| if (row < store.components.count) {
            const component = &store.components.slice()[row];
            const column = std.meta.stringToEnum(ComponentColumn, change.key) orelse return;
            switch (column) {
                .name => component.rename(change.text()),
                .surface => component.setSurface(change.text()),
                .shape => component.shape = load_store.fromLabel(load_store.Shape, change.text()) orelse component.shape,
                .support => component.support = load_store.fromLabel(load_store.Support, change.text()) orelse component.support,
                .material => component.material = store.materials.find(change.text()) orelse component.material,
                else => {
                    const value = change.number() orelse return;
                    switch (column) {
                        .length => component.length = value,
                        .outer => component.outer = value * 1e-3,
                        .inner => component.inner = value * 1e-3,
                        .width => component.width = value * 1e-3,
                        .flange => component.flange = value * 1e-3,
                        .elements => component.elements = @intFromFloat(std.math.clamp(@round(value), 1, beam.max_elements)),
                        else => {},
                    }
                },
            }
        },
    }
    store.componentsTouched();
}

const component_plots = [_]simulation.Plot{.{ .key = "stiffness", .title = "Rigidez dos componentes", .xlabel = "massa por metro (g/m)", .ylabel = "$EI$ (N·m²)" }};

fn componentFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const grids = [_]simulation.Grid{try componentGrid(store, arena.allocator(), aircraft)};
    try simulation.writeSpecs(out, &.{}, &component_plots, Components.description, .{ .grids = &grids, .aircraft = aircraft });
}

const ComponentsState = struct {
    list: []const load_store.Component = &.{},
    properties: []?section.SectionProperties = &.{},
};

/// as propriedades da seção de um componente com os materiais de agora (nulo se falta material ou medida)
fn propertiesOf(store: *const load_store.Store, component: *const load_store.Component) ?section.SectionProperties {
    var materials_buffer: [load_store.max_materials]section.Material = undefined;
    const materials = store.materials.sectionMaterials(&materials_buffer);
    var parts_buffer: [3]section.SectionPart = undefined;
    return section.properties(materials, component.parts(&parts_buffer)) catch null;
}

fn componentStart(run: *simulation.Run, state: *ComponentsState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    _ = values;
    store.sync(run.aircraft);
    const memory = run.memory();
    state.list = try memory.dupe(load_store.Component, store.components.view());
    state.properties = try memory.alloc(?section.SectionProperties, state.list.len);
    for (state.list, state.properties) |*component, *found| found.* = propertiesOf(store, component);
    run.progress = 1;
}

fn componentAdvance(run: *simulation.Run, state: *ComponentsState) simulation.Error!bool {
    return noAdvance(run, state);
}

fn componentResult(run: *simulation.Run, state: *ComponentsState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    const figures = try simulation.Figures.init(memory, &component_plots);
    var summary: std.ArrayList([2][]const u8) = .empty;
    var checks: std.ArrayList(simulation.Check) = .empty;
    for (state.list, state.properties, 0..) |*component, found, k| {
        const label = try memory.dupe(u8, component.title());
        const properties = found orelse {
            try checks.append(memory, .{ .status = .atencao, .item = label, .value = "sem seção", .why = "falta o material ou uma medida da seção", .group = "componentes" });
            continue;
        };
        try figures.curve("stiffness", .{ .name = label, .x = try memory.dupe(f64, &.{properties.mass_per_length * 1e3}), .y = try memory.dupe(f64, &.{properties.bending}), .color = colors[k % colors.len], .marker = "o", .size = 10 });
        try summary.append(memory, .{ label, try text(memory, "EI = {d:.1} N·m², EA = {d:.0} N, {d:.1} g/m, massa {d:.1} g", .{ properties.bending, properties.axial, properties.mass_per_length * 1e3, properties.mass_per_length * component.length * 1e3 }) });
    }
    if (state.list.len == 0) try checks.append(memory, .{ .status = .info, .item = "componentes", .value = "nenhum", .fix = "ponha a longarina e os tubos", .group = "componentes" });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}

// ================================================================== Verificação

pub const Verification = struct {
    pub const name: []const u8 = "verification";
    pub const title: [:0]const u8 = "Verificação";
    pub const area: []const u8 = "Estruturas";
    pub const description: []const u8 = "Cada componente com os casos de carga ligados: flecha, tensão de flexão e margem pelo critério escolhido.";
    pub const State = VerificationState;
    pub const specs = verificationFields;
    pub const start = verificationStart;
    pub const advance = verificationAdvance;
    pub const result = verificationResult;
};

const criterion_labels = blk: {
    var out: [std.enums.values(failure.Criterion).len][]const u8 = undefined;
    for (std.enums.values(failure.Criterion), 0..) |value, i| out[i] = value.label();
    break :blk out;
};

/// como a sustentação se reparte ao longo do componente
const Distribution = enum {
    elliptic,
    uniform,
    schrenk,

    pub fn label(distribution: Distribution) []const u8 {
        return switch (distribution) {
            .elliptic => "elíptica",
            .uniform => "uniforme",
            .schrenk => "Schrenk (média da elíptica e da uniforme)",
        };
    }

    /// o peso da estação a `fraction` da raiz (0) à ponta (1), sem normalizar
    fn weight(distribution: Distribution, fraction: f64) f64 {
        const elliptic = @sqrt(@max(1 - fraction * fraction, 0));
        return switch (distribution) {
            .elliptic => elliptic,
            .uniform => 1,
            .schrenk => 0.5 * (elliptic + std.math.pi / 4.0),
        };
    }
};

const distribution_labels = blk: {
    var out: [std.enums.values(Distribution).len][]const u8 = undefined;
    for (std.enums.values(Distribution), 0..) |value, i| out[i] = value.label();
    break :blk out;
};

const all_components = "todos";

const verification_plots = [_]simulation.Plot{
    .{ .key = "deflection", .title = "Flecha", .xlabel = "$y$ (m)", .ylabel = "$w$ (mm)" },
    .{ .key = "stress", .title = "Tensão", .xlabel = "$y$ (m)", .ylabel = "$\\sigma$ (MPa)" },
    .{ .key = "margin", .title = "Margem", .xlabel = "$y$ (m)", .ylabel = "MS" },
};

fn verificationFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var component_choices: std.ArrayList([]const u8) = .empty;
    try component_choices.append(memory, all_components);
    try component_choices.appendSlice(memory, try store.componentTitles(memory));
    const params = [_]simulation.Param{
        .{ .key = "component", .label = "Componente", .kind = .choice, .default = .{ .text = all_components }, .choices = component_choices.items },
        .{ .key = "criterion", .label = "Critério de falha", .kind = .choice, .default = .{ .text = criterion_labels[0] }, .choices = &criterion_labels },
        .{ .key = "distribution", .label = "Sustentação ao longo", .kind = .choice, .default = .{ .text = distribution_labels[2] }, .choices = &distribution_labels, .help = "a carga do caso repartida ao longo do componente" },
        .{ .key = "share", .label = "fração do peso no componente", .default = .{ .number = 0.5 }, .minimum = 0, .maximum = 1, .help = "a semiasa de uma asa só leva 0,5 do n·W" },
        .{ .key = "margin_min", .label = "MS mínima", .default = .{ .number = 0 }, .minimum = -1, .maximum = 5 },
        .{ .key = "ultimate", .label = "usar o n último", .kind = .bool, .default = .{ .toggle = true }, .help = "falso: o n limite" },
    };
    try simulation.writeSpecs(out, &params, &verification_plots, Verification.description, .{ .aircraft = aircraft });
}

/// um componente num caso: as estações, a flecha, a tensão e a margem
const Check = struct {
    component: []const u8,
    case: []const u8,
    positions: []f64,
    deflection: []f64,
    stress: []f64,
    margin: []f64,
    worst: f64,
};

const VerificationState = struct {
    checks: []Check = &.{},
    worst: ?usize = null,
    margin_min: f64 = 0,
    criterion: failure.Criterion = .von_mises,
    problems: std.ArrayList([]const u8) = .empty,
};

fn supportMasks(support: load_store.Support) [2]u8 {
    return switch (support) {
        .clamped_root => .{ beam.clamped, 0 },
        .pinned_both => .{ beam.pinned, beam.pinned },
        .clamped_both => .{ beam.clamped, beam.clamped },
    };
}

fn verifyOne(store: *const load_store.Store, memory: std.mem.Allocator, component: *const load_store.Component, case: load_store.Case, plane_mass: f64, values: simulation.Values, criterion: failure.Criterion) !?Check {
    const properties = propertiesOf(store, component) orelse return null;
    if (component.material >= store.materials.count or !(component.length > 0)) return null;
    const material = store.materials.view()[component.material];
    const count = @max(component.elements, 1);
    const nodes = try memory.alloc(beam.Node, count + 1);
    const elements = try memory.alloc(beam.Element, count);
    const distribution = load_store.fromLabel(Distribution, values.text("distribution", distribution_labels[2])) orelse .schrenk;
    const factor = if (values.toggle("ultimate", true)) case.ultimate else case.load_factor;
    const mass = if (case.mass > 0) case.mass else plane_mass;
    const total = factor * mass * common.gravity * values.number("share", 0.5);
    var weights_sum: f64 = 0;
    for (0..count + 1) |i| weights_sum += distribution.weight(@as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(count)));
    const step = component.length / @as(f64, @floatFromInt(count));
    const masks = supportMasks(component.support);
    for (nodes, 0..) |*node, i| {
        const fraction = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(count));
        const lift = total * distribution.weight(fraction) / weights_sum;
        const relief = factor * properties.mass_per_length * step * common.gravity;
        node.* = .{ .position = fraction * component.length, .force = lift - relief };
        if (i == 0) node.restraint = masks[0];
        if (i == count) node.restraint = masks[1];
    }
    const shear_modulus = if (material.kind == .ply) material.ply.shear_modulus else material.isotropic.shear_modulus;
    const torsion = section.tubeTorsion(@max(shear_modulus, 1), component.outer, if (component.shape == .tube) component.inner else 0);
    for (elements) |*element| element.* = .{ .bending_stiffness = properties.bending, .torsional_stiffness = @max(torsion, 1e-6) };
    const node_out = try memory.alloc(beam.NodeResult, count + 1);
    const element_out = try memory.alloc(beam.ElementResult, count);
    beam.solve(nodes, elements, node_out, element_out) catch return null;

    var check: Check = .{
        .component = component.title(),
        .case = case.title(),
        .positions = try memory.alloc(f64, count + 1),
        .deflection = try memory.alloc(f64, count + 1),
        .stress = try memory.alloc(f64, count + 1),
        .margin = try memory.alloc(f64, count + 1),
        .worst = std.math.inf(f64),
    };
    var materials_buffer: [load_store.max_materials]section.Material = undefined;
    const section_materials = store.materials.sectionMaterials(&materials_buffer);
    const modulus = section_materials[component.material].modulus;
    const fiber = 0.5 * component.outer;
    const strength = material.strength();
    for (nodes, 0..) |node, i| {
        // o fletor no nó: o da ponta do elemento que chega nele (o primeiro nó usa o começo do primeiro elemento)
        const moment = if (i == 0) element_out[0].bending[0] else element_out[i - 1].bending[1];
        const stress = @max(@abs(section.bendingStress(properties, modulus, moment, fiber)), @abs(section.bendingStress(properties, modulus, moment, -fiber)));
        const margin = failure.margin(criterion, .{ .normal_1 = stress }, strength);
        const margin_compression = failure.margin(criterion, .{ .normal_1 = -stress }, strength);
        check.positions[i] = node.position;
        check.deflection[i] = node_out[i].deflection * 1e3;
        check.stress[i] = stress / mega;
        check.margin[i] = @min(margin, margin_compression);
        check.worst = @min(check.worst, check.margin[i]);
    }
    return check;
}

fn verificationStart(run: *simulation.Run, state: *VerificationState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    const memory = run.memory();
    store.sync(run.aircraft);
    const plane = try common.build(run, .{});
    state.criterion = load_store.fromLabel(failure.Criterion, values.text("criterion", criterion_labels[0])) orelse .von_mises;
    state.margin_min = values.number("margin_min", 0);
    const wanted = values.text("component", all_components);
    var list: std.ArrayList(Check) = .empty;
    for (store.components.view()) |*component| {
        if (!std.mem.eql(u8, wanted, all_components) and !std.mem.eql(u8, wanted, component.title())) continue;
        var any = false;
        for (store.cases()) |case| {
            if (case.enabled == 0 or case.source == .ground) continue;
            if (try verifyOne(store, memory, component, case, plane.mass, values, state.criterion)) |found| {
                if (state.worst == null or found.worst < list.items[state.worst.?].worst) state.worst = list.items.len;
                try list.append(memory, found);
                any = true;
            }
        }
        if (!any) try state.problems.append(memory, try text(memory, "{s}: sem material, sem medida ou sem caso de voo", .{component.title()}));
    }
    state.checks = list.items;
    run.progress = 1;
}

fn verificationAdvance(run: *simulation.Run, state: *VerificationState) simulation.Error!bool {
    return noAdvance(run, state);
}

fn verificationResult(run: *simulation.Run, state: *VerificationState, out: *simulation.Writer) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    const memory = run.memory();
    const figures = try simulation.Figures.init(memory, &verification_plots);
    var summary: std.ArrayList([2][]const u8) = .empty;
    var checks: std.ArrayList(simulation.Check) = .empty;
    // nos gráficos só o caso crítico de cada componente
    var drawn: std.ArrayList([]const u8) = .empty;
    for (state.checks, 0..) |check, k| {
        var critical = k;
        for (state.checks, 0..) |other, j| if (std.mem.eql(u8, other.component, check.component) and other.worst < state.checks[critical].worst) {
            critical = j;
        };
        const label = try text(memory, "{s} · {s}", .{ check.component, check.case });
        try summary.append(memory, .{ label, try text(memory, "MS mínima {d:.2}; flecha na ponta {d:.1} mm", .{ check.worst, check.deflection[check.deflection.len - 1] }) });
        if (critical != k) continue;
        var seen = false;
        for (drawn.items) |name| seen = seen or std.mem.eql(u8, name, check.component);
        if (seen) continue;
        try drawn.append(memory, check.component);
        const color = colors[(drawn.items.len - 1) % colors.len];
        try figures.curve("deflection", .{ .name = label, .x = check.positions, .y = check.deflection, .color = color });
        try figures.curve("stress", .{ .name = label, .x = check.positions, .y = check.stress, .color = color });
        try figures.curve("margin", .{ .name = label, .x = check.positions, .y = check.margin, .color = color });
        try checks.append(memory, .{
            .status = if (check.worst >= state.margin_min) .ok else .falha,
            .item = try memory.dupe(u8, check.component),
            .value = try text(memory, "MS = {d:.2} em {s}", .{ check.worst, check.case }),
            .criterion = try text(memory, "MS ≥ {d:.2} ({s})", .{ state.margin_min, state.criterion.label() }),
            .group = "componentes",
        });
    }
    try figures.guide("margin", .{ .name = "MS mínima", .value = state.margin_min, .vertical = false, .color = "#cc0000", .dashed = true });
    for (state.problems.items) |problem| try checks.append(memory, .{ .status = .atencao, .item = "componente", .value = problem, .group = "componentes" });
    if (store.components.count == 0) try checks.append(memory, .{ .status = .info, .item = "componentes", .value = "nenhum", .fix = "ponha os componentes na subaba Componentes", .group = "componentes" });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}

// ================================================================== Trem de pouso

pub const LandingGear = struct {
    pub const name: []const u8 = "landing_gear";
    pub const title: [:0]const u8 = "Trem de pouso";
    pub const area: []const u8 = "Estruturas";
    pub const description: []const u8 = "A treliça de tubos do trem como pórtico 3D, carregada com um caso de solo: esforços e margens de cada tubo.";
    pub const State = GearState;
    pub const specs = gearFields;
    pub const edit = gearEdit;
    pub const start = gearStart;
    pub const advance = gearAdvance;
    pub const result = gearResult;
};

const GearTables = struct {
    nodes: [gear.max_nodes]gear.Node = undefined,
    wheel: [gear.max_nodes]bool = undefined,
    node_count: usize = 0,
    members: [gear.max_members]gear.Member = undefined,
    member_count: usize = 0,
};

/// o que o Trem de pouso guarda no documento aberto (`simulation.Workspace`) é o `GearTables`
const node_columns = [_]simulation.Column{
    .{ .key = "x", .label = "x (m)" },
    .{ .key = "y", .label = "y (m)" },
    .{ .key = "z", .label = "z (m)", .help = "+ para baixo" },
    .{ .key = "fixed", .label = "preso na fuselagem", .kind = .check },
    .{ .key = "wheel", .label = "roda", .kind = .check, .help = "a carga do caso entra aqui" },
};

fn gearGrids(store: *const load_store.Store, gear_tables: *const GearTables, memory: std.mem.Allocator) ![2]simulation.Grid {
    const node_rows = try memory.alloc([]const simulation.Cell, gear_tables.node_count);
    for (gear_tables.nodes[0..gear_tables.node_count], gear_tables.wheel[0..gear_tables.node_count], node_rows) |node, wheel, *row| {
        const cells = try memory.alloc(simulation.Cell, node_columns.len);
        cells[0] = .{ .number = node.position[0] };
        cells[1] = .{ .number = node.position[1] };
        cells[2] = .{ .number = node.position[2] };
        cells[3] = .{ .flag = node.fixed != 0 };
        cells[4] = .{ .flag = wheel };
        row.* = cells;
    }
    const materials = try store.materialTitles(memory);
    const member_columns = try memory.dupe(simulation.Column, &.{
        .{ .key = "a", .label = "nó A" },
        .{ .key = "b", .label = "nó B" },
        .{ .key = "material", .label = "material", .kind = .choice, .choices = materials },
        .{ .key = "outer", .label = "D externo (mm)" },
        .{ .key = "inner", .label = "D interno (mm)" },
        .{ .key = "K", .label = "K de Euler", .help = "fator de comprimento de flambagem" },
    });
    const member_rows = try memory.alloc([]const simulation.Cell, gear_tables.member_count);
    for (gear_tables.members[0..gear_tables.member_count], member_rows) |member, *row| {
        const cells = try memory.alloc(simulation.Cell, member_columns.len);
        const index: usize = @intCast(@max(member.material, 0));
        cells[0] = .{ .number = @floatFromInt(member.node_a + 1) };
        cells[1] = .{ .number = @floatFromInt(member.node_b + 1) };
        cells[2] = .{ .text = if (index < store.materials.count) try memory.dupe(u8, store.materials.view()[index].title()) else "" };
        cells[3] = .{ .number = member.outer * 1e3 };
        cells[4] = .{ .number = member.inner * 1e3 };
        cells[5] = .{ .number = member.length_factor };
        row.* = cells;
    }
    return .{
        .{ .name = "gear_nodes", .title = "Nós", .columns = &node_columns, .rows = node_rows, .buttons = &.{ .{ .operation = "add", .label = "+ nó" }, .{ .operation = "delete", .label = "− nó" } } },
        .{ .name = "gear_members", .title = "Tubos", .columns = member_columns, .rows = member_rows, .buttons = &.{ .{ .operation = "add", .label = "+ tubo" }, .{ .operation = "delete", .label = "− tubo" } } },
    };
}

fn gearEdit(workspace: *simulation.Workspace, aircraft: ?*const simulation.Aircraft, change: simulation.GridEdit) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    store.sync(aircraft);
    const operation = std.meta.stringToEnum(enum { set, add, delete }, change.operation) orelse return;
    const tables = try workspace.tables(GearTables);
    if (std.mem.eql(u8, change.grid, "gear_nodes")) {
        switch (operation) {
            .add => if (tables.node_count < gear.max_nodes) {
                tables.nodes[tables.node_count] = .{};
                tables.wheel[tables.node_count] = false;
                tables.node_count += 1;
            },
            .delete => if (change.row) |row| if (row < tables.node_count) {
                std.mem.copyForwards(gear.Node, tables.nodes[row .. tables.node_count - 1], tables.nodes[row + 1 .. tables.node_count]);
                std.mem.copyForwards(bool, tables.wheel[row .. tables.node_count - 1], tables.wheel[row + 1 .. tables.node_count]);
                tables.node_count -= 1;
            },
            .set => if (change.row) |row| if (row < tables.node_count) {
                const column = std.meta.stringToEnum(enum { x, y, z, fixed, wheel }, change.key) orelse return;
                switch (column) {
                    .fixed => tables.nodes[row].fixed = @intFromBool(flag(change)),
                    .wheel => tables.wheel[row] = flag(change),
                    else => tables.nodes[row].position[@intFromEnum(column)] = change.number() orelse return,
                }
            },
        }
    } else if (std.mem.eql(u8, change.grid, "gear_members")) {
        switch (operation) {
            .add => if (tables.member_count < gear.max_members) {
                tables.members[tables.member_count] = if (change.row) |row| tables.members[@min(row, tables.member_count -| 1)] else .{};
                tables.member_count += 1;
            },
            .delete => if (change.row) |row| if (row < tables.member_count) {
                std.mem.copyForwards(gear.Member, tables.members[row .. tables.member_count - 1], tables.members[row + 1 .. tables.member_count]);
                tables.member_count -= 1;
            },
            .set => if (change.row) |row| if (row < tables.member_count) {
                const member = &tables.members[row];
                const column = std.meta.stringToEnum(enum { a, b, material, outer, inner, K }, change.key) orelse return;
                switch (column) {
                    .material => member.material = @intCast(store.materials.find(change.text()) orelse return),
                    else => {
                        const value = change.number() orelse return;
                        switch (column) {
                            .a => member.node_a = @intFromFloat(@max(@round(value) - 1, 0)),
                            .b => member.node_b = @intFromFloat(@max(@round(value) - 1, 0)),
                            .outer => member.outer = value * 1e-3,
                            .inner => member.inner = value * 1e-3,
                            .K => member.length_factor = value,
                            .material => {},
                        }
                    },
                }
            },
        }
    }
}

const gear_plots = [_]simulation.Plot{.{ .key = "margins", .title = "Margens dos tubos", .xlabel = "tubo", .ylabel = "MS" }};

fn gearFields(workspace: *simulation.Workspace, out: *simulation.Writer, aircraft: ?*const simulation.Aircraft, values: simulation.Values) simulation.Error!void {
    const store = try workspace.tables(load_store.Store);
    _ = values;
    store.sync(aircraft);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var ground_cases: std.ArrayList([]const u8) = .empty;
    for (store.cases()) |*case| if (case.source == .ground and case.enabled != 0) try ground_cases.append(memory, try memory.dupe(u8, case.title()));
    const params = [_]simulation.Param{
        .{ .key = "case", .label = "Caso de solo", .kind = .choice, .default = .{ .text = if (ground_cases.items.len > 0) ground_cases.items[0] else "" }, .choices = ground_cases.items, .help = "os casos que o Solo mandou" },
        .{ .key = "ultimate", .label = "usar o n último", .kind = .bool, .default = .{ .toggle = true } },
        .{ .key = "share", .label = "fração do peso neste trem", .default = .{ .number = 1 }, .minimum = 0, .maximum = 1, .help = "1: a carga toda do caso nas rodas marcadas" },
    };
    const grids = try gearGrids(store, try workspace.tables(GearTables), memory);
    try simulation.writeSpecs(out, &params, &gear_plots, LandingGear.description, .{ .grids = &grids, .aircraft = aircraft });
}

const GearState = struct {
    results: []gear.MemberResult = &.{},
    case_name: []const u8 = "",
    error_name: []const u8 = "",
};

fn gearStart(run: *simulation.Run, state: *GearState, values: simulation.Values) simulation.Error!void {
    const store = try run.workspace.tables(load_store.Store);
    const memory = run.memory();
    store.sync(run.aircraft);
    const chosen = values.text("case", "");
    const case = store.findCase(chosen) orelse {
        run.fail("escolha um caso de solo (rode o Solo em Cargas antes)", .{});
        return error.Failed;
    };
    state.case_name = try memory.dupe(u8, chosen);
    const plane = try common.build(run, .{});
    const tables = try run.workspace.tables(GearTables);
    const nodes = try memory.dupe(gear.Node, tables.nodes[0..tables.node_count]);
    var wheels: usize = 0;
    for (tables.wheel[0..tables.node_count]) |wheel| wheels += @intFromBool(wheel);
    if (wheels == 0) {
        run.fail("marque pelo menos um nó como roda", .{});
        return error.Failed;
    }
    const factor = if (values.toggle("ultimate", true)) case.ultimate / @max(case.load_factor, 1e-9) else 1.0;
    const weight = (if (case.mass > 0) case.mass else plane.mass) * common.gravity * values.number("share", 1) * factor;
    for (nodes, tables.wheel[0..tables.node_count]) |*node, wheel| {
        if (!wheel) continue;
        const each = weight / @as(f64, @floatFromInt(wheels));
        // vertical para cima (−z), arrasto para trás (−x), lateral em y
        node.force = .{ -case.load_factor_x * each, case.load_factor_y * each, -case.load_factor * each };
    }
    var materials_buffer: [load_store.max_materials]section.Material = undefined;
    const materials = store.materials.sectionMaterials(&materials_buffer);
    state.results = try memory.alloc(gear.MemberResult, tables.member_count);
    gear.solveFrame(materials, nodes, tables.members[0..tables.member_count], state.results) catch |err| {
        state.error_name = @errorName(err);
        state.results = &.{};
    };
    run.progress = 1;
}

fn gearAdvance(run: *simulation.Run, state: *GearState) simulation.Error!bool {
    return noAdvance(run, state);
}

fn gearResult(run: *simulation.Run, state: *GearState, out: *simulation.Writer) simulation.Error!void {
    const memory = run.memory();
    const figures = try simulation.Figures.init(memory, &gear_plots);
    var summary: std.ArrayList([2][]const u8) = .empty;
    var checks: std.ArrayList(simulation.Check) = .empty;
    if (state.error_name.len > 0) try checks.append(memory, .{ .status = .falha, .item = "pórtico", .value = state.error_name, .fix = "confira os nós presos, os materiais e os tubos", .group = "trem" });
    const count = state.results.len;
    if (count > 0) {
        const xs = try memory.alloc(f64, count);
        const normal = try memory.alloc(f64, count);
        const shear = try memory.alloc(f64, count);
        const buckling = try memory.alloc(f64, count);
        for (state.results, 0..) |member, i| {
            xs[i] = @floatFromInt(i + 1);
            normal[i] = member.normal_margin;
            shear[i] = member.shear_margin;
            buckling[i] = member.buckling_margin;
            try summary.append(memory, .{ try text(memory, "tubo {d}", .{i + 1}), try text(memory, "N = {d:.1} N, M = {d:.2} N·m; MS normal {d:.2}, cisalhamento {d:.2}, flambagem {d:.2}", .{ member.axial, member.bending, member.normal_margin, member.shear_margin, member.buckling_margin }) });
        }
        try figures.curve("margins", .{ .name = "normal", .x = xs, .y = normal, .color = colors[0], .marker = "o" });
        try figures.curve("margins", .{ .name = "cisalhamento", .x = xs, .y = shear, .color = colors[1], .marker = "x" });
        try figures.curve("margins", .{ .name = "flambagem", .x = xs, .y = buckling, .color = colors[2], .marker = "+" });
        try figures.guide("margins", .{ .name = "MS = 0", .value = 0, .vertical = false, .color = "#cc0000", .dashed = true, .legend = false });
    }
    try summary.append(memory, .{ "caso", state.case_name });
    try simulation.beginResult(out, summary.items, checks.items);
    try figures.write(out, true);
    try simulation.endResult(out);
}
