//! Aparência das telas do jogo: as cores comuns e a fonte vêm da capacidade gui (`gui/theme.zig`); aqui ficam só as
//! cores do voo (céu, vidro, comandos) e a barra de comando.
const std = @import("std");
const rl = @import("raylib");
const gui_theme = @import("ui").theme;

// as cores comuns das telas vêm da capacidade gui (`gui/theme.zig`), no modo em uso (claro ou escuro: `setDark`);
// por isso são funções, lidas a cada quadro
const palette = &gui_theme.colors;
pub fn bg() rl.Color { // fundo do 3D (o da GUI)
    return palette.background;
}
pub fn panel() rl.Color {
    return palette.panel;
}
pub fn hover() rl.Color {
    return palette.hover;
}
pub fn selected() rl.Color {
    return palette.selected;
}
pub fn text() rl.Color {
    return palette.ink;
}
pub fn muted() rl.Color {
    return palette.muted;
}
pub fn danger() rl.Color {
    return palette.failure;
}
pub fn ok() rl.Color {
    return palette.ok;
}
/// os títulos e o item escolhido: o azul do AeroDrive no claro, o laranja da gui no escuro
pub fn title() rl.Color {
    return if (isDark()) palette.accent else .{ .r = 31, .g = 78, .b = 140, .a = 255 }; // #1f4e8c
}
pub fn title_hi() rl.Color {
    return if (isDark()) palette.accent_hover else .{ .r = 46, .g = 110, .b = 196, .a = 255 };
}
pub fn panel_alt() rl.Color {
    return if (isDark()) palette.field else .{ .r = 220, .g = 226, .b = 236, .a = 255 };
}
pub fn muted_light() rl.Color {
    return if (isDark()) palette.line else .{ .r = 196, .g = 202, .b = 214, .a = 255 };
}

/// o modo escuro está em uso?
pub fn isDark() bool {
    return gui_theme.mode == .dark;
}

/// liga ou desliga o modo escuro (o mesmo da gui: fundo quase preto, texto claro e o destaque laranja)
pub fn setDark(dark: bool) void {
    gui_theme.setMode(if (dark) .dark else .light);
}

// as cores só do voo (céu, painel de vidro sobre o 3D, barras de comando)
pub const sky: rl.Color = .{ .r = 112, .g = 172, .b = 236, .a = 255 }; // céu do voo (saturado)
pub const sky_low: rl.Color = .{ .r = 196, .g = 226, .b = 250, .a = 255 }; // perto do horizonte
pub const shade: rl.Color = .{ .r = 10, .g = 20, .b = 40, .a = 150 }; // escurece o fundo (pausa)
pub const panel_glass: rl.Color = .{ .r = 245, .g = 247, .b = 250, .a = 215 };
pub const accent: rl.Color = .{ .r = 242, .g = 166, .b = 38, .a = 255 }; // cor dos comandos

/// a fonte do jogo: a de texto da capacidade gui (a mesma procura, o mesmo tamanho exato na tela)
pub const Fonts = struct {
    shared: gui_theme.Fonts,

    /// carrega as fontes da gui; precisa da janela aberta
    pub fn load() Fonts {
        return .{ .shared = gui_theme.Fonts.load() };
    }

    /// libera as fontes
    pub fn deinit(fonts: *Fonts) void {
        fonts.shared.deinit();
    }

    /// escreve `content` com o canto de cima à esquerda em (x, y)
    pub fn draw(fonts: *const Fonts, content: [:0]const u8, x: f32, y: f32, size: f32, color: rl.Color) void {
        gui_theme.text(fonts.shared.regular, content, x, y, size, color);
    }

    /// largura de `content` em pixels do desenho
    pub fn width(fonts: *const Fonts, content: [:0]const u8, size: f32) f32 {
        return gui_theme.textWidth(fonts.shared.regular, content, size);
    }
};

/// as cores de uma barra de comando: o nome, o trilho, a parte cheia e o valor
pub const BarColors = struct {
    label: rl.Color,
    track: rl.Color,
    fill: rl.Color = accent,
    value: rl.Color,

    /// as cores do painel das telas (as do modo em uso)
    pub fn onPanel() BarColors {
        return .{ .label = text(), .track = selected(), .value = muted() };
    }
};
/// as barras sobre o painel preto do voo
pub const bar_on_dark: BarColors = .{
    .label = .{ .r = 240, .g = 242, .b = 246, .a = 255 },
    .track = .{ .r = 255, .g = 255, .b = 255, .a = 40 },
    .fill = accent,
    .value = .{ .r = 170, .g = 176, .b = 188, .a = 255 },
};
/// o painel preto do HUD do voo
/// o cartão dos menus (o painel redondo dos itens sobre o 3D): quase preto no modo escuro, branco no claro
pub fn card() rl.Color {
    return if (isDark()) .{ .r = 6, .g = 7, .b = 10, .a = 225 } else .{ .r = 255, .g = 255, .b = 255, .a = 235 };
}
pub const panel_dark: rl.Color = .{ .r = 0, .g = 0, .b = 0, .a = 190 };

/// barra de comando: centrada (−max..max, em graus) ou de 0 a 1 (em %)
pub fn commandBar(f: *const Fonts, name: [:0]const u8, v: f64, max: f64, centered: bool, x: f32, y: f32, w: f32) void {
    commandBarColored(f, BarColors.onPanel(), name, v, max, centered, x, y, w);
}

/// como `commandBar`, com as cores `colors`
pub fn commandBarColored(f: *const Fonts, colors: BarColors, name: [:0]const u8, v: f64, max: f64, centered: bool, x: f32, y: f32, w: f32) void {
    var buf: [32]u8 = undefined;
    f.draw(name, x, y, 17, colors.label);
    const bx = x + 100;
    const bw = w - 100 - 56;
    rl.drawRectangleRounded(.{ .x = bx, .y = y + 4, .width = bw, .height = 11 }, 1, 8, colors.track);
    const frac: f32 = @floatCast(if (std.math.isFinite(v / max)) std.math.clamp(v / max, -1, 1) else 0);
    if (centered) {
        const mid = bx + bw / 2;
        const len = frac * bw / 2;
        if (@abs(len) >= 1) rl.drawRectangleRounded(.{ .x = if (len < 0) mid + len else mid, .y = y + 4, .width = @abs(len), .height = 11 }, 1, 8, colors.fill);
        rl.drawLineEx(.{ .x = mid, .y = y }, .{ .x = mid, .y = y + 19 }, 1.5, colors.value);
        const deg = std.math.radiansToDegrees(v);
        f.draw(std.fmt.bufPrintZ(&buf, "{d:.0}°", .{if (@abs(deg) < 0.5) 0 else deg}) catch "", bx + bw + 8, y, 15, colors.value);
    } else {
        if (frac * bw >= 1) rl.drawRectangleRounded(.{ .x = bx, .y = y + 4, .width = frac * bw, .height = 11 }, 1, 8, colors.fill);
        f.draw(std.fmt.bufPrintZ(&buf, "{d:.0} %", .{100 * v}) catch "", bx + bw + 8, y, 15, colors.value);
    }
}
