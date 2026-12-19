//! A aba Biblioteca das Variáveis: o que as listas da busca podem escolher (perfis, motores, hélices, baterias) e a
//! lista de equipamentos, tudo no mesmo canto. À esquerda, acrescentar um arquivo à biblioteca do programa (a mesma
//! do aerosim, que vale para todos os projetos) ou montar uma bateria nova; à direita, os equipamentos com a massa e
//! a quantidade de cada um, cuja soma é a massa dos sistemas do avião.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const design = @import("design");
const catalog = @import("aircraft_model").catalog;
const problem_mod = @import("../../problem/problem.zig");
const variables_io = @import("../../problem/variables_io.zig");
const link = @import("../../problem/project_link.zig");
const inputs = @import("../../problem/inputs.zig");

const theme = ui_kit.theme;
const widgets = ui_kit.widgets;
const dialogs = ui_kit.dialogs;
const table = ui_kit.table;
const form_mod = ui_kit.form;
const library = design.library;
const store = design.store;
const Problem = problem_mod.Problem;

const max_equipment = 64;

/// o que a aba pede para quem a desenha: escolher um arquivo para pôr na biblioteca
pub const Request = union(enum) { none, add_file: library.Kind };

pub const LibraryTab = struct {
    equipment_table: table.EditTable = .{},
    scroll: ui_kit.scroll.ScrollArea = .{},
    battery_groups: [1]form_mod.Group = .{.{ .title = "Bateria nova" }},
    battery_fields: [6]form_mod.Field = undefined,
    battery_form: form_mod.Form = undefined,
    ready: bool = false,
    note: [200:0]u8 = [_:0]u8{0} ** 200,

    fn prepare(tab: *LibraryTab) void {
        if (tab.ready) return;
        tab.battery_fields = .{
            .{ .label = "nome", .group = 0, .kind = .text },
            .{ .label = "células (em série)", .group = 0, .number = 3, .minimum = 1, .maximum = 14 },
            .{ .label = "capacidade", .unit = "mAh", .group = 0, .number = 2200, .minimum = 50, .maximum = 50000 },
            .{ .label = "massa", .unit = "kg", .group = 0, .number = 0.19, .minimum = 0.001, .maximum = 10 },
            .{ .label = "tensão por célula", .unit = "V", .group = 0, .number = 3.7, .minimum = 1, .maximum = 5 },
            .{ .label = "resistência do pacote", .unit = "Ω", .group = 0, .number = 0.025, .minimum = 0, .maximum = 1 },
        };
        tab.battery_fields[0].setText("LiPo 3S 2200 da equipe");
        tab.battery_form = .{ .groups = &tab.battery_groups, .fields = &tab.battery_fields };
        tab.ready = true;
    }

    /// escreve o aviso da aba (o resultado da última ação)
    pub fn say(tab: *LibraryTab, comptime fmt: []const u8, args: anytype) void {
        _ = widgets.format(&tab.note, fmt, args);
    }

    /// desenha a aba; devolve o arquivo a escolher, se um botão de acrescentar foi apertado
    pub fn draw(tab: *LibraryTab, program_library: *library.Library, ui: *widgets.Ui, body: rl.Rectangle, memory: std.mem.Allocator, opened: *Problem, project: ?*store.Project) Request {
        tab.prepare();
        var request: Request = .none;
        const io = ui_kit.system.io();
        const left_width = @min(420, body.width * 0.4);
        var x = body.x + 4;
        var y = body.y + 6;

        // acrescentar arquivos
        theme.text(ui.fonts.bold, "Acrescentar à biblioteca (vale para todos os projetos)", x, y, 14, theme.colors.accent);
        y += 26;
        const buttons = [_]struct { caption: [:0]const u8, kind: library.Kind }{
            .{ .caption = "+ Perfil (.dat)…", .kind = .airfoils },
            .{ .caption = "+ Motor (.dat)…", .kind = .motors },
            .{ .caption = "+ Hélice (.dat)…", .kind = .propellers },
            .{ .caption = "+ Bateria (.dat)…", .kind = .batteries },
        };
        const button_width = (left_width - 8) / 2;
        for (buttons, 0..) |button, i| {
            const column: f32 = @floatFromInt(i % 2);
            const row: f32 = @floatFromInt(i / 2);
            if (dialogs.button(ui, .{ .x = x + column * (button_width + 8), .y = y + row * 38, .width = button_width, .height = 30 }, button.caption)) request = .{ .add_file = button.kind };
        }
        y += 2 * 38 + 4;

        // o que já tem
        var counts: [160]u8 = undefined;
        const no_names: []const []const u8 = &.{};
        const airfoil_count = (link.available(&program_library.catalog, memory, io, project, inputs.find("wing.airfoil").?) catch no_names).len;
        const user = program_library.catalog.userItems();
        y += widgets.paragraph(ui.fonts.regular, widgets.format(&counts, "Na lista: {d} perfis, {d} motores ({d} seus), {d} hélices ({d} suas), {d} baterias ({d} suas).", .{ airfoil_count, catalog.motors.len + user.motors.len, user.motors.len, catalog.propellers.len + user.propellers.len, user.propellers.len, catalog.batteries.len + user.batteries.len, user.batteries.len }), x, y, left_width, 13, theme.colors.label) + 10;

        // bateria nova
        const form_height: f32 = 8 * 30 + 16;
        _ = tab.battery_form.draw(ui, .{ .x = x, .y = y, .width = left_width, .height = form_height });
        y += form_height + 4;
        if (widgets.primaryButton(ui, .{ .x = x, .y = y, .width = left_width, .height = 32 }, "Guardar bateria na biblioteca", true)) tab.storeBattery(program_library, memory, io);
        y += 42;
        _ = widgets.paragraph(ui.fonts.regular, std.mem.sliceTo(&tab.note, 0), x, y, left_width, 13, theme.colors.muted);

        // equipamentos
        x = body.x + left_width + 24;
        const right_width = body.x + body.width - x;
        y = body.y + 6;
        theme.text(ui.fonts.bold, "Equipamentos (a soma é a massa dos sistemas)", x, y, 14, theme.colors.accent);
        if (dialogs.button(ui, .{ .x = x + right_width - 162, .y = y - 6, .width = 150, .height = 28 }, "+ equipamento")) {
            const no_items: []variables_io.Equipment = &.{};
            var items = variables_io.equipmentOf(memory, opened) catch no_items;
            var grown = memory.alloc(variables_io.Equipment, items.len + 1) catch return request;
            @memcpy(grown[0..items.len], items);
            grown[items.len] = .{ .name = "servo", .mass = 0.009, .count = 1 };
            items = grown;
            variables_io.setEquipment(memory, opened, items) catch {};
            _ = variables_io.applyEquipment(opened, project);
        }
        y += 30;
        const columns = [_]table.Column{
            .{ .title = "equipamento", .kind = .text, .width = 0.40 },
            .{ .title = "massa (kg)", .kind = .number, .width = 0.18 },
            .{ .title = "quantidade", .kind = .number, .width = 0.16 },
            .{ .title = "total (kg)", .kind = .label, .width = 0.16 },
            .{ .title = "", .kind = .button },
        };
        const no_items: []variables_io.Equipment = &.{};
        const items = variables_io.equipmentOf(memory, opened) catch no_items;
        const count = @min(items.len, max_equipment);
        var rows: [max_equipment][columns.len]table.Cell = undefined;
        var row_slices: [max_equipment][]const table.Cell = undefined;
        var names: [max_equipment][64:0]u8 = undefined;
        var totals: [max_equipment][24]u8 = undefined;
        var sum: f64 = 0;
        for (items[0..count], 0..) |item, i| {
            sum += item.mass * item.count;
            rows[i] = .{
                .{ .text = widgets.format(&names[i], "{s}", .{item.name}) },
                .{ .number = item.mass },
                .{ .number = item.count },
                .{ .text = widgets.format(&totals[i], "{d:.3}", .{item.mass * item.count}) },
                .{ .text = "tirar" },
            };
            row_slices[i] = &rows[i];
        }
        const area: rl.Rectangle = .{ .x = x, .y = y, .width = right_width, .height = body.y + body.height - y - 30 };
        tab.scroll.content_height = tab.equipment_table.fullHeight(count) + 8;
        const top = tab.scroll.begin(ui, area);
        const edit = tab.equipment_table.draw(ui, area.x, top, area.width - 12, &columns, row_slices[0..count]);
        tab.scroll.end(ui, area, top + tab.scroll.content_height);
        var total_text: [120]u8 = undefined;
        const systems = if (count > 0) widgets.format(&total_text, "soma: {d:.3} kg (é a massa dos sistemas do avião)", .{sum}) else widgets.format(&total_text, "sem lista: os sistemas ficam com a massa das regras do projeto", .{});
        theme.text(ui.fonts.regular, systems, x, body.y + body.height - 22, 14, theme.colors.ink);
        if (tab.equipment_table.drawOpen(ui, &columns)) |open_edit| tab.editEquipment(memory, opened, project, items[0..count], open_edit);
        if (edit) |made| tab.editEquipment(memory, opened, project, items[0..count], made);
        _ = tab.battery_form.drawOpen(ui);
        return request;
    }

    fn editEquipment(_: *LibraryTab, memory: std.mem.Allocator, opened: *Problem, project: ?*store.Project, items: []variables_io.Equipment, edit: table.Edit) void {
        if (edit.row >= items.len) return;
        var list = memory.dupe(variables_io.Equipment, items) catch return;
        switch (edit.value) {
            .text => |name| list[edit.row].name = memory.dupe(u8, name) catch return,
            .number => |value| switch (edit.column) {
                1 => list[edit.row].mass = @max(value, 0),
                2 => list[edit.row].count = @max(@round(value), 0),
                else => {},
            },
            .pressed => {
                std.mem.copyForwards(variables_io.Equipment, list[edit.row .. list.len - 1], list[edit.row + 1 ..]);
                list = list[0 .. list.len - 1];
            },
            else => {},
        }
        variables_io.setEquipment(memory, opened, list) catch return;
        _ = variables_io.applyEquipment(opened, project);
    }

    fn storeBattery(tab: *LibraryTab, program_library: *library.Library, memory: std.mem.Allocator, io: std.Io) void {
        const fields = &tab.battery_fields;
        const name = std.mem.trim(u8, fields[0].textValue(), " ");
        if (name.len == 0) return tab.say("dê um nome para a bateria", .{});
        if (program_library.catalog.findBattery(name) != null) return tab.say("já há uma bateria \"{s}\"", .{name});
        const battery: catalog.Battery = .{ .name = memory.dupe(u8, name) catch return, .cells = @round(fields[1].number), .capacity_mAh = fields[2].number, .mass = fields[3].number, .V_cell = fields[4].number, .Rint = fields[5].number, .source = "biblioteca do usuário" };
        library.storeBattery(program_library, io, memory, battery) catch return tab.say("não deu para gravar a bateria na biblioteca", .{});
        tab.say("bateria \"{s}\" guardada: ela já aparece na lista da variável bateria", .{name});
    }

    /// põe na biblioteca o arquivo escolhido
    pub fn addFile(tab: *LibraryTab, program_library: *library.Library, memory: std.mem.Allocator, kind: library.Kind, path: []const u8) void {
        const name = library.addFile(program_library, ui_kit.system.io(), memory, kind, path) catch |err| return tab.say("{s} não entrou: {s}", .{ std.fs.path.basename(path), switch (err) {
            error.IncompleteMotor => "faltam Kv, Rm, Imax ou massa",
            error.IncompleteBattery => "faltam células, capacidade ou massa",
            error.MissingDiameter => "falta o diâmetro da hélice",
            error.ShortTable, error.UnsortedTable => "a tabela J, C_T, C_P não se lê",
            else => "o arquivo não se lê",
        } });
        tab.say("\"{s}\" entrou na biblioteca e já aparece na lista", .{name});
    }
};
