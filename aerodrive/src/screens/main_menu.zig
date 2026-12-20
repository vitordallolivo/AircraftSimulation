//! Menu inicial: a aeronave em exposição, viva (o controle mexe nas superfícies e o gatilho gira a
//! hélice), e à esquerda o cartão redondo (claro ou escuro, pelo modo) com a logo do modo, o nome com brilho, o
//! avião, os itens e o botão que troca o modo.
const std = @import("std");
const rl = @import("raylib");
const display = @import("../ui/display.zig");
const app_mod = @import("../app/app.zig");
const theme = @import("../ui/theme.zig");
const widgets = @import("../ui/widgets.zig");
const Showcase = @import("../ui/showcase.zig").Showcase;
const pose = @import("../gfx/pose.zig");
const ch = @import("../input/channels.zig");
const platform = @import("../sys/platform.zig");
const gui_widgets = @import("ui").widgets;

const App = app_mod.App;
const Next = app_mod.Next;

/// a largura do painel dos itens e a faixa das dicas embaixo (pixels da tela)
const menu_width: f32 = 400;
const footer_height: f32 = 40;
const row_height: f32 = 50;
/// a altura da logo e do nome, e o botão do modo no canto do cartão
const logo_size: f32 = 84;
const name_size: f32 = 44;
const mode_button_width: f32 = 132;
const mode_button_height: f32 = 32;

const Item = struct { label: [:0]const u8, hint: ?[:0]const u8, next: Next };
const items = [_]Item{
    .{ .label = "Voar", .hint = null, .next = .{ .open = .fly } },
    .{ .label = "Aeronave", .hint = "arquivo, vento, LAPES", .next = .{ .open = .aircraft } },
    .{ .label = "Opções", .hint = "controle, câmera, som", .next = .{ .open = .options } },
    // no navegador, "Sair" volta à tela inicial do site
    .{ .label = if (platform.in_browser) "Voltar ao início" else "Sair", .hint = null, .next = .quit },
};

pub const MainMenu = struct {
    show: Showcase = .{},
    input: ch.State = .{},
    prop: f64 = 0,

    pub fn planeChanged(m: *MainMenu, app: *App) void {
        if (app.plane) |*p| m.show.frame(&p.skel);
    }

    pub fn enter(m: *MainMenu, app: *App) void {
        m.planeChanged(app);
    }

    pub fn deinit(m: *MainMenu, _: *App) void {
        m.show.deinit();
    }

    pub fn frame(m: *MainMenu, app: *App, dt: f64) Next {
        const W: f32 = @floatFromInt(display.width());
        const H: f32 = @floatFromInt(display.height());
        const margin: f32 = 20;
        const panel_width = @min(menu_width, W - 2 * margin);
        // a altura do que o painel mostra: a logo, o nome, o avião e os itens
        const logo_height: f32 = if (app.logo != null) logo_size + 10 else 0;
        const content = 24 + logo_height + 52 + 40 + @as(f32, items.len) * (row_height + 4) + 16;
        const panel: rl.Rectangle = .{ .x = margin, .y = margin, .width = panel_width, .height = @min(content, H - 2 * margin - footer_height) };
        rl.clearBackground(theme.bg());

        // a aeronave viva à direita do painel; o mouse a gira ali
        const cmd = m.input.step(app.effectiveProfile(), app.reader.raw(app.profile().keys, dt), dt);
        m.prop += cmd.thr * 60 * dt;
        if (app.plane) |*p| {
            m.show.input(.{ .x = panel.x + panel.width, .y = 0, .width = W - panel.x - panel.width, .height = H }, dt);
            var st: pose.DriveState = .{ .de = cmd.de, .da = cmd.da, .dr = cmd.dr };
            for (&st.prop_angle) |*a| a.* = m.prop;
            m.show.draw(.{ .x = panel.x + panel.width, .y = 0, .width = W - panel.x - panel.width, .height = H }, &p.scene, st);
        }

        rl.drawRectangleRounded(panel, 0.08, 12, theme.card());
        // a logo do modo + o nome do jogo com o brilho que passa por ele (como o nome do avião no aerosim)
        var y: f32 = panel.y + 24;
        const x: f32 = panel.x + 26;
        if (app.logo) |*logo| {
            _ = logo.draw(x, y, logo_size);
            y += logo_size + 10;
        }
        _ = gui_widgets.shimmerName(app.fonts.shared.bold, "AeroDrive", x, y, name_size);
        y += 52;
        if (app.plane) |p| {
            var size: f32 = 19;
            while (size > 12 and app.fonts.width(p.name, size) > panel.width - 52) size -= 1;
            app.fonts.draw(p.name, x, y, size, theme.muted());
        } else app.fonts.draw("nenhum avião aberto", x, y, 19, theme.danger());
        y += 40;

        var col: widgets.Column = .{ .x = panel.x + 12, .y = y, .w = panel.width - 24, .gap = 4 };
        const row_h = row_height;
        var next: Next = .stay;
        for (items) |it| {
            const disabled = it.next == .open and it.next.open == .fly and app.plane == null;
            if (app.ui.menuItem(col.next(row_h), it.label, if (disabled) "abra um avião" else it.hint) and !disabled) next = it.next;
        }
        // o modo das cores, no canto de cima do cartão (o último item da navegação; também está em Opções)
        const mode_button: rl.Rectangle = .{ .x = panel.x + panel.width - mode_button_width - 16, .y = panel.y + 20, .width = mode_button_width, .height = mode_button_height };
        if (app.ui.button(mode_button, if (theme.isDark()) "Modo claro" else "Modo escuro", false)) {
            app.settings.dark_mode = !app.settings.dark_mode;
            theme.setDark(app.settings.dark_mode);
            app.saveSettings();
        }
        if (app.planeError()) |e| {
            var buf: [300]u8 = undefined;
            app.fonts.draw(std.fmt.bufPrintZ(&buf, "{s}", .{e[0..@min(e.len, 280)]}) catch "", x, panel.y + panel.height - 30, 15, theme.danger());
        }
        widgets.footer(&app.fonts, &.{ widgets.nav, widgets.accept, .{ .btn = .rs, .key = "mouse", .label = "girar o avião" } });
        if (platform.in_browser and app.ui.back()) next = .quit; // Esc no menu inicial: volta à tela inicial do site
        return next;
    }
};
