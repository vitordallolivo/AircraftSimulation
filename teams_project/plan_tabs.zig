//! As abas Cronograma, Otimização e Equipe do painel do projeto. Só desenham o que `team_plan` leu e devolvem o que a
//! pessoa pediu (`Request`); quem pergunta, grava e versiona é a tela dos Projetos.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const plot = ui_kit.plot;
const dialogs = ui_kit.dialogs;
const aircraft_model = @import("aircraft");
const delivery = aircraft_model.delivery;
const team_plan = @import("team_plan.zig");

/// o que a pessoa pediu numa das três abas
pub const Request = union(enum) {
    none,
    new_task,
    finish_task: usize,
    new_meeting,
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
};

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

/// os membros, o grupo de e-mail e as próximas reuniões (cada uma com o botão do Google Agenda)
pub fn drawTeam(ui: *widgets.Ui, area: rl.Rectangle, state: *State, day_now: i64, owner: bool) Request {
    var request: Request = .none;
    const left_width = area.width * 0.62;
    const members_card: rl.Rectangle = .{ .x = area.x, .y = area.y, .width = left_width, .height = area.height };
    const inner = widgets.card(ui, members_card, "Membros");
    if (dialogs.button(ui, .{ .x = members_card.x + members_card.width - 112, .y = members_card.y + 6, .width = 100, .height = 26 }, if (owner) "Convidar…" else "Convidar 🔒") and owner) request = .invite;
    const columns = [_]f32{ 0, 0.2, 0.36, 0.62, 0.84 };
    const headers = [_][:0]const u8{ "nome", "GitHub", "e-mail", "áreas", "chave" };
    for (headers, columns) |caption, fraction| theme.text(ui.fonts.regular, caption, inner.x + 6 + fraction * inner.width, inner.y + 4, 13, theme.colors.muted);
    var y = inner.y + 28;
    if (state.team.membros.len == 0) theme.text(ui.fonts.regular, "sem membros", inner.x + 6, y + 4, 15, theme.colors.muted);
    for (state.team.membros) |member| {
        var cell: [200:0]u8 = undefined;
        theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{member.nome}), inner.x + 6, y + 6, 14, theme.colors.ink);
        theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{member.papel}), inner.x + 6, y + 23, 12, theme.colors.muted);
        theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{member.github}), inner.x + 6 + columns[1] * inner.width, y + 12, 14, theme.colors.ink);
        var fitted: [200]u8 = undefined;
        theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{member.email}), 14, (columns[3] - columns[2]) * inner.width - 10, &fitted), inner.x + 6 + columns[2] * inner.width, y + 12, 14, theme.colors.ink);
        var areas_text: std.Io.Writer = .fixed(cell[0..199]);
        for (member.areas, 0..) |name, index| areas_text.print("{s}{s}", .{ if (index > 0) ", " else "", name }) catch break;
        cell[areas_text.end] = 0;
        theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, cell[0..areas_text.end :0], 13, (columns[4] - columns[3]) * inner.width - 10, &fitted), inner.x + 6 + columns[3] * inner.width, y + 12, 13, theme.colors.ink);
        const approved = hasKey(state.signers, member);
        theme.text(ui.fonts.regular, if (approved) "aprovada" else "sem chave", inner.x + 6 + columns[4] * inner.width, y + 12, 13, if (approved) theme.colors.ok else theme.colors.warning);
        y += 42;
        rl.drawLineV(.{ .x = inner.x, .y = y - 2 }, .{ .x = inner.x + inner.width, .y = y - 2 }, theme.colors.grid);
    }
    // o grupo de e-mail
    const group_y = inner.y + inner.height - 30;
    var group_cell: [200:0]u8 = undefined;
    theme.text(ui.fonts.regular, widgets.format(&group_cell, "grupo de e-mail: {s}", .{if (state.team.grupo_email.len > 0) state.team.grupo_email else "—"}), inner.x + 6, group_y + 6, 14, theme.colors.ink);
    if (dialogs.button(ui, .{ .x = inner.x + inner.width - 110, .y = group_y, .width = 104, .height = 26 }, "Trocar…")) request = .group_email;

    // as próximas reuniões
    const meetings_card: rl.Rectangle = .{ .x = area.x + left_width + 14, .y = area.y, .width = area.width - left_width - 14, .height = area.height };
    const meetings = widgets.card(ui, meetings_card, "Próximas reuniões");
    if (dialogs.button(ui, .{ .x = meetings_card.x + meetings_card.width - 142, .y = meetings_card.y + 6, .width = 130, .height = 26 }, "Marcar reunião")) request = .new_meeting;
    var meeting_y = meetings.y + 4;
    var shown: usize = 0;
    for (state.schedule.reunioes, 0..) |meeting, index| {
        const day = team_plan.dayOf(meeting.quando) orelse continue;
        if (day < day_now) continue;
        var cell: [200:0]u8 = undefined;
        theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{meeting.titulo}), meetings.x + 6, meeting_y + 4, 15, theme.colors.ink);
        theme.text(ui.fonts.mono, widgets.format(&cell, "{s}", .{meeting.quando}), meetings.x + 6, meeting_y + 24, 12, theme.colors.muted);
        if (dialogs.button(ui, .{ .x = meetings.x + meetings.width - 140, .y = meeting_y + 6, .width = 134, .height = 26 }, "Google Agenda")) request = .{ .calendar = index };
        meeting_y += 52;
        shown += 1;
    }
    if (shown == 0) theme.text(ui.fonts.regular, "nenhuma marcada", meetings.x + 6, meeting_y + 4, 15, theme.colors.muted);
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
