//! As abas do Time (Histórias, Cronograma, Equipe, Reuniões) e a Otimização do painel do projeto. Só desenham o que
//! `team_plan` leu e devolvem o que a pessoa pediu (`Request`); quem pergunta, grava e versiona é a tela dos Projetos.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const panes = ui_kit.panes;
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
    /// criar a agenda da equipe no Google (ou compartilhar de novo com os membros)
    team_calendar,
    take_run: usize,
    pick_run: usize,
    new_story,
    new_sprint,
    /// a história `index` foi arrastada para a coluna `state`
    move_story: struct { index: usize, state: team_plan.StoryState },
    /// clique direito na história: sai do quadro
    remove_story: usize,
    /// clique num item: abre a janela de editar (com "Excluir")
    open_story: usize,
    /// clique na sprint já escolhida (ou clique direito): editar ou excluir
    open_sprint: usize,
    open_task: usize,
    /// clique no membro (só capitão): editar ou tirar da equipe
    /// convida de novo o membro e mostra o link do convite
    invite_link: usize,
    open_member: usize,
    open_meeting: usize,
    open_deadline: usize,
};

/// o que as três abas leram do projeto
// as divisas dos painéis (o tamanho fica guardado neste PC)
var pane_runs: panes.Pane = .{ .name = "projetos_rodadas", .size = 380 };
var pane_curve: panes.Pane = .{ .name = "projetos_convergencia", .size = 0.45, .vertical = true };
var pane_calendar: panes.Pane = .{ .name = "projetos_calendario", .size = 420 };
var pane_tasks: panes.Pane = .{ .name = "projetos_tarefas", .size = 250 };

pub const State = struct {
    schedule: team_plan.Schedule = .{},
    team: team_plan.Team = .{},
    /// as áreas do projeto (as dos Papéis, com as subáreas)
    area_names: []const []const u8 = &.{},
    /// as linhas de `.aircraftsim/assinantes` (quem já tem a chave aprovada)
    signers: []const u8 = "",
    /// (só o capitão sabe) as contas do GitHub convidadas que ainda não aceitaram, e as que já têm acesso
    invited: []const []const u8 = &.{},
    accepted: []const []const u8 = &.{},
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
    /// o quadro das histórias, a história sendo arrastada e a sprint escolhida (nula: todas)
    stories: team_plan.Stories = .{},
    dragging_story: ?usize = null,
    sprint_filter: ?usize = null,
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
pub fn areaColor(index: usize) rl.Color {
    const index_in = index % theme.colors.plot.len;
    return theme.colors.plot[index_in];
}

/// a posição da área na lista de cores: as cinco das entregas primeiro, depois as outras do projeto (`names`)
pub fn areaIndex(names: []const []const u8, name: []const u8) usize {
    const kinds = std.enums.values(delivery.Area);
    for (kinds, 0..) |area, index| {
        if (std.ascii.eqlIgnoreCase(area.label(), name) or std.ascii.eqlIgnoreCase(@tagName(area), name)) return index;
    }
    var position = kinds.len;
    for (names) |known| {
        const delivers = for (kinds) |area| {
            if (std.ascii.eqlIgnoreCase(area.label(), known)) break true;
        } else false;
        if (delivers) continue;
        if (std.ascii.eqlIgnoreCase(known, name)) return position;
        position += 1;
    }
    return position;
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
    const sides = pane_tasks.split(ui, inner, 120, 300);
    const label_width = sides.first.width + panes.gap;
    const chart: rl.Rectangle = .{ .x = sides.second.x, .y = inner.y + 30, .width = sides.second.width - 8, .height = inner.height - 60 };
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
    std.mem.sort(usize, order, state, struct {
        fn before(from: *State, left: usize, right: usize) bool {
            const all = from.schedule.tarefas;
            const left_area = areaIndex(from.area_names, all[left].area);
            const right_area = areaIndex(from.area_names, all[right].area);
            if (left_area != right_area) return left_area < right_area;
            return std.mem.order(u8, all[left].inicio, all[right].inicio) == .lt;
        }
    }.before);
    if (ui.hovering(chart) or ui.hovering(.{ .x = inner.x, .y = chart.y, .width = label_width, .height = chart.height }))
        state.schedule_scroll = std.math.clamp(state.schedule_scroll - ui.wheel * 30, 0, @max(0, row_height * @as(f32, @floatFromInt(count)) - chart.height + 10));
    ui.pushClip(.{ .x = inner.x, .y = chart.y, .width = inner.width, .height = chart.height });
    var y = chart.y + 6 - state.schedule_scroll;
    var previous_area: ?usize = null;
    var first_row_of_area: [32]?f32 = @splat(null);
    for (order) |index| {
        const task = tasks[index];
        const area_index = areaIndex(state.area_names, task.area);
        const color = areaColor(area_index);
        if (previous_area != area_index) {
            if (previous_area != null) y += 6;
            previous_area = area_index;
            if (area_index < first_row_of_area.len and first_row_of_area[area_index] == null) first_row_of_area[area_index] = y;
        }
        var cell: [160:0]u8 = undefined;
        var fitted: [160]u8 = undefined;
        rl.drawRectangleRec(.{ .x = inner.x + 4, .y = y + 4, .width = 4, .height = row_height - 8 }, color);
        theme.text(ui.fonts.bold, widgets.fitted(ui.fonts.bold, widgets.format(&cell, "{s}", .{task.nome}), 14, sides.first.width - 16, &fitted), inner.x + 16, y + 2, 14, theme.colors.ink);
        theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s} · {s}", .{ task.area, task.pessoa }), 12, sides.first.width - 16, &fitted), inner.x + 16, y + 17, 12, theme.colors.muted);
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
        if (ui.clickedIn(row_rect)) request = .{ .open_task = index };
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
    // (o nome de cada uma é clicável: abre para editar ou excluir)
    for (state.schedule.reunioes, 0..) |meeting, index| if (team_plan.dayOf(meeting.quando)) |day| {
        const x = xOf(chart, first, span, day) + 0.5;
        var dash = chart.y;
        while (dash < chart.y + chart.height) : (dash += 8) rl.drawLineV(.{ .x = x, .y = dash }, .{ .x = x, .y = @min(dash + 4, chart.y + chart.height) }, theme.colors.accent);
        var cell: [120:0]u8 = undefined;
        const caption = widgets.format(&cell, "{s}", .{meeting.titulo});
        theme.text(ui.fonts.regular, caption, x + 4, chart.y - 18, 12, theme.colors.accent);
        if (ui.clickedIn(.{ .x = x, .y = chart.y - 20, .width = theme.textWidth(ui.fonts.regular, caption, 12) + 8, .height = 18 })) request = .{ .open_meeting = index };
    };
    for (state.schedule.prazos, 0..) |deadline, index| if (team_plan.dayOf(deadline.data)) |day| {
        const x = xOf(chart, first, span, day);
        rl.drawLineEx(.{ .x = x, .y = chart.y }, .{ .x = x, .y = chart.y + chart.height }, 2, theme.colors.failure);
        var cell: [120:0]u8 = undefined;
        const caption = widgets.format(&cell, "{s}", .{deadline.nome});
        theme.text(ui.fonts.bold, caption, x + 4, chart.y - 18, 12, theme.colors.failure);
        if (ui.clickedIn(.{ .x = x, .y = chart.y - 20, .width = theme.textWidth(ui.fonts.bold, caption, 12) + 8, .height = 18 })) request = .{ .open_deadline = index };
    };
    const now_x = xOf(chart, first, span, day_now);
    rl.drawLineEx(.{ .x = now_x, .y = chart.y }, .{ .x = now_x, .y = chart.y + chart.height }, 1.5, theme.colors.warning);
    theme.text(ui.fonts.mono, "hoje", now_x + 3, chart.y + chart.height - 16, 11, theme.colors.warning);
    return request;
}

// ------------------------------------------------------------------ histórias

/// o nome de cada coluna do quadro
fn columnName(story_state: team_plan.StoryState) [:0]const u8 {
    return switch (story_state) {
        .a_fazer => "A fazer",
        .fazendo => "Fazendo",
        .revisao => "Revisão",
        .feito => "Feito",
    };
}

/// a história `story` entra no quadro com a sprint escolhida (`filter`, nula: todas)
fn inSprint(stories: team_plan.Stories, story: team_plan.Story, filter: ?usize) bool {
    const index = filter orelse return true;
    if (index >= stories.sprints.len) return true;
    return std.mem.eql(u8, story.sprint, stories.sprints[index].nome);
}

/// a aba Histórias: o quadro no jeito do Jira (quatro colunas), as sprints em botões para filtrar, arrastar um
/// cartão muda a coluna e o clique direito tira do quadro
pub fn drawStories(ui: *widgets.Ui, area: rl.Rectangle, state: *State, day_now: i64) Request {
    var request: Request = .none;
    const stories = state.stories;
    const inner = widgets.card(ui, area, "Histórias");
    const buttons = [_]struct { caption: [:0]const u8, request: Request }{
        .{ .caption = "Nova história", .request = .new_story },
        .{ .caption = "Nova sprint", .request = .new_sprint },
    };
    var button_x = area.x + area.width - 12;
    for (buttons) |item| {
        const button_width = theme.textWidth(ui.fonts.regular, item.caption, 14) + 26;
        button_x -= button_width;
        if (dialogs.button(ui, .{ .x = button_x, .y = area.y + 6, .width = button_width, .height = 26 }, item.caption)) request = item.request;
        button_x -= 8;
    }
    // as sprints: "Todas" e uma por sprint (com as datas)
    var chip_x = inner.x + 4;
    const chip_y = inner.y + 4;
    var cell: [200:0]u8 = undefined;
    for (0..stories.sprints.len + 1) |slot| {
        const chosen = if (slot == 0) state.sprint_filter == null else (state.sprint_filter != null and state.sprint_filter.? == slot - 1);
        const caption = if (slot == 0) widgets.format(&cell, "Todas", .{}) else blk: {
            const sprint = stories.sprints[slot - 1];
            const from = team_plan.dayOf(sprint.inicio);
            const to = team_plan.dayOf(sprint.fim);
            var from_text: [16]u8 = undefined;
            var to_text: [16]u8 = undefined;
            if (from != null and to != null) break :blk widgets.format(&cell, "{s} · {s}–{s}", .{ sprint.nome, date_picker.brazilian(&from_text, from.?)[0..5], date_picker.brazilian(&to_text, to.?)[0..5] });
            break :blk widgets.format(&cell, "{s}", .{sprint.nome});
        };
        const chip_width = theme.textWidth(ui.fonts.regular, caption, 13) + 22;
        if (chip_x + chip_width > inner.x + inner.width) break;
        const chip: rl.Rectangle = .{ .x = chip_x, .y = chip_y, .width = chip_width, .height = 26 };
        widgets.rounded(chip, 13, if (chosen) theme.colors.accent else if (ui.hovering(chip)) theme.colors.selected else theme.colors.field);
        if (!chosen) widgets.roundedLines(chip, 13, theme.colors.line);
        theme.text(ui.fonts.regular, caption, chip.x + 11, chip.y + 5, 13, if (chosen) theme.colors.on_accent else theme.colors.ink);
        if (slot > 0 and ((chosen and ui.clickedIn(chip)) or (ui.hovering(chip) and rl.isMouseButtonPressed(.right)))) {
            request = .{ .open_sprint = slot - 1 };
        } else if (ui.clickedIn(chip)) state.sprint_filter = if (slot == 0) null else slot - 1;
        chip_x += chip_width + 8;
    }
    // as quatro colunas
    const columns = std.enums.values(team_plan.StoryState);
    const gap: f32 = 12;
    const top = chip_y + 40;
    const column_width = (inner.width - gap * @as(f32, @floatFromInt(columns.len - 1))) / @as(f32, @floatFromInt(columns.len));
    const column_height = inner.y + inner.height - top;
    const card_height: f32 = 84;
    var drop_column: ?team_plan.StoryState = null;
    var dragged_rect: ?rl.Rectangle = null;
    for (columns, 0..) |column_state, column_index| {
        const column: rl.Rectangle = .{ .x = inner.x + @as(f32, @floatFromInt(column_index)) * (column_width + gap), .y = top, .width = column_width, .height = column_height };
        const over = state.dragging_story != null and ui.hovering(column);
        if (over) drop_column = column_state;
        widgets.rounded(column, 8, if (over) theme.colors.selected else theme.colors.hover);
        var count: usize = 0;
        var points: u32 = 0;
        for (stories.historias) |story| if (story.estado == column_state and inSprint(stories, story, state.sprint_filter)) {
            count += 1;
            points += story.pontos;
        };
        theme.text(ui.fonts.bold, widgets.format(&cell, "{s}  {d}", .{ columnName(column_state), count }), column.x + 10, column.y + 8, 14, theme.colors.label);
        const points_text = widgets.format(&cell, "{d} pts", .{points});
        theme.text(ui.fonts.mono, points_text, column.x + column.width - theme.textWidth(ui.fonts.mono, points_text, 12) - 10, column.y + 10, 12, theme.colors.muted);
        ui.pushClip(.{ .x = column.x, .y = column.y + 32, .width = column.width, .height = column.height - 32 });
        var card_y = column.y + 34;
        for (stories.historias, 0..) |story, index| {
            if (story.estado != column_state or !inSprint(stories, story, state.sprint_filter)) continue;
            const card: rl.Rectangle = .{ .x = column.x + 6, .y = card_y, .width = column.width - 12, .height = card_height };
            card_y += card_height + 8;
            if (state.dragging_story != null and state.dragging_story.? == index) {
                widgets.roundedLines(card, 6, theme.colors.line);
                dragged_rect = card;
                continue;
            }
            drawStoryCard(ui, card, story, state.area_names, day_now);
            if (state.dragging_story == null and ui.hovering(card)) {
                if (rl.isMouseButtonPressed(.left)) state.dragging_story = index;
                if (rl.isMouseButtonPressed(.right)) request = .{ .remove_story = index };
            }
        }
        ui.popClip();
    }
    if (stories.historias.len == 0) theme.text(ui.fonts.regular, "nenhuma história: \"Nova história\" põe a primeira", inner.x + 10, top + 40, 15, theme.colors.muted);
    // o cartão arrastado segue o mouse; soltar numa coluna muda o estado
    if (state.dragging_story) |index| {
        if (index < stories.historias.len) if (dragged_rect) |from| {
            drawStoryCard(ui, .{ .x = ui.mouse.x - from.width / 2, .y = ui.mouse.y - 20, .width = from.width, .height = from.height }, stories.historias[index], state.area_names, day_now);
        };
        if (rl.isMouseButtonReleased(.left)) {
            // soltou em outra coluna: muda; na mesma (um clique): abre para editar ou excluir
            if (drop_column) |target| if (index < stories.historias.len) {
                request = if (stories.historias[index].estado != target) .{ .move_story = .{ .index = index, .state = target } } else .{ .open_story = index };
            };
            state.dragging_story = null;
        }
    }
    return request;
}

/// um cartão do quadro: a faixa da cor da área, o número, o título, a pessoa, os pontos e o prazo
fn drawStoryCard(ui: *widgets.Ui, card: rl.Rectangle, story: team_plan.Story, area_names: []const []const u8, day_now: i64) void {
    widgets.rounded(card, 6, theme.colors.field);
    widgets.roundedLines(card, 6, theme.colors.line);
    const color = if (story.area.len > 0) areaColor(areaIndex(area_names, story.area)) else theme.colors.muted;
    rl.drawRectangleRec(.{ .x = card.x, .y = card.y + 6, .width = 4, .height = card.height - 12 }, color);
    var cell: [200:0]u8 = undefined;
    var fitted: [200]u8 = undefined;
    const room = card.width - 24;
    theme.text(ui.fonts.mono, widgets.format(&cell, "{s}", .{story.id}), card.x + 12, card.y + 8, 11, theme.colors.muted);
    theme.text(ui.fonts.bold, widgets.fitted(ui.fonts.bold, story.titulo, 14, room, &fitted), card.x + 12, card.y + 24, 14, theme.colors.ink);
    const who = widgets.format(&cell, "{s}{s}{s}", .{ story.area, if (story.area.len > 0 and story.pessoa.len > 0) " · " else "", story.pessoa });
    theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, who, 12, room, &fitted), card.x + 12, card.y + 44, 12, theme.colors.muted);
    const points = widgets.format(&cell, "{d}", .{story.pontos});
    const pill: rl.Rectangle = .{ .x = card.x + card.width - 34, .y = card.y + card.height - 26, .width = 24, .height = 18 };
    widgets.rounded(pill, 9, theme.colors.hover);
    theme.text(ui.fonts.mono, points, pill.x + (pill.width - theme.textWidth(ui.fonts.mono, points, 12)) / 2, pill.y + 2, 12, theme.colors.ink);
    if (team_plan.dayOf(story.prazo)) |day| {
        var date_text: [16]u8 = undefined;
        const late = day < day_now and story.estado != .feito;
        theme.text(ui.fonts.regular, widgets.format(&cell, "até {s}", .{date_picker.brazilian(&date_text, day)}), card.x + 12, card.y + card.height - 22, 12, if (late) theme.colors.failure else theme.colors.muted);
    }
}

/// o próximo número de história (`H-<n>`), um a mais que o maior do quadro
pub fn nextStoryId(memory: std.mem.Allocator, stories: team_plan.Stories) ![]const u8 {
    var highest: u32 = 0;
    for (stories.historias) |story| if (std.mem.startsWith(u8, story.id, "H-")) {
        highest = @max(highest, std.fmt.parseInt(u32, story.id[2..], 10) catch 0);
    };
    return std.fmt.allocPrint(memory, "H-{d}", .{highest + 1});
}

test "o número da história nova" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("H-1", try nextStoryId(arena.allocator(), .{}));
    try std.testing.expectEqualStrings("H-8", try nextStoryId(arena.allocator(), .{ .historias = &.{ .{ .id = "H-2" }, .{ .id = "H-7" } } }));
}

// ------------------------------------------------------------------ otimização

/// as rodadas do aeroopt: a lista à esquerda, a convergência e a nuvem nota × massa vazia da escolhida à direita,
/// com o melhor avião e o "Levar como variante"
pub fn drawOptimization(ui: *widgets.Ui, area: rl.Rectangle, state: *State, memory: std.mem.Allocator) Request {
    var request: Request = .none;
    const sides = pane_runs.split(ui, area, 220, 360);
    const list = widgets.card(ui, sides.first, "Rodadas");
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
    const charts = pane_curve.split(ui, sides.second, 160, 160);
    const curve = team_plan.convergence(memory, run) catch return request;
    plot.lines(ui, charts.first, .{ .title = "Convergência", .x_label = "geração", .y_label = "melhor nota" }, &.{
        .{ .name = "melhor nota", .xs = curve.xs, .ys = curve.ys, .marker_line = true },
    });
    const cloud_rect = charts.second;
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
        // no navegador, criar a variante e gravar nela são dois pedidos soltos à página: só no programa instalado
        if (@import("builtin").os.tag != .emscripten and dialogs.button(ui, .{ .x = cloud_rect.x + cloud_rect.width - button_width - 70, .y = cloud_rect.y + 6, .width = button_width, .height = 26 }, caption)) request = .{ .take_run = state.selected_run };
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
            if (name.len == 0 or !std.ascii.startsWithIgnoreCase(principal, name)) continue;
            // a chave de um navegador da pessoa entra como `<conta>-navegador...`
            if (principal.len == name.len or std.mem.startsWith(u8, principal[name.len..], "-navegador")) return true;
        }
    }
    return false;
}

fn listed(logins: []const []const u8, login: []const u8) bool {
    for (logins) |item| if (login.len > 0 and std.ascii.eqlIgnoreCase(item, login)) return true;
    return false;
}

test "membro na equipe: pela chave do PC ou de um navegador, nunca pela de outra conta" {
    const member: team_plan.Member = .{ .nome = "Ana Lima", .github = "ana" };
    try std.testing.expect(hasKey("ana ssh-ed25519 AAAA\n", member));
    try std.testing.expect(hasKey("ana-navegador-3f2a ssh-ed25519 AAAA\n", member));
    try std.testing.expect(!hasKey("anabela ssh-ed25519 AAAA\n", member));
}

/// a equipe em cartões (nome, GitHub, papel, áreas e se a chave já foi aprovada) e, do lado, o calendário das
/// reuniões: um clique num dia mostra as reuniões dele e "Marcar reunião" já vem nesse dia
/// a aba Equipe: um cartão por pessoa (áreas, papel, e-mail deste PC, chave) e o grupo de e-mail
pub fn drawTeam(ui: *widgets.Ui, area: rl.Rectangle, state: *State, owner: bool) Request {
    var request: Request = .none;
    const members_card = area;
    const inner = widgets.card(ui, members_card, "Membros");
    if (lockedButton(ui, .{ .x = members_card.x + members_card.width - 112, .y = members_card.y + 6, .width = 100, .height = 26 }, "Convidar…", owner, theme.colors.accent)) request = .invite;
    if (state.team.membros.len == 0) theme.text(ui.fonts.regular, "ninguém ainda", inner.x + 6, inner.y + 10, 15, theme.colors.muted);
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
        const color = if (member.areas.len > 0) areaColor(areaIndex(state.area_names, member.areas[0])) else theme.colors.muted;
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
            if (area_x + name_width + 14 > tile.x + tile.width - 130) break;
            rl.drawCircleV(.{ .x = area_x + 4, .y = tile.y + 76 }, 4, areaColor(areaIndex(state.area_names, name)));
            theme.text(ui.fonts.regular, name_text, area_x + 11, tile.y + 69, 12, theme.colors.ink);
            area_x += name_width + 22;
        }
        const email = team_plan.emailOf(state.contacts, state.team, member.nome);
        const email_rect: rl.Rectangle = .{ .x = text_left, .y = tile.y + 44, .width = text_room, .height = 14 };
        const email_caption = if (email.len > 0) widgets.format(&cell, "{s}", .{email}) else widgets.format(&cell, "+ e-mail", .{});
        theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, email_caption, 12, text_room, &fitted), text_left, tile.y + 44, 12, if (email.len > 0) theme.colors.muted else theme.colors.accent);
        if (ui.hovering(email_rect)) rl.setMouseCursor(.pointing_hand);
        if (ui.clickedIn(email_rect)) request = .{ .member_email = index } else if (owner and ui.clickedIn(tile)) request = .{ .open_member = index };
        if (owner and ui.hovering(tile) and !ui.hovering(email_rect)) rl.setMouseCursor(.pointing_hand);
        const approved = hasKey(state.signers, member);
        // tinha entrado, mas já não alcança o projeto no GitHub (saiu do time ou da organização)
        const left = approved and state.accepted.len > 0 and member.github.len > 0 and !listed(state.accepted, member.github);
        const pill_caption: [:0]const u8 = if (left)
            "saiu do GitHub"
        else if (approved)
            "na equipe"
        else if (listed(state.invited, member.github))
            "convidado"
        else if (listed(state.accepted, member.github))
            "falta entrar"
        else
            "sem acesso";
        const pill_width = theme.textWidth(ui.fonts.regular, pill_caption, 12) + 16;
        const pill: rl.Rectangle = .{ .x = tile.x + tile.width - pill_width - 8, .y = tile.y + 66, .width = pill_width, .height = 22 };
        widgets.roundedLines(pill, 11, if (approved and !left) theme.colors.ok else theme.colors.warning);
        theme.text(ui.fonts.regular, pill_caption, pill.x + 8, pill.y + 4, 12, if (approved and !left) theme.colors.ok else theme.colors.warning);
        // quem ainda não entrou: o clique convida (de novo) e mostra o link
        if (owner and !approved and member.github.len > 0 and ui.clickedIn(pill)) request = .{ .invite_link = index };
    }
    // o grupo de e-mail
    const group_y = inner.y + inner.height - 30;
    var group_cell: [200:0]u8 = undefined;
    const group = if (state.contacts.grupo_email.len > 0) state.contacts.grupo_email else if (state.team.grupo_email.len > 0) state.team.grupo_email else "—";
    theme.text(ui.fonts.regular, widgets.format(&group_cell, "grupo de e-mail: {s}", .{group}), inner.x + 6, group_y + 6, 14, theme.colors.ink);
    if (dialogs.button(ui, .{ .x = inner.x + inner.width - 110, .y = group_y, .width = 104, .height = 26 }, "Trocar…")) request = .group_email;
    // a agenda da equipe no Google: criar uma vez, depois compartilhar de novo com quem tem e-mail
    if (state.google_email.len > 0) {
        const caption: [:0]const u8 = if (state.team.agenda_google.len > 0) "Compartilhar agenda" else "Criar agenda da equipe";
        const caption_width = theme.textWidth(ui.fonts.regular, caption, 14) + 24;
        if (dialogs.button(ui, .{ .x = inner.x + inner.width - 118 - caption_width, .y = group_y, .width = caption_width, .height = 26 }, caption)) request = .team_calendar;
    }
    return request;
}

/// a aba Reuniões: o calendário com os dias marcados e a lista do dia escolhido (ou as próximas), com o Meet e a
/// agenda do Google
pub fn drawMeetings(ui: *widgets.Ui, area: rl.Rectangle, state: *State, day_now: i64) Request {
    var request: Request = .none;
    const meetings_card = area;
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
    const sides = pane_calendar.split(ui, meetings, 260, 320);
    const calendar_rect: rl.Rectangle = .{ .x = meetings.x + 6, .y = meetings.y + 4, .width = sides.first.width - 6, .height = 0 };
    if (state.team_calendar.draw(ui, calendar_rect, day_now, state.team_day, null, marked[0..marked_count])) |day| {
        state.team_day = if (state.team_day != null and state.team_day.? == day) null else day;
    }
    // a lista ao lado do calendário
    const list_x = sides.second.x + 6;
    const list_width = meetings.x + meetings.width - list_x;
    var meeting_y = meetings.y + 4;
    var heading: [80:0]u8 = undefined;
    var date_text: [16]u8 = undefined;
    const heading_text = if (state.team_day) |day| widgets.format(&heading, "em {s}", .{date_picker.brazilian(&date_text, day)}) else "próximas";
    theme.text(ui.fonts.bold, heading_text, list_x, meeting_y, 14, theme.colors.label);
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
        theme.text(ui.fonts.bold, widgets.format(&cell, "{s}", .{meeting.titulo}), list_x, meeting_y + 4, 15, theme.colors.ink);
        theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{meetingWhen(&when, meeting.quando)}), list_x, meeting_y + 24, 13, theme.colors.muted);
        const action: [:0]const u8 = if (meeting.meet.len > 0) "Abrir o Meet" else if (state.google_email.len > 0) "Criar na agenda" else "Google Agenda";
        if (dialogs.button(ui, .{ .x = list_x + list_width - 140, .y = meeting_y + 6, .width = 134, .height = 26 }, action)) request = .{ .calendar = index } else {
            // o resto da linha abre a reunião para editar (data, hora, áreas) ou excluir
            const row: rl.Rectangle = .{ .x = list_x - 6, .y = meeting_y, .width = list_width - 150, .height = 46 };
            if (ui.hovering(row)) widgets.roundedLines(row, 6, theme.colors.line);
            if (ui.clickedIn(row)) request = .{ .open_meeting = index };
        }
        meeting_y += 52;
        shown += 1;
    }
    if (shown == 0) theme.text(ui.fonts.regular, if (state.team_day != null) "nenhuma reunião nesse dia" else "nenhuma marcada", list_x, meeting_y + 2, 14, theme.colors.muted);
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
