//! Desenho do controle e do teclado com o que cada botão e cada tecla faz no voo (a tela Teclado e controle).
//! O controle mostra o esquema e os botões do perfil em uso (`channels.Profile`); o teclado mostra as teclas fixas
//! (`gamepad.keyboard`). O que está apertado agora acende na cor do destaque.
//!
//!   input_drawing.gamepad(&fontes, área, perfil);
//!   input_drawing.keyboard(&fontes, área);
//!   input_drawing.legend(&fontes, área);
const std = @import("std");
const rl = @import("raylib");
const theme = @import("theme.zig");
const glyphs = @import("glyphs.zig");
const ch = @import("../input/channels.zig");
const gp = @import("../input/gamepad.zig");

const Rect = rl.Rectangle;
const Vec = rl.Vector2;

/// a largura de cada coluna de rótulos ao lado do controle, o tamanho do texto deles e o vão até a linha
const label_column: f32 = 250;
const label_size: f32 = 15;
const label_gap: f32 = 8;

/// os nomes dos quatro comandos, na ordem das fontes do perfil (profundor, aileron, leme, motor)
const command_names = [_][:0]const u8{ "Profundor", "Aileron", "Leme", "Motor" };

fn sources(profile: ch.Profile) [4]ch.Source {
    return .{ profile.src_elev, profile.src_ail, profile.src_rud, profile.src_thr };
}

/// as peças do controle que ganham rótulo
const Part = enum { lt, lb, back, ls, dpad, rt, rb, y, x, b, a, start, rs };

/// o lado do rótulo de cada peça
fn leftSide(part: Part) bool {
    return switch (part) {
        .lt, .lb, .back, .ls, .dpad => true,
        else => false,
    };
}

/// o texto que vai no rótulo: os comandos que leem da peça e as ações presas nos botões dela
fn describe(part: Part, profile: ch.Profile, buffer: []u8) [:0]const u8 {
    var writer: std.Io.Writer = .fixed(buffer[0 .. buffer.len - 1]);
    var any = false;
    const src = sources(profile);
    for (src, 0..) |source, i| {
        const text: ?[]const u8 = switch (part) {
            .ls => switch (source) {
                .lx => "← →",
                .ly => "↑↓",
                else => null,
            },
            .rs => switch (source) {
                .rx => "← →",
                .ry => "↑↓",
                else => null,
            },
            .lt => if (source == .lt) "" else null,
            .rt => if (source == .rt) "" else null,
            .lb => if (source == .buttons) "←" else null,
            .rb => if (source == .buttons) "→" else null,
            else => null,
        };
        if (text) |direction| {
            if (any) writer.writeAll(" · ") catch {};
            writer.print("{s}{s}{s}", .{ command_names[i], if (direction.len > 0) " " else "", direction }) catch {};
            any = true;
        }
    }
    const pads: []const ch.Pad = switch (part) {
        .lt => &.{.lt},
        .lb => &.{.lb},
        .back => &.{.back},
        .ls => &.{.ls},
        .dpad => &.{ .up, .down, .left, .right },
        .rt => &.{.rt},
        .rb => &.{.rb},
        .y => &.{.y},
        .x => &.{.x},
        .b => &.{.b},
        .a => &.{.a},
        .start => &.{.start},
        .rs => &.{.rs},
    };
    for (pads) |pad| for (ch.Action.all) |action| {
        if (profile.buttons.get(action) != pad) continue;
        if (any) writer.writeAll(" · ") catch {};
        const arrow: []const u8 = switch (pad) {
            .up => "↑ ",
            .down => "↓ ",
            .left => "← ",
            .right => "→ ",
            else => "",
        };
        writer.print("{s}{s}", .{ arrow, action.label() }) catch {};
        any = true;
    };
    if (!any) writer.writeAll("livre") catch {};
    const used = writer.end;
    buffer[used] = 0;
    return buffer[0..used :0];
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
pub fn gamepad(fonts: *const theme.Fonts, area: Rect, profile: ch.Profile) void {
    const body_width = @min(area.width - 2 * label_column - 40, area.height * 1.5);
    if (body_width < 120) return;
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
        const text = describe(anchor.part, profile, &buffer);
        var size: f32 = label_size;
        while (size > 11 and fonts.width(text, size) > label_column - 10) size -= 1;
        const free = std.mem.eql(u8, text, "livre");
        const ink = if (free) theme.muted_light() else if (pressed(anchor.part)) theme.title() else theme.text();
        const line_end: Vec = if (left) .{ .x = area.x + label_column, .y = y } else .{ .x = area.x + area.width - label_column, .y = y };
        lines[line_count] = .{ anchor.point, line_end };
        line_count += 1;
        const text_x = if (left) line_end.x - label_gap - fonts.width(text, size) else line_end.x + label_gap;
        fonts.draw(text, text_x, y - size / 2, size, ink);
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

/// uma tecla do desenho: o que vai escrito, a tecla do raylib e a largura (em teclas)
const Key = struct { cap: [:0]const u8, key: rl.KeyboardKey, width: f32 = 1 };
/// um vão no desenho (entre o Esc e as F, por exemplo)
fn gap(width: f32) Key {
    return .{ .cap = "", .key = .null, .width = width };
}

const row_function = [_]Key{ .{ .cap = "Esc", .key = .escape }, gap(1), .{ .cap = "F1", .key = .f1 }, .{ .cap = "F2", .key = .f2 }, .{ .cap = "F3", .key = .f3 }, .{ .cap = "F4", .key = .f4 }, gap(0.5), .{ .cap = "F5", .key = .f5 }, .{ .cap = "F6", .key = .f6 }, .{ .cap = "F7", .key = .f7 }, .{ .cap = "F8", .key = .f8 }, gap(0.5), .{ .cap = "F9", .key = .f9 }, .{ .cap = "F10", .key = .f10 }, .{ .cap = "F11", .key = .f11 }, .{ .cap = "F12", .key = .f12 } };
const row_numbers = [_]Key{ .{ .cap = "'", .key = .grave }, .{ .cap = "1", .key = .one }, .{ .cap = "2", .key = .two }, .{ .cap = "3", .key = .three }, .{ .cap = "4", .key = .four }, .{ .cap = "5", .key = .five }, .{ .cap = "6", .key = .six }, .{ .cap = "7", .key = .seven }, .{ .cap = "8", .key = .eight }, .{ .cap = "9", .key = .nine }, .{ .cap = "0", .key = .zero }, .{ .cap = "-", .key = .minus }, .{ .cap = "=", .key = .equal }, .{ .cap = "Apagar", .key = .backspace, .width = 2 } };
const row_top = [_]Key{ .{ .cap = "Tab", .key = .tab, .width = 1.5 }, .{ .cap = "Q", .key = .q }, .{ .cap = "W", .key = .w }, .{ .cap = "E", .key = .e }, .{ .cap = "R", .key = .r }, .{ .cap = "T", .key = .t }, .{ .cap = "Y", .key = .y }, .{ .cap = "U", .key = .u }, .{ .cap = "I", .key = .i }, .{ .cap = "O", .key = .o }, .{ .cap = "P", .key = .p }, .{ .cap = "[", .key = .left_bracket }, .{ .cap = "]", .key = .right_bracket }, .{ .cap = "\\", .key = .backslash, .width = 1.5 } };
const row_home = [_]Key{ .{ .cap = "Caps", .key = .caps_lock, .width = 1.75 }, .{ .cap = "A", .key = .a }, .{ .cap = "S", .key = .s }, .{ .cap = "D", .key = .d }, .{ .cap = "F", .key = .f }, .{ .cap = "G", .key = .g }, .{ .cap = "H", .key = .h }, .{ .cap = "J", .key = .j }, .{ .cap = "K", .key = .k }, .{ .cap = "L", .key = .l }, .{ .cap = "Ç", .key = .semicolon }, .{ .cap = "~", .key = .apostrophe }, .{ .cap = "Enter", .key = .enter, .width = 2.25 } };
const row_bottom = [_]Key{ .{ .cap = "Shift", .key = .left_shift, .width = 2.25 }, .{ .cap = "Z", .key = .z }, .{ .cap = "X", .key = .x }, .{ .cap = "C", .key = .c }, .{ .cap = "V", .key = .v }, .{ .cap = "B", .key = .b }, .{ .cap = "N", .key = .n }, .{ .cap = "M", .key = .m }, .{ .cap = ",", .key = .comma }, .{ .cap = ".", .key = .period }, .{ .cap = ";", .key = .slash }, .{ .cap = "Shift", .key = .right_shift, .width = 2.75 }, gap(1.5), .{ .cap = "↑", .key = .up } };
const row_space = [_]Key{ .{ .cap = "Ctrl", .key = .left_control, .width = 1.5 }, .{ .cap = "Alt", .key = .left_alt, .width = 1.5 }, .{ .cap = "", .key = .space, .width = 7 }, .{ .cap = "Alt", .key = .right_alt, .width = 1.5 }, .{ .cap = "Ctrl", .key = .right_control, .width = 3.5 }, gap(0.5), .{ .cap = "←", .key = .left }, .{ .cap = "↓", .key = .down }, .{ .cap = "→", .key = .right } };
const rows = [_][]const Key{ &row_function, &row_numbers, &row_top, &row_home, &row_bottom, &row_space };
/// a largura do teclado inteiro, em teclas (a fileira de baixo, com as setas)
const keyboard_units: f32 = 18.5;
/// o espaço entre as teclas, em fração da tecla
const key_spacing: f32 = 0.12;

/// a altura que o teclado ocupa com a largura `width`
pub fn keyboardHeight(width: f32) f32 {
    return width / keyboard_units * @as(f32, rows.len);
}

/// o teclado em `area` (pela largura): as teclas do voo na cor do destaque, a apertada agora cheia
pub fn keyboard(fonts: *const theme.Fonts, area: Rect) void {
    const unit = @min(area.width / keyboard_units, area.height / @as(f32, rows.len));
    const space = unit * key_spacing;
    for (rows, 0..) |row, row_index| {
        var x = area.x;
        const y = area.y + @as(f32, @floatFromInt(row_index)) * unit;
        for (row) |key| {
            defer x += key.width * unit;
            if (key.key == .null) continue;
            const rect: Rect = .{ .x = x + space / 2, .y = y + space / 2, .width = key.width * unit - space, .height = unit - space };
            const used = gp.roleOf(key.key) != null;
            const down = rl.isKeyDown(key.key);
            const fill = if (down) theme.title() else if (used) tint(theme.title(), 46) else theme.panel_alt();
            rl.drawRectangleRounded(rect, 0.25, 6, fill);
            if (used) rl.drawRectangleRoundedLinesEx(rect, 0.25, 6, 1.5, theme.title());
            if (key.cap.len == 0) continue;
            var size = unit * if (key.cap.len > 2 and key.width <= 1) @as(f32, 0.30) else 0.38;
            while (size > 8 and fonts.width(key.cap, size) > rect.width - 6) size -= 1;
            const ink = if (down) rl.Color.white else if (used) theme.title() else theme.muted();
            centered(fonts, key.cap, .{ .x = rect.x + rect.width / 2, .y = rect.y + rect.height / 2 }, size, ink);
        }
    }
}

fn tint(color: rl.Color, alpha: u8) rl.Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = alpha };
}

/// a legenda do teclado em `area`: cada tecla do voo e o que ela faz, em duas colunas
pub fn legend(fonts: *const theme.Fonts, area: Rect) void {
    const roles = std.enums.values(gp.KeyRole);
    const per_column = (roles.len + 1 + 1) / 2; // + a combinação do painel de desempenho
    const row_height = @min(30, area.height / @as(f32, @floatFromInt(per_column)));
    const column_width = area.width / 2;
    const cap_height = row_height * 0.78;
    var slot: usize = 0;
    for (roles) |role| {
        const x = area.x + @as(f32, @floatFromInt(slot / per_column)) * column_width;
        const y = area.y + @as(f32, @floatFromInt(slot % per_column)) * row_height;
        slot += 1;
        var cursor = x;
        for (gp.keyboard) |use| {
            if (use.role != role) continue;
            cursor += glyphs.key(fonts, use.cap, cursor, y, cap_height) + 4;
        }
        fonts.draw(role.label(), cursor + 4, y + (cap_height - 15) / 2, 15, if (gp.roleDown(role)) theme.title() else theme.text());
    }
    const x = area.x + @as(f32, @floatFromInt(slot / per_column)) * column_width;
    const y = area.y + @as(f32, @floatFromInt(slot % per_column)) * row_height;
    const width = glyphs.key(fonts, gp.dev_combo, x, y, cap_height);
    fonts.draw(gp.KeyRole.dev_panel.label(), x + width + 8, y + (cap_height - 15) / 2, 15, theme.text());
}
