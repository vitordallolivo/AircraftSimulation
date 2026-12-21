//! A Visão do projeto da equipe: o avião em 3D (as peças do esqueleto, as mesmas da Montagem do aerosim) e a lista
//! das peças. Clicar numa peça, no 3D ou na lista, seleciona: ela fica em destaque no 3D e a tela mostra os números
//! dela e as entregas das áreas que trabalham nela.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const aircraft_model = @import("aircraft");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const view3d = ui_kit.view3d;
const aircraft_mesh = ui_kit.aircraft_mesh;
const delivery = aircraft_model.delivery;
const model = aircraft_model.aircraft;

/// o tipo de uma peça, pela chave da GUI (`surface:0`, `prop:1`, `fuselage`...)
pub const Kind = enum { surface, prop, tank, fuselage, boom, gear, payload, ballast, other };

/// uma peça da lista: a chave (a mesma dos triângulos) e o nome que a tela mostra
pub const Component = struct { key: []const u8, index: u16, kind: Kind, label: []const u8 };

/// um número da peça selecionada
pub const Fact = struct { name: []const u8, text: []const u8 };

pub const PlaneView = struct {
    mesh: ?aircraft_mesh.Mesh = null,
    camera: view3d.View = .{},
    /// a peça selecionada (o índice em `mesh.components`)
    selected: ?u16 = null,
    /// a primeira linha mostrada da lista
    first_row: usize = 0,

    /// refaz as peças do avião `plane` (nulo: a pasta não tem avião); a seleção sai se a peça não existe mais
    pub fn rebuild(plane_view: *PlaneView, plane: ?*const model.Aircraft) void {
        const kept_key: ?[]const u8 = if (plane_view.selected) |index| (if (plane_view.mesh) |*mesh| mesh.components[index] else null) else null;
        var kept_buffer: [64]u8 = undefined;
        const kept = if (kept_key) |key| kept_buffer[0..@min(key.len, kept_buffer.len)] else null;
        if (kept) |copy| @memcpy(copy, kept_key.?[0..copy.len]);
        if (plane_view.mesh) |*old| old.deinit();
        plane_view.mesh = null;
        plane_view.selected = null;
        const aircraft = plane orelse return;
        var diagnosis: model.Diag = .{};
        plane_view.mesh = aircraft_mesh.buildMesh(std.heap.page_allocator, aircraft, &diagnosis) catch null;
        const mesh = plane_view.mesh orelse return;
        if (kept) |key| for (mesh.components, 0..) |component, index| {
            if (std.mem.eql(u8, component, key)) plane_view.selected = @intCast(index);
        };
    }

    /// libera as peças e a textura do 3D
    pub fn deinit(plane_view: *PlaneView) void {
        if (plane_view.mesh) |*mesh| mesh.deinit();
        plane_view.mesh = null;
        plane_view.camera.deinit();
    }

    /// o 3D em `rect` (o cartão inteiro): arrastar gira, a roda aproxima, o clique numa peça a seleciona
    pub fn draw3d(plane_view: *PlaneView, ui: *widgets.Ui, rect: rl.Rectangle, modal: bool) void {
        const inner = widgets.card(ui, rect, "Avião");
        const area: rl.Rectangle = .{ .x = inner.x, .y = inner.y, .width = inner.width, .height = inner.height };
        const mesh = plane_view.mesh orelse {
            theme.text(ui.fonts.regular, "a pasta ainda não tem o avião", area.x + 10, area.y + 10, 15, theme.colors.muted);
            return;
        };
        if (!modal and ui.clicked and !ui.click_taken and ui.hovering(area)) {
            if (plane_view.camera.ray(ui.mouse, area)) |ray| {
                if (mesh.pick(ray)) |hit| plane_view.selected = hit.component;
            }
        }
        if (!modal) plane_view.camera.handleInput(ui, area);
        const size = mesh.size();
        const middle = mesh.center();
        if (plane_view.camera.begin(area, middle, 1.1 * size)) {
            defer plane_view.camera.end();
            view3d.floor(.{ middle[0], middle[1], 0 }, mesh.high[2] + 0.02, 1.6 * size, 0.25);
            // com uma peça escolhida, as outras ficam apagadas (quase da cor do fundo) e ela fica na cor dela
            for ([2][]aircraft_mesh.Triangle{ mesh.solid, mesh.translucent }) |list| for (list) |triangle| {
                const faded = plane_view.selected != null and plane_view.selected.? != triangle.component;
                view3d.triangle(triangle.a, triangle.b, triangle.c, if (faded) fade(triangle.color) else triangle.color);
            };
        }
        plane_view.camera.blit(ui, area);
    }

    /// a lista das peças em `rect`; o clique numa linha seleciona a peça
    pub fn drawList(plane_view: *PlaneView, ui: *widgets.Ui, rect: rl.Rectangle, pieces: []const Component, modal: bool) void {
        const inner = widgets.card(ui, rect, "Peças");
        const row_height: f32 = 26;
        const visible: usize = @intFromFloat(@max(1, @floor(inner.height / row_height)));
        if (!modal and ui.hovering(inner) and ui.wheel != 0) {
            if (ui.wheel < 0 and plane_view.first_row + visible < pieces.len) plane_view.first_row += 1;
            if (ui.wheel > 0 and plane_view.first_row > 0) plane_view.first_row -= 1;
            ui.wheel = 0;
        }
        plane_view.first_row = @min(plane_view.first_row, pieces.len -| visible);
        var y = inner.y;
        var label_buffer: [96]u8 = undefined;
        for (pieces[plane_view.first_row..@min(pieces.len, plane_view.first_row + visible)]) |component| {
            const row: rl.Rectangle = .{ .x = inner.x, .y = y, .width = inner.width, .height = row_height - 2 };
            const chosen = plane_view.selected != null and plane_view.selected.? == component.index;
            if (chosen) rl.drawRectangleRec(row, theme.colors.selected) else if (!modal and ui.hovering(row)) rl.drawRectangleRec(row, theme.colors.hover);
            rl.drawRectangleRec(.{ .x = row.x + 6, .y = row.y + 7, .width = 10, .height = 10 }, kindColor(component.kind));
            theme.text(ui.fonts.regular, widgets.format(&label_buffer, "{s}", .{component.label}), row.x + 24, row.y + 4, 15, theme.colors.ink);
            theme.text(ui.fonts.regular, kindLabel(component.kind), row.x + row.width - theme.textWidth(ui.fonts.regular, kindLabel(component.kind), 13) - 8, row.y + 5, 13, theme.colors.muted);
            if (!modal and ui.clickedIn(row)) plane_view.selected = component.index;
            y += row_height;
        }
    }
};

/// a cor `color` 70% puxada para o fundo da tela
fn fade(color: rl.Color) rl.Color {
    const background = theme.colors.background;
    const mix = struct {
        fn channel(from: u8, to: u8) u8 {
            return @intFromFloat(0.3 * @as(f32, @floatFromInt(from)) + 0.7 * @as(f32, @floatFromInt(to)));
        }
    }.channel;
    return .{ .r = mix(color.r, background.r), .g = mix(color.g, background.g), .b = mix(color.b, background.b), .a = color.a };
}

/// as peças do avião na ordem da lista: superfícies, motores, fuselagem, tubos, trem, tanques, carga e lastro
pub fn components(memory: std.mem.Allocator, mesh: *const aircraft_mesh.Mesh, plane: *const model.Aircraft) ![]const Component {
    var list: std.ArrayList(Component) = .empty;
    for (std.enums.values(Kind)) |kind| for (mesh.components, 0..) |key, index| {
        if (kindOf(key) != kind) continue;
        try list.append(memory, .{ .key = key, .index = @intCast(index), .kind = kind, .label = try labelOf(memory, key, plane) });
    };
    return list.items;
}

/// o tipo de uma chave da GUI
pub fn kindOf(key: []const u8) Kind {
    const head = if (std.mem.indexOfScalar(u8, key, ':')) |cut| key[0..cut] else key;
    if (std.mem.eql(u8, head, "surface")) return .surface;
    if (std.mem.eql(u8, head, "prop")) return .prop;
    if (std.mem.eql(u8, head, "tank")) return .tank;
    if (std.mem.eql(u8, head, "fuselage")) return .fuselage;
    if (std.mem.eql(u8, head, "boom")) return .boom;
    if (std.mem.eql(u8, head, "gear")) return .gear;
    if (std.mem.eql(u8, head, "payload")) return .payload;
    if (std.mem.eql(u8, head, "ballast")) return .ballast;
    return .other;
}

fn indexOf(key: []const u8) ?usize {
    const cut = std.mem.indexOfScalar(u8, key, ':') orelse return null;
    return std.fmt.parseInt(usize, key[cut + 1 ..], 10) catch null;
}

/// o nome de uma peça (o do arquivo, quando ela tem um)
fn labelOf(memory: std.mem.Allocator, key: []const u8, plane: *const model.Aircraft) ![]const u8 {
    return switch (kindOf(key)) {
        .surface => if (indexOf(key)) |index| (if (index < plane.surfaces.len) plane.surfaces[index].name else key) else key,
        .prop => if (indexOf(key)) |index| (if (index < plane.propulsion.len) plane.propulsion[index].name else key) else key,
        .tank => if (indexOf(key)) |index| (if (index < plane.tanks.len) plane.tanks[index].name else key) else key,
        .fuselage => "fuselagem",
        .boom => "tubos",
        .gear => "trem de pouso",
        .payload => "carga",
        .ballast => "lastro",
        .other => try memory.dupe(u8, key),
    };
}

/// o nome do tipo na lista
pub fn kindLabel(kind: Kind) [:0]const u8 {
    return switch (kind) {
        .surface => "superfície",
        .prop => "motor e hélice",
        .tank => "tanque",
        .fuselage => "fuselagem",
        .boom => "tubo",
        .gear => "trem",
        .payload => "carga",
        .ballast => "lastro",
        .other => "",
    };
}

fn kindColor(kind: Kind) rl.Color {
    return switch (kind) {
        .surface => view3d.kindColor(.wing),
        .prop => view3d.kindColor(.motor),
        .tank => view3d.colorByName("liquid"),
        .fuselage => view3d.kindColor(.fuselage),
        .boom => view3d.kindColor(.boom),
        .gear => view3d.colorByName("strut"),
        .payload => view3d.colorByName("payload"),
        .ballast => view3d.colorByName("ballast"),
        .other => theme.colors.muted,
    };
}

/// as áreas que trabalham com um tipo de peça (as entregas delas aparecem ao lado da peça)
pub fn areasOf(kind: Kind) []const delivery.Area {
    return switch (kind) {
        .surface => &.{ .aerodinamica, .estabilidade, .cargas, .estruturas },
        .prop => &.{ .desempenho, .estabilidade },
        .fuselage, .boom => &.{ .estruturas, .cargas },
        .gear => &.{ .cargas, .desempenho },
        .tank, .payload, .ballast => &.{ .estabilidade, .desempenho },
        .other => &.{},
    };
}

/// os números da peça `key` do avião `plane`
pub fn facts(memory: std.mem.Allocator, key: []const u8, plane: *const model.Aircraft) ![]const Fact {
    var list: std.ArrayList(Fact) = .empty;
    const index = indexOf(key);
    switch (kindOf(key)) {
        .surface => if (index) |at| if (at < plane.surfaces.len) {
            const surface = &plane.surfaces[at];
            const geometry = surfaceGeometry(surface);
            const chord = aircraft_model.derived.meanChord(plane, surface);
            try list.append(memory, .{ .name = "função", .text = roleLabel(surface.role) });
            try list.append(memory, .{ .name = "envergadura", .text = try number(memory, geometry.span, "m") });
            try list.append(memory, .{ .name = "área", .text = try number(memory, geometry.area, "m²") });
            try list.append(memory, .{ .name = "alongamento", .text = try number(memory, if (geometry.area > 0) geometry.span * geometry.span / geometry.area else 0, "") });
            try list.append(memory, .{ .name = "corda média (CMA)", .text = try number(memory, chord.chord, "m") });
            try list.append(memory, .{ .name = "perfil", .text = surface.airfoil.name });
            try list.append(memory, .{ .name = "incidência", .text = try number(memory, surface.incidence, "°") });
            try list.append(memory, .{ .name = "posição x", .text = try number(memory, surface.x, "m") });
            try list.append(memory, .{ .name = "comandos", .text = try std.fmt.allocPrint(memory, "{d}", .{surface.controls.len}) });
            if (surface.mass > 0) try list.append(memory, .{ .name = "massa", .text = try number(memory, surface.mass, "kg") });
        },
        .prop => if (index) |at| if (at < plane.propulsion.len) {
            const unit = &plane.propulsion[at];
            try list.append(memory, .{ .name = "tração", .text = unit.thrust_model });
            try list.append(memory, .{ .name = "hélice (diâmetro)", .text = try number(memory, unit.propeller.D, "m") });
            try list.append(memory, .{ .name = "motor (Kv)", .text = try number(memory, unit.motor.Kv, "rpm/V") });
            try list.append(memory, .{ .name = "bateria", .text = try std.fmt.allocPrint(memory, "{d:.0}S, {d:.0} mAh", .{ unit.battery.cells, unit.battery.capacity_mAh }) });
            try list.append(memory, .{ .name = "posição x", .text = try number(memory, unit.x, "m") });
            try list.append(memory, .{ .name = "massa (motor + hélice + bateria)", .text = try number(memory, unit.motor.mass + unit.propeller.mass + unit.battery.mass, "kg") });
        },
        .tank => if (index) |at| if (at < plane.tanks.len) {
            const tank = &plane.tanks[at];
            try list.append(memory, .{ .name = "volume", .text = try number(memory, tank.volume, "L") });
            try list.append(memory, .{ .name = "posição x", .text = try number(memory, tank.x, "m") });
        },
        .fuselage => {
            try list.append(memory, .{ .name = "comprimento", .text = try number(memory, plane.fuselage.length, "m") });
            try list.append(memory, .{ .name = "largura", .text = try number(memory, plane.fuselage.width, "m") });
            try list.append(memory, .{ .name = "altura", .text = try number(memory, plane.fuselage.height, "m") });
            if (plane.fuselage.mass > 0) try list.append(memory, .{ .name = "massa", .text = try number(memory, plane.fuselage.mass, "kg") });
        },
        .boom => for (plane.allBooms()) |boom| if (boom.enabled) {
            try list.append(memory, .{ .name = boom.name, .text = try std.fmt.allocPrint(memory, "{d:.3} m × ⌀ {d:.0} mm", .{ boom.length, boom.diameter * 1000 }) });
        },
        .gear => {
            try list.append(memory, .{ .name = "arranjo", .text = plane.gear.layout });
            try list.append(memory, .{ .name = "bitola", .text = try number(memory, plane.gear.main_track, "m") });
            try list.append(memory, .{ .name = "trem principal x", .text = try number(memory, plane.gear.main_x, "m") });
        },
        .payload => {
            try list.append(memory, .{ .name = "posição x", .text = try number(memory, plane.payload.x, "m") });
        },
        .ballast => {
            try list.append(memory, .{ .name = "massa", .text = try number(memory, plane.ballast.mass, "kg") });
            try list.append(memory, .{ .name = "posição x", .text = try number(memory, plane.ballast.x, "m") });
        },
        .other => {},
    }
    return list.items;
}

fn number(memory: std.mem.Allocator, value: f64, unit: []const u8) ![]const u8 {
    var digits: [40]u8 = undefined;
    const text = ui_kit.numbers.significant(&digits, value, 4); // como os cartões dos números
    return if (unit.len == 0) memory.dupe(u8, text) else std.fmt.allocPrint(memory, "{s} {s}", .{ text, unit });
}

fn roleLabel(role: []const u8) []const u8 {
    const names = [_][2][]const u8{ .{ "wing", "asa" }, .{ "htail", "profundor" }, .{ "vtail", "leme" }, .{ "canard", "canard" }, .{ "winglet", "winglet" } };
    for (names) |pair| if (std.mem.eql(u8, pair[0], role)) return pair[1];
    return role;
}

/// a envergadura e a área de uma superfície pelas seções (trapézios; as duas metades se é simétrica)
pub fn surfaceGeometry(surface: *const model.Surface) struct { span: f64, area: f64 } {
    if (surface.sections.len < 2) return .{ .span = 0, .area = 0 };
    var area: f64 = 0;
    for (surface.sections[0 .. surface.sections.len - 1], surface.sections[1..]) |inner, outer| {
        area += 0.5 * (inner.chord + outer.chord) * @abs(outer.y - inner.y);
    }
    const half = @abs(surface.sections[surface.sections.len - 1].y - surface.sections[0].y);
    const sides: f64 = if (surface.symmetric) 2 else 1;
    return .{ .span = sides * half, .area = sides * area };
}

test "a envergadura e a área de uma asa retangular simétrica" {
    const sections = [_]model.Section{ .{ .y = 0, .chord = 0.4 }, .{ .y = 1.25, .chord = 0.4 } };
    const surface: model.Surface = .{ .sections = &sections };
    const geometry = surfaceGeometry(&surface);
    try std.testing.expectApproxEqAbs(@as(f64, 2.5), geometry.span, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), geometry.area, 1e-12);
    try std.testing.expectEqual(Kind.surface, kindOf("surface:3"));
    try std.testing.expectEqual(Kind.gear, kindOf("gear"));
}
