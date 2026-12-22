//! Os papéis (o cartão da aba Equipe), os pedidos de junção (a aba Pedidos) e as janelas deles: as pessoas de uma área e
//! a variante nova. Só desenham o que o núcleo leu (`aircraft.roles`, `GitProcess.requests`) e devolvem o que a pessoa
//! pediu (`Request`); quem grava e versiona é a tela dos Projetos.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const dialogs = ui_kit.dialogs;
const aircraft_model = @import("aircraft");
const roles = aircraft_model.roles;
const versioning = aircraft_model.versioning;
const field_merge = aircraft_model.field_merge;
const plan_tabs = @import("plan_tabs.zig");
const request_view = @import("request_view.zig");

const Pending = versioning.GitProcess.Pending;

/// o que a pessoa pediu
pub const Request = union(enum) {
    none,
    /// área nova (nulo) ou subárea da área escolhida
    new_area: ?usize,
    rename_area: usize,
    area_files: usize,
    remove_area: usize,
    /// as regras mudaram na tela: gravar
    save: roles.Roles,
    approve: usize,
    ask_change: usize,
    refuse: usize,
    withdraw: usize,
    /// a variante do pedido recebe a principal
    refresh: usize,
};

/// o que a janela de pessoas edita
const People = union(enum) { captains, area: usize };

pub const State = struct {
    rules: roles.Roles = .{},
    /// quem está neste PC na lista de assinantes
    own: []const u8 = "",
    /// os nomes da lista de assinantes
    names: []const []const u8 = &.{},
    selected_area: ?usize = null,
    scroll: f32 = 0,
    // a janela das pessoas (as marcas seguem `names`)
    people: ?People = null,
    member_on: [64]bool = @splat(false),
    reviewer_on: [64]bool = @splat(false),
    // os pedidos
    pending: []const Pending = &.{},
    selected_request: usize = 0,
    /// o pedido cujas diferenças estão lidas
    shown_commit: []const u8 = "",
    changes: []const field_merge.Change = &.{},
    /// as áreas cuja entrega fica desatualizada com a mudança
    outdated: []const []const u8 = &.{},

    /// quantos pedidos de outras pessoas esperam por quem está neste PC
    pub fn waiting(state: *const State) usize {
        var count: usize = 0;
        for (state.pending) |item| count += @intFromBool(item.data.estado == .aberto and item.for_me and !std.ascii.eqlIgnoreCase(item.data.quem, state.own));
        return count;
    }

    /// abre a janela das pessoas, com as marcas de agora
    pub fn openPeople(state: *State, people: People) void {
        state.people = people;
        for (state.names[0..@min(state.names.len, 64)], 0..) |name, index| switch (people) {
            .captains => state.member_on[index] = roles.isCaptain(state.rules, name),
            .area => |area| {
                state.member_on[index] = roles.has(state.rules.areas[area].membros, name);
                state.reviewer_on[index] = roles.has(state.rules.areas[area].revisores, name);
            },
        };
    }
};

fn joined(buffer: []u8, names: []const []const u8) []const u8 {
    var length: usize = 0;
    for (names, 0..) |name, index| {
        const piece = std.fmt.bufPrint(buffer[length..], "{s}{s}", .{ if (index > 0) ", " else "", name }) catch break;
        length += piece.len;
    }
    return buffer[0..length];
}

/// uma etiqueta clicável com o modo de juntar; devolve o clique
fn modeChip(ui: *widgets.Ui, rect: rl.Rectangle, mode: roles.Mode, enabled: bool) bool {
    const color = if (mode == .livre) theme.colors.ok else theme.colors.accent;
    widgets.roundedLines(rect, rect.height / 2, color);
    const caption: [:0]const u8 = if (mode == .livre) "livre" else "pedido";
    theme.text(ui.fonts.regular, caption, rect.x + (rect.width - theme.textWidth(ui.fonts.regular, caption, 13)) / 2, rect.y + 5, 13, color);
    if (enabled and ui.hovering(rect)) rl.setMouseCursor(.pointing_hand);
    return enabled and ui.clickedIn(rect);
}

fn otherMode(mode: roles.Mode) roles.Mode {
    return if (mode == .livre) .pedido else .livre;
}

/// as áreas na ordem da árvore (cada uma seguida das subáreas dela)
fn treeOrder(memory: std.mem.Allocator, rules: roles.Roles) []const usize {
    var out: std.ArrayList(usize) = .empty;
    appendChildren(memory, rules, null, &out);
    return out.items;
}

fn appendChildren(memory: std.mem.Allocator, rules: roles.Roles, parent: ?usize, out: *std.ArrayList(usize)) void {
    for (0..rules.areas.len) |index| {
        const above = roles.areaNamed(rules, rules.areas[index].pai);
        if (above != parent or out.items.len >= rules.areas.len) continue;
        out.append(memory, index) catch return;
        appendChildren(memory, rules, index, out);
    }
}

/// o cartão "Papéis" da aba Equipe: capitães, o geral e a árvore das áreas, com o modo de juntar de cada uma
pub fn drawRoles(ui: *widgets.Ui, area: rl.Rectangle, state: *State, captain: bool, memory: std.mem.Allocator) Request {
    var request: Request = .none;
    const inner = widgets.card(ui, area, "Papéis");
    if (plan_tabs.lockedButton(ui, .{ .x = area.x + area.width - 122, .y = area.y + 6, .width = 110, .height = 26 }, "Nova área…", captain, theme.colors.accent)) request = .{ .new_area = null };
    const rules = state.rules;
    const font = ui.fonts.regular;
    const row_height: f32 = 46;
    const chip_width: f32 = 70;
    var cell: [300:0]u8 = undefined;
    var list_buffer: [240]u8 = undefined;
    var fitted: [300]u8 = undefined;
    const order = treeOrder(memory, rules);
    const footer: f32 = if (state.selected_area != null) 78 else 0;
    const body: rl.Rectangle = .{ .x = inner.x, .y = inner.y + 4, .width = inner.width, .height = inner.height - footer - 4 };
    const content = row_height * @as(f32, @floatFromInt(order.len + 2));
    if (ui.hovering(body)) state.scroll -= rl.getMouseWheelMove() * 40;
    state.scroll = std.math.clamp(state.scroll, 0, @max(0, content - body.height));
    ui.pushClip(body);
    var y = body.y - state.scroll;
    const text_width = inner.width - chip_width - 40;
    // os capitães
    const captains_row: rl.Rectangle = .{ .x = inner.x, .y = y, .width = inner.width, .height = row_height - 4 };
    if (captain and ui.hovering(captains_row)) widgets.rounded(captains_row, 6, theme.colors.hover);
    theme.text(ui.fonts.bold, "Capitães", inner.x + 26, y + 5, 15, theme.colors.ink);
    theme.text(font, widgets.fitted(font, joined(&list_buffer, rules.capitaes), 13, text_width, &fitted), inner.x + 26, y + 24, 13, theme.colors.muted);
    if (captain and ui.clickedIn(captains_row)) state.openPeople(.captains);
    y += row_height;
    // o que não é de área nenhuma
    theme.text(ui.fonts.bold, "Geral", inner.x + 26, y + 5, 15, theme.colors.ink);
    theme.text(font, "avião montado e massas", inner.x + 26, y + 24, 13, theme.colors.muted);
    if (modeChip(ui, .{ .x = inner.x + inner.width - chip_width - 8, .y = y + 9, .width = chip_width, .height = 24 }, rules.juntar_geral, captain)) {
        var changed = rules;
        changed.juntar_geral = otherMode(rules.juntar_geral);
        request = .{ .save = changed };
    }
    y += row_height;
    for (order, 0..) |index, position| {
        const item = rules.areas[index];
        const indent = 20 * @as(f32, @floatFromInt(@min(roles.depth(rules, index), 6)));
        const row: rl.Rectangle = .{ .x = inner.x + indent, .y = y, .width = inner.width - indent, .height = row_height - 4 };
        const chip: rl.Rectangle = .{ .x = inner.x + inner.width - chip_width - 8, .y = y + 9, .width = chip_width, .height = 24 };
        if (state.selected_area == index) widgets.rounded(row, 6, theme.colors.selected) else if (ui.hovering(row)) widgets.rounded(row, 6, theme.colors.hover);
        rl.drawCircleV(.{ .x = row.x + 13, .y = y + 13 }, 5, theme.colors.plot[position % theme.colors.plot.len]);
        theme.text(ui.fonts.bold, widgets.fitted(ui.fonts.bold, item.nome, 15, text_width - indent, &fitted), row.x + 26, y + 5, 15, theme.colors.ink);
        const reviewers = joined(list_buffer[0..110], item.revisores);
        const members = joined(list_buffer[110..], item.membros);
        const note = if (!roles.hasReviewer(rules, index) and item.juntar == .pedido)
            widgets.format(&cell, "sem revisor{s}{s}", .{ if (members.len > 0) " · " else "", members })
        else
            widgets.format(&cell, "{s}{s}{s}{s}", .{ if (reviewers.len > 0) "revisa: " else "", reviewers, if (reviewers.len > 0 and members.len > 0) " · " else "", members });
        theme.text(font, widgets.fitted(font, note, 13, text_width - indent, &fitted), row.x + 26, y + 24, 13, if (std.mem.startsWith(u8, note, "sem")) theme.colors.warning else theme.colors.muted);
        if (modeChip(ui, chip, item.juntar, captain)) {
            const areas = memory.dupe(roles.Area, rules.areas) catch return .none;
            areas[index].juntar = otherMode(item.juntar);
            var changed = rules;
            changed.areas = areas;
            request = .{ .save = changed };
        } else if (ui.clickedIn(row)) state.selected_area = if (state.selected_area == index) null else index;
        y += row_height;
    }
    ui.popClip();
    if (state.selected_area) |index| {
        if (index >= rules.areas.len) {
            state.selected_area = null;
            return request;
        }
        const captions = [_][:0]const u8{ "Pessoas…", "Nova subárea…", "Arquivos…", "Renomear…", "Apagar" };
        const gap: f32 = 8;
        const width = (inner.width - 2 * gap) / 3;
        for (captions, 0..) |caption, button| {
            const column: f32 = @floatFromInt(button % 3);
            const line: f32 = @floatFromInt(button / 3);
            const rect: rl.Rectangle = .{ .x = inner.x + column * (width + gap), .y = inner.y + inner.height - 70 + line * 36, .width = width, .height = 30 };
            if (plan_tabs.lockedButton(ui, rect, caption, captain, if (button == 4) theme.colors.failure else theme.colors.accent)) switch (button) {
                0 => state.openPeople(.{ .area = index }),
                1 => request = .{ .new_area = index },
                2 => request = .{ .area_files = index },
                3 => request = .{ .rename_area = index },
                else => request = .{ .remove_area = index },
            };
        }
    }
    return request;
}

/// a janela das pessoas de uma área (membro e revisor) ou dos capitães; devolve as regras novas no "Guardar"
pub fn drawPeople(ui: *widgets.Ui, screen: rl.Rectangle, state: *State, memory: std.mem.Allocator) ?roles.Roles {
    const people = state.people orelse return null;
    if (rl.isKeyPressed(.escape)) {
        state.people = null;
        return null;
    }
    rl.drawRectangleRec(screen, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
    const names = state.names[0..@min(state.names.len, 64)];
    const height = @min(screen.height - 60, 130 + 32 * @as(f32, @floatFromInt(@max(names.len, 1))));
    const box: rl.Rectangle = .{ .x = screen.x + (screen.width - 460) / 2, .y = screen.y + (screen.height - height) / 2, .width = 460, .height = height };
    var title: [120:0]u8 = undefined;
    const inner = widgets.card(ui, box, switch (people) {
        .captains => "Capitães",
        .area => |index| widgets.format(&title, "{s}", .{state.rules.areas[index].nome}),
    });
    const font = ui.fonts.regular;
    const first = inner.x + inner.width - 180;
    const second = inner.x + inner.width - 80;
    if (people == .area) {
        theme.text(font, "membro", first, inner.y, 13, theme.colors.label);
        theme.text(font, "revisor", second, inner.y, 13, theme.colors.label);
    }
    var y = inner.y + 24;
    var cell: [120]u8 = undefined;
    for (names, 0..) |name, index| {
        if (y + 30 > box.y + box.height - 54) break;
        theme.text(font, widgets.fitted(font, name, 15, first - inner.x - 16, &cell), inner.x + 8, y + 3, 15, theme.colors.ink);
        const member_box: rl.Rectangle = .{ .x = if (people == .area) first + 12 else second + 12, .y = y, .width = 20, .height = 20 };
        widgets.checkBox(member_box, state.member_on[index]);
        if (ui.clickedIn(member_box)) state.member_on[index] = !state.member_on[index];
        if (people == .area) {
            const reviewer_box: rl.Rectangle = .{ .x = second + 12, .y = y, .width = 20, .height = 20 };
            widgets.checkBox(reviewer_box, state.reviewer_on[index]);
            if (ui.clickedIn(reviewer_box)) state.reviewer_on[index] = !state.reviewer_on[index];
        }
        y += 32;
    }
    var any_captain = false;
    for (0..names.len) |index| any_captain = any_captain or state.member_on[index];
    const bottom = box.y + box.height - 48;
    if (dialogs.button(ui, .{ .x = box.x + 20, .y = bottom, .width = 110, .height = 32 }, "Cancelar")) state.people = null;
    const saved = widgets.primaryButton(ui, .{ .x = box.x + box.width - 140, .y = bottom, .width = 120, .height = 32 }, "Guardar", people == .area or any_captain);
    ui.click_taken = true;
    if (!saved) return null;
    state.people = null;
    var out = state.rules;
    switch (people) {
        .captains => for (names, 0..) |name, index| {
            out.capitaes = roles.toggled(memory, out.capitaes, name, state.member_on[index]) catch return null;
        },
        .area => |area| {
            const areas = memory.dupe(roles.Area, out.areas) catch return null;
            for (names, 0..) |name, index| {
                areas[area].membros = roles.toggled(memory, areas[area].membros, name, state.member_on[index]) catch return null;
                areas[area].revisores = roles.toggled(memory, areas[area].revisores, name, state.reviewer_on[index]) catch return null;
            }
            out.areas = areas;
        },
    }
    return out;
}

/// os campos do avião que mudam: o valor na principal e no pedido
fn drawChanges(ui: *widgets.Ui, area: rl.Rectangle, changes: []const field_merge.Change, memory: std.mem.Allocator) void {
    const font = ui.fonts.regular;
    var cell: [300:0]u8 = undefined;
    var fitted: [300]u8 = undefined;
    var y = area.y;
    const columns = [_]f32{ area.x + 6, area.x + area.width * 0.5, area.x + area.width * 0.75 };
    rl.drawRectangleRec(.{ .x = area.x, .y = y, .width = area.width, .height = 24 }, theme.colors.panel);
    theme.text(font, "campo", columns[0], y + 4, 14, theme.colors.muted);
    theme.text(font, "principal", columns[1], y + 4, 14, theme.colors.muted);
    theme.text(font, "pedido", columns[2], y + 4, 14, theme.colors.muted);
    y += 28;
    if (changes.len == 0) theme.text(font, "nada muda no avião", columns[0], y, 14, theme.colors.muted);
    for (changes, 0..) |change, count| {
        if (y + 44 > area.y + area.height) {
            theme.text(font, widgets.format(&cell, "e mais {d}", .{changes.len - count}), columns[0], y, 14, theme.colors.muted);
            y += 22;
            break;
        }
        theme.text(font, widgets.fitted(font, change.path, 14, columns[1] - columns[0] - 8, &fitted), columns[0], y, 14, theme.colors.ink);
        theme.text(font, widgets.fitted(font, field_merge.valueText(memory, change.before) catch "?", 14, columns[2] - columns[1] - 8, &fitted), columns[1], y, 14, theme.colors.ink);
        theme.text(font, widgets.fitted(font, field_merge.valueText(memory, change.after) catch "?", 14, area.x + area.width - columns[2], &fitted), columns[2], y, 14, theme.colors.accent);
        y += 22;
    }
}

/// a aba Pedidos: a lista à esquerda e o pedido escolhido (o que muda, as áreas, os comentários e os botões)
pub fn drawRequests(ui: *widgets.Ui, area: rl.Rectangle, state: *State, comparison: *request_view.RequestView, repo: versioning.Versioning, memory: std.mem.Allocator) Request {
    const font = ui.fonts.regular;
    const list_width: f32 = @min(380, area.width * 0.36);
    const list = widgets.card(ui, .{ .x = area.x, .y = area.y, .width = list_width, .height = area.height }, "Pedidos");
    const detail_card: rl.Rectangle = .{ .x = area.x + list_width + 14, .y = area.y, .width = area.width - list_width - 14, .height = area.height };
    if (state.pending.len == 0) {
        theme.text(font, "nenhum pedido aberto", list.x + 6, list.y + 8, 15, theme.colors.muted);
        _ = widgets.card(ui, detail_card, "");
        return .none;
    }
    state.selected_request = @min(state.selected_request, state.pending.len - 1);
    var cell: [300:0]u8 = undefined;
    var fitted: [300]u8 = undefined;
    var y = list.y + 4;
    for (state.pending, 0..) |item, index| {
        const row: rl.Rectangle = .{ .x = list.x, .y = y, .width = list.width, .height = 62 };
        if (y + 62 > list.y + list.height) break;
        widgets.rounded(row, 7, if (index == state.selected_request) theme.colors.selected else if (ui.hovering(row)) theme.colors.hover else theme.colors.field);
        theme.text(ui.fonts.bold, widgets.fitted(ui.fonts.bold, item.data.titulo, 15, row.width - 24, &fitted), row.x + 12, y + 8, 15, theme.colors.ink);
        const note = widgets.format(&cell, "{s} · {s} · {s}", .{ item.data.quem, item.name, if (item.data.estado == .aberto and item.for_me) "espera você" else item.data.estado.label() });
        theme.text(font, widgets.fitted(font, note, 13, row.width - 24, &fitted), row.x + 12, y + 34, 13, if (item.data.estado == .aberto and item.for_me) theme.colors.accent else theme.colors.muted);
        if (ui.clickedIn(row)) state.selected_request = index;
        y += 68;
    }
    const chosen = state.selected_request;
    const item = state.pending[chosen];
    var title: [240:0]u8 = undefined;
    const inner = widgets.card(ui, detail_card, widgets.format(&title, "{s}", .{item.data.titulo}));
    y = inner.y + 4;
    theme.text(font, widgets.fitted(font, widgets.format(&cell, "{s} · {s} · {s}{s}", .{ item.data.quem, item.name, item.date[0..@min(item.date.len, 10)], if (item.stale) " · a principal andou depois" else "" }), 14, inner.width - 12, &fitted), inner.x + 6, y, 14, if (item.stale) theme.colors.warning else theme.colors.muted);
    y += 28;
    // as áreas: aprovada ou falta
    var x = inner.x + 6;
    for (item.areas) |name| {
        const lacking = roles.has(item.missing, name);
        const caption = widgets.format(&cell, "{s} · {s}", .{ name, if (lacking) "falta aprovar" else "aprovada" });
        const width = theme.textWidth(font, caption, 13) + 22;
        const color = if (lacking) theme.colors.warning else theme.colors.ok;
        if (x + width > inner.x + inner.width) {
            x = inner.x + 6;
            y += 32;
        }
        widgets.roundedLines(.{ .x = x, .y = y, .width = width, .height = 25 }, 12, color);
        theme.text(font, caption, x + 11, y + 6, 13, color);
        x += width + 8;
    }
    y += 36;
    if (state.outdated.len > 0) {
        var names: [200]u8 = undefined;
        theme.text(font, widgets.fitted(font, widgets.format(&cell, "entrega desatualizada: {s}", .{joined(&names, state.outdated)}), 14, inner.width - 12, &fitted), inner.x + 6, y, 14, theme.colors.warning);
        y += 26;
    }
    // o que muda no avião
    const bottom = inner.y + inner.height - 40;
    const comments_height = 26 * @as(f32, @floatFromInt(@min(item.data.comentarios.len, 5)));
    comparison.drawTabs(ui, .{ .x = inner.x, .y = y, .width = inner.width, .height = 38 });
    y += 46;
    const body: rl.Rectangle = .{ .x = inner.x, .y = y, .width = inner.width, .height = bottom - comments_height - 10 - y };
    switch (@as(request_view.Tab, @enumFromInt(comparison.tab))) {
        .plane => comparison.drawPlane(ui, body),
        .graphs => comparison.drawGraphs(ui, body, repo),
        .values => drawChanges(ui, body, state.changes, memory),
    }
    y = bottom - comments_height - 6;
    const skip = item.data.comentarios.len - @min(item.data.comentarios.len, 5);
    for (item.data.comentarios[skip..]) |comment| {
        theme.text(font, widgets.fitted(font, widgets.format(&cell, "{s}: {s}", .{ comment.quem, comment.texto }), 14, inner.width - 12, &fitted), inner.x + 6, y, 14, theme.colors.ink);
        y += 26;
    }
    // os botões: quem revisa aprova ou devolve; quem pediu atualiza ou desiste
    var request: Request = .none;
    x = inner.x;
    const mine = std.ascii.eqlIgnoreCase(item.data.quem, state.own);
    if (item.for_me and item.data.estado != .recusado) {
        const alone = item.missing_with_me.len == 0;
        if (widgets.primaryButton(ui, .{ .x = x, .y = bottom, .width = 160, .height = 32 }, if (alone) "Aprovar e juntar" else "Aprovar", true)) request = .{ .approve = chosen };
        x += 168;
        if (dialogs.button(ui, .{ .x = x, .y = bottom, .width = 140, .height = 32 }, "Pedir mudança…")) request = .{ .ask_change = chosen };
        x += 148;
        if (dialogs.button(ui, .{ .x = x, .y = bottom, .width = 100, .height = 32 }, "Recusar…")) request = .{ .refuse = chosen };
        x += 108;
    }
    if (mine) {
        if (item.stale) {
            if (dialogs.button(ui, .{ .x = x, .y = bottom, .width = 200, .height = 32 }, "Atualizar com a principal")) request = .{ .refresh = chosen };
            x += 208;
        }
        if (dialogs.button(ui, .{ .x = x, .y = bottom, .width = 100, .height = 32 }, "Desistir")) request = .{ .withdraw = chosen };
    }
    return request;
}

/// a janela "Nova variante": a área (o começo do nome), o nome e de onde ela parte
pub const VariantForm = struct {
    open: bool = false,
    area: ?usize = null,
    name: [61:0]u8 = @splat(0),
    base: [160]u8 = undefined,
    base_length: usize = 0,

    /// abre a janela para uma variante que parte de `base` (vazio: da aberta), com a área de quem está neste PC marcada
    pub fn show(form: *VariantForm, state: *const State, base: []const u8) void {
        form.* = .{ .open = true };
        form.base_length = @min(base.len, form.base.len);
        @memcpy(form.base[0..form.base_length], base[0..form.base_length]);
        if (state.own.len > 0) for (0..state.rules.areas.len) |index| if (roles.isMember(state.rules, index, state.own)) {
            form.area = index;
            break;
        };
    }

    /// desenha; devolve o nome inteiro (`aerodinamica/leve`) no "Criar"
    pub fn draw(form: *VariantForm, ui: *widgets.Ui, screen: rl.Rectangle, state: *const State, memory: std.mem.Allocator) ?[]const u8 {
        if (!form.open) return null;
        if (rl.isKeyPressed(.escape)) {
            form.open = false;
            return null;
        }
        rl.drawRectangleRec(screen, .{ .r = 20, .g = 30, .b = 50, .a = 90 });
        const font = ui.fonts.regular;
        const areas = state.rules.areas;
        const chip_width: f32 = 168;
        const rows: f32 = @floatFromInt((areas.len + 1 + 2) / 3);
        const box: rl.Rectangle = .{ .x = screen.x + (screen.width - 560) / 2, .y = screen.y + screen.height * 0.18, .width = 560, .height = 210 + rows * 36 };
        const inner = widgets.card(ui, box, "Nova variante");
        var cell: [200:0]u8 = undefined;
        var fitted: [200]u8 = undefined;
        var y = inner.y + 4;
        const from = form.base[0..form.base_length];
        theme.text(font, widgets.fitted(font, widgets.format(&cell, "a partir de: {s}", .{if (from.len > 0) from else "a variante aberta"}), 14, inner.width - 20, &fitted), inner.x + 10, y, 14, theme.colors.muted);
        y += 28;
        const order = treeOrder(memory, state.rules);
        for (0..areas.len + 1) |position| {
            const index: ?usize = if (position == 0) null else if (position - 1 < order.len) order[position - 1] else break;
            const chip: rl.Rectangle = .{ .x = inner.x + 10 + @as(f32, @floatFromInt(position % 3)) * (chip_width + 8), .y = y + @as(f32, @floatFromInt(position / 3)) * 36, .width = chip_width, .height = 28 };
            const on = form.area == index;
            widgets.rounded(chip, 6, if (on) theme.colors.accent else if (ui.hovering(chip)) theme.colors.selected else theme.colors.field);
            if (!on) widgets.roundedLines(chip, 6, theme.colors.line);
            theme.text(font, widgets.fitted(font, if (index) |known| areas[known].nome else "Geral", 14, chip.width - 16, &fitted), chip.x + 8, chip.y + 7, 14, if (on) theme.colors.on_accent else theme.colors.ink);
            if (ui.clickedIn(chip)) form.area = index;
        }
        y += rows * 36 + 6;
        theme.text(font, "nome", inner.x + 10, y, 14, theme.colors.label);
        y += 20;
        _ = ui_kit.raygui.textBox(.{ .x = inner.x + 10, .y = y, .width = inner.width - 20, .height = 30 }, &form.name, true);
        const name = roles.slug(memory, std.mem.sliceTo(&form.name, 0)) catch "";
        const bottom = box.y + box.height - 48;
        if (dialogs.button(ui, .{ .x = box.x + 20, .y = bottom, .width = 110, .height = 32 }, "Cancelar")) form.open = false;
        const ready = name.len > 0;
        const created = widgets.primaryButton(ui, .{ .x = box.x + box.width - 140, .y = bottom, .width = 120, .height = 32 }, "Criar", ready) or (ready and (rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter)));
        ui.click_taken = true;
        if (!created) return null;
        form.open = false;
        const index = form.area orelse return name;
        return std.fmt.allocPrint(memory, "{s}/{s}", .{ roles.branchFolder(memory, state.rules, index) catch return name, name }) catch name;
    }
};
