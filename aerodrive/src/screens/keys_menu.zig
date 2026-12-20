//! Teclado e controle: o desenho do controle com o que cada botão e cada analógico faz, e o teclado com as teclas do
//! voo (o que está apertado acende; o que está repetido pisca em vermelho). Tudo troca aqui mesmo:
//!   - clicar no rótulo de uma peça do controle abre a janela da peça, com a função de cada posição (os dois eixos de
//!     um analógico, os quatro botões do direcional);
//!   - clicar numa tecla da legenda espera a tecla nova (Delete tira a tecla; clicar fora ou esperar 8 s desiste).
//! No alto, o modo de controle: o Padrão ou um modo guardado; "Guardar como novo" guarda o perfil como está.
//! O esquema pronto, as curvas e o resto ficam no Avançado (a tela Controle).
const std = @import("std");
const rl = @import("raylib");
const display = @import("../ui/display.zig");
const app_mod = @import("../app/app.zig");
const settings_mod = @import("../app/settings.zig");
const theme = @import("../ui/theme.zig");
const widgets = @import("../ui/widgets.zig");
const input_drawing = @import("../ui/input_drawing.zig");
const ch = @import("../input/channels.zig");
const gp = @import("../input/gamepad.zig");
const mapping = @import("../input/mapping.zig");
const layout = @import("../input/keyboard_layout.zig");

const App = app_mod.App;
const Next = app_mod.Next;

/// onde as partes da tela começam e as margens dentro do cartão (pixels)
const side_margin: f32 = 40;
const modes_top: f32 = 98;
const row_height: f32 = 40;
const content_top: f32 = 150;
const advanced_height: f32 = 44;
const advanced_width: f32 = 460;
const bottom_reserve: f32 = 70;
const section_gap: f32 = 24;
const title_size: f32 = 17;
const popup_width: f32 = 520;
/// quanto tempo a tecla nova é esperada antes de desistir (s)
const capture_seconds: f64 = 8;

pub const KeysMenu = struct {
    /// a peça cuja janela de troca está aberta
    editing: ?mapping.Part = null,
    /// a tecla da legenda que espera a tecla nova, e há quanto tempo
    capturing: ?input_drawing.KeySlot = null,
    capture_time: f64 = 0,
    /// o quadro em que a espera começou (o clique que abriu não desiste dela)
    capture_fresh: bool = false,
    /// a peça que abre já com a janela de troca (o print `peca=`)
    open_part: ?mapping.Part = null,

    pub fn enter(m: *KeysMenu, _: *App) void {
        m.editing = m.open_part;
        m.open_part = null;
        m.capturing = null;
    }

    pub fn frame(m: *KeysMenu, app: *App, dt: f64) Next {
        const W: f32 = @floatFromInt(display.width());
        const H: f32 = @floatFromInt(display.height());
        const profile = app.profile();
        widgets.header(&app.fonts, "Teclado e controle", profile.scheme.label());
        var next: Next = .stay;
        const busy = m.editing != null or m.capturing != null;
        if (m.capturing != null) m.capture(app, profile, dt);

        if (!busy) {
            const advanced: rl.Rectangle = .{ .x = W - side_margin - advanced_width, .y = 30, .width = advanced_width, .height = advanced_height };
            if (app.ui.menuItem(advanced, "Avançado", "esquema, curvas e botões")) next = .{ .open = .control };
        }
        m.modes(app, profile, busy);

        const usable = H - content_top - bottom_reserve;
        const pad_area: rl.Rectangle = .{ .x = side_margin, .y = content_top, .width = W - 2 * side_margin, .height = usable * 0.5 };
        if (input_drawing.gamepad(&app.ui, pad_area, profile.*, !busy)) |part| m.editing = part;

        const keys_top = pad_area.y + pad_area.height + section_gap;
        app.fonts.draw("Teclado", side_margin, keys_top, title_size, theme.title());
        const keys_width = @min((W - 2 * side_margin) * 0.55, (H - bottom_reserve - keys_top - 28) * layout.keyboard_units / @as(f32, layout.rows.len));
        const keys_area: rl.Rectangle = .{ .x = side_margin, .y = keys_top + 28, .width = keys_width, .height = input_drawing.keyboardHeight(keys_width) };
        input_drawing.keyboard(&app.fonts, keys_area, profile.keys);
        const legend_x = keys_area.x + keys_area.width + section_gap;
        const legend_area: rl.Rectangle = .{ .x = legend_x, .y = keys_area.y, .width = W - side_margin - legend_x, .height = keys_area.height };
        if (input_drawing.legend(&app.ui, legend_area, profile.keys, m.capturing, !busy)) |slot| {
            m.capturing = slot;
            m.capture_time = 0;
            m.capture_fresh = true;
        }

        if (m.editing) |part| m.drawPart(app, profile, part, W, H);

        if (m.capturing != null) {
            widgets.footer(&app.fonts, &.{.{ .btn = .none, .key = "Delete", .label = "tirar a tecla" }});
        } else if (m.editing != null) {
            widgets.footer(&app.fonts, &.{ widgets.nav, widgets.change, widgets.back_hint });
        } else widgets.footer(&app.fonts, &.{ widgets.nav, .{ .btn = .a, .key = "Enter", .label = "trocar" }, widgets.back_hint });
        // Esc pode ser a tecla nova: na espera, ele não volta
        if (m.capturing == null and app.ui.back()) {
            if (m.editing != null) {
                m.editing = null;
            } else return .back;
        }
        return next;
    }

    /// a espera da tecla nova: a primeira tecla do desenho que descer vai para a posição; Delete tira a tecla
    fn capture(m: *KeysMenu, app: *App, profile: *ch.Profile, dt: f64) void {
        const waiting = m.capturing.?;
        m.capture_time += dt;
        if (rl.isKeyPressed(.delete)) {
            profile.keys.set(waiting.role, waiting.slot, 0);
            return m.finishCapture(app);
        }
        if (gp.pressedKey()) |code| {
            profile.keys.set(waiting.role, waiting.slot, code);
            return m.finishCapture(app);
        }
        const clicked_away = app.ui.clicked and !m.capture_fresh;
        m.capture_fresh = false;
        if (clicked_away or m.capture_time > capture_seconds) m.capturing = null;
    }

    fn finishCapture(m: *KeysMenu, app: *App) void {
        m.capturing = null;
        app.saveSettings();
    }

    /// a linha dos modos de controle: o modo em uso e os botões de guardar e apagar
    fn modes(m: *KeysMenu, app: *App, profile: *ch.Profile, busy: bool) void {
        _ = m;
        const s = &app.settings;
        var names: [settings_mod.max_modes + 1][:0]const u8 = undefined;
        names[0] = "Padrão";
        for (s.modes[0..s.mode_count], 1..) |*mode, index| names[index] = mode.name();
        var chosen: usize = if (s.active_mode) |index| index + 1 else 0;
        const choice_rect: rl.Rectangle = .{ .x = side_margin - 14, .y = modes_top, .width = 420, .height = row_height };
        // o modo de antes mexido: o perfil já não é igual ao guardado
        const reference: ch.Profile = if (s.active_mode) |index| s.modes[index].profile else .{};
        const changed = !std.meta.eql(profile.*, reference);
        if (busy) {
            app.fonts.draw(names[chosen], choice_rect.x + 14, choice_rect.y + 10, 19, theme.text());
            return;
        }
        if (app.ui.choice(choice_rect, if (changed) "Modo de controle (mexido)" else "Modo de controle", &chosen, names[0 .. s.mode_count + 1])) {
            s.active_mode = if (chosen == 0) null else chosen - 1;
            profile.* = if (chosen == 0) .{} else s.modes[chosen - 1].profile;
            app.saveSettings();
        }
        var x = choice_rect.x + choice_rect.width + 16;
        const button_height = row_height - 4;
        if (s.mode_count < settings_mod.max_modes and app.ui.button(.{ .x = x, .y = modes_top + 2, .width = 200, .height = button_height }, "Guardar como novo", false)) {
            _ = s.addMode(profile.*);
            app.saveSettings();
        }
        x += 212;
        if (s.active_mode) |index| {
            if (changed and app.ui.button(.{ .x = x, .y = modes_top + 2, .width = 120, .height = button_height }, "Guardar", true)) {
                s.modes[index].profile = profile.*;
                app.saveSettings();
            }
            x += 132;
            if (app.ui.button(.{ .x = x, .y = modes_top + 2, .width = 120, .height = button_height }, "Apagar", false)) {
                s.removeMode(index);
                app.saveSettings();
            }
        } else if (changed and app.ui.button(.{ .x = x, .y = modes_top + 2, .width = 200, .height = button_height }, "Voltar ao Padrão", false)) {
            profile.* = .{};
            app.saveSettings();
        }
    }

    /// a janela de troca de uma peça: uma escolha por posição (eixo ou botão), que muda na hora
    fn drawPart(m: *KeysMenu, app: *App, profile: *ch.Profile, part: mapping.Part, W: f32, H: f32) void {
        rl.drawRectangle(0, 0, @intFromFloat(W), @intFromFloat(H), .{ .r = 0, .g = 0, .b = 0, .a = 150 });
        const slots = part.slots();
        var warnings: f32 = 0;
        for (slots) |slot| {
            if (mapping.conflict(profile.*, slot)) warnings += 1;
        }
        const height = 90 + @as(f32, @floatFromInt(slots.len)) * (row_height + 6) + warnings * 24 + 76;
        const box: rl.Rectangle = .{ .x = (W - popup_width) / 2, .y = (H - height) / 2, .width = popup_width, .height = height };
        // a janela é opaca: o fundo do modo e o cartão por cima (o desenho não aparece através)
        const roundness = 24 / @min(box.width, box.height);
        rl.drawRectangleRounded(box, roundness, 12, theme.bg());
        rl.drawRectangleRounded(box, roundness, 12, theme.card());
        app.fonts.draw(part.label(), box.x + 24, box.y + 20, 28, theme.title());
        app.fonts.draw("o que cada posição faz", box.x + 26, box.y + 56, 15, theme.muted());
        var col: widgets.Column = .{ .x = box.x + 12, .y = box.y + 86, .w = box.width - 24, .gap = 6 };
        for (slots) |slot| {
            const options = mapping.options(slot);
            var labels: [16][:0]const u8 = undefined;
            for (options, 0..) |option, index| labels[index] = option.label();
            var index = mapping.optionIndex(slot, mapping.current(profile.*, slot));
            const name = if (slot.label().len > 0) slot.label() else "Faz";
            if (app.ui.choice(col.next(row_height), name, &index, labels[0..options.len])) {
                mapping.assign(profile, slot, options[index]);
                app.saveSettings();
            }
            if (mapping.conflict(profile.*, slot)) input_drawing.conflictText(&app.fonts, "repetido: esta posição faz mais de uma coisa", col.x + 14, col.next(18).y, 13);
        }
        col.space(10);
        if (app.ui.button(.{ .x = box.x + box.width - 152, .y = box.y + box.height - 56, .width = 136, .height = 40 }, "Pronto", true)) m.editing = null;
    }
};
