//! Desenho do controle e do teclado com o que cada botão e cada tecla faz no voo (a tela Teclado e controle).
//! O controle mostra o perfil em uso (`channels.Profile`, peça por peça pelo `mapping`); o teclado e a legenda mostram
//! as teclas do perfil (`channels.Keys`). O que está apertado agora acende na cor do destaque, e o que está repetido
//! (a mesma tecla em duas funções, dois comandos no mesmo eixo) fica em vermelho, piscando.
//! Os rótulos e as teclas da legenda são itens do menu: devolvem o que foi clicado, e a tela abre a troca.
//!
//!   if (input_drawing.gamepad(&ui, área, perfil, true)) |peça| ...
//!   input_drawing.keyboard(&fontes, área, perfil.keys);
//!   if (input_drawing.legend(&ui, área, perfil.keys, capturando)) |posição| ...
const std = @import("std");
const rl = @import("raylib");
const theme = @import("theme.zig");
const glyphs = @import("glyphs.zig");
const widgets = @import("widgets.zig");
const ch = @import("../input/channels.zig");
const gp = @import("../input/gamepad.zig");
const mapping = @import("../input/mapping.zig");
const layout = @import("../input/keyboard_layout.zig");

const Rect = rl.Rectangle;
const Vec = rl.Vector2;

/// a largura de cada coluna de rótulos ao lado do controle, o tamanho do texto deles e o vão até a linha
const label_column: f32 = 250;
const label_size: f32 = 15;
const label_gap: f32 = 8;

const Part = mapping.Part;

/// o lado do rótulo de cada peça
fn leftSide(part: Part) bool {
    return switch (part) {
        .lt, .lb, .back, .ls, .dpad => true,
        else => false,
    };
}

/// o vermelho que pisca no que está repetido (o brilho sobe e desce duas vezes por segundo)
fn conflictGlow() u8 {
    const wave: f32 = @floatCast(0.5 + 0.5 * @sin(rl.getTime() * 2 * std.math.pi * 2));
    return @intFromFloat(40 + 80 * wave);
}

/// o texto em vermelho com um brilho que pulsa atrás (o aviso de repetido)
pub fn conflictText(fonts: *const theme.Fonts, text: [:0]const u8, x: f32, y: f32, size: f32) void {
    const width = fonts.width(text, size);
    const danger = theme.danger();
    rl.drawRectangleRounded(.{ .x = x - 6, .y = y - 3, .width = width + 12, .height = size + 6 }, 0.5, 8, tint(danger, conflictGlow()));
    fonts.draw(text, x, y, size, danger);
}

/// a peça está apertada agora (no controle ligado)
fn pressed(part: Part) bool {
    if (!rl.isGamepadAvailable(0)) return false;
    const pads: []const ch.Pad = switch (part) {
        .dpad => &.{ .up, .down, .left, .right },
        inline else => |tag| &.{@field(ch.Pad, @tagName(tag))},
    };
    for (pads) |pad| if (rl.isGamepadButtonDown(0, gp.toRaylib(pad))) return true;
    return false;
}

/// as cores do desenho: o corpo, as peças, o contorno, e o destaque do que está apertado
fn bodyColor() rl.Color {
    return theme.panel_alt();
}
fn partColor(on: bool) rl.Color {
    return if (on) theme.title() else if (theme.isDark()) theme.bg() else rl.Color{ .r = 60, .g = 66, .b = 78, .a = 255 };
}

/// o controle no meio de `area`, com os rótulos dos dois lados ligados por uma linha a cada peça
/// `interactive`: os rótulos são itens do menu e a peça clicada volta (falso com a janela de troca aberta por cima)
pub fn gamepad(ui: *widgets.Ui, area: Rect, profile: ch.Profile, interactive: bool) ?Part {
    const fonts = ui.fonts;
    const body_width = @min(area.width - 2 * label_column - 40, area.height * 1.5);
    if (body_width < 120) return null;
    var clicked: ?Part = null;
    const body_height = body_width * 0.62;
    const cx = area.x + area.width / 2;
    const cy = area.y + area.height / 2 + body_height * 0.08;
    const at = struct {
        fn f(x0: f32, y0: f32, bw: f32, bh: f32, u: f32, v: f32) Vec {
            return .{ .x = x0 + u * bw, .y = y0 + v * bh };
        }
    }.f;

    const trigger_width = body_width * 0.15;
    const shoulder_width = body_width * 0.24;
    const shoulder_y = cy - body_height * 0.42;
    const stick_radius = body_height * 0.12;
    const button_radius = body_height * 0.065;
    const left_stick = at(cx, cy, body_width, body_height, -0.30, -0.06);
    const right_stick = at(cx, cy, body_width, body_height, 0.12, 0.22);
    const dpad_center = at(cx, cy, body_width, body_height, -0.12, 0.22);
    const face_center = at(cx, cy, body_width, body_height, 0.30, -0.06);
    const back_center = at(cx, cy, body_width, body_height, -0.08, -0.12);
    const start_center = at(cx, cy, body_width, body_height, 0.08, -0.12);
    const spread = body_height * 0.14;

    // os rótulos: cada lado em ordem de altura, espaçados por igual; as linhas passam sobre o corpo e por baixo das peças
    const anchors = [_]struct { part: Part, point: Vec }{
        .{ .part = .lt, .point = .{ .x = cx - body_width * 0.30 - trigger_width / 2, .y = shoulder_y - body_height * 0.08 } },
        .{ .part = .lb, .point = .{ .x = cx - body_width * 0.30 - shoulder_width / 2, .y = shoulder_y + body_height * 0.05 } },
        .{ .part = .back, .point = back_center },
        .{ .part = .ls, .point = left_stick },
        .{ .part = .dpad, .point = dpad_center },
        .{ .part = .rt, .point = .{ .x = cx + body_width * 0.30 + trigger_width / 2, .y = shoulder_y - body_height * 0.08 } },
        .{ .part = .rb, .point = .{ .x = cx + body_width * 0.30 + shoulder_width / 2, .y = shoulder_y + body_height * 0.05 } },
        .{ .part = .y, .point = .{ .x = face_center.x, .y = face_center.y - spread } },
        .{ .part = .start, .point = start_center },
        .{ .part = .b, .point = .{ .x = face_center.x + spread, .y = face_center.y } },
        .{ .part = .x, .point = .{ .x = face_center.x - spread, .y = face_center.y } },
        .{ .part = .a, .point = .{ .x = face_center.x, .y = face_center.y + spread } },
        .{ .part = .rs, .point = right_stick },
    };
    const top = shoulder_y - body_height * 0.16;
    const bottom = cy + body_height * 0.50;
    var left_count: f32 = 0;
    var right_count: f32 = 0;
    for (anchors) |anchor| {
        if (leftSide(anchor.part)) left_count += 1 else right_count += 1;
    }
    var left_index: f32 = 0;
    var right_index: f32 = 0;
    var buffer: [160]u8 = undefined;
    var lines: [anchors.len][2]Vec = undefined;
    var line_count: usize = 0;
    for (anchors) |anchor| {
        const left = leftSide(anchor.part);
        const count = if (left) left_count else right_count;
        const index = if (left) &left_index else &right_index;
        const y = top + (bottom - top) * (index.* + 0.5) / count;
        index.* += 1;
        const text = mapping.describe(profile, anchor.part, &buffer);
        var size: f32 = label_size;
        while (size > 11 and fonts.width(text, size) > label_column - 20) size -= 1;
        const free = std.mem.eql(u8, text, "livre");
        const line_end: Vec = if (left) .{ .x = area.x + label_column, .y = y } else .{ .x = area.x + area.width - label_column, .y = y };
        lines[line_count] = .{ anchor.point, line_end };
        line_count += 1;
        const text_x = if (left) line_end.x - label_gap - fonts.width(text, size) else line_end.x + label_gap;
        // o rótulo inteiro é clicável: abre a troca do que a peça faz
        const hit: Rect = if (left) .{ .x = area.x, .y = y - 14, .width = label_column, .height = 28 } else .{ .x = line_end.x, .y = y - 14, .width = label_column, .height = 28 };
        if (interactive and ui.spot(hit).activated) clicked = anchor.part;
        if (mapping.partConflict(profile, anchor.part)) {
            conflictText(fonts, text, text_x, y - size / 2, size);
        } else {
            const ink = if (free) theme.muted() else if (pressed(anchor.part)) theme.title() else theme.text();
            fonts.draw(text, text_x, y - size / 2, size, ink);
        }
    }

    // gatilhos e ombros (atrás do corpo)
    for ([_]Part{ .lt, .rt }) |part| {
        const side: f32 = if (part == .lt) -1 else 1;
        const rect: Rect = .{ .x = cx + side * body_width * 0.30 - trigger_width / 2, .y = shoulder_y - body_height * 0.16, .width = trigger_width, .height = body_height * 0.16 };
        rl.drawRectangleRounded(rect, 0.5, 8, partColor(pressed(part)));
        centered(fonts, if (part == .lt) "LT" else "RT", .{ .x = rect.x + rect.width / 2, .y = rect.y + rect.height / 2 }, body_height * 0.08, .white);
    }
    for ([_]Part{ .lb, .rb }) |part| {
        const side: f32 = if (part == .lb) -1 else 1;
        const rect: Rect = .{ .x = cx + side * body_width * 0.30 - shoulder_width / 2, .y = shoulder_y, .width = shoulder_width, .height = body_height * 0.10 };
        rl.drawRectangleRounded(rect, 0.8, 8, partColor(pressed(part)));
    }

    // o corpo: o meio e as duas empunhaduras
    const body = bodyColor();
    rl.drawRectangleRounded(.{ .x = cx - body_width * 0.40, .y = cy - body_height * 0.36, .width = body_width * 0.80, .height = body_height * 0.56 }, 0.6, 16, body);
    for ([_]f32{ -1, 1 }) |side| {
        rl.drawCircleV(.{ .x = cx + side * body_width * 0.32, .y = cy - body_height * 0.02 }, body_height * 0.34, body);
        rl.drawCircleV(.{ .x = cx + side * body_width * 0.37, .y = cy + body_height * 0.30 }, body_height * 0.22, body);
    }

    for (lines[0..line_count]) |line| rl.drawLineEx(line[0], line[1], 1.2, theme.muted());

    // as peças de cima do corpo
    const live = livePad();
    stick(left_stick, stick_radius, .{ .x = live.lx, .y = live.ly }, pressed(.ls));
    stick(right_stick, stick_radius, .{ .x = live.rx, .y = live.ry }, pressed(.rs));
    dpad(dpad_center, body_height * 0.20, pressed(.dpad));
    const faces = [_]struct { part: Part, offset: Vec, text: [:0]const u8 }{
        .{ .part = .y, .offset = .{ .x = 0, .y = -spread }, .text = "Y" },
        .{ .part = .x, .offset = .{ .x = -spread, .y = 0 }, .text = "X" },
        .{ .part = .b, .offset = .{ .x = spread, .y = 0 }, .text = "B" },
        .{ .part = .a, .offset = .{ .x = 0, .y = spread }, .text = "A" },
    };
    for (faces) |face| {
        const center: Vec = .{ .x = face_center.x + face.offset.x, .y = face_center.y + face.offset.y };
        rl.drawCircleV(center, button_radius, partColor(pressed(face.part)));
        centered(fonts, face.text, center, button_radius * 1.1, .white);
    }
    for ([_]struct { part: Part, center: Vec }{ .{ .part = .back, .center = back_center }, .{ .part = .start, .center = start_center } }) |small| {
        rl.drawRectangleRounded(.{ .x = small.center.x - button_radius, .y = small.center.y - button_radius * 0.55, .width = 2 * button_radius, .height = 1.1 * button_radius }, 1, 8, partColor(pressed(small.part)));
    }

    // o ponto de cada peça, sobre o desenho
    for (anchors) |anchor| rl.drawCircleV(anchor.point, 2.5, theme.muted());
    return clicked;
}

/// os eixos do controle ligado agora (zero sem controle)
fn livePad() struct { lx: f32 = 0, ly: f32 = 0, rx: f32 = 0, ry: f32 = 0 } {
    if (!rl.isGamepadAvailable(0)) return .{};
    return .{ .lx = rl.getGamepadAxisMovement(0, .left_x), .ly = rl.getGamepadAxisMovement(0, .left_y), .rx = rl.getGamepadAxisMovement(0, .right_x), .ry = rl.getGamepadAxisMovement(0, .right_y) };
}

/// um analógico: o poço e o topo, que anda com o eixo
fn stick(center: Vec, radius: f32, tilt: Vec, on: bool) void {
    rl.drawCircleV(center, radius, partColor(false));
    const moved = @abs(tilt.x) + @abs(tilt.y) > 0.1;
    const head: Vec = .{ .x = center.x + tilt.x * radius * 0.4, .y = center.y + tilt.y * radius * 0.4 };
    rl.drawCircleV(head, radius * 0.72, if (on or moved) theme.title() else partColor(false));
    rl.drawRing(head, radius * 0.5, radius * 0.62, 0, 360, 32, .{ .r = 255, .g = 255, .b = 255, .a = 70 });
}

/// o direcional (a cruz)
fn dpad(center: Vec, size: f32, on: bool) void {
    const arm = size * 0.34;
    const color = partColor(on);
    rl.drawRectangleRounded(.{ .x = center.x - arm / 2, .y = center.y - size / 2, .width = arm, .height = size }, 0.3, 4, color);
    rl.drawRectangleRounded(.{ .x = center.x - size / 2, .y = center.y - arm / 2, .width = size, .height = arm }, 0.3, 4, color);
}

fn centered(fonts: *const theme.Fonts, text: [:0]const u8, center: Vec, size: f32, color: rl.Color) void {
    fonts.draw(text, center.x - fonts.width(text, size) / 2, center.y - size / 2, size, color);
}

/// a altura que o teclado ocupa com a largura `width`
pub fn keyboardHeight(width: f32) f32 {
    return width / layout.keyboard_units * @as(f32, layout.rows.len);
}

/// o teclado em `area` (pela largura): as teclas do voo na cor do destaque, a apertada agora cheia, a repetida em
/// vermelho
pub fn keyboard(fonts: *const theme.Fonts, area: Rect, keys: ch.Keys) void {
    const unit = @min(area.width / layout.keyboard_units, area.height / @as(f32, layout.rows.len));
    const space = unit * layout.key_spacing;
    for (layout.rows, 0..) |row, row_index| {
        var x = area.x;
        const y = area.y + @as(f32, @floatFromInt(row_index)) * unit;
        for (row) |key| {
            defer x += key.width * unit;
            if (key.key == .null) continue;
            const rect: Rect = .{ .x = x + space / 2, .y = y + space / 2, .width = key.width * unit - space, .height = unit - space };
            const code: ch.KeyCode = @intCast(@intFromEnum(key.key));
            const users = keys.users(code);
            const down = rl.isKeyDown(key.key);
            const accent = if (users > 1) theme.danger() else theme.title();
            const fill = if (down) accent else if (users > 1) tint(accent, conflictGlow()) else if (users == 1) tint(accent, 46) else theme.panel_alt();
            rl.drawRectangleRounded(rect, 0.25, 6, fill);
            if (users > 0) rl.drawRectangleRoundedLinesEx(rect, 0.25, 6, 1.5, accent);
            if (key.cap.len == 0) continue;
            var size = unit * if (key.cap.len > 2 and key.width <= 1) @as(f32, 0.30) else 0.38;
            while (size > 8 and fonts.width(key.cap, size) > rect.width - 6) size -= 1;
            const ink = if (down) rl.Color.white else if (users > 0) accent else theme.muted();
            centered(fonts, key.cap, .{ .x = rect.x + rect.width / 2, .y = rect.y + rect.height / 2 }, size, ink);
        }
    }
}

fn tint(color: rl.Color, alpha: u8) rl.Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = alpha };
}

/// uma posição de tecla de uma função (cada função tem `channels.keys_per_role`)
pub const KeySlot = struct { role: ch.KeyRole, slot: usize };

/// a legenda do teclado em `area`, em duas colunas: cada função com as suas duas teclas (a vazia é um "+"). As
/// teclas são itens do menu: a clicada volta, e a tela espera a tecla nova; `capturing` pisca a que espera
pub fn legend(ui: *widgets.Ui, area: Rect, keys: ch.Keys, capturing: ?KeySlot, interactive: bool) ?KeySlot {
    const fonts = ui.fonts;
    const roles = std.enums.values(ch.KeyRole);
    const per_column = (roles.len + 1 + 1) / 2; // + a combinação do painel de desempenho
    const row_height = @min(30, area.height / @as(f32, @floatFromInt(per_column)));
    const column_width = area.width / 2;
    const cap_height = row_height * 0.78;
    const cap_width = cap_height * 2.2;
    var clicked: ?KeySlot = null;
    var row: usize = 0;
    for (roles) |role| {
        const x = area.x + @as(f32, @floatFromInt(row / per_column)) * column_width;
        const y = area.y + @as(f32, @floatFromInt(row % per_column)) * row_height;
        row += 1;
        for (keys.get(role), 0..) |code, slot| {
            const rect: Rect = .{ .x = x + @as(f32, @floatFromInt(slot)) * (cap_width + 4), .y = y, .width = cap_width, .height = cap_height };
            const waiting = if (capturing) |c| c.role == role and c.slot == slot else false;
            if (interactive and ui.spot(rect).activated) clicked = .{ .role = role, .slot = slot };
            capButton(fonts, rect, code, keys.users(code) > 1, waiting);
        }
        const label_x = x + 2 * (cap_width + 4) + 6;
        fonts.draw(role.label(), label_x, y + (cap_height - 15) / 2, 15, if (gp.keyDown(keys, role)) theme.title() else theme.text());
    }
    const x = area.x + @as(f32, @floatFromInt(row / per_column)) * column_width;
    const y = area.y + @as(f32, @floatFromInt(row % per_column)) * row_height;
    const width = glyphs.key(fonts, gp.dev_combo, x, y, cap_height);
    fonts.draw(ch.KeyRole.dev_panel.label(), x + width + 8, y + (cap_height - 15) / 2, 15, theme.muted());
    return clicked;
}

/// uma tecla da legenda: o nome dela, "+" se vazia, "aperte…" piscando se espera a tecla nova, vermelha se repetida
fn capButton(fonts: *const theme.Fonts, rect: Rect, code: ch.KeyCode, repeated: bool, waiting: bool) void {
    const pulse = conflictGlow();
    const border = if (waiting) theme.title() else if (repeated) theme.danger() else theme.muted();
    const fill = if (waiting) tint(theme.title(), pulse) else if (repeated) tint(theme.danger(), pulse) else if (theme.isDark()) theme.panel_alt() else rl.Color{ .r = 250, .g = 250, .b = 252, .a = 240 };
    rl.drawRectangleRounded(rect, 0.3, 6, fill);
    rl.drawRectangleRoundedLinesEx(rect, 0.3, 6, 1.2, border);
    const text: [:0]const u8 = if (waiting) "aperte…" else if (code == 0) "+" else layout.name(code);
    var size = rect.height * 0.55;
    while (size > 8 and fonts.width(text, size) > rect.width - 6) size -= 1;
    const ink = if (repeated and !waiting) theme.danger() else if (code == 0 and !waiting) theme.muted() else theme.text();
    centered(fonts, text, .{ .x = rect.x + rect.width / 2, .y = rect.y + rect.height / 2 }, size, ink);
}
