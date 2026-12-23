//! O formulário lateral: campos agrupados (cada grupo com o título em azul, abre e fecha no clique), número, marcador,
//! escolha, texto e arquivo (o caminho; o clique pede o arquivo a quem desenha, que abre a janela de escolher). A tela descreve os campos numa lista (o equivalente do `ParamSpec` do
//! aerosim em Python) e o mesmo código desenha o formulário de qualquer aba. A edição de número e a lista de
//! escolhas são do raygui.
const std = @import("std");
const rl = @import("raylib");
const rg = @import("raygui");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");
const scroll = @import("scroll.zig");
const numbers = @import("numbers.zig");
const system = @import("system.zig");
const numberText = numbers.numberText;

pub const Kind = enum { number, toggle, choice, text, file, color };

const text_capacity = 256;

/// a caixa de um valor: branca, de cantos arredondados, borda fina
fn fieldBox(control: rl.Rectangle) void {
    widgets.rounded(control, 5, theme.colors.field);
    widgets.roundedLines(control, 5, theme.colors.line);
}

/// um campo do formulário
pub const Field = struct {
    label: [:0]const u8,
    unit: [:0]const u8 = "",
    group: usize, // índice em `Form.groups`
    kind: Kind = .number,
    number: f64 = 0,
    minimum: f64 = -std.math.inf(f64),
    maximum: f64 = std.math.inf(f64),
    checked: bool = false,
    choices: [:0]const u8 = "", // opções separadas por ";" (o formato do raygui)
    choice: i32 = 0,
    text: [text_capacity:0]u8 = [_:0]u8{0} ** text_capacity, // o valor de um campo de texto (um nome, um caminho, uma cor "#3a7bd5")
    enabled: bool = true, // desligado: aparece em cinza e não edita (o campo que outro modo calcula)
    help: [:0]const u8 = "", // a dica com o mouse em cima do rótulo

    /// o texto de um campo de texto
    pub fn textValue(field: *const Field) []const u8 {
        return std.mem.sliceTo(&field.text, 0);
    }

    /// troca o texto de um campo de texto
    pub fn setText(field: *Field, value: []const u8) void {
        field.text = [_:0]u8{0} ** text_capacity;
        const length = @min(value.len, text_capacity - 1);
        @memcpy(field.text[0..length], value[0..length]);
    }
};

pub const Group = struct {
    title: [:0]const u8,
    open: bool = true,
};

const row_height: f32 = 30;
const band_height: f32 = 30;
/// a caixa do valor: no mínimo isto, e larga o bastante para a maior opção das escolhas (até metade da linha)
const control_minimum: f32 = 112;

/// as cores prontas da janela de cor, oito por linha
const color_choices = [_]rl.Color{
    theme.hex(0x4c8cd9), theme.hex(0x1f4e9c), theme.hex(0x22b8cf), theme.hex(0x2f9e44), theme.hex(0x94d82d), theme.hex(0xfcc419), theme.hex(0xf76707), theme.hex(0xe03131),
    theme.hex(0xe64980), theme.hex(0x9c36b5), theme.hex(0x6741d9), theme.hex(0x8b5e3c), theme.hex(0xffffff), theme.hex(0xadb5bd), theme.hex(0x495057), theme.hex(0x15171a),
};
const color_columns = 8;
const color_cell: f32 = 26;

/// a janela de cor do campo em `control`: embaixo dele, encostada à direita
fn colorCard(control: rl.Rectangle) rl.Rectangle {
    const width = color_cell * color_columns + 16;
    const height = 10 + color_cell * @as(f32, color_choices.len / color_columns) + 4 + 110 + 8 + 24 + 10;
    const below = control.y + control.height + 4;
    // sem espaço embaixo, abre em cima do campo
    const y = if (below + height > @as(f32, @floatFromInt(rl.getScreenHeight()))) control.y - height - 4 else below;
    return .{ .x = control.x + control.width - width, .y = y, .width = width, .height = height };
}

/// estado do formulário entre quadros: rolagem e o campo em edição
pub const Form = struct {
    groups: []Group,
    fields: []Field,
    area: scroll.ScrollArea = .{},
    editing: ?usize = null, // número sendo digitado
    open_choice: ?usize = null, // escolha com a lista aberta
    opening: bool = false, // a lista abriu neste quadro (o raygui veria o mesmo clique e fecharia)
    open_drawn: bool = false, // a lista aberta já foi desenhada neste quadro (`drawOpen` uma vez só)
    picked_color: rl.Color = color_choices[0], // a cor na janela de escolher
    color_moved: bool = false, // arrastando na escolha livre
    edit_text: [32:0]u8 = [_:0]u8{0} ** 32,
    edit_fresh: bool = false, // o valor antigo está todo marcado: digitar troca ele inteiro
    edit_start: usize = 0,
    file_request: ?usize = null, // clicou num campo de arquivo: quem desenha abre a janela de escolher e põe o caminho
    origin: rl.Vector2 = .{ .x = 0, .y = 0 }, // onde o formulário foi desenhado no último quadro
    width: f32 = 0,
    control_width: f32 = control_minimum, // a largura das caixas de valor neste quadro

    /// a largura das caixas: a maior opção de escolha inteira, sem passar da metade da linha nem de 260 px
    fn measureControls(form: *Form, ui: *widgets.Ui, width: f32) void {
        var widest: f32 = control_minimum;
        for (form.fields) |field| {
            if (field.kind != .choice) continue;
            var options = std.mem.splitScalar(u8, field.choices, ';');
            while (options.next()) |option| {
                var buffer: [128]u8 = undefined;
                widest = @max(widest, theme.textWidth(ui.fonts.mono, widgets.format(&buffer, "{s}", .{option}), 14) + 34);
            }
        }
        form.control_width = @max(control_minimum, @min(widest, @min(260, (width - 20) * 0.5)));
    }

    /// altura total do conteúdo
    pub fn contentHeight(form: *const Form) f32 {
        var height: f32 = 8;
        for (form.groups, 0..) |group, g| {
            height += band_height + 10;
            if (group.open) height += row_height * @as(f32, @floatFromInt(form.countIn(g))) + 6;
        }
        return height;
    }

    fn countIn(form: *const Form, group_index: usize) usize {
        var count: usize = 0;
        for (form.fields) |field| count += @intFromBool(field.group == group_index);
        return count;
    }

    /// desenha o formulário em `rect`, com a rolagem própria; devolve verdadeiro se algum valor mudou
    pub fn draw(form: *Form, ui: *widgets.Ui, rect: rl.Rectangle) bool {
        const top = form.area.begin(ui, rect);
        var changed = form.drawAt(ui, rect.x, top, rect.width);
        form.area.end(ui, rect, top + form.contentHeight());
        changed = form.drawOpen(ui) or changed;
        return changed;
    }

    /// desenha o formulário a partir de (x, y), sem rolagem própria (dentro de uma área rolável de quem chama, que
    /// soma `contentHeight` ao y). Depois de fechar o recorte, chamar `drawOpen` para a lista aberta ficar por cima
    pub fn drawAt(form: *Form, ui: *widgets.Ui, x: f32, top: f32, width: f32) bool {
        form.open_drawn = false;
        form.origin = .{ .x = x, .y = top };
        form.width = width;
        form.measureControls(ui, width);
        var changed = false;
        // a lista aberta fica por cima de tudo e pega o clique antes dos campos (mesmo fora do recorte)
        if (form.open_choice) |index| {
            if (form.fieldRect(index)) |r| {
                const options = std.mem.count(u8, form.fields[index].choices, ";") + 1;
                const list: rl.Rectangle = if (form.fields[index].kind == .color) colorCard(r) else .{ .x = r.x, .y = r.y, .width = r.width, .height = r.height * @as(f32, @floatFromInt(options + 1)) };
                if (ui.clicked and rl.checkCollisionPointRec(ui.mouse, list)) ui.click_taken = true;
            }
        }
        var y = top + 8;
        for (form.groups, 0..) |*group, g| {
            const band: rl.Rectangle = .{ .x = x + 10, .y = y, .width = width - 20, .height = band_height };
            if (ui.hovering(band)) widgets.rounded(band, 7, theme.colors.hover);
            widgets.disclosure(band.x + 14, band.y + band_height / 2, 9, group.open, theme.colors.accent);
            theme.text(ui.fonts.regular, group.title, band.x + 28, band.y + 6, 16, theme.colors.accent);
            if (ui.clickedIn(band)) group.open = !group.open;
            y += band_height;
            if (group.open) {
                const body: rl.Rectangle = .{ .x = band.x, .y = y, .width = band.width, .height = row_height * @as(f32, @floatFromInt(form.countIn(g))) + 6 };
                rl.drawRectangleRec(body, theme.colors.panel);
                y += 3;
                for (form.fields, 0..) |*field, i| {
                    if (field.group != g) continue;
                    changed = form.drawField(ui, i, field, band.x + 10, y, band.width - 20) or changed;
                    y += row_height;
                }
                y += 3;
            }
            y += 10;
        }
        return changed;
    }

    /// a lista aberta de uma escolha, por cima do resto (fora de qualquer recorte)
    pub fn drawOpen(form: *Form, ui: *widgets.Ui) bool {
        // uma vez por quadro: chamada de novo, a lista leria o mesmo clique outra vez (abria e fechava sozinha)
        if (form.open_drawn) return false;
        form.open_drawn = true;
        const index = form.open_choice orelse return false;
        return form.drawOpenChoice(ui, index);
    }

    /// onde fica o controle do campo `index` (para a lista aberta, desenhada por cima)
    fn fieldRect(form: *const Form, index: usize) ?rl.Rectangle {
        const x = form.origin.x + 10;
        const width = form.width - 20;
        var y = form.origin.y + 8;
        for (form.groups, 0..) |group, g| {
            y += band_height;
            if (group.open) {
                y += 3;
                for (form.fields, 0..) |field, i| {
                    if (field.group != g) continue;
                    if (i == index) return .{ .x = x + 10 + width - 20 - form.control_width, .y = y + 3, .width = form.control_width, .height = row_height - 6 };
                    y += row_height;
                }
                y += 3;
            }
            y += 10;
        }
        return null;
    }

    /// o rótulo de um campo em `room` de largura: se não cabe, a letra diminui um pouco (até 11); se nem assim
    /// cabe, ele é cortado na borda do campo e a dica mostra o texto inteiro
    fn fittedLabel(ui: *widgets.Ui, caption: [:0]const u8, x: f32, y: f32, room: f32, color: rl.Color) void {
        var size: f32 = 14;
        while (size > 11 and theme.textWidth(ui.fonts.regular, caption, size) > room) size -= 0.5;
        const fits = theme.textWidth(ui.fonts.regular, caption, size) <= room;
        if (!fits) ui.pushClip(.{ .x = x, .y = y, .width = room, .height = row_height });
        theme.text(ui.fonts.regular, caption, x, y + 7 + (14 - size) / 2, size, color);
        if (!fits) {
            ui.popClip();
            ui.tooltip(.{ .x = x, .y = y, .width = room, .height = row_height }, caption);
        }
    }

    fn drawField(form: *Form, ui: *widgets.Ui, index: usize, field: *Field, x: f32, y: f32, width: f32) bool {
        var buffer: [96]u8 = undefined;
        const control_width = form.control_width;
        const control: rl.Rectangle = .{ .x = x + width - control_width, .y = y + 3, .width = control_width, .height = row_height - 6 };
        const label_color = if (field.enabled) theme.colors.label else theme.colors.muted;
        ui.tooltip(.{ .x = x, .y = y, .width = width - control_width - 4, .height = row_height }, field.help);
        if (!field.enabled) {
            if (form.editing == index) form.editing = null;
            if (form.open_choice == index) form.open_choice = null;
        }
        switch (field.kind) {
            .toggle => {
                widgets.checkBox(.{ .x = x, .y = y + 7, .width = 16, .height = 16 }, field.checked);
                fittedLabel(ui, field.label, x + 26, y, width - 26, label_color);
                const row: rl.Rectangle = .{ .x = x, .y = y, .width = width, .height = row_height };
                if (field.enabled and ui.clickedIn(row)) {
                    field.checked = !field.checked;
                    return true;
                }
                return false;
            },
            .number, .choice, .text, .file, .color => {
                const caption = if (field.unit.len > 0) widgets.format(&buffer, "{s} ({s})", .{ field.label, field.unit }) else field.label;
                fittedLabel(ui, caption, x, y, width - control_width - 6, label_color);
            },
        }
        if (field.kind == .file) {
            fieldBox(control);
            const shown = std.fs.path.basename(field.textValue());
            var name_buffer: [96]u8 = undefined;
            ui.pushClip(control);
            theme.text(ui.fonts.mono, widgets.format(&name_buffer, "{s}", .{if (shown.len > 0) shown else "escolher…"}), control.x + 6, control.y + 5, 14, if (shown.len > 0) theme.colors.ink else theme.colors.muted);
            ui.popClip();
            if (field.textValue().len > 0) ui.tooltip(control, field.text[0..field.textValue().len :0]);
            if (field.enabled and ui.clickedIn(control)) form.file_request = index;
            return false;
        }
        if (field.kind == .text) {
            if (form.editing == index) {
                if (rg.textBox(control, &field.text, true)) {
                    form.editing = null;
                    return true;
                }
                return false;
            }
            fieldBox(control);
            ui.pushClip(control);
            theme.text(ui.fonts.mono, field.text[0..field.textValue().len :0], control.x + 6, control.y + 5, 14, if (field.enabled) theme.colors.ink else theme.colors.muted);
            ui.popClip();
            if (field.enabled and ui.clickedIn(control)) {
                // no celular, o teclado do sistema (o raylib não abre o teclado na página)
                if (ui.touch) return askText(field);
                form.editing = index;
                widgets.caretToEnd(ui, &field.text);
            }
            return false;
        }
        if (field.kind == .color) {
            fieldBox(control);
            const swatch: rl.Rectangle = .{ .x = control.x + 5, .y = control.y + 5, .width = 22, .height = control.height - 10 };
            if (theme.parseHex(field.textValue())) |chosen| widgets.rounded(swatch, 3, chosen) else widgets.roundedLines(swatch, 3, theme.colors.muted);
            theme.text(ui.fonts.mono, if (field.textValue().len > 0) field.text[0..field.textValue().len :0] else "auto", control.x + 34, control.y + 5, 14, if (field.textValue().len > 0) theme.colors.ink else theme.colors.muted);
            if (field.enabled and ui.clickedIn(control)) {
                form.open_choice = index;
                form.opening = true;
                form.picked_color = theme.parseHex(field.textValue()) orelse color_choices[0];
            }
            return false;
        }
        if (field.kind == .choice) {
            fieldBox(control);
            var options = std.mem.splitScalar(u8, field.choices, ';');
            var k: i32 = 0;
            var current: []const u8 = "";
            while (options.next()) |option| : (k += 1) {
                if (k == field.choice) current = option;
            }
            var text_buffer: [96]u8 = undefined;
            const shown = widgets.format(&text_buffer, "{s}", .{current});
            ui.pushClip(.{ .x = control.x, .y = control.y, .width = control.width - 18, .height = control.height });
            theme.text(ui.fonts.mono, shown, control.x + 6, control.y + 5, 14, if (field.enabled) theme.colors.ink else theme.colors.muted);
            ui.popClip();
            widgets.disclosure(control.x + control.width - 11, control.y + control.height / 2, 8, true, theme.colors.muted);
            if (field.enabled and ui.clickedIn(control)) {
                form.open_choice = index;
                form.opening = true;
            }
            return false;
        }
        // número: o raygui edita o texto; fora da edição, o valor em fonte monoespaçada
        if (form.editing == index) {
            const done = rg.textBox(control, &form.edit_text, true);
            widgets.replaceOnType(ui, control, &form.edit_text, &form.edit_fresh, form.edit_start);
            if (done) {
                form.editing = null;
                const typed = std.mem.sliceTo(&form.edit_text, 0);
                const value = std.fmt.parseFloat(f64, std.mem.trim(u8, typed, " ")) catch return false;
                field.number = std.math.clamp(value, field.minimum, field.maximum);
                return true;
            }
            return false;
        }
        if (field.enabled) fieldBox(control) else widgets.rounded(control, 5, theme.colors.panel);
        theme.text(ui.fonts.mono, numbers.fieldText(&buffer, field.number), control.x + 6, control.y + 5, 14, if (field.enabled) theme.colors.ink else theme.colors.muted);
        if (field.enabled and ui.clickedIn(control)) {
            if (ui.touch) return askNumber(field);
            form.editing = index;
            form.edit_text = [_:0]u8{0} ** 32;
            const typed = numbers.fieldText(&buffer, field.number);
            @memcpy(form.edit_text[0..typed.len], typed);
            widgets.caretToEnd(ui, &form.edit_text);
            form.edit_fresh = true;
            form.edit_start = typed.len;
        }
        return false;
    }

    /// no celular: o número pela janela do navegador (aceita a vírgula decimal); devolve verdadeiro se mudou
    fn askNumber(field: *Field) bool {
        var current: [96]u8 = undefined;
        var answer: [64]u8 = undefined;
        const reply = system.askText(field.label, numbers.fieldText(&current, field.number), &answer) orelse return false;
        for (answer[0..reply.len]) |*char| if (char.* == ',') {
            char.* = '.';
        };
        const value = std.fmt.parseFloat(f64, std.mem.trim(u8, answer[0..reply.len], " ")) catch return false;
        field.number = std.math.clamp(value, field.minimum, field.maximum);
        return true;
    }

    /// no celular: o texto pela janela do navegador; devolve verdadeiro se mudou
    fn askText(field: *Field) bool {
        var answer: [text_capacity]u8 = undefined;
        const reply = system.askText(field.label, field.textValue(), &answer) orelse return false;
        field.text = [_:0]u8{0} ** text_capacity;
        @memcpy(field.text[0..reply.len], reply);
        return true;
    }

    /// a janela de cor aberta: as cores prontas, "auto" (a cor de sempre da peça) e a escolha livre; verdadeiro se mudou
    fn drawColorCard(form: *Form, ui: *widgets.Ui, field: *Field, control: rl.Rectangle) bool {
        const card = colorCard(control);
        widgets.rounded(card, 8, theme.colors.field);
        widgets.roundedLines(card, 8, theme.colors.line);
        const pressed = rl.isMouseButtonPressed(.left);
        var changed = false;
        for (color_choices, 0..) |choice, k| {
            const cell: rl.Rectangle = .{
                .x = card.x + 10 + color_cell * @as(f32, @floatFromInt(k % color_columns)),
                .y = card.y + 10 + color_cell * @as(f32, @floatFromInt(k / color_columns)),
                .width = color_cell - 4,
                .height = color_cell - 4,
            };
            widgets.rounded(cell, 4, choice);
            const over = rl.checkCollisionPointRec(ui.mouse, cell);
            widgets.roundedLines(cell, 4, if (over) theme.colors.ink else theme.colors.line);
            if (over and pressed) {
                form.picked_color = choice;
                form.writeColor(field);
                changed = true;
            }
        }
        const rows_bottom = card.y + 10 + color_cell * @as(f32, color_choices.len / color_columns);
        const panel: rl.Rectangle = .{ .x = card.x + 10, .y = rows_bottom + 4, .width = color_cell * color_columns - 34, .height = 110 };
        const before = form.picked_color;
        _ = rg.colorPicker(panel, "", &form.picked_color);
        if (!std.meta.eql(before, form.picked_color)) form.color_moved = true;
        // a cor vale quando o mouse solta (cada troca refaz o avião)
        if (form.color_moved and !rl.isMouseButtonDown(.left)) {
            form.color_moved = false;
            form.writeColor(field);
            changed = true;
        }
        const automatic: rl.Rectangle = .{ .x = card.x + 10, .y = panel.y + panel.height + 8, .width = card.width - 20, .height = 24 };
        const over = rl.checkCollisionPointRec(ui.mouse, automatic);
        widgets.rounded(automatic, 5, if (over) theme.colors.hover else theme.colors.panel);
        theme.text(ui.fonts.regular, "auto", automatic.x + 0.5 * (automatic.width - theme.textWidth(ui.fonts.regular, "auto", 14)), automatic.y + 4, 14, theme.colors.ink);
        if (over and pressed) {
            field.setText("");
            form.open_choice = null;
            return true;
        }
        if (pressed and !rl.checkCollisionPointRec(ui.mouse, card)) form.open_choice = null;
        return changed;
    }

    /// põe a cor escolhida no texto do campo
    fn writeColor(form: *const Form, field: *Field) void {
        var buffer: [8]u8 = undefined;
        const chosen = form.picked_color;
        field.setText(std.fmt.bufPrint(&buffer, "#{x:0>2}{x:0>2}{x:0>2}", .{ chosen.r, chosen.g, chosen.b }) catch return);
    }

    fn drawOpenChoice(form: *Form, ui: *widgets.Ui, index: usize) bool {
        const field = &form.fields[index];
        const control = form.fieldRect(index) orelse {
            form.open_choice = null;
            return false;
        };
        if (form.opening) { // no quadro em que abriu, o clique é o de abrir
            form.opening = false;
            return false;
        }
        if (field.kind == .color) return form.drawColorCard(ui, field, control);
        var active: i32 = field.choice;
        const pressed = rg.dropdownBox(control, field.choices, &active, true);
        if (pressed != 0) {
            form.open_choice = null;
            const changed = active != field.choice;
            field.choice = active;
            return changed;
        }
        return false;
    }
};
