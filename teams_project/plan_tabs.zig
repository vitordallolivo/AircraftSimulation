//! As abas Cronograma, Otimização e Equipe do painel do projeto. Só desenham o que `team_plan` leu e devolvem o que a
//! pessoa pediu (`Request`); quem pergunta, grava e versiona é a tela dos Projetos.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const plot = ui_kit.plot;
const dialogs = ui_kit.dialogs;
const date_picker = ui_kit.date_picker;
const aircraft_model = @import("aircraft");
const delivery = aircraft_model.delivery;
const team_plan = @import("team_plan.zig");

/// o que a pessoa pediu numa das três abas
pub const Request = union(enum) {
    none,
    new_task,
    finish_task: usize,
    new_meeting,
    /// marcar reunião no dia escolhido no calendário da Equipe
    meeting_on: i64,
    /// guardar neste PC o e-mail da pessoa (índice em `team.membros`)
    member_email: usize,
    google_login,
    /// tira a conta do Google deste PC
    google_logout,
    new_deadline,
    invite,
    group_email,
    calendar: usize,
    take_run: usize,
    pick_run: usize,
};

/// o que as três abas leram do projeto
pub const State = struct {
    schedule: team_plan.Schedule = .{},
    team: team_plan.Team = .{},
    /// as linhas de `.aircraftsim/assinantes` (quem já tem a chave aprovada)
    signers: []const u8 = "",
    runs: []const team_plan.Run = &.{},
    runs_loaded: bool = false,
    selected_run: usize = 0,
    schedule_scroll: f32 = 0,
    /// o calendário das reuniões na aba Equipe e o dia escolhido nele
    team_calendar: date_picker.Calendar = .{},
    team_day: ?i64 = null,
    /// os e-mails da equipe neste PC (nunca no repositório) e a conta do Google daqui
    contacts: team_plan.Contacts = .{},
    google_email: []const u8 = "",
    /// há aplicativo do Google configurado (sem ele, o botão abre a página de criar evento)
    google_ready: bool = false,
};

/// os dias que têm reunião ou prazo (para marcar no calendário); devolve quantos couberam em `out`
pub fn markedDays(schedule: *const team_plan.Schedule, out: []i64) usize {
    var count: usize = 0;
    for (schedule.reunioes) |meeting| if (team_plan.dayOf(meeting.quando)) |day| if (count < out.len) {
        out[count] = day;
        count += 1;
    };
    for (schedule.prazos) |deadline| if (team_plan.dayOf(deadline.data)) |day| if (count < out.len) {
        out[count] = day;
        count += 1;
    };
    return count;
}

/// "seg, 22/12/2026 · 14:00" de `AAAA-MM-DD HH:MM`
fn meetingWhen(buffer: []u8, when: []const u8) []const u8 {
    const day = team_plan.dayOf(when) orelse return when;
    var date_text: [16]u8 = undefined;
    const time = if (when.len >= 16) when[11..16] else "";
    return std.fmt.bufPrint(buffer, "{s}, {s}{s}{s}", .{ date_picker.weekday_names[date_picker.weekday(day)], date_picker.brazilian(&date_text, day), if (time.len > 0) " · " else "", time }) catch when;
}

/// a cor de cada área no Gantt (a mesma ordem de `delivery.Area`)
fn areaColor(index: usize) rl.Color {
    const index_in = index % theme.colors.plot.len;
    return theme.colors.plot[index_in];
}

fn areaIndex(name: []const u8) usize {
    for (std.enums.values(delivery.Area), 0..) |area, index| {
        if (std.ascii.eqlIgnoreCase(area.label(), name) or std.ascii.eqlIgnoreCase(@tagName(area), name)) return index;
    }
    return std.enums.values(delivery.Area).len;
}

/// o dia de hoje (dias desde 1970), pelo relógio do sistema
pub fn today(io: std.Io) i64 {
    const seconds = @divFloor(std.Io.Clock.real.now(io).toNanoseconds(), std.time.ns_per_s);
    return @intCast(@divFloor(seconds, 86400));
}

// ------------------------------------------------------------------ cronograma

/// o Gantt: uma linha por tarefa (agrupadas por área), o planejado claro, o feito cheio, o atraso em vermelho até
/// hoje, ◆ nas entregas, as reuniões tracejadas e os prazos cheios
pub fn drawSchedule(ui: *widgets.Ui, area: rl.Rectangle, state: *State, deliveries: []const delivery.Delivery, day_now: i64) Request {
    var request: Request = .none;
    const inner = widgets.card(ui, area, "Cronograma");
    const buttons = [_]struct { caption: [:0]const u8, request: Request }{
        .{ .caption = "Nova tarefa", .request = .new_task },
        .{ .caption = "Marcar reunião", .request = .new_meeting },
        .{ .caption = "Novo prazo", .request = .new_deadline },
    };
    var button_x = area.x + area.width - 12;
    for (buttons) |item| {
        const button_width = theme.textWidth(ui.fonts.regular, item.caption, 14) + 26;
        button_x -= button_width;
        if (dialogs.button(ui, .{ .x = button_x, .y = area.y + 6, .width = button_width, .height = 26 }, item.caption)) request = item.request;
        button_x -= 8;
    }
    const tasks = state.schedule.tarefas;
    // o intervalo de datas: tudo o que existe e mais uma semana depois de hoje
    var first: i64 = day_now - 7;
    var last: i64 = day_now + 14;
    for (tasks) |task| {
        if (team_plan.dayOf(task.inicio)) |day| first = @min(first, day);
        if (team_plan.dayOf(task.fim)) |day| last = @max(last, day + 1);
    }
    for (state.schedule.reunioes) |meeting| if (team_plan.dayOf(meeting.quando)) |day| {
        first = @min(first, day);
        last = @max(last, day + 1);
    };
    for (state.schedule.prazos) |deadline| if (team_plan.dayOf(deadline.data)) |day| {
        first = @min(first, day);
        last = @max(last, day + 1);
    };
    if (tasks.len > 0) for (deliveries) |item| if (team_plan.dayOf(item.quando)) |day| {
        first = @min(first, day);
    };
    const label_width: f32 = 250;
    const chart: rl.Rectangle = .{ .x = inner.x + label_width, .y = inner.y + 30, .width = inner.width - label_width - 8, .height = inner.height - 60 };
    const span: f32 = @floatFromInt(@max(1, last - first));
    const xOf = struct {
        fn at(rect: rl.Rectangle, start: i64, days: f32, day: i64) f32 {
            return rect.x + rect.width * @as(f32, @floatFromInt(day - start)) / days;
        }
    }.at;
    // a régua das semanas
    var tick = first;
    var date_buffer: [16]u8 = undefined;
    while (tick <= last) : (tick += 7) {
        const x = xOf(chart, first, span, tick);
        rl.drawLineV(.{ .x = x, .y = chart.y }, .{ .x = x, .y = chart.y + chart.height }, theme.colors.grid);
        const date = team_plan.dateOf(&date_buffer, tick);
        var label: [8:0]u8 = undefined;
        theme.text(ui.fonts.mono, widgets.format(&label, "{s}/{s}", .{ date[8..10], date[5..7] }), x - 16, chart.y + chart.height + 8, 12, theme.colors.muted);
    }
    if (tasks.len == 0) theme.text(ui.fonts.regular, "sem tarefas", inner.x + 6, inner.y + 36, 15, theme.colors.muted);
    // as tarefas, em ordem de área
    const row_height: f32 = 32;
    var order_buffer: [256]usize = undefined;
    const count = @min(tasks.len, order_buffer.len);
    const order = order_buffer[0..count];
    for (order, 0..) |*slot, index| slot.* = index;
    std.mem.sort(usize, order, tasks, struct {
        fn before(all: []const team_plan.Task, left: usize, right: usize) bool {
            const left_area = areaIndex(all[left].area);
            const right_area = areaIndex(all[right].area);
            if (left_area != right_area) return left_area < right_area;
            return std.mem.order(u8, all[left].inicio, all[right].inicio) == .lt;
        }
    }.before);
    if (ui.hovering(chart) or ui.hovering(.{ .x = inner.x, .y = chart.y, .width = label_width, .height = chart.height }))
        state.schedule_scroll = std.math.clamp(state.schedule_scroll - ui.wheel * 30, 0, @max(0, row_height * @as(f32, @floatFromInt(count)) - chart.height + 10));
    ui.pushClip(.{ .x = inner.x, .y = chart.y, .width = inner.width, .height = chart.height });
    var y = chart.y + 6 - state.schedule_scroll;
    var previous_area: ?usize = null;
    var first_row_of_area: [8]?f32 = @splat(null);
    for (order) |index| {
        const task = tasks[index];
        const area_index = areaIndex(task.area);
        const color = areaColor(area_index);
        if (previous_area != area_index) {
            if (previous_area != null) y += 6;
            previous_area = area_index;
            if (area_index < first_row_of_area.len and first_row_of_area[area_index] == null) first_row_of_area[area_index] = y;
        }
        var cell: [160:0]u8 = undefined;
        rl.drawRectangleRec(.{ .x = inner.x + 4, .y = y + 4, .width = 4, .height = row_height - 8 }, color);
        theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{task.nome}), inner.x + 16, y + 2, 14, theme.colors.ink);
        theme.text(ui.fonts.regular, widgets.format(&cell, "{s} · {s}", .{ task.area, task.pessoa }), inner.x + 16, y + 17, 12, theme.colors.muted);
        const start = team_plan.dayOf(task.inicio) orelse day_now;
        const end = (team_plan.dayOf(task.fim) orelse start) + 1;
        const bar: rl.Rectangle = .{ .x = xOf(chart, first, span, start), .y = y + 7, .width = @max(3, xOf(chart, first, span, end) - xOf(chart, first, span, start)), .height = row_height - 14 };
        widgets.rounded(bar, 4, theme.withAlpha(color, 0.3));
        widgets.roundedLines(bar, 4, color);
        switch (team_plan.taskState(task, day_now)) {
            .feita => {
                const done = (team_plan.dayOf(task.feito) orelse end - 1) + 1;
                widgets.rounded(.{ .x = bar.x, .y = bar.y, .width = @max(3, xOf(chart, first, span, done) - bar.x), .height = bar.height }, 4, color);
            },
            .atrasada => {
                const late_end = xOf(chart, first, span, day_now + 1);
                widgets.rounded(.{ .x = bar.x + bar.width, .y = bar.y + 3, .width = @max(2, late_end - bar.x - bar.width), .height = bar.height - 6 }, 3, theme.colors.failure);
            },
            .em_dia => {},
        }
        const row_rect: rl.Rectangle = .{ .x = inner.x, .y = y, .width = inner.width, .height = row_height };
        if (task.feito.len == 0 and ui.hovering(row_rect) and rl.isMouseButtonPressed(.right)) request = .{ .finish_task = index };
        y += row_height;
    }
    // ◆ as entregas assinadas, na primeira linha da área
    for (deliveries) |item| {
        const area_value = item.areaOf() orelse continue;
        const row_y = first_row_of_area[@intFromEnum(area_value)] orelse continue;
        const day = team_plan.dayOf(item.quando) orelse continue;
        const center: rl.Vector2 = .{ .x = xOf(chart, first, span, day), .y = row_y + row_height / 2 };
        const size: f32 = 7;
        rl.drawTriangle(.{ .x = center.x, .y = center.y - size }, .{ .x = center.x - size, .y = center.y }, .{ .x = center.x + size, .y = center.y }, theme.colors.ink);
        rl.drawTriangle(.{ .x = center.x - size, .y = center.y }, .{ .x = center.x, .y = center.y + size }, .{ .x = center.x + size, .y = center.y }, theme.colors.ink);
    }
    ui.popClip();
    // as reuniões (tracejadas), os prazos (cheios) e hoje
    for (state.schedule.reunioes) |meeting| if (team_plan.dayOf(meeting.quando)) |day| {
        const x = xOf(chart, first, span, day) + 0.5;
        var dash = chart.y;
        while (dash < chart.y + chart.height) : (dash += 8) rl.drawLineV(.{ .x = x, .y = dash }, .{ .x = x, .y = @min(dash + 4, chart.y + chart.height) }, theme.colors.accent);
        var cell: [120:0]u8 = undefined;
        theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{meeting.titulo}), x + 4, chart.y - 18, 12, theme.colors.accent);
    };
    for (state.schedule.prazos) |deadline| if (team_plan.dayOf(deadline.data)) |day| {
        const x = xOf(chart, first, span, day);
        rl.drawLineEx(.{ .x = x, .y = chart.y }, .{ .x = x, .y = chart.y + chart.height }, 2, theme.colors.failure);
        var cell: [120:0]u8 = undefined;
        theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{deadline.nome}), x + 4, chart.y - 18, 12, theme.colors.failure);
    };
    const now_x = xOf(chart, first, span, day_now);
    rl.drawLineEx(.{ .x = now_x, .y = chart.y }, .{ .x = now_x, .y = chart.y + chart.height }, 1.5, theme.colors.warning);
    theme.text(ui.fonts.mono, "hoje", now_x + 3, chart.y + chart.height - 16, 11, theme.colors.warning);
    return request;
}

// ------------------------------------------------------------------ otimização

/// as rodadas do aeroopt: a lista à esquerda, a convergência e a nuvem nota × massa vazia da escolhida à direita,
/// com o melhor avião e o "Levar como variante"
pub fn drawOptimization(ui: *widgets.Ui, area: rl.Rectangle, state: *State, memory: std.mem.Allocator) Request {
    var request: Request = .none;
    const list_width = @min(420, area.width * 0.34);
    const list_card: rl.Rectangle = .{ .x = area.x, .y = area.y, .width = list_width, .height = area.height };
    const list = widgets.card(ui, list_card, "Rodadas");
    if (state.runs.len == 0) {
        theme.text(ui.fonts.regular, "sem rodadas do aeroopt", list.x + 6, list.y + 6, 15, theme.colors.muted);
        return .none;
    }
    var y = list.y + 2;
    for (state.runs, 0..) |run, index| {
        if (y + 48 > list.y + list.height) break;
        const row: rl.Rectangle = .{ .x = list.x, .y = y, .width = list.width, .height = 46 };
        if (index == state.selected_run) widgets.rounded(row, 6, theme.colors.selected) else if (ui.hovering(row)) widgets.rounded(row, 6, theme.colors.hover);
        var cell: [200:0]u8 = undefined;
        theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{run.problem}), row.x + 10, row.y + 6, 15, theme.colors.ink);
        const best_score = if (run.best) |best| run.scores[best] else std.math.nan(f64);
        theme.text(ui.fonts.regular, widgets.format(&cell, "{s} · {d} aviões · melhor {d:.1}", .{ run.date, run.scores.len, best_score }), row.x + 10, row.y + 25, 12, theme.colors.muted);
        if (ui.clickedIn(row)) request = .{ .pick_run = index };
        y += 50;
    }
    const run = state.runs[@min(state.selected_run, state.runs.len - 1)];
    const right_x = area.x + list_width + 14;
    const right_width = area.width - list_width - 14;
    const top_height = (area.height - 14) * 0.45;
    const curve = team_plan.convergence(memory, run) catch return request;
    plot.lines(ui, .{ .x = right_x, .y = area.y, .width = right_width, .height = top_height }, .{ .title = "Convergência", .x_label = "geração", .y_label = "melhor nota" }, &.{
        .{ .name = "melhor nota", .xs = curve.xs, .ys = curve.ys, .marker_line = true },
    });
    const cloud_rect: rl.Rectangle = .{ .x = right_x, .y = area.y + top_height + 14, .width = right_width, .height = area.height - top_height - 14 };
    plot.cloud(ui, cloud_rect, .{ .title = "Nota e massa vazia", .x_label = "massa vazia (kg)", .y_label = "nota" }, .{
        .xs = run.empty_mass,
        .ys = run.scores,
        .values = run.generations,
        .value_name = "geração",
        .highlight = run.best,
    });
    if (run.best) |best| {
        var cell: [120:0]u8 = undefined;
        const caption = widgets.format(&cell, "Levar o nº {d} como variante", .{run.numbers[best]});
        const button_width = theme.textWidth(ui.fonts.regular, caption, 14) + 26;
        if (dialogs.button(ui, .{ .x = cloud_rect.x + cloud_rect.width - button_width - 70, .y = cloud_rect.y + 6, .width = button_width, .height = 26 }, caption)) request = .{ .take_run = state.selected_run };
    }
    return request;
}

// ------------------------------------------------------------------ equipe

/// a chave do membro está em `.aircraftsim/assinantes`? (procura o nome, o GitHub ou o e-mail como principal)
pub fn hasKey(signers: []const u8, member: team_plan.Member) bool {
    var lines = std.mem.splitScalar(u8, signers, '\n');
    while (lines.next()) |line| {
        const principal_end = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
        const principal = line[0..principal_end];
        if (principal.len == 0 or line[0] == '#') continue;
        for ([_][]const u8{ member.nome, member.github, member.email }) |name| {
            if (name.len > 0 and std.ascii.eqlIgnoreCase(principal, name)) return true;
        }
    }
    return false;
}

/// a equipe em cartões (nome, GitHub, papel, áreas e se a chave já foi aprovada) e, do lado, o calendário das
/// reuniões: um clique num dia mostra as reuniões dele e "Marcar reunião" já vem nesse dia
pub fn drawTeam(ui: *widgets.Ui, area: rl.Rectangle, state: *State, day_now: i64, owner: bool) Request {
    var request: Request = .none;
    const left_width = area.width * 0.6;
    const members_card: rl.Rectangle = .{ .x = area.x, .y = area.y, .width = left_width, .height = area.height };
    const inner = widgets.card(ui, members_card, "Membros");
    if (lockedButton(ui, .{ .x = members_card.x + members_card.width - 112, .y = members_card.y + 6, .width = 100, .height = 26 }, "Convidar…", owner, theme.colors.accent)) request = .invite;
    if (state.team.membros.len == 0) theme.text(ui.fonts.regular, "ninguém ainda: \"Convidar…\" põe a primeira pessoa", inner.x + 6, inner.y + 10, 15, theme.colors.muted);
    const tile_width: f32 = @max(240, (inner.width - 12) / @max(1, @floor((inner.width - 12) / 260)));
    const per_row: usize = @intFromFloat(@max(1, @floor((inner.width - 12) / tile_width)));
    for (state.team.membros, 0..) |member, index| {
        const column: f32 = @floatFromInt(index % per_row);
        const row: f32 = @floatFromInt(index / per_row);
        const tile: rl.Rectangle = .{ .x = inner.x + 4 + column * tile_width, .y = inner.y + 6 + row * 108, .width = tile_width - 10, .height = 98 };
        if (tile.y + tile.height > inner.y + inner.height - 40) break;
        widgets.rounded(tile, 8, theme.colors.field);
        widgets.roundedLines(tile, 8, theme.colors.line);
        // a bolinha com a inicial, na cor da primeira área
        const color = if (member.areas.len > 0) areaColor(areaIndex(member.areas[0])) else theme.colors.muted;
        const center: rl.Vector2 = .{ .x = tile.x + 30, .y = tile.y + 30 };
        rl.drawCircleV(center, 18, color);
        var initial: [8:0]u8 = undefined;
        const first_length = if (member.nome.len > 0) (std.unicode.utf8ByteSequenceLength(member.nome[0]) catch 1) else 0;
        const initial_text = widgets.format(&initial, "{s}", .{member.nome[0..@min(first_length, member.nome.len)]});
        const initial_width = theme.textWidth(ui.fonts.bold, initial_text, 18);
        theme.text(ui.fonts.bold, initial_text, center.x - initial_width / 2, center.y - 11, 18, theme.colors.on_accent);
        var cell: [200:0]u8 = undefined;
        var fitted: [200]u8 = undefined;
        const text_left = tile.x + 58;
        const text_room = tile.x + tile.width - text_left - 8;
        theme.text(ui.fonts.bold, widgets.fitted(ui.fonts.bold, member.nome, 15, text_room, &fitted), text_left, tile.y + 10, 15, theme.colors.ink);
        const second = if (member.github.len > 0)
            widgets.format(&cell, "@{s}{s}{s}", .{ member.github, if (member.papel.len > 0) " · " else "", member.papel })
        else
            widgets.format(&cell, "{s}", .{member.papel});
        theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, second, 13, text_room, &fitted), text_left, tile.y + 30, 13, theme.colors.muted);
        // as áreas em bolinhas coloridas com o nome
        var area_x = tile.x + 12;
        for (member.areas) |name| {
            const name_text = widgets.format(&cell, "{s}", .{name});
            const name_width = theme.textWidth(ui.fonts.regular, name_text, 12);
            if (area_x + name_width + 14 > tile.x + tile.width - 100) break;
            rl.drawCircleV(.{ .x = area_x + 4, .y = tile.y + 76 }, 4, areaColor(areaIndex(name)));
            theme.text(ui.fonts.regular, name_text, area_x + 11, tile.y + 69, 12, theme.colors.ink);
            area_x += name_width + 22;
        }
        const email = team_plan.emailOf(state.contacts, state.team, member.nome);
        const email_rect: rl.Rectangle = .{ .x = text_left, .y = tile.y + 44, .width = text_room, .height = 14 };
        const email_caption = if (email.len > 0) widgets.format(&cell, "{s}", .{email}) else widgets.format(&cell, "pôr o e-mail (só neste PC)", .{});
        theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, email_caption, 12, text_room, &fitted), text_left, tile.y + 44, 12, if (email.len > 0) theme.colors.muted else theme.colors.accent);
        if (ui.hovering(email_rect)) rl.setMouseCursor(.pointing_hand);
        if (ui.clickedIn(email_rect)) request = .{ .member_email = index };
        const approved = hasKey(state.signers, member);
        const pill_caption: [:0]const u8 = if (approved) "chave aprovada" else "sem chave";
        const pill_width = theme.textWidth(ui.fonts.regular, pill_caption, 12) + 16;
        const pill: rl.Rectangle = .{ .x = tile.x + tile.width - pill_width - 8, .y = tile.y + 66, .width = pill_width, .height = 22 };
        widgets.roundedLines(pill, 11, if (approved) theme.colors.ok else theme.colors.warning);
        theme.text(ui.fonts.regular, pill_caption, pill.x + 8, pill.y + 4, 12, if (approved) theme.colors.ok else theme.colors.warning);
    }
    // o grupo de e-mail
    const group_y = inner.y + inner.height - 30;
    var group_cell: [200:0]u8 = undefined;
    const group = if (state.contacts.grupo_email.len > 0) state.contacts.grupo_email else if (state.team.grupo_email.len > 0) state.team.grupo_email else "—";
    theme.text(ui.fonts.regular, widgets.format(&group_cell, "grupo de e-mail (só neste PC): {s}", .{group}), inner.x + 6, group_y + 6, 14, theme.colors.ink);
    if (dialogs.button(ui, .{ .x = inner.x + inner.width - 110, .y = group_y, .width = 104, .height = 26 }, "Trocar…")) request = .group_email;

    // as reuniões: o calendário e a lista do dia escolhido (ou as próximas)
    const meetings_card: rl.Rectangle = .{ .x = area.x + left_width + 14, .y = area.y, .width = area.width - left_width - 14, .height = area.height };
    const meetings = widgets.card(ui, meetings_card, "Reuniões");
    if (dialogs.button(ui, .{ .x = meetings_card.x + meetings_card.width - 142, .y = meetings_card.y + 6, .width = 130, .height = 26 }, "Marcar reunião"))
        request = if (state.team_day) |day| .{ .meeting_on = day } else .new_meeting;
    if (state.google_email.len > 0) {
        var account_cell: [160:0]u8 = undefined;
        var account_fitted: [160]u8 = undefined;
        const account_text = widgets.format(&account_cell, "Google: {s}", .{state.google_email});
        const room = meetings_card.width - 142 - 140 - 130;
        const text_width = @min(theme.textWidth(ui.fonts.regular, account_text, 13), room);
        theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, account_text, 13, room, &account_fitted), meetings_card.x + meetings_card.width - 282 - text_width, meetings_card.y + 12, 13, theme.colors.muted);
        if (dialogs.button(ui, .{ .x = meetings_card.x + meetings_card.width - 272, .y = meetings_card.y + 6, .width = 120, .height = 26 }, "Sair do Google")) request = .google_logout;
    } else if (state.google_ready) {
        if (dialogs.button(ui, .{ .x = meetings_card.x + meetings_card.width - 290, .y = meetings_card.y + 6, .width = 140, .height = 26 }, "Entrar no Google…")) request = .google_login;
    }
    var marked: [64]i64 = undefined;
    const marked_count = markedDays(&state.schedule, &marked);
    const calendar_rect: rl.Rectangle = .{ .x = meetings.x + 6, .y = meetings.y + 4, .width = @min(meetings.width - 12, 320), .height = 0 };
    if (state.team_calendar.draw(ui, calendar_rect, day_now, state.team_day, null, marked[0..marked_count])) |day| {
        state.team_day = if (state.team_day != null and state.team_day.? == day) null else day;
    }
    var meeting_y = calendar_rect.y + date_picker.Calendar.height(calendar_rect.width) + 10;
    var heading: [80:0]u8 = undefined;
    var date_text: [16]u8 = undefined;
    const heading_text = if (state.team_day) |day| widgets.format(&heading, "em {s}", .{date_picker.brazilian(&date_text, day)}) else "próximas";
    theme.text(ui.fonts.bold, heading_text, meetings.x + 6, meeting_y, 14, theme.colors.label);
    meeting_y += 24;
    var shown: usize = 0;
    for (state.schedule.reunioes, 0..) |meeting, index| {
        const day = team_plan.dayOf(meeting.quando) orelse continue;
        if (state.team_day) |chosen| {
            if (day != chosen) continue;
        } else if (day < day_now) continue;
        if (meeting_y + 48 > meetings.y + meetings.height) break;
        var cell: [200:0]u8 = undefined;
        var when: [80]u8 = undefined;
        theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{meeting.titulo}), meetings.x + 6, meeting_y + 4, 15, theme.colors.ink);
        theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{meetingWhen(&when, meeting.quando)}), meetings.x + 6, meeting_y + 24, 13, theme.colors.muted);
        const action: [:0]const u8 = if (meeting.meet.len > 0) "Abrir o Meet" else if (state.google_email.len > 0) "Criar na agenda" else "Google Agenda";
        if (dialogs.button(ui, .{ .x = meetings.x + meetings.width - 140, .y = meeting_y + 6, .width = 134, .height = 26 }, action)) request = .{ .calendar = index };
        meeting_y += 52;
        shown += 1;
    }
    if (shown == 0) theme.text(ui.fonts.regular, if (state.team_day != null) "nenhuma reunião nesse dia" else "nenhuma marcada", meetings.x + 6, meeting_y + 2, 14, theme.colors.muted);
    return request;
}

/// o endereço do Google Agenda que abre a reunião `meeting` já preenchida (uma hora, convidando `guests`), sem login
/// nem chave nossa: é a página "criar evento" do próprio Google com os campos na URL
pub fn calendarUrl(memory: std.mem.Allocator, meeting: team_plan.Meeting, guests: []const []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    const writer = &out.writer;
    try writer.writeAll("https://calendar.google.com/calendar/render?action=TEMPLATE&text=");
    try percent(writer, meeting.titulo);
    const day = team_plan.dayOf(meeting.quando);
    if (day) |start_day| {
        var date_buffer: [16]u8 = undefined;
        const date = team_plan.dateOf(&date_buffer, start_day);
        const hour = if (meeting.quando.len >= 16) std.fmt.parseInt(u32, meeting.quando[11..13], 10) catch 19 else 19;
        const minute = if (meeting.quando.len >= 16) std.fmt.parseInt(u32, meeting.quando[14..16], 10) catch 0 else 0;
        try writer.print("&dates={s}{s}{s}T{d:0>2}{d:0>2}00/{s}{s}{s}T{d:0>2}{d:0>2}00", .{ date[0..4], date[5..7], date[8..10], hour, minute, date[0..4], date[5..7], date[8..10], @min(hour + 1, 23), minute });
    }
    if (guests.len > 0) {
        try writer.writeAll("&add=");
        for (guests, 0..) |guest, index| {
            if (index > 0) try writer.writeAll("%2C");
            try percent(writer, guest);
        }
    }
    return out.written();
}

fn percent(writer: *std.Io.Writer, text: []const u8) !void {
    for (text) |char| {
        if (std.ascii.isAlphanumeric(char) or char == '-' or char == '_' or char == '.' or char == '~') try writer.writeByte(char) else try writer.print("%{X:0>2}", .{char});
    }
}

/// divide a resposta de um campo em partes (separadas por `·`, `;` ou `|`), sem os espaços das pontas
pub fn parts(memory: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var rest = text;
    while (rest.len > 0) {
        var cut: ?usize = null;
        var width: usize = 1;
        for (0..rest.len) |index| {
            if (rest[index] == ';' or rest[index] == '|') {
                cut = index;
                break;
            }
            if (std.mem.startsWith(u8, rest[index..], "·")) {
                cut = index;
                width = "·".len;
                break;
            }
        }
        const piece = if (cut) |at| rest[0..at] else rest;
        try out.append(memory, std.mem.trim(u8, piece, " \t"));
        rest = if (cut) |at| rest[at + width ..] else "";
    }
    return out.items;
}

test "Google Agenda: o endereço da reunião" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const url = try calendarUrl(arena.allocator(), .{ .titulo = "Revisão asa", .quando = "2026-12-22 19:30" }, &.{"equipe@exemplo.org"});
    try std.testing.expectEqualStrings("https://calendar.google.com/calendar/render?action=TEMPLATE&text=Revis%C3%A3o%20asa&dates=20261222T193000/20261222T203000&add=equipe%40exemplo.org", url);
    const split = try parts(arena.allocator(), "Aerodinâmica · polar ; ana| 2027-01-10");
    try std.testing.expectEqual(@as(usize, 4), split.len);
    try std.testing.expectEqualStrings("polar", split[1]);
}

/// o cadeado das ações só do dono (desenhado: a fonte pode não ter o símbolo)
pub fn drawLock(x: f32, y: f32, color: rl.Color) void {
    rl.drawRing(.{ .x = x + 5, .y = y + 5 }, 2.6, 4.2, 180, 360, 12, color);
    rl.drawRectangleRec(.{ .x = x, .y = y + 5, .width = 10, .height = 8 }, color);
}

/// um botão com o cadeado: só responde para o dono
pub fn lockedButton(ui: *widgets.Ui, rect: rl.Rectangle, caption: [:0]const u8, owner: bool, color: rl.Color) bool {
    const hover = owner and ui.hovering(rect);
    widgets.rounded(rect, 6, if (hover) theme.colors.hover else theme.colors.field);
    widgets.roundedLines(rect, 6, theme.colors.line);
    const ink = if (owner) color else theme.colors.line;
    const width = theme.textWidth(ui.fonts.regular, caption, 14);
    const left = rect.x + (rect.width - width - 16) / 2;
    theme.text(ui.fonts.regular, caption, left, rect.y + (rect.height - 15) / 2, 14, ink);
    drawLock(left + width + 6, rect.y + rect.height / 2 - 7, ink);
    return owner and ui.clickedIn(rect);
}
