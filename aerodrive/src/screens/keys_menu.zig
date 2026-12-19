//! Teclado e controle: o desenho do controle com o que cada botão e cada analógico faz no esquema em uso, e o
//! teclado com as teclas do voo (o que está apertado acende). Mudar o esquema, as curvas e os botões fica no
//! Avançado (a tela Controle).
const rl = @import("raylib");
const display = @import("../ui/display.zig");
const app_mod = @import("../app/app.zig");
const theme = @import("../ui/theme.zig");
const widgets = @import("../ui/widgets.zig");
const input_drawing = @import("../ui/input_drawing.zig");

const App = app_mod.App;
const Next = app_mod.Next;

/// onde as partes da tela começam e as margens dentro do cartão (pixels)
const side_margin: f32 = 40;
const content_top: f32 = 100;
const advanced_height: f32 = 44;
const advanced_width: f32 = 460;
const bottom_reserve: f32 = 70;
const section_gap: f32 = 24;
const title_size: f32 = 17;

pub const KeysMenu = struct {
    pub fn frame(_: *KeysMenu, app: *App, _: f64) Next {
        const W: f32 = @floatFromInt(display.width());
        const H: f32 = @floatFromInt(display.height());
        widgets.header(&app.fonts, "Teclado e controle", app.effectiveProfile().scheme.label());
        var next: Next = .stay;
        const advanced: rl.Rectangle = .{ .x = W - side_margin - advanced_width, .y = 30, .width = advanced_width, .height = advanced_height };
        if (app.ui.menuItem(advanced, "Avançado", "esquema, curvas e botões")) next = .{ .open = .control };

        const usable = H - content_top - bottom_reserve;
        const pad_area: rl.Rectangle = .{ .x = side_margin, .y = content_top, .width = W - 2 * side_margin, .height = usable * 0.5 };
        input_drawing.gamepad(&app.fonts, pad_area, app.effectiveProfile());

        const keys_top = pad_area.y + pad_area.height + section_gap;
        app.fonts.draw("Teclado", side_margin, keys_top, title_size, theme.title());
        const keys_width = @min((W - 2 * side_margin) * 0.6, (H - bottom_reserve - keys_top - 28) * 18.5 / 6.0);
        const keys_area: rl.Rectangle = .{ .x = side_margin, .y = keys_top + 28, .width = keys_width, .height = input_drawing.keyboardHeight(keys_width) };
        input_drawing.keyboard(&app.fonts, keys_area);
        const legend_x = keys_area.x + keys_area.width + section_gap;
        input_drawing.legend(&app.fonts, .{ .x = legend_x, .y = keys_area.y, .width = W - side_margin - legend_x, .height = keys_area.height });

        widgets.footer(&app.fonts, &.{ .{ .btn = .a, .key = "Enter", .label = "avançado" }, widgets.back_hint });
        if (app.ui.back()) return .back;
        return next;
    }
};
