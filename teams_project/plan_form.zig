//! A janela de preencher o Time: tarefa, reunião, prazo, convite, história e sprint, nova ou aberta para editar (com
//! "Excluir"). Cada coisa tem o seu campo
//! (nada de texto separado por pontos): o título, a área e a pessoa em botões, as datas em dia / mês / ano com o
//! calendário do lado (a tarefa escolhe o início e o fim nele, e a faixa aparece pintada) e a hora em hora : minuto.
//! A janela só devolve o que foi preenchido (`Result`); quem grava e versiona é a tela dos Projetos.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const dialogs = ui_kit.dialogs;
const date_picker = ui_kit.date_picker;
const rg = ui_kit.raygui;
const aircraft_model = @import("aircraft");
const delivery = aircraft_model.delivery;
const team_plan = @import("team_plan.zig");

pub const Kind = enum { task, meeting, deadline, invite, story, sprint };

/// o que a janela preencheu (os textos ficam na memória dada ao `draw`); `remove` é o "Excluir" do que estava aberto.
/// Com `Form.edit_index`, o resultado troca o item desse índice em vez de entrar um novo
pub const Result = union(enum) {
    task: team_plan.Task,
    meeting: team_plan.Meeting,
    deadline: team_plan.Deadline,
    invite: team_plan.Member,
    /// um time inteiro da organização do GitHub, com as áreas dele
    invite_team: team_plan.GithubTeam,
    story: team_plan.Story,
    sprint: team_plan.Sprint,
    remove,
};

/// os pontos que uma história pode valer
const point_choices = [_]u32{ 1, 2, 3, 5, 8, 13 };

/// quantas áreas do projeto cabem na janela
const max_areas = 32;

/// os campos de texto da janela
const TextField = enum { none, title, github, role };

pub const Form = struct {
    open: bool = false,
    kind: Kind = .task,
    title: [121:0]u8 = [_:0]u8{0} ** 121,
    github: [61:0]u8 = [_:0]u8{0} ** 61,
    /// a chave pública do código de entrada colado no convite (vazia: convite só com a ficha)
    entry_key: [160:0]u8 = [_:0]u8{0} ** 160,
    role: [61:0]u8 = [_:0]u8{0} ** 61,
    editing: TextField = .none,
    start: date_picker.DateFields = .{},
    end: date_picker.DateFields = .{},
    time: date_picker.TimeFields = .{},
    calendar: date_picker.Calendar = .{},
    /// o próximo clique no calendário marca o fim (só na tarefa)
    picking_end: bool = false,
    chosen_areas: [max_areas]bool = @splat(false),
    /// a pessoa da tarefa: índice em `members` (nulo: ninguém ainda)
    person: ?usize = null,
    /// as áreas do projeto (a tela põe antes de abrir)
    area_names: []const []const u8 = &.{},
    /// na ficha de um membro: o link do convite dele (vazio: o projeto não está no GitHub), e o "Copiar link"
    invite_link: []const u8 = "",
    copy_asked: bool = false,
    problem: [120:0]u8 = [_:0]u8{0} ** 120,
    /// reunião geral: chama a equipe inteira
    general: bool = false,
    /// o item aberto para editar (índice na lista do arquivo); nulo: é um novo
    edit_index: ?usize = null,
    /// o que o item aberto tem e a janela não mostra (o estado da história, o número, o Meet da reunião)
    kept_story: team_plan.Story = .{},
    kept_meet: []const u8 = "",
    /// o evento do Google da reunião editada (e a agenda dele), para ela continuar ligada
    kept_event: []const u8 = "",
    kept_calendar: []const u8 = "",
    kept_done: []const u8 = "",
    /// a história: os pontos (índice em `point_choices`), a sprint (índice em `sprints`, nula: backlog) e as sprints
    /// do quadro (a tela põe antes de desenhar)
    points: usize = 0,
    sprint: ?usize = null,
    sprints: []const team_plan.Sprint = &.{},
    /// o convite: as pessoas e os times da organização, e as contas achadas na busca (a tela põe antes de desenhar)
    people: []const []const u8 = &.{},
    teams: []const aircraft_model.team_account.OrgTeam = &.{},
    found: []const []const u8 = &.{},
    people_note: []const u8 = "",
    people_scroll: usize = 0,
    /// o time escolhido (índice em `teams`); nulo: uma pessoa só
    chosen_team: ?usize = null,
    /// "Excluir" pediu a confirmação
    confirm_remove: bool = false,
    /// os horários livres sugeridos pela agenda do Google (minutos do dia) e o pedido deles para a tela
    suggest_asked: bool = false,
    suggest_state: enum { none, loading, ready } = .none,
    suggest_day: i64 = 0,
    suggestions: [48]i64 = undefined,
    suggestion_count: usize = 0,
    hidden_count: usize = 0,
    suggest_note: [120:0]u8 = [_:0]u8{0} ** 120,

    /// abre a janela de `kind`; as datas começam em `day` (hoje, ou o dia escolhido no calendário da Equipe)
    pub fn show(form: *Form, kind: Kind, day: i64) void {
        form.* = .{ .open = true, .kind = kind, .sprints = form.sprints, .area_names = form.area_names };
        form.start.set(day);
        form.end.set(day + 7);
        form.calendar.showDay(day);
    }

    fn setTitle(form: *Form, text: []const u8) void {
        _ = widgets.format(&form.title, "{s}", .{text});
    }

    /// marca as áreas `names`
    pub fn chooseAreas(form: *Form, names: []const []const u8) void {
        for (form.shownAreas(), 0..) |area, index| {
            // um time do GitHub vem pelo endereço dele ("eletrica")
            var buffer: [100]u8 = undefined;
            const slug = aircraft_model.versioning.slugOf(&buffer, area);
            for (names) |name| if (std.ascii.eqlIgnoreCase(name, area) or std.ascii.eqlIgnoreCase(name, slug)) {
                form.chosen_areas[index] = true;
            };
        }
    }

    fn shownAreas(form: *const Form) []const []const u8 {
        return form.area_names[0..@min(form.area_names.len, max_areas)];
    }

    fn choosePerson(form: *Form, name: []const u8, members: []const team_plan.Member) void {
        for (members, 0..) |member, index| if (name.len > 0 and std.mem.eql(u8, member.nome, name)) {
            form.person = index;
        };
    }

    /// abre a tarefa `index` para editar
    pub fn editTask(form: *Form, index: usize, task: team_plan.Task, members: []const team_plan.Member, today: i64) void {
        form.show(.task, team_plan.dayOf(task.inicio) orelse today);
        form.edit_index = index;
        form.setTitle(task.nome);
        form.chooseAreas(&.{task.area});
        form.choosePerson(task.pessoa, members);
        if (team_plan.dayOf(task.fim)) |day| form.end.set(day);
        form.kept_done = task.feito;
    }

    /// abre a reunião `index` para editar (a data, a hora, as áreas)
    pub fn editMeeting(form: *Form, index: usize, meeting: team_plan.Meeting, today: i64) void {
        form.show(.meeting, team_plan.dayOf(meeting.quando) orelse today);
        form.edit_index = index;
        form.setTitle(meeting.titulo);
        form.chooseAreas(meeting.areas);
        form.general = meeting.geral;
        form.kept_meet = meeting.meet;
        form.kept_event = meeting.evento;
        form.kept_calendar = meeting.agenda;
        if (meeting.quando.len >= 16) {
            @memcpy(&form.time.hour, meeting.quando[11..13]);
            @memcpy(&form.time.minute, meeting.quando[14..16]);
        }
    }

    /// abre o prazo `index` para editar
    pub fn editDeadline(form: *Form, index: usize, deadline: team_plan.Deadline, today: i64) void {
        form.show(.deadline, team_plan.dayOf(deadline.data) orelse today);
        form.edit_index = index;
        form.setTitle(deadline.nome);
    }

    /// abre a história `index` para editar (o estado e o número ficam como estão)
    pub fn editStory(form: *Form, index: usize, story: team_plan.Story, members: []const team_plan.Member, today: i64) void {
        form.show(.story, team_plan.dayOf(story.prazo) orelse today + 7);
        form.edit_index = index;
        form.kept_story = story;
        form.setTitle(story.titulo);
        form.chooseAreas(&.{story.area});
        form.choosePerson(story.pessoa, members);
        for (point_choices, 0..) |value, choice| if (value == story.pontos) {
            form.points = choice;
        };
        for (form.sprints, 0..) |sprint, choice| if (std.mem.eql(u8, sprint.nome, story.sprint)) {
            form.sprint = choice;
        };
    }

    /// abre a sprint `index` para editar (nome e datas; "Excluir" devolve as histórias dela ao backlog)
    pub fn editSprint(form: *Form, index: usize, sprint: team_plan.Sprint, today: i64) void {
        form.show(.sprint, team_plan.dayOf(sprint.inicio) orelse today);
        form.edit_index = index;
        form.setTitle(sprint.nome);
        if (team_plan.dayOf(sprint.fim)) |day| form.end.set(day);
    }

    /// abre o membro `index` para editar (nome, GitHub, papel, áreas); "Excluir" tira a pessoa da equipe
    pub fn editMember(form: *Form, index: usize, member: team_plan.Member, today: i64) void {
        form.show(.invite, today);
        form.edit_index = index;
        form.setTitle(member.nome);
        _ = widgets.format(&form.github, "{s}", .{member.github});
        _ = widgets.format(&form.role, "{s}", .{member.papel});
        form.chooseAreas(member.areas);
    }

    /// lê o código de entrada colado (`aircraftsim-entrada-v1 ...`): nome, GitHub e a chave do PC de quem entra
    pub fn takeEntryCode(form: *Form, text: []const u8) void {
        const entry = aircraft_model.team_account.parseEntry(text) orelse return;
        if (entry.name.len > 0) form.setTitle(entry.name);
        _ = widgets.format(&form.github, "{s}", .{entry.github});
        _ = widgets.format(&form.entry_key, "{s}", .{entry.key_line});
    }

    fn titleOf(kind: Kind) [:0]const u8 {
        return switch (kind) {
            .task => "Nova tarefa",
            .meeting => "Marcar reunião",
            .deadline => "Novo prazo",
            .invite => "Convidar",
            .story => "Nova história",
            .sprint => "Nova sprint",
        };
    }

    fn textBox(form: *Form, rect: rl.Rectangle, buffer: [:0]u8, field: TextField) void {
        if (rg.textBox(rect, buffer, form.editing == field)) form.editing = if (form.editing == field) .none else field;
    }

    fn label(ui: *widgets.Ui, caption: [:0]const u8, x: f32, y: f32) void {
        theme.text(ui.fonts.regular, caption, x, y, 14, theme.colors.label);
    }

    /// uma fileira de botões de escolha; devolve o índice clicado
    fn chips(ui: *widgets.Ui, x: f32, y: f32, width: f32, captions: []const []const u8, chosen: []const bool) struct { clicked: ?usize, height: f32 } {
        var cursor_x = x;
        var cursor_y = y;
        var clicked: ?usize = null;
        for (captions, 0..) |caption, index| {
            var buffer: [80:0]u8 = undefined;
            const text = widgets.format(&buffer, "{s}", .{caption});
            const chip_width = theme.textWidth(ui.fonts.regular, text, 14) + 22;
            if (cursor_x + chip_width > x + width) {
                cursor_x = x;
                cursor_y += 34;
            }
            const chip: rl.Rectangle = .{ .x = cursor_x, .y = cursor_y, .width = chip_width, .height = 28 };
            const on = index < chosen.len and chosen[index];
            widgets.rounded(chip, 14, if (on) theme.colors.accent else if (ui.hovering(chip)) theme.colors.selected else theme.colors.field);
            if (!on) widgets.roundedLines(chip, 14, theme.colors.line);
            theme.text(ui.fonts.regular, text, chip.x + 11, chip.y + 6, 14, if (on) theme.colors.on_accent else theme.colors.ink);
            if (ui.clickedIn(chip)) clicked = index;
            cursor_x += chip_width + 8;
        }
        return .{ .clicked = clicked, .height = cursor_y - y + 34 };
    }

    /// o recado da caixa de sugestões (sem conta do Google, recusa, ...)
    pub fn setSuggestNote(form: *Form, text: []const u8) void {
        _ = widgets.format(&form.suggest_note, "{s}", .{text});
    }

    /// o que a janela do convite tem do lado: os times da organização (um clique escolhe o time inteiro, com a área de
    /// mesmo nome) e as pessoas que ainda não são da equipe, filtradas pelo que se digita no usuário
    fn drawPeople(form: *Form, ui: *widgets.Ui, area: rl.Rectangle, members: []const team_plan.Member) void {
        var y = area.y;
        const bottom = area.y + area.height;
        if (form.teams.len > 0) {
            label(ui, "times", area.x, y);
            y += 20;
            var names: [12][]const u8 = undefined;
            var chosen = [_]bool{false} ** names.len;
            const shown = @min(form.teams.len, names.len);
            for (form.teams[0..shown], 0..) |team, index| {
                names[index] = team.name;
                chosen[index] = form.chosen_team == index;
            }
            const picked = chips(ui, area.x, y, area.width, names[0..shown], &chosen);
            if (picked.clicked) |index| {
                form.chosen_team = if (form.chosen_team == index) null else index;
                form.chosen_areas = @splat(false);
                if (form.chosen_team != null) form.chooseAreas(&.{ form.teams[index].slug, form.teams[index].name });
                form.editing = .none;
            }
            y += picked.height + 8;
        }
        label(ui, "pessoas", area.x, y);
        y += 22;
        const typed = std.mem.trim(u8, std.mem.sliceTo(&form.github, 0), " @");
        var rows: usize = 0;
        var skipped: usize = 0;
        for ([_][]const []const u8{ form.people, form.found }, 0..) |list, source| for (list) |login| {
            if (typed.len > 0 and std.ascii.indexOfIgnoreCase(login, typed) == null) continue;
            if (source == 1 and has(form.people, login)) continue;
            const already = for (members) |member| {
                if (std.ascii.eqlIgnoreCase(member.github, login)) break true;
            } else false;
            if (already) continue;
            if (skipped < form.people_scroll) {
                skipped += 1;
                continue;
            }
            if (y + 28 > bottom) break;
            const row: rl.Rectangle = .{ .x = area.x, .y = y, .width = area.width, .height = 26 };
            const on = std.ascii.eqlIgnoreCase(login, typed);
            if (on or ui.hovering(row)) widgets.rounded(row, 6, theme.colors.selected);
            var cell: [80:0]u8 = undefined;
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{login}), row.x + 8, row.y + 5, 14, theme.colors.ink);
            if (ui.clickedIn(row)) {
                form.chosen_team = null;
                form.editing = .none;
                _ = widgets.format(&form.github, "{s}", .{login});
            }
            y += 28;
            rows += 1;
        };
        if (ui.hovering(area)) {
            if (ui.wheel < 0 and rows > 1) form.people_scroll += 1;
            if (ui.wheel > 0) form.people_scroll -|= 1;
        }
        if (rows == 0) {
            var cell: [160:0]u8 = undefined;
            const text: []const u8 = if (form.people_note.len > 0) form.people_note else "digite o usuário";
            theme.text(ui.fonts.regular, widgets.format(&cell, "{s}", .{text}), area.x, y + 2, 14, theme.colors.muted);
            form.people_scroll = 0;
        }
    }

    fn has(list: []const []const u8, login: []const u8) bool {
        for (list) |item| if (std.ascii.eqlIgnoreCase(item, login)) return true;
        return false;
    }

    fn setProblem(form: *Form, text: []const u8) void {
        _ = widgets.format(&form.problem, "{s}", .{text});
    }

    /// desenha a janela por cima de `screen`; devolve o que foi preenchido no "OK". `members` são as pessoas da
    /// equipe (para a tarefa), `marked` os dias que já têm algo (reuniões, prazos) e `memory` guarda os textos
    pub fn draw(form: *Form, ui: *widgets.Ui, screen: rl.Rectangle, members: []const team_plan.Member, today: i64, marked: []const i64, memory: std.mem.Allocator) ?Result {
        if (!form.open) return null;
        if (rl.isKeyPressed(.escape)) {
            form.open = false;
            return null;
        }
        rl.drawRectangleRec(screen, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const with_calendar = form.kind != .invite;
        const with_people = form.kind == .invite and form.edit_index == null;
        const with_code = form.kind == .invite and form.invite_link.len > 0;
        const width: f32 = if (with_calendar or with_people or with_code) 760 else 520;
        const box_height: f32 = switch (form.kind) {
            .meeting => 560,
            .story => 600,
            .invite => 470,
            else => 470,
        };
        const box: rl.Rectangle = .{ .x = screen.x + (screen.width - width) / 2, .y = screen.y + @max(20, (screen.height - box_height) / 2), .width = width, .height = box_height };
        const inner = widgets.card(ui, box, if (form.edit_index != null) "Editar" else titleOf(form.kind));
        const column_width: f32 = if (with_calendar or with_people or with_code) 420 else inner.width - 20;
        const x = inner.x + 10;
        var y = inner.y + 6;

        const team: ?aircraft_model.team_account.OrgTeam = if (form.chosen_team) |index| (if (index < form.teams.len) form.teams[index] else null) else null;
        if (form.kind == .invite) {
            label(ui, if (team != null) "time do GitHub" else "usuário do GitHub", x, y);
            y += 20;
            if (team) |chosen| {
                var cell: [160:0]u8 = undefined;
                theme.text(ui.fonts.bold, widgets.format(&cell, "{s} · {d} pessoa{s}", .{ chosen.name, chosen.members.len, if (chosen.members.len == 1) "" else "s" }), x, y + 6, 16, theme.colors.ink);
            } else form.textBox(.{ .x = x, .y = y, .width = column_width, .height = 30 }, &form.github, .github);
            y += 44;
        }
        // o título (ou o nome, no convite)
        if (team == null) label(ui, switch (form.kind) {
            .task => "tarefa",
            .meeting => "assunto",
            .deadline => "o que vence",
            .invite => "nome",
            .story => "história",
            .sprint => "nome da sprint",
        }, x, y);
        if (team == null) {
            y += 20;
            form.textBox(.{ .x = x, .y = y, .width = column_width, .height = 30 }, &form.title, .title);
            y += 44;
        }

        switch (form.kind) {
            .task => {
                label(ui, "área", x, y);
                y += 20;
                const picked = chips(ui, x, y, column_width, form.shownAreas(), form.chosen_areas[0..form.shownAreas().len]);
                if (picked.clicked) |index| {
                    form.chosen_areas = @splat(false);
                    form.chosen_areas[index] = true;
                }
                y += picked.height + 6;
                label(ui, "quem faz", x, y);
                y += 20;
                if (members.len == 0) {
                    theme.text(ui.fonts.regular, "ninguém na equipe ainda", x, y + 6, 14, theme.colors.muted);
                    y += 34;
                } else {
                    var people: [24][]const u8 = undefined;
                    var on: [24]bool = [_]bool{false} ** 24;
                    const shown = @min(members.len, people.len);
                    for (members[0..shown], 0..) |member, index| {
                        people[index] = member.nome;
                        on[index] = form.person == index;
                    }
                    const picked_person = chips(ui, x, y, column_width, people[0..shown], on[0..shown]);
                    if (picked_person.clicked) |index| form.person = index;
                    y += picked_person.height;
                }
                y += 6;
                label(ui, "começa", x, y);
                label(ui, "termina", x + 214, y);
                y += 20;
                const start_before = form.start.value();
                const end_before = form.end.value();
                _ = form.start.draw(ui, x, y);
                _ = form.end.draw(ui, x + 214, y);
                // digitou uma data: o calendário vai para ela
                if (form.start.value()) |day| if (day != start_before) form.calendar.showDay(day);
                if (form.end.value()) |day| if (day != end_before) form.calendar.showDay(day);
                y += 44;
            },
            .meeting => {
                label(ui, "dia", x, y);
                label(ui, "hora", x + 214, y);
                y += 20;
                const before = form.start.value();
                _ = form.start.draw(ui, x, y);
                if (form.start.value()) |day| if (day != before) form.calendar.showDay(day);
                _ = form.time.draw(ui, x + 214, y);
                y += 44;
                label(ui, "áreas", x, y);
                y += 20;
                const picked = chips(ui, x, y, column_width, form.shownAreas(), form.chosen_areas[0..form.shownAreas().len]);
                if (picked.clicked) |index| form.chosen_areas[index] = !form.chosen_areas[index];
                y += picked.height + 4;
                const check: rl.Rectangle = .{ .x = x, .y = y, .width = 20, .height = 20 };
                widgets.checkBox(check, form.general);
                theme.text(ui.fonts.regular, "reunião geral (a equipe inteira)", x + 30, y + 2, 15, theme.colors.ink);
                if (ui.clickedIn(.{ .x = x, .y = y, .width = 300, .height = 22 })) form.general = !form.general;
                y += 34;
                y = form.drawSuggestions(ui, x, y, column_width);
            },
            .deadline => {
                label(ui, "dia", x, y);
                y += 20;
                const before = form.start.value();
                _ = form.start.draw(ui, x, y);
                if (form.start.value()) |day| if (day != before) form.calendar.showDay(day);
                y += 44;
            },
            .story => {
                label(ui, "área", x, y);
                y += 20;
                const picked = chips(ui, x, y, column_width, form.shownAreas(), form.chosen_areas[0..form.shownAreas().len]);
                if (picked.clicked) |index| {
                    form.chosen_areas = @splat(false);
                    form.chosen_areas[index] = true;
                }
                y += picked.height + 6;
                label(ui, "quem faz", x, y);
                y += 20;
                var people: [24][]const u8 = undefined;
                var on: [24]bool = [_]bool{false} ** 24;
                const shown = @min(members.len, people.len);
                for (members[0..shown], 0..) |member, index| {
                    people[index] = member.nome;
                    on[index] = form.person == index;
                }
                if (shown == 0) {
                    theme.text(ui.fonts.regular, "ninguém na equipe ainda", x, y + 6, 14, theme.colors.muted);
                    y += 34;
                } else {
                    const picked_person = chips(ui, x, y, column_width, people[0..shown], on[0..shown]);
                    if (picked_person.clicked) |index| form.person = if (form.person == index) null else index;
                    y += picked_person.height;
                }
                y += 6;
                label(ui, "pontos", x, y);
                y += 20;
                var point_names: [point_choices.len][]const u8 = undefined;
                var point_on: [point_choices.len]bool = [_]bool{false} ** point_choices.len;
                var point_text: [point_choices.len][4]u8 = undefined;
                for (point_choices, 0..) |value, index| {
                    point_names[index] = std.fmt.bufPrint(&point_text[index], "{d}", .{value}) catch "?";
                    point_on[index] = form.points == index;
                }
                const picked_points = chips(ui, x, y, column_width, &point_names, &point_on);
                if (picked_points.clicked) |index| form.points = index;
                y += picked_points.height + 6;
                label(ui, "sprint", x, y);
                y += 20;
                var sprint_names: [16][]const u8 = undefined;
                var sprint_on: [16]bool = [_]bool{false} ** 16;
                sprint_names[0] = "backlog";
                sprint_on[0] = form.sprint == null;
                const sprint_count = @min(form.sprints.len, sprint_names.len - 1);
                for (form.sprints[0..sprint_count], 0..) |sprint, index| {
                    sprint_names[index + 1] = sprint.nome;
                    sprint_on[index + 1] = form.sprint == index;
                }
                const picked_sprint = chips(ui, x, y, column_width, sprint_names[0 .. sprint_count + 1], sprint_on[0 .. sprint_count + 1]);
                if (picked_sprint.clicked) |index| form.sprint = if (index == 0) null else index - 1;
                y += picked_sprint.height + 6;
                label(ui, "prazo", x, y);
                y += 20;
                const before = form.start.value();
                _ = form.start.draw(ui, x, y);
                if (form.start.value()) |day| if (day != before) form.calendar.showDay(day);
                y += 44;
            },
            .sprint => {
                label(ui, "começa", x, y);
                label(ui, "termina", x + 214, y);
                y += 20;
                const start_before = form.start.value();
                const end_before = form.end.value();
                _ = form.start.draw(ui, x, y);
                _ = form.end.draw(ui, x + 214, y);
                if (form.start.value()) |day| if (day != start_before) form.calendar.showDay(day);
                if (form.end.value()) |day| if (day != end_before) form.calendar.showDay(day);
                y += 44;
            },
            .invite => {
                if (team == null) {
                    label(ui, "papel na equipe", x, y);
                    y += 20;
                    form.textBox(.{ .x = x, .y = y, .width = column_width, .height = 30 }, &form.role, .role);
                    y += 44;
                }
                label(ui, "áreas", x, y);
                y += 20;
                const picked = chips(ui, x, y, column_width, form.shownAreas(), form.chosen_areas[0..form.shownAreas().len]);
                if (picked.clicked) |index| form.chosen_areas[index] = !form.chosen_areas[index];
                y += picked.height + 12;
                // sem GitHub, o código de entrada que a pessoa mandou preenche nome e GitHub e traz a chave do PC dela
                if (team == null) {
                    const paste_rect: rl.Rectangle = .{ .x = x, .y = y, .width = 230, .height = 30 };
                    if (dialogs.button(ui, paste_rect, "Sem GitHub: colar código")) form.takeEntryCode(widgets.clipboardText());
                    const key_text = std.mem.sliceTo(&form.entry_key, 0);
                    var key_cell: [80:0]u8 = undefined;
                    if (key_text.len > 0) theme.text(ui.fonts.mono, widgets.format(&key_cell, "chave …{s}", .{key_text[key_text.len -| 12..]}), x + 244, y + 8, 13, theme.colors.ok);
                }
            },
        }

        if (with_people) form.drawPeople(ui, .{ .x = inner.x + column_width + 34, .y = inner.y + 6, .width = inner.width - column_width - 44, .height = box_height - 110 }, members);

        // o calendário do lado: a tarefa marca o início e depois o fim; o resto, o dia
        if (with_calendar) {
            const calendar_rect: rl.Rectangle = .{ .x = inner.x + column_width + 34, .y = inner.y + 6, .width = inner.width - column_width - 44, .height = 300 };
            const ranged = form.kind == .task or form.kind == .sprint;
            const range_end: ?i64 = if (ranged) form.end.value() else null;
            if (form.calendar.draw(ui, calendar_rect, today, form.start.value(), range_end, marked)) |day| {
                if (ranged and form.picking_end) {
                    if (form.start.value()) |from| if (day < from) {
                        form.end.set(from);
                        form.start.set(day);
                    } else form.end.set(day) else form.end.set(day);
                    form.picking_end = false;
                } else {
                    form.start.set(day);
                    if (ranged) {
                        if (form.end.value()) |to| if (to < day) form.end.set(day);
                        form.picking_end = true;
                    }
                }
            }
            if (ranged) {
                const hint: [:0]const u8 = if (form.picking_end) "clique no dia em que termina" else "clique no dia em que começa";
                const hint_y = calendar_rect.y + date_picker.Calendar.height(calendar_rect.width) + 6;
                theme.text(ui.fonts.regular, hint, calendar_rect.x + 4, hint_y, 13, theme.colors.muted);
            }
        }

        if (with_code) {
            // o convite de quem está na ficha, para mandar de novo a qualquer hora
            const left = x + column_width + 24;
            label(ui, "convite", left, inner.y + 6);
            const room = inner.x + inner.width - left - 8;
            const side = widgets.qrCode(form.invite_link, left, inner.y + 28, @floor(room / (widgets.qrSide(form.invite_link, 1))));
            if (dialogs.button(ui, .{ .x = left, .y = inner.y + 40 + side, .width = side, .height = 32 }, "Copiar link")) form.copy_asked = true;
        }
        theme.text(ui.fonts.regular, std.mem.sliceTo(&form.problem, 0), x, box.y + box.height - 84, 14, theme.colors.failure);
        const bottom = box.y + box.height - 52;
        if (dialogs.button(ui, .{ .x = box.x + 20, .y = bottom, .width = 120, .height = 34 }, "Cancelar")) {
            form.open = false;
            ui.click_taken = true;
            return null;
        }
        // "Excluir" (só no que foi aberto para editar): o segundo clique confirma
        if (form.edit_index != null) {
            const remove_caption: [:0]const u8 = if (form.confirm_remove) "Excluir mesmo?" else "Excluir";
            if (dialogs.button(ui, .{ .x = box.x + 152, .y = bottom, .width = 150, .height = 34 }, remove_caption)) {
                ui.click_taken = true;
                if (form.confirm_remove) {
                    form.open = false;
                    return .remove;
                }
                form.confirm_remove = true;
            }
        }
        const confirmed = widgets.primaryButton(ui, .{ .x = box.x + box.width - 190, .y = bottom, .width = 170, .height = 34 }, "OK", true) or
            (form.editing == .none and (rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter)));
        ui.click_taken = true;
        if (!confirmed) return null;
        const result = form.collect(memory, members) catch |err| {
            form.setProblem(switch (err) {
                error.NoTitle => if (form.kind == .invite) "falta o usuário do GitHub ou o nome" else "falta o título",
                error.BadDate => "a data não existe",
                error.BadTime => "a hora não existe",
                error.EndBeforeStart => "termina antes de começar",
                error.NoArea => "escolha a área",
                else => "sem memória",
            });
            return null;
        };
        form.open = false;
        return result;
    }

    /// a caixa "horários livres": pede à agenda do Google de quem vai e mostra os começos livres do dia; um clique
    /// põe a hora
    fn drawSuggestions(form: *Form, ui: *widgets.Ui, x: f32, top: f32, width: f32) f32 {
        var y = top;
        const box: rl.Rectangle = .{ .x = x, .y = y, .width = width, .height = 112 };
        widgets.rounded(box, 8, theme.colors.field);
        widgets.roundedLines(box, 8, theme.colors.line);
        theme.text(ui.fonts.bold, "horários livres de quem vai", x + 10, y + 8, 14, theme.colors.label);
        const day = form.start.value();
        if (form.suggest_state == .ready and (day == null or day.? != form.suggest_day)) form.suggest_state = .none;
        const ask: rl.Rectangle = .{ .x = x + width - 130, .y = y + 4, .width = 120, .height = 24 };
        if (dialogs.button(ui, ask, if (form.suggest_state == .loading) "procurando…" else "Sugerir") and form.suggest_state != .loading) {
            form.setSuggestNote("");
            form.suggest_asked = true;
        }
        y += 36;
        switch (form.suggest_state) {
            .ready => {
                if (form.suggestion_count == 0) theme.text(ui.fonts.regular, "ninguém livre nesse dia entre 8h e 22h", x + 10, y, 13, theme.colors.muted);
                var chip_x = x + 10;
                var chip_y = y;
                for (form.suggestions[0..form.suggestion_count]) |minutes| {
                    var caption: [8:0]u8 = undefined;
                    const text = widgets.format(&caption, "{d:0>2}:{d:0>2}", .{ @as(u64, @intCast(@divFloor(minutes, 60))), @as(u64, @intCast(@mod(minutes, 60))) });
                    const chip: rl.Rectangle = .{ .x = chip_x, .y = chip_y, .width = 58, .height = 24 };
                    if (chip_x + chip.width > x + width - 8) {
                        if (chip_y > y + 20) break;
                        chip_x = x + 10;
                        chip_y += 30;
                        continue;
                    }
                    const chosen = form.time.value() == minutes;
                    widgets.rounded(chip, 12, if (chosen) theme.colors.accent else if (ui.hovering(chip)) theme.colors.selected else theme.colors.panel);
                    theme.text(ui.fonts.mono, text, chip.x + 10, chip.y + 5, 13, if (chosen) theme.colors.on_accent else theme.colors.ink);
                    if (ui.clickedIn(chip)) {
                        _ = std.fmt.bufPrint(&form.time.hour, "{d:0>2}", .{@as(u64, @intCast(@divFloor(minutes, 60)))}) catch {};
                        _ = std.fmt.bufPrint(&form.time.minute, "{d:0>2}", .{@as(u64, @intCast(@mod(minutes, 60)))}) catch {};
                    }
                    chip_x += 64;
                }
                if (form.hidden_count > 0) {
                    var note: [80:0]u8 = undefined;
                    theme.text(ui.fonts.regular, widgets.format(&note, "{d} agenda{s} não visível (não compartilhada)", .{ form.hidden_count, if (form.hidden_count > 1) "s" else "" }), x + 10, top + box.height - 20, 12, theme.colors.warning);
                }
            },
            .loading => theme.text(ui.fonts.regular, "perguntando à agenda do Google…", x + 10, y, 13, theme.colors.muted),
            .none => {
                const note = std.mem.sliceTo(&form.suggest_note, 0);
                theme.text(ui.fonts.regular, if (note.len > 0) note else "pelas agendas do Google de quem vai (o dia escolhido)", x + 10, y, 13, theme.colors.muted);
            },
        }
        return top + box.height + 8;
    }

    /// junta os campos no que vai para o arquivo (datas em AAAA-MM-DD, como sempre)
    fn collect(form: *Form, memory: std.mem.Allocator, members: []const team_plan.Member) !Result {
        const typed = std.mem.trim(u8, std.mem.sliceTo(&form.title, 0), " ");
        // no convite, o usuário do GitHub sozinho já serve de nome
        const title = try memory.dupe(u8, if (typed.len == 0 and form.kind == .invite) std.mem.trim(u8, std.mem.sliceTo(&form.github, 0), " @") else typed);
        const team = if (form.kind == .invite) form.chosen_team else null;
        if (title.len == 0 and team == null) return error.NoTitle;
        var chosen: std.ArrayList([]const u8) = .empty;
        for (form.shownAreas(), 0..) |area, index| if (form.chosen_areas[index]) try chosen.append(memory, area);
        switch (form.kind) {
            .task => {
                const from = form.start.value() orelse return error.BadDate;
                const to = form.end.value() orelse return error.BadDate;
                if (to < from) return error.EndBeforeStart;
                if (chosen.items.len == 0) return error.NoArea;
                const person = if (form.person) |index| (if (index < members.len) members[index].nome else "") else "";
                return .{ .task = .{ .area = chosen.items[0], .pessoa = person, .nome = title, .inicio = try isoDate(memory, from), .fim = try isoDate(memory, to), .feito = form.kept_done } };
            },
            .meeting => {
                const day = form.start.value() orelse return error.BadDate;
                const minutes = form.time.value() orelse return error.BadTime;
                var day_text: [16]u8 = undefined;
                const when = try std.fmt.allocPrint(memory, "{s} {d:0>2}:{d:0>2}", .{ team_plan.dateOf(&day_text, day), @as(u64, @intCast(@divFloor(minutes, 60))), @as(u64, @intCast(@mod(minutes, 60))) });
                return .{ .meeting = .{ .titulo = title, .quando = when, .areas = chosen.items, .geral = form.general, .meet = form.kept_meet, .evento = form.kept_event, .agenda = form.kept_calendar } };
            },
            .deadline => {
                const day = form.start.value() orelse return error.BadDate;
                return .{ .deadline = .{ .nome = title, .data = try isoDate(memory, day) } };
            },
            .story => {
                const day = form.start.value() orelse return error.BadDate;
                var story = form.kept_story;
                story.titulo = title;
                story.area = if (chosen.items.len > 0) chosen.items[0] else "";
                story.pessoa = if (form.person) |index| (if (index < members.len) members[index].nome else "") else "";
                story.pontos = point_choices[@min(form.points, point_choices.len - 1)];
                story.prazo = try isoDate(memory, day);
                story.sprint = if (form.sprint) |index| (if (index < form.sprints.len) form.sprints[index].nome else "") else "";
                return .{ .story = story };
            },
            .sprint => {
                const from = form.start.value() orelse return error.BadDate;
                const to = form.end.value() orelse return error.BadDate;
                if (to < from) return error.EndBeforeStart;
                return .{ .sprint = .{ .nome = title, .inicio = try isoDate(memory, from), .fim = try isoDate(memory, to) } };
            },
            .invite => if (team) |index| return .{ .invite_team = .{
                .time = try memory.dupe(u8, form.teams[@min(index, form.teams.len - 1)].slug),
                .areas = chosen.items,
            } } else return .{ .invite = .{
                .nome = title,
                .github = try memory.dupe(u8, std.mem.trim(u8, std.mem.sliceTo(&form.github, 0), " @")),
                .areas = chosen.items,
                .papel = try memory.dupe(u8, std.mem.trim(u8, std.mem.sliceTo(&form.role, 0), " ")),
            } },
        }
    }
};

fn isoDate(memory: std.mem.Allocator, day: i64) ![]const u8 {
    var buffer: [16]u8 = undefined;
    return memory.dupe(u8, team_plan.dateOf(&buffer, day));
}

test "a tarefa sai com as datas em AAAA-MM-DD e a área escolhida" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var form: Form = .{ .area_names = &.{ "Aerodinâmica", "Cargas" } };
    const day = date_picker.daysOf(.{ .year = 2027, .month = 3, .day = 1 });
    form.show(.task, day);
    _ = widgets.format(&form.title, "Polar do perfil", .{});
    try std.testing.expectError(error.NoArea, form.collect(arena.allocator(), &.{}));
    form.chosen_areas[0] = true;
    const result = try form.collect(arena.allocator(), &.{});
    try std.testing.expectEqualStrings("2027-03-01", result.task.inicio);
    try std.testing.expectEqualStrings("2027-03-08", result.task.fim);
    try std.testing.expectEqualStrings("Aerodinâmica", result.task.area);
    form.end.set(day - 1);
    try std.testing.expectError(error.EndBeforeStart, form.collect(arena.allocator(), &.{}));
}

test {
    _ = date_picker; // os testes das contas de datas vêm junto
}

test "convite de um time: sai com o endereço dele e as áreas, sem pedir nome" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var form: Form = .{ .area_names = &.{ "Aerodinâmica", "Cargas" } };
    form.show(.invite, 0);
    form.teams = &.{.{ .name = "Cargas", .slug = "cargas" }};
    form.chosen_team = 0;
    form.chooseAreas(&.{"cargas"});
    const result = try form.collect(arena.allocator(), &.{});
    try std.testing.expectEqualStrings("cargas", result.invite_team.time);
    try std.testing.expectEqual(@as(usize, 1), result.invite_team.areas.len);
}
