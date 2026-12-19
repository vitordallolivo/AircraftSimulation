//! Pausa (Start / Esc no voo): o voo congelado por trás e o menu no painel escuro do HUD, na ordem do que se faz
//! mais: continuar, recomeçar, gravar, as opções (controle, câmera, som, voos gravados e tela: a mesma tela do menu
//! inicial), voltar ao menu inicial e sair.
const std = @import("std");
const rl = @import("raylib");
const display = @import("../ui/display.zig");
const app_mod = @import("../app/app.zig");
const platform = @import("../sys/platform.zig");
const theme = @import("../ui/theme.zig");
const widgets = @import("../ui/widgets.zig");

const App = app_mod.App;
const Next = app_mod.Next;

pub const PauseMenu = struct {
    pub fn enter(_: *PauseMenu, app: *App) void {
        app.audio.silence();
    }

    pub fn frame(_: *PauseMenu, app: *App, _: f64) Next {
        app.screens.flight.drawFrozen(app);
        const W: f32 = @floatFromInt(display.width());
        const H: f32 = @floatFromInt(display.height());
        rl.drawRectangleRec(.{ .x = 0, .y = 0, .width = W, .height = H }, theme.shade);
        const pw: f32 = @min(420, W - 40);
        const row: f32 = 50;
        const items: f32 = if (platform.in_browser) 5 else 6;
        const ph: f32 = 86 + items * (row + 4) + 14;
        const panel: rl.Rectangle = .{ .x = (W - pw) / 2, .y = @max(20, (H - ph) / 2), .width = pw, .height = ph };
        rl.drawRectangleRounded(panel, 0.12, 12, theme.panel_dark);
        app.fonts.draw("Pausa", panel.x + 30, panel.y + 24, 32, .white);
        var col: widgets.Column = .{ .x = panel.x + 16, .y = panel.y + 82, .w = pw - 32, .gap = 4 };
        var next: Next = .stay;
        const b = app.profile().buttons;
        const g = @import("../ui/glyphs.zig");
        app.ui.dark = true;
        defer app.ui.dark = false;
        if (app.ui.menuItemKey(col.next(row), "Continuar", .{ .btn = g.fromPad(b.pause), .key = "Esc", .label = "" })) next = .back;
        if (app.ui.menuItemKey(col.next(row), "Recomeçar", .{ .btn = g.fromPad(b.restart), .key = "R", .label = "" })) {
            app.screens.flight.restart(app);
            next = .back;
        }
        if (app.ui.menuItemKey(col.next(row), if (app.recording()) "Parar a gravação ●" else "Gravar", .{ .btn = g.fromPad(b.record), .key = "G", .label = "" })) {
            if (app.recording()) app.stopRecording() else app.startRecording();
            next = .back;
        }
        if (app.ui.menuItem(col.next(row), "Opções", "controle, câmera, som")) next = .{ .open = .options };
        if (app.ui.menuItem(col.next(row), "Menu inicial", null)) next = .home;
        if (!platform.in_browser and app.ui.menuItem(col.next(row), "Sair do jogo", null)) next = .quit;
        const gp = @import("../input/gamepad.zig");
        if (app.ui.back() or rl.isGamepadButtonPressed(0, gp.toRaylib(b.pause)) or gp.rolePressed(.pause)) next = .back;
        return next;
    }
};
