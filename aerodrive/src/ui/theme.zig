//! Aparência das telas do jogo: as cores comuns e a fonte vêm da capacidade gui (`gui/theme.zig`); aqui ficam só as
//! cores do voo (céu, vidro, comandos) e a barra de comando.
const std = @import("std");
const rl = @import("raylib");
const gui_theme = @import("ui").theme;

// as cores comuns das telas vêm da capacidade gui (`gui/theme.zig`, modo claro); aqui só os nomes que o jogo usa
const shared = gui_theme.light;
pub const bg: rl.Color = shared.background; // fundo do 3D (o da GUI)
pub const panel: rl.Color = shared.panel;
pub const hover: rl.Color = shared.hover;
pub const selected: rl.Color = shared.selected;
pub const text: rl.Color = shared.ink;
pub const muted: rl.Color = shared.muted;
pub const danger: rl.Color = shared.failure;
pub const ok: rl.Color = shared.ok;

// as cores só do voo (céu, painel de vidro sobre o 3D, barras de comando)
pub const sky: rl.Color = .{ .r = 112, .g = 172, .b = 236, .a = 255 }; // céu do voo (saturado)
pub const sky_low: rl.Color = .{ .r = 196, .g = 226, .b = 250, .a = 255 }; // perto do horizonte
pub const panel_alt: rl.Color = .{ .r = 220, .g = 226, .b = 236, .a = 255 };
pub const muted_light: rl.Color = .{ .r = 196, .g = 202, .b = 214, .a = 255 };
pub const title_hi: rl.Color = .{ .r = 46, .g = 110, .b = 196, .a = 255 };
pub const shade: rl.Color = .{ .r = 10, .g = 20, .b = 40, .a = 150 }; // escurece o fundo (pausa)
pub const panel_glass: rl.Color = .{ .r = 245, .g = 247, .b = 250, .a = 215 };
pub const title: rl.Color = .{ .r = 31, .g = 78, .b = 140, .a = 255 }; // #1f4e8c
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
pub const BarColors = struct { label: rl.Color = text, track: rl.Color = selected, fill: rl.Color = accent, value: rl.Color = muted };
/// as barras sobre o painel preto do voo
pub const bar_on_dark: BarColors = .{
    .label = .{ .r = 240, .g = 242, .b = 246, .a = 255 },
    .track = .{ .r = 255, .g = 255, .b = 255, .a = 40 },
    .fill = accent,
    .value = .{ .r = 170, .g = 176, .b = 188, .a = 255 },
};
/// o painel preto do HUD do voo
pub const panel_dark: rl.Color = .{ .r = 0, .g = 0, .b = 0, .a = 190 };

/// barra de comando: centrada (−max..max, em graus) ou de 0 a 1 (em %)
pub fn commandBar(f: *const Fonts, name: [:0]const u8, v: f64, max: f64, centered: bool, x: f32, y: f32, w: f32) void {
    commandBarColored(f, .{}, name, v, max, centered, x, y, w);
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
