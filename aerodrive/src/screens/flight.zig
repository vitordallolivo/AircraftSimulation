//! Voo: o drive_manager avança a física em tempo real; no manual, o controle (com as curvas do
//! menu Controle) vai direto às superfícies; no automático, o piloto do núcleo segue o percurso.
//! Desenha céu, campo, setas fracas do vento, rastro, a aeronave, HUD, minimapa e o aviso de
//! gravação. Botões (remapeáveis no menu Controle): pausa, manual ⇄ automático, LAPES, gravar,
//! câmera, recomeçar.
const std = @import("std");
const rl = @import("raylib");
const display = @import("../ui/display.zig");
const v3 = @import("aircraft").vec3;
const app_mod = @import("../app/app.zig");
const settings = @import("../app/settings.zig");
const pose = @import("../gfx/pose.zig");
const render = @import("../gfx/render.zig");
const cam = @import("../camera/camera.zig");
const field = @import("../world/field.zig");
const theme = @import("../ui/theme.zig");
const minimap = @import("../ui/minimap_view.zig");
const touch_view = @import("../ui/touch_view.zig");
const touch = @import("../input/touch.zig");
const dm_mod = @import("../sim/drive_manager.zig");
const types = @import("aerosim").types;
const ch = @import("../input/channels.zig");
const glyphs = @import("../ui/glyphs.zig");
const attitude = @import("../ui/attitude.zig");

fn short(a: ch.Action) [:0]const u8 {
    return switch (a) {
        .pause => "pausa",
        .mode => "modo",
        .drop => "LAPES",
        .record => "gravar",
        .camera => "câmera",
        .restart => "recomeçar",
    };
}

const App = app_mod.App;
const Next = app_mod.Next;

const max_trail = 6000;
/// por quanto tempo (s do voo) o aviso de simulação atrasada fica na tela depois do último atraso descartado
const late_notice_seconds = 2.0;
/// o painel de baixo do HUD (pixels da tela): altura, a coluna do estado e a dos comandos; o horizonte é um quadrado
/// da altura do painel
const hud_panel_height: f32 = 166;
const hud_info_width: f32 = 244;
const hud_bars_width: f32 = 246;
const hud_panel_width: f32 = 10 + (hud_panel_height - 20) + 14 + hud_info_width + hud_bars_width + 10;
const kinds = [_]settings.CameraKind{ .chase, .ground, .orbit };

pub const Flight = struct {
    fld: field.Field = .{},
    cam_kind: settings.CameraKind = .chase,
    cams: [3]cam.Camera = .{ .{ .chase = .{} }, .{ .ground = .{} }, .{ .orbit = .{} } },
    trail: [max_trail]v3.V3 = undefined,
    n_trail: usize = 0,
    trail_t: f64 = 0,
    wind_t: f64 = 0,
    wind_lines: [600]field.Line = undefined,
    shown: dm_mod.Frame = .{}, // o estado desenhado no último quadro (a pausa desenha este, parado)
    behind_at: ?f64 = null, // o tempo da física do último atraso descartado (o aviso)

    /// novo voo (o drive_manager já foi montado)
    pub fn begin(fl: *Flight, app: *App) void {
        const dm = &(app.dm orelse return);
        const p = &dm.inst.p;
        fl.fld = field.build(app.flight_ac.airfield.x_warning, p.seg[0..@intCast(p.n_seg)], p.pads[0..@intCast(p.n_pad)]);
        const span = if (app.plane) |pl| pl.span else 2;
        var orbit = cam.Orbit.framing(span);
        orbit.distance = 4 * span;
        fl.cams = .{
            .{ .chase = .{} },
            // piloto no chão: à direita da pista, perto do meio da corrida de decolagem
            .{ .ground = .{ .eye = .{ 0.5 * app.flight_ac.airfield.x_warning, 14, -1.7 }, .size = span } },
            .{ .orbit = orbit },
        };
        fl.cam_kind = app.camera().start;
        fl.applyCamera(app);
        fl.n_trail = 0;
        fl.trail_t = 0;
        fl.shown = dm.step(0).*;
        fl.behind_at = null;
    }

    /// distância/altura/fov da perseguição vindos das configurações
    fn applyCamera(fl: *Flight, app: *App) void {
        const span = if (app.plane) |pl| pl.span else 2;
        const c = app.camera();
        fl.cams[0].chase.distance = @max(c.chase_distance * span, 0.5);
        fl.cams[0].chase.height = c.chase_height * span;
        fl.cams[0].chase.fov_deg = c.fov;
    }

    pub fn enter(fl: *Flight, app: *App) void {
        fl.applyCamera(app); // voltando da pausa (talvez da tela de câmera)
    }

    pub fn restart(fl: *Flight, app: *App) void {
        const dm = &(app.dm orelse return);
        app.physics.stop(); // o DriveManager volta a ser só da tela
        app.stopRecording();
        dm.mode = app.session().start_mode;
        dm.restart() catch {};
        app.channel_state = .{};
        fl.n_trail = 0;
        fl.trail_t = 0;
        fl.shown = dm.step(0).*;
        fl.behind_at = null;
    }

    fn camIndex(fl: *const Flight) usize {
        return switch (fl.cam_kind) {
            .chase => 0,
            .ground => 1,
            .orbit => 2,
        };
    }

    fn record(fl: *Flight, f: *const dm_mod.Frame) void {
        fl.recordPoint(f.t, f.pos_ned);
    }

    /// um ponto do rastro a cada 0,1 s de voo
    fn recordPoint(fl: *Flight, t: f64, pos_ned: v3.V3) void {
        if (t - fl.trail_t >= 0.1 and fl.n_trail < max_trail) {
            fl.trail[fl.n_trail] = pos_ned;
            fl.n_trail += 1;
            fl.trail_t = t;
        }
    }

    /// só avança (sem desenhar) — para pular para um instante (fotos); pelos mesmos tiques do voo
    pub fn advance(fl: *Flight, app: *App, dt: f64) void {
        const dm = &(app.dm orelse return);
        var cockpit: Cockpit = .{ .flight = fl, .app = app };
        _ = dm.advance(dt, cockpit.pilot());
    }

    /// quem pilota a cada tique da física: o controle (no manual) e o rastro e a gravação depois do tique
    const Cockpit = struct {
        flight: *Flight,
        app: *App,

        fn pilot(cockpit: *Cockpit) dm_mod.Pilot {
            return .{ .context = cockpit, .command = command, .ticked = ticked };
        }

        /// os comandos do tique: o controle lido agora, com as curvas e a rampa do perfil (no automático o
        /// controle fica parado, mas a rampa acompanha)
        fn command(context: *anyopaque, tick_seconds: f64) ?dm_mod.Commands {
            const cockpit: *Cockpit = @ptrCast(@alignCast(context));
            const app = cockpit.app;
            const cmd = app.channel_state.step(app.effectiveProfile(), app.reader.raw(tick_seconds), tick_seconds);
            const dm = &(app.dm orelse return null);
            if (dm.mode != .manual) return null;
            return .{ .de = cmd.de, .da = cmd.da, .dr = cmd.dr, .thr = cmd.thr };
        }

        /// uma linha de um tique da thread da física: o rastro e a gravação
        fn threadRow(cockpit: *Cockpit, line: *const types.LogRow) void {
            cockpit.flight.recordPoint(line.t, .{ line.n, line.e, -line.h });
            if (cockpit.app.rec) |*recording| recording.addRow(line);
        }

        /// depois de cada tique: o rastro e a linha da gravação (a gravação fica com todos os tiques)
        fn ticked(context: *anyopaque, frame_after: *const dm_mod.Frame, row: ?*const types.LogRow) void {
            const cockpit: *Cockpit = @ptrCast(@alignCast(context));
            cockpit.flight.record(frame_after);
            if (cockpit.app.rec) |*recording| if (row) |line| recording.addRow(line);
        }
    };

    pub fn frame(fl: *Flight, app: *App, dt_in: f64) Next {
        const dm = &(app.dm orelse return .home);
        // o tempo do quadro inteiro vai para a física (`advance` corta o atraso grande); as câmeras e o som usam o
        // mesmo tempo
        const dt = if (std.math.isFinite(dt_in)) @max(dt_in, 0) else 0;
        const prof = app.profile();
        const act = app.reader.actions(prof.buttons);
        if (act.pause) return .{ .open = .pause };
        if (act.restart) {
            fl.restart(app);
            return .stay;
        }
        // no PC a física roda na thread dela (`sim/realtime.zig`): os pedidos vão por mensagem
        const threaded = app.physics.ensure(app.io, dm, &app.channel_state);
        if (act.toggle_mode) {
            if (threaded) app.physics.requestToggleMode() else dm.toggleMode();
        }
        if (act.drop) {
            if (threaded) app.physics.requestDrop() else dm.dropPayload();
        }
        if (act.camera) {
            fl.cam_kind = kinds[(fl.camIndex() + 1) % kinds.len];
        }
        if (act.record) {
            if (app.recording()) app.stopRecording() else app.startRecording();
        }

        // a física em tiques fixos, com os comandos lidos em cada tique; `f` é o estado entre os dois últimos
        var cockpit: Cockpit = .{ .flight = fl, .app = app };
        if (threaded) {
            app.physics.post(.{ .raw = app.reader.raw(dt), .profile = app.effectiveProfile() });
            app.physics.drainRows(&cockpit, Cockpit.threadRow);
            const snapshot = app.physics.latest();
            fl.shown = dm_mod.blend(&snapshot.previous, &snapshot.current, app.physics.fraction(snapshot), dm.tick_seconds);
            fl.behind_at = snapshot.behind_at;
        } else {
            fl.shown = dm.advance(dt, cockpit.pilot()).*;
            fl.behind_at = dm.behind_at;
        }
        const f = &fl.shown;
        app.audio.update(if (f.phase == .landed or f.phase == .crashed) 0 else f.thr, app.settings.volume, dt);
        app.audio.updateWind(f.Va, app.settings.volume);

        var in: cam.Input = .{ .target = f.pos_ned, .heading = f.psi, .zoom = rl.getMouseWheelMove() };
        if (rl.isMouseButtonDown(.left) and !app.reader.touchActive()) { // no toque o dedo é dos manches
            const d = rl.getMouseDelta();
            in.drag = .{ -d.x, d.y };
        }
        const right_free = for ([_]@TypeOf(prof.src_elev){ prof.src_elev, prof.src_ail, prof.src_rud, prof.src_thr }) |sv| {
            if (sv == .rx or sv == .ry) break false;
        } else true;
        if (right_free and rl.isGamepadAvailable(0)) { // analógico direito livre: gira a câmera
            const x = rl.getGamepadAxisMovement(0, .right_x);
            const y = rl.getGamepadAxisMovement(0, .right_y);
            if (@abs(x) > 0.15 or @abs(y) > 0.15) in.drag = .{ -x * 600 * dt, y * 400 * dt };
        }
        fl.cams[fl.camIndex()].update(in, dt);
        fl.wind_t += dt;
        fl.draw(app, f);
        return .stay;
    }

    /// o último quadro, sem avançar (atrás da pausa)
    pub fn drawFrozen(fl: *Flight, app: *App) void {
        if (app.dm == null) return;
        fl.draw(app, &fl.shown);
    }

    fn draw(fl: *Flight, app: *App, f: *const dm_mod.Frame) void {
        const plane = &(app.plane orelse return);
        const W = display.width();
        const H = display.height();
        rl.clearBackground(theme.sky);
        rl.drawRectangleGradientV(0, 0, W, H, theme.sky, theme.sky_low);
        rl.beginMode3D(render.camera3d(fl.cams[fl.camIndex()].view()));
        render.drawField(&fl.fld);
        const env = app.flight_ac.environment;
        for (field.windArrows(f.pos_ned[0], f.pos_ned[1], env.wind_from, env.wind_speed, fl.wind_t, &fl.wind_lines)) |l| rl.drawLine3D(render.toScreen(l.a), render.toScreen(l.b), .{ .r = l.color[0], .g = l.color[1], .b = l.color[2], .a = l.color[3] });
        render.drawTrail(fl.trail[0..fl.n_trail], .{ .r = 230, .g = 40, .b = 40, .a = 220 });
        var payload: ?pose.Rigid = null;
        if (f.payload_ned) |pk| { // a carga solta: mesma proa, na posição dela
            const R = v3.bodyToNed(0, 0, f.psi);
            const r = app.flight_ac.payload;
            payload = .{ .R = R, .t = v3.sub(pk, v3.apply(R, .{ r.x, r.y, r.z })) };
        }
        plane.scene.draw(pose.body(f.pos_ned, f.phi, f.theta, f.psi), f.drive, payload);
        rl.endMode3D();
        display.restoreScale();
        fl.hud(app, f);
    }

    fn hud(fl: *const Flight, app: *App, f: *const dm_mod.Frame) void {
        const ft = &app.fonts;
        const W: f32 = @floatFromInt(display.width());
        const H: f32 = @floatFromInt(display.height());
        const dm = &app.dm.?;
        var buf: [128]u8 = undefined;

        // com toque (celular): painel e minimapa menores, os manches no lugar do painel de comandos e
        // das dicas de teclas, e o modo e o LAPES viram botões
        const touched = app.reader.touchActive();
        const feats = if (app.plane) |p| p.feats else @import("aircraft").features.Features{};
        const can_drop = feats.payload and dm.hasPayload() and f.payload_ned == null;

        // canto superior esquerdo: quem pilota, etapa, t, V, h
        const manual = f.mode == .manual;
        const legs = app.flight_ac.mission.legs;
        const stage: []const u8 = if (f.phase == .ground_run) "na pista" else if (manual) "voo livre" else if (f.seg < legs.len) legs[f.seg].name else "rolagem";
        // a física descartou atraso há pouco (a máquina não deu conta dos tiques): avisa no lugar da fase
        const late = if (fl.behind_at) |at| f.t - at < late_notice_seconds else false;
        const phase_text: struct { [:0]const u8, rl.Color } = switch (f.phase) {
            .ground_run => .{ "na pista", theme.muted },
            .flying => .{ "voando", theme.ok },
            .landed => .{ "pousou e parou", theme.ok },
            .crashed => .{ "caiu — recomece", theme.danger },
            .timeout => .{ "tempo máximo", theme.muted },
        };
        const ph: struct { [:0]const u8, rl.Color } = if (late) .{ "simulação atrasada", theme.danger } else .{ phase_text[0], phase_text[1] };
        if (touched) {
            rl.drawRectangleRounded(.{ .x = 8, .y = 8, .width = 236, .height = 74 }, 0.12, 6, theme.panel_glass);
            ft.draw(std.fmt.bufPrintZ(&buf, "{s} · {s} · t = {d:.0} s", .{ if (manual) "manual" else "automático", stage, f.t }) catch "", 16, 14, 15, theme.text);
            ft.draw(std.fmt.bufPrintZ(&buf, "V = {d:.1} m/s   h = {d:.1} m", .{ f.Va, -f.pos_ned[2] }) catch "", 16, 36, 15, theme.text);
            ft.draw(ph[0], 16, 58, 15, ph[1]);
        }

        if (touched) {
            var shown = std.EnumSet(touch.Button).initFull();
            if (!can_drop) shown.remove(.drop);
            touch_view.draw(ft, app.reader.touch_state, shown);
        }

        // canto inferior esquerdo, um painel só: o horizonte artificial, quem pilota e o estado do voo, e o que vai
        // para as superfícies
        const ap = &dm.inst.p.ap;
        const pr = app.effectiveProfile();
        const de_max = if (manual) pr.de_max else ap.de_max;
        const da_max = if (manual) pr.da_max else ap.da_max;
        const dr_max = if (manual) pr.dr_max else ap.dr_max;
        if (!touched) {
            const panel: rl.Rectangle = .{ .x = 12, .y = H - 12 - hud_panel_height, .width = hud_panel_width, .height = hud_panel_height };
            rl.drawRectangleRounded(panel, 0.08, 6, theme.panel_glass);
            const dial = panel.height - 20;
            attitude.draw(.{ .x = panel.x + 10, .y = panel.y + 10, .width = dial, .height = dial }, f.phi, f.theta);
            // quem pilota e o estado
            const info_x = panel.x + 10 + dial + 14;
            const badge: rl.Rectangle = .{ .x = info_x, .y = panel.y + 12, .width = if (manual) 96 else 150, .height = 26 };
            rl.drawRectangleRounded(badge, 0.5, 6, if (manual) theme.accent else theme.title);
            ft.draw(if (manual) "MANUAL" else "AUTOMÁTICO", badge.x + 10, badge.y + 4, 16, .white);
            _ = glyphs.hints(ft, badge.x + badge.width + 8, badge.y + 2, &.{.{ .btn = glyphs.fromPad(app.profile().buttons.mode), .key = "M", .label = "trocar" }}, theme.muted);
            ft.draw(std.fmt.bufPrintZ(&buf, "{s} · t = {d:.1} s", .{ stage, f.t }) catch "", info_x, panel.y + 48, 16, theme.text);
            ft.draw(std.fmt.bufPrintZ(&buf, "V = {d:.1} m/s", .{f.Va}) catch "", info_x, panel.y + 72, 16, theme.text);
            ft.draw(std.fmt.bufPrintZ(&buf, "h = {d:.1} m", .{-f.pos_ned[2]}) catch "", info_x + 124, panel.y + 72, 16, theme.text);
            ft.draw(std.fmt.bufPrintZ(&buf, "α = {d:.1}°", .{std.math.radiansToDegrees(f.alpha)}) catch "", info_x, panel.y + 96, 16, theme.text);
            ft.draw(std.fmt.bufPrintZ(&buf, "n = {d:.2}", .{f.nz}) catch "", info_x + 124, panel.y + 96, 16, theme.text);
            ft.draw(ph[0], info_x, panel.y + 124, 16, ph[1]);
            // os comandos
            const bars_x = info_x + hud_info_width;
            var y = panel.y + 18;
            if (feats.has(.elevator)) {
                theme.commandBar(ft, "profundor", f.drive.de, de_max, true, bars_x, y, hud_bars_width);
                y += 32;
            }
            if (feats.has(.aileron)) {
                theme.commandBar(ft, "aileron", f.drive.da, da_max, true, bars_x, y, hud_bars_width);
                y += 32;
            }
            if (feats.has(.rudder)) {
                theme.commandBar(ft, "leme", f.drive.dr, dr_max, true, bars_x, y, hud_bars_width);
                y += 32;
            }
            if (feats.has(.throttle)) theme.commandBar(ft, "motor", f.thr, 1, false, bars_x, y, hud_bars_width);
        }

        // canto superior direito: minimapa
        const ms: f32 = if (touched) @min(W, H) * 0.2 else @min(240, @min(W, H) * 0.32);
        const env = app.flight_ac.environment;
        minimap.draw(ft, .{ .x = W - ms - 14, .y = 14, .width = ms, .height = ms }, .{ .fld = &fl.fld, .trail = fl.trail[0..fl.n_trail], .pos = f.pos_ned, .psi = f.psi, .payload = f.payload_ned, .wind_from_deg = env.wind_from, .wind_speed = env.wind_speed });

        // gravação, LAPES e recados
        var ry = 14 + ms + 12;
        if (app.rec) |r| {
            const blink = @mod(app.time, 1.0) < 0.6;
            if (blink) rl.drawCircleV(.{ .x = W - ms, .y = ry + 10 }, 7, theme.danger);
            const dur = r.t_last - (r.t0 orelse r.t_last);
            ft.draw(std.fmt.bufPrintZ(&buf, "gravando {d:.0} s{s}", .{ dur, if (r.video == null and !app.browser_video) " (só dados)" else "" }) catch "", W - ms + 14, ry, 17, theme.danger);
            ry += 26;
        }
        if (can_drop and !touched) {
            _ = glyphs.hints(ft, W - ms - 14, ry, &.{.{ .btn = glyphs.fromPad(app.profile().buttons.drop), .key = "L", .label = "soltar o LAPES" }}, theme.text);
            ry += 22;
        }
        if (app.message()) |msg| {
            const s = std.fmt.bufPrintZ(&buf, "{s}", .{msg[0..@min(msg.len, 120)]}) catch "";
            ft.draw(s, W - ft.width(s, 15) - 16, H - 52, 15, theme.text);
        }
        // dicas: os botões configurados (símbolo do controle, ou a tecla)
        const b = app.profile().buttons;
        var items: [ch.Action.all.len]glyphs.Hint = undefined;
        for (ch.Action.all, 0..) |a, i| items[i] = .{ .btn = glyphs.fromPad(b.get(a)), .key = a.key(), .label = short(a) };
        // à direita do painel; numa janela estreita, sobem para cima dele
        const hints_width = glyphs.hintsWidth(ft, &items);
        const beside = W - hints_width - 4 >= 12 + hud_panel_width + 12;
        if (!touched) _ = glyphs.hints(ft, if (beside) W - hints_width - 4 else 12, if (beside) H - 34 else H - 12 - hud_panel_height - 30, &items, theme.text);
    }
};
