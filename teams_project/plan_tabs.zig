//! A aba Otimização do painel do projeto e o que a página do Time usa (os dias marcados, o endereço da agenda).
//! Só desenha o que `team_plan` leu e devolve o que a pessoa pediu (`Request`); quem grava e versiona é a tela dos Projetos.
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
