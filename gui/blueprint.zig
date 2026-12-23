//! O desenho de planta (blueprint) da tela inicial e dos Projetos da equipe: o fundo azul com a grade fina e a grossa,
//! a moldura da folha, o traço branco, a letra de máquina nos rótulos e o carimbo no canto. Só desenha: quem chama
//! decide o que vai em cada lugar.
const std = @import("std");
const rl = @import("raylib");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

/// o azul da planta
const blue = theme.hex(0x1d5fa6);

/// o fundo da folha: azul no modo claro; no escuro, o mesmo escuro das outras telas, com a grade por cima
pub fn ground() rl.Color {
    return if (theme.mode == .dark) theme.dark.panel else blue;
}

/// o traço e o texto
pub const ink = theme.hex(0xffffff);
/// o texto de apoio (rótulos, datas): passa 4,5:1 sobre o azul
pub const muted = theme.hex(0xd5e5f7);
/// o aviso (desatualizado, atrasado)
pub const warning = theme.hex(0xffe1a3);
/// a linha da moldura e das divisões
pub const line = rgba(0xffffff, 200);
/// a divisão fraca (entre linhas de tabela)
pub const faint = rgba(0xffffff, 110);
/// o fundo de uma linha sob o mouse
pub const hover = rgba(0xffffff, 22);
/// o fundo do que está escolhido
pub const chosen = rgba(0xffffff, 40);

/// uma cor `rgb` com a opacidade `alpha` (0 a 255)
pub fn rgba(rgb: u24, alpha: u8) rl.Color {
    var color = theme.hex(rgb);
    color.a = alpha;
    return color;
}

/// o fundo: o azul e a grade de 16 px, com a de 96 px mais forte por cima
pub fn background(width: f32, height: f32) void {
    rl.clearBackground(ground());
    const minor = rgba(0xffffff, 18);
    const major = rgba(0xffffff, 40);
    var x: f32 = 0;
    var column: usize = 0;
    while (x < width) : ({
        x += 16;
        column += 1;
    }) rl.drawLineV(.{ .x = x + 0.5, .y = 0 }, .{ .x = x + 0.5, .y = height }, if (column % 6 == 0) major else minor);
    var y: f32 = 0;
    var row: usize = 0;
    while (y < height) : ({
        y += 16;
        row += 1;
    }) rl.drawLineV(.{ .x = 0, .y = y + 0.5 }, .{ .x = width, .y = y + 0.5 }, if (row % 6 == 0) major else minor);
}

/// a moldura da folha, `margin` px para dentro da janela; devolve o retângulo de dentro
pub fn sheet(width: f32, height: f32, margin: f32) rl.Rectangle {
    const rect: rl.Rectangle = .{ .x = margin, .y = margin, .width = width - 2 * margin, .height = height - 2 * margin };
    rl.drawRectangleLinesEx(rect, 1.5, line);
    return rect;
}

/// uma linha horizontal de divisão de `x0` a `x1`
pub fn rule(x0: f32, x1: f32, y: f32, color: rl.Color) void {
    rl.drawLineEx(.{ .x = x0, .y = y + 0.5 }, .{ .x = x1, .y = y + 0.5 }, 1, color);
}

/// uma linha vertical de divisão de `y0` a `y1`
pub fn divider(x: f32, y0: f32, y1: f32, color: rl.Color) void {
    rl.drawLineEx(.{ .x = x + 0.5, .y = y0 }, .{ .x = x + 0.5, .y = y1 }, 1, color);
}

/// uma linha tracejada (as linhas das tabelas)
pub fn dashed(x0: f32, x1: f32, y: f32, color: rl.Color) void {
    var x = x0;
    while (x < x1) : (x += 6) rl.drawLineV(.{ .x = x, .y = y + 0.5 }, .{ .x = @min(x + 3, x1), .y = y + 0.5 }, color);
}

/// um campo do carimbo: o rótulo pequeno em cima e o valor embaixo; `width` 0 usa a largura comum das células
pub const Field = struct { label: [:0]const u8, value: [:0]const u8, width: f32 = 0 };

/// o carimbo no canto de baixo à direita de `area`: uma caixa por campo, de `cell_width` px cada (ou a do campo);
/// o valor que não cabe na célula sai cortado com "…"
pub fn titleBlock(font: rl.Font, area: rl.Rectangle, fields: []const Field, cell_width: f32) void {
    const height: f32 = 46;
    var total: f32 = 0;
    for (fields) |field| total += if (field.width > 0) field.width else cell_width;
    const box: rl.Rectangle = .{ .x = area.x + area.width - total, .y = area.y + area.height - height, .width = total, .height = height };
    rule(box.x, box.x + box.width, box.y, line);
    divider(box.x, box.y, box.y + height, line);
    var x = box.x;
    for (fields, 0..) |field, index| {
        const width = if (field.width > 0) field.width else cell_width;
        if (index > 0) divider(x, box.y, box.y + height, line);
        var buffer: [128]u8 = undefined;
        theme.text(font, widgets.fitted(font, field.label, 11, width - 20, &buffer), x + 12, box.y + 7, 11, muted);
        theme.text(font, widgets.fitted(font, field.value, 14, width - 20, &buffer), x + 12, box.y + 23, 14, ink);
        x += width;
    }
}

/// um botão de contorno branco (ou cheio, `filled`); devolve verdadeiro no clique
pub fn button(font: rl.Font, rect: rl.Rectangle, caption: [:0]const u8, filled: bool, hovered: bool, clicked: bool) bool {
    if (filled) {
        rl.drawRectangleRec(rect, if (hovered) muted else ink);
    } else {
        if (hovered) rl.drawRectangleRec(rect, hover);
        rl.drawRectangleLinesEx(rect, 1, ink);
    }
    const size: f32 = 13;
    const width = theme.textWidth(font, caption, size);
    theme.text(font, caption, rect.x + (rect.width - width) / 2, rect.y + (rect.height - size) / 2, size, if (filled) ground() else ink);
    return clicked;
}

/// as logos dos três programas, na versão clara (que fica sobre o azul como uma etiqueta); carrega na primeira vez
pub const Logos = struct {
    loaded: bool = false,
    textures: [3]rl.Texture2D = undefined,

    /// a textura do `program`, ou nula se não carregou
    pub fn of(logos: *Logos, program: theme.Program) ?rl.Texture2D {
        if (!logos.loaded) {
            for (std.enums.values(theme.Program), 0..) |each, index| {
                const image = rl.loadImageFromMemory(".png", theme.Logo.png(each, .light)) catch return null;
                defer rl.unloadImage(image);
                var texture = rl.loadTextureFromImage(image) catch return null;
                rl.genTextureMipmaps(&texture);
                rl.setTextureFilter(texture, .trilinear);
                logos.textures[index] = texture;
            }
            logos.loaded = true;
        }
        return logos.textures[@intFromEnum(program)];
    }

    /// desenha a logo do `program` num quadrado de `size` px com o canto de cima à esquerda em (x, y)
    pub fn draw(logos: *Logos, program: theme.Program, x: f32, y: f32, size: f32) void {
        const texture = logos.of(program) orelse return;
        const side: f32 = @floatFromInt(texture.width);
        rl.drawTexturePro(texture, .{ .x = 0, .y = 0, .width = side, .height = side }, .{ .x = x, .y = y, .width = size, .height = size }, .{ .x = 0, .y = 0 }, 0, .white);
        rl.drawRectangleRoundedLinesEx(.{ .x = x, .y = y, .width = size, .height = size }, 0.22, 8, 1, line);
    }
};

/// o símbolo dos Projetos da equipe no jeito das outras logos: o fundo claro arredondado, os ramos em azul escuro e
/// uma cor por nó (a principal em azul, as variantes em laranja e verde), num quadrado de `size` px
pub fn teamSymbol(x: f32, y: f32, size: f32) void {
    const square: rl.Rectangle = .{ .x = x, .y = y, .width = size, .height = size };
    rl.drawRectangleRounded(square, 0.22, 8, theme.hex(0xeef3fb));
    rl.drawRectangleRoundedLinesEx(square, 0.22, 8, 1, line);
    const unit = size / 44;
    const branch_ink = theme.hex(0x1f4e8c);
    const start: rl.Vector2 = .{ .x = x + 10 * unit, .y = y + 14 * unit };
    const middle: rl.Vector2 = .{ .x = x + 22 * unit, .y = y + 14 * unit };
    const end: rl.Vector2 = .{ .x = x + 34 * unit, .y = y + 14 * unit };
    const side: rl.Vector2 = .{ .x = x + 30 * unit, .y = y + 31 * unit };
    const thickness = @max(1.6, 2.2 * unit);
    rl.drawLineEx(start, end, thickness, branch_ink);
    rl.drawSplineSegmentBezierCubic(start, .{ .x = start.x, .y = y + 29 * unit }, .{ .x = x + 16 * unit, .y = side.y }, side, thickness, branch_ink);
    const nodes = [_]struct { at: rl.Vector2, color: rl.Color }{
        .{ .at = start, .color = theme.hex(0x1a6fd9) },
        .{ .at = middle, .color = theme.hex(0x1a6fd9) },
        .{ .at = end, .color = theme.hex(0x2fb36b) },
        .{ .at = side, .color = theme.hex(0xf08c3a) },
    };
    for (nodes) |node| {
        rl.drawCircleV(node.at, 4.4 * unit, branch_ink);
        rl.drawCircleV(node.at, 3.2 * unit, node.color);
    }
}

/// as cores do tema no desenho de planta: com elas os widgets comuns (abas, botões, cartões, gráficos) saem em
/// traço branco sobre o azul (no modo escuro, as cores escuras de sempre). Quem desenha troca `theme.colors` por esta e devolve a de antes no fim
pub fn palette() theme.Palette {
    return if (theme.mode == .dark) theme.dark else blue_palette;
}

const blue_palette: theme.Palette = .{
    .background = blue,
    .panel = theme.hex(0x1a5596),
    .selected = theme.hex(0x3a74b3),
    .hover = theme.hex(0x2c6aae),
    .field = theme.hex(0x2366ad),
    .line = theme.hex(0xa9c6e8),
    .grid = theme.hex(0x3d77b6),
    .ink = ink,
    .label = ink,
    .muted = muted,
    .accent = ink,
    .accent_hover = theme.hex(0xdde9f7),
    .on_accent = blue,
    .ok = theme.hex(0x8ce99a),
    .warning = warning,
    .failure = theme.hex(0xffa8a8),
    .glow = .{ .r = 0xff, .g = 0xff, .b = 0xff, .a = 50 },
    .note = theme.hex(0x2366ad),
    .plot = .{
        theme.hex(0xffffff), theme.hex(0xffd43b), theme.hex(0x8ce99a), theme.hex(0xffa8a8), theme.hex(0x99e9f2),
        theme.hex(0xffc078), theme.hex(0xd0bfff), theme.hex(0xfaa2c1), theme.hex(0xc0eb75), theme.hex(0xe9ecef),
    },
    .groups = .{ theme.hex(0xffffff), theme.hex(0x8ce99a), theme.hex(0xd0bfff), theme.hex(0xffc078), theme.hex(0x99e9f2), theme.hex(0xe9ecef) },
};
