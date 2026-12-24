//! O avião do projeto: um avião só, do Dimensionamento à Montagem e às análises. O arquivo do avião é o dono dele:
//! abrir o projeto nunca regrava o avião. Quando uma etapa muda, só o que mudou nela (e nas etapas seguintes, que
//! dependem dela) vai para o avião; o resto, o que a pessoa fez na Montagem (um motor em outro lugar, a fuselagem com
//! estações, uma peça a mais), fica como está. As partes de cada etapa:
//!
//!   requisitos                    a densidade do dia, o limite de potência e os avisos da pista
//!   perfis, asa, empenagem        as superfícies, os tubos e as referências S, c, b
//!   motores, estudo               os motores, a fuselagem, as massas, o CG de projeto e a calibração do piloto
//!
//! Na primeira vez (o projeto ainda sem arquivo do avião) o avião inteiro sai das etapas. O trem, os tanques, a carga,
//! o lastro, o percurso, o piloto automático e os ajustes da simulação são da Montagem depois disso.
const std = @import("std");
const aircraft_model = @import("aircraft_model");
const templates = @import("aircraft_model").templates;
const store = @import("store.zig");
const registry = @import("registry.zig");
const stages = @import("stages.zig");
const wing_stage = @import("stage_wing.zig");
const power_stage = @import("stage_power.zig");
const tail_stage = @import("stage_tail.zig");

const model = aircraft_model.aircraft;
const aero_file = aircraft_model.aero_file;
const zon_json = @import("aerosim").zon_json;

/// o nome do arquivo do avião dentro da pasta do projeto
pub const file_name = "aviao" ++ aero_file.extension;

/// o modelo padrão do avião (o do "Novo"), para um projeto que ainda não tem configuração
pub const template_json = templates.all[0].json;

/// o avião montado com o que as etapas já têm; nulo: o projeto ainda não tem nem uma configuração guardada
pub fn build(context: *stages.Context, memory: std.mem.Allocator) !?model.Aircraft {
    const project = &context.project;
    if (project.list("sets").items.len > 0) {
        if (power_stage.assemble(context, memory, project.section("power_draft")) catch null) |assembled| {
            var plane = assembled.plane;
            plane.design_cg_percents = tail_stage.projectCgList(context, memory) catch &.{};
            return plane;
        }
    }
    const configs = project.list("configs").items;
    if (configs.len == 0) return null;
    const last = configs[configs.len - 1];
    if (last != .object) return null;
    const name = store.text(&last.object, "name", "");
    const wings = try wing_stage.configSurfaces(context, memory, name);
    if (wings.len == 0) return null;
    var plane = try std.json.parseFromSliceLeaky(model.Aircraft, memory, templates.all[0].json, .{ .ignore_unknown_fields = true });
    plane.name = try memory.dupe(u8, name);
    const surfaces = try memory.alloc(model.Surface, wings.len);
    for (wings, surfaces) |wing, *surface| {
        surface.* = wing;
        surface.role = "wing";
    }
    plane.surfaces = surfaces;
    // só as asas pesam (a densidade de asa das regras de massa), no centro de área delas
    const wing_density = registry.fieldNumber(project.section("rules"), &registry.rule_fields, "wing_density");
    var mass: f64 = 0;
    var moment = [3]f64{ 0, 0, 0 };
    for (surfaces) |surface| {
        const part = power_stage.surfaceArea(surface) * wing_density;
        const chord = if (surface.sections.len > 0) surface.sections[0].chord else 0;
        mass += part;
        moment[0] += part * (surface.x - 0.4 * chord);
        moment[2] += part * surface.z;
    }
    const center: [3]f64 = if (mass > 0) .{ moment[0] / mass, 0, moment[2] / mass } else .{ 0, 0, 0 };
    plane.mass = .{ .base_mass = @max(mass, 1e-3), .base_cg = center, .Ixx = 0.1, .Iyy = 0.1, .Izz = 0.2, .Ixz = 0 };
    plane.propulsion = &.{};
    plane.booms = &.{};
    plane.boom = .{};
    plane.tanks = &.{};
    plane.payload.enabled = false;
    plane.fuselage.enabled = false;
    plane.Sref = null;
    plane.cref = null;
    plane.bref = null;
    return plane;
}

/// o caminho do avião do projeto (na pasta dele)
pub fn path(context: *stages.Context, memory: std.mem.Allocator) ![]const u8 {
    if (context.project.document.len > 0) return memory.dupe(u8, context.project.document);
    return std.fs.path.join(memory, &.{ context.project.folder, file_name });
}

/// a parte do avião que cada etapa monta, na ordem do Dimensionamento: uma etapa muda o avião da parte dela em diante
pub const Part = enum(u8) {
    requirements,
    surfaces,
    power,

    /// a parte da etapa `stage_name`; nula: a etapa não monta nada do avião (as bibliotecas)
    pub fn ofStage(stage_name: []const u8) ?Part {
        const owners = [_]struct { stage: []const u8, part: Part }{
            .{ .stage = "requisitos", .part = .requirements },
            .{ .stage = "perfis", .part = .surfaces },
            .{ .stage = "asa", .part = .surfaces },
            .{ .stage = "empenagem", .part = .surfaces },
            .{ .stage = "motores", .part = .power },
            .{ .stage = "estudo", .part = .power },
        };
        for (owners) |owner| if (std.mem.eql(u8, owner.stage, stage_name)) return owner.part;
        return null;
    }
};

/// o que muda o avião gravado: `.create` só monta quando o projeto ainda não tem avião; `.stage` leva para o avião
/// gravado o que mudou numa etapa (e nas seguintes); `.all` põe todas as partes das etapas
pub const Change = union(enum) {
    create,
    stage: struct {
        part: Part,
        /// o avião das etapas antes da mudança (`build`); nulo: ainda não havia, e a parte inteira entra
        before: ?model.Aircraft,
    },
    all,
};

/// o avião `existing` com o que mudou de `before` para `rebuilt` nas partes das etapas de `from` em diante. A fuselagem
/// e as massas mexidas na Montagem valem mais que as estimadas pelas etapas
pub fn followStage(memory: std.mem.Allocator, existing: model.Aircraft, before: *const model.Aircraft, rebuilt: *const model.Aircraft, from: Part) !model.Aircraft {
    var after = before.*;
    contribute(&after, rebuilt, from);
    var trees: [3]std.json.Value = undefined;
    for (&trees, [3]*const model.Aircraft{ before, &existing, &after }) |*tree, plane| {
        const text = try std.json.Stringify.valueAlloc(memory, plane.*, .{ .emit_null_optional_fields = false });
        tree.* = try std.json.parseFromSliceLeaky(std.json.Value, memory, text, .{});
    }
    var merged = (try aircraft_model.field_merge.follow(memory, trees[0], trees[1], trees[2], .after)) orelse return existing;
    for ([_][]const u8{ "fuselage", "mass" }) |key| {
        const kept = try aircraft_model.field_merge.follow(memory, trees[0].object.get(key), trees[1].object.get(key), trees[2].object.get(key), .existing);
        if (kept) |value| try merged.object.put(memory, key, value);
    }
    return std.json.parseFromValueLeaky(model.Aircraft, memory, merged, .{ .ignore_unknown_fields = true });
}

/// o avião `existing` com as partes das etapas de `from` em diante tiradas de `rebuilt`; o resto fica
pub fn contribute(existing: *model.Aircraft, rebuilt: *const model.Aircraft, from: Part) void {
    const start = @intFromEnum(from);
    if (start <= @intFromEnum(Part.requirements)) {
        existing.environment.rho = rebuilt.environment.rho;
        existing.environment.density_altitude = rebuilt.environment.density_altitude;
        existing.power_limit = rebuilt.power_limit;
        existing.airfield.x_warning = rebuilt.airfield.x_warning;
        existing.airfield.z_warning = rebuilt.airfield.z_warning;
    }
    if (start <= @intFromEnum(Part.surfaces)) {
        existing.surfaces = rebuilt.surfaces;
        existing.booms = rebuilt.booms;
        existing.boom = rebuilt.boom;
        existing.Sref = rebuilt.Sref;
        existing.cref = rebuilt.cref;
        existing.bref = rebuilt.bref;
    }
    if (start <= @intFromEnum(Part.power)) {
        existing.propulsion = rebuilt.propulsion;
        existing.fuselage = rebuilt.fuselage;
        existing.mass = rebuilt.mass;
        existing.design_cg = rebuilt.design_cg;
        existing.design_cg_percents = rebuilt.design_cg_percents;
        existing.modifiers = rebuilt.modifiers;
        existing.autopilot.CL0 = rebuilt.autopilot.CL0;
        existing.autopilot.CLa = rebuilt.autopilot.CLa;
        existing.takeoff.VR = rebuilt.takeoff.VR;
        existing.takeoff.sR = rebuilt.takeoff.sR;
    }
}

/// o avião gravado no projeto, ou null quando o projeto ainda não tem avião (ou o arquivo não abre)
pub fn savedAircraft(context: *stages.Context, memory: std.mem.Allocator) !?model.Aircraft {
    if (!context.has_project) return null;
    const target = try path(context, memory);
    const bytes = std.Io.Dir.cwd().readFileAlloc(context.io, target, memory, .limited(1 << 24)) catch return null;
    var diagnosis: model.Diag = .{};
    const document = aero_file.readDocument(memory, bytes, &diagnosis) catch return null;
    return std.json.parseFromSliceLeaky(model.Aircraft, memory, document.json, .{ .ignore_unknown_fields = true }) catch null;
}

/// grava o avião do projeto conforme `change` e devolve o caminho quando gravou (a tela abre de novo); nulo se nada
/// mudou, se ainda não há avião ou se o avião é de um arquivo aberto sem projeto
pub fn sync(context: *stages.Context, memory: std.mem.Allocator, change: Change) !?[]const u8 {
    // sem projeto (um avião aberto direto), as etapas não tocam no avião
    if (!context.has_project) return null;
    const rebuilt = (try build(context, memory)) orelse return null;
    const target = try path(context, memory);
    var created: []const u8 = "";
    var saved: ?[]const u8 = null;
    if (std.Io.Dir.cwd().readFileAlloc(context.io, target, memory, .limited(1 << 24))) |bytes| {
        var diagnosis: model.Diag = .{};
        if (aero_file.readDocument(memory, bytes, &diagnosis)) |document| {
            saved = document.json;
            created = document.manifest.criado_em;
        } else |_| {}
    } else |_| {}
    var plane = rebuilt;
    if (saved) |json_text| {
        switch (change) {
            .create => return null, // o avião já existe: abrir não regrava nada
            .all => {},
            .stage => |stage| if (std.json.parseFromSliceLeaky(model.Aircraft, memory, json_text, .{ .ignore_unknown_fields = true })) |existing| {
                if (stage.before) |*before| {
                    plane = try followStage(memory, existing, before, &rebuilt, stage.part);
                } else {
                    plane = existing;
                    contribute(&plane, &rebuilt, stage.part);
                }
            } else |_| {},
        }
    }
    var out: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(plane, .{ .emit_null_optional_fields = false }, &out.writer);
    const json = out.written();
    // o mesmo avião: nada a gravar (compara o avião, não as datas do manifesto)
    if (saved) |json_text| if (std.mem.eql(u8, json_text, try aero_file.canonicalJson(memory, json))) return null;
    // o `.aero` que leva o projeto: o avião remontado entra no lugar do de lá, com o projeto junto
    if (context.project.document.len > 0) {
        const part: aero_file.Part = .{ .name = aero_file.project_part, .data = try zon_json.toZon(memory, context.project.root) };
        return if (stages.writeIntoDocument(context, memory, json, part)) target else null;
    }
    const bytes = try aero_file.writeDocument(memory, json, .{ .program = "aerosim", .now = try aero_file.isoNow(memory, context.io), .created = created }, &.{});
    std.Io.Dir.cwd().createDirPath(context.io, context.project.folder) catch {};
    try std.Io.Dir.cwd().writeFile(context.io, .{ .sub_path = target, .data = bytes });
    return target;
}
