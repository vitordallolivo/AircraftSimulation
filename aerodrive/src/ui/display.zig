//! As medidas da tela em que o jogo desenha. No PC são os pixels da janela. No navegador o canvas
//! tem os pixels de verdade da tela (página × `devicePixelRatio`; `main.zig`, `followViewport`), e
//! o jogo continua desenhando na área lógica de antes (a página, com pelo menos 640 de altura),
//! ampliada pelo fator `scale`: no celular a imagem sai nítida em vez de esticada pelo navegador.
//!
//!   const W = display.width();               // no lugar de display.width()
//!   rl.endMode3D(); display.restoreScale();  // o raylib zera a ampliação no fim do 3D
const rl = @import("raylib");
/// o fator mora na capacidade gui (`gui/theme.zig`, `display_scale`): as letras e o desenho usam o mesmo
const gui_theme = @import("ui").theme;

/// pixels da tela por pixel do desenho (1 no PC)
pub fn scale() f32 {
    return gui_theme.display_scale;
}

/// largura da área de desenho (em pixels do desenho)
pub fn width() i32 {
    return logical(rl.getScreenWidth());
}

/// altura da área de desenho (em pixels do desenho)
pub fn height() i32 {
    return logical(rl.getScreenHeight());
}

fn logical(pixels: i32) i32 {
    if (scale() == 1) return pixels;
    return @intFromFloat(@round(@as(f32, @floatFromInt(pixels)) / scale()));
}

/// troca o fator: o mouse do raylib passa a vir em pixels do desenho
pub fn setScale(value: f32) void {
    gui_theme.display_scale = value;
    rl.setMouseScale(1 / value, 1 / value);
}

/// amplia o desenho pelo fator; no começo do quadro e depois de `endMode3D`/`endTextureMode`,
/// que zeram a matriz do raylib
pub fn restoreScale() void {
    if (scale() == 1) return;
    rl.gl.rlScalef(scale(), scale(), 1);
}

/// recorte em pixels do desenho (o `beginScissorMode` do raylib conta pixels da tela)
pub fn beginScissor(area: rl.Rectangle) void {
    if (scale() == 1) return rl.beginScissorMode(@intFromFloat(area.x), @intFromFloat(area.y), @intFromFloat(area.width), @intFromFloat(area.height));
    rl.beginScissorMode(
        @intFromFloat(@floor(area.x * scale())),
        @intFromFloat(@floor(area.y * scale())),
        @intFromFloat(@ceil(area.width * scale())),
        @intFromFloat(@ceil(area.height * scale())),
    );
}

/// o toque do raylib vem em pixels da tela; isto o passa para pixels do desenho
pub fn touchPosition(index: i32) rl.Vector2 {
    const position = rl.getTouchPosition(index);
    return .{ .x = position.x / scale(), .y = position.y / scale() };
}
