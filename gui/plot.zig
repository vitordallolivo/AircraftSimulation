//! Gráfico de linhas dentro de um cartão: eixos com marcas redondas, grade fraca, as curvas na paleta do tema
//! (uma cor por curva, tracejada se pedido) e a legenda embaixo, quebrando em linhas. Também faz nuvem de pontos
//! colorida por um valor (o mapa do aeroopt).
//!
//! Todo gráfico de linhas tem o mesmo comportamento, em qualquer tela: um clique num nome da legenda liga ou
//! desliga aquela curva (as desligadas ficam apagadas na legenda e saem dos eixos), e o botão direito abre um menu
//! para marcar as curvas e exportar o gráfico em PNG, em PDF ou só os dados das curvas marcadas em CSV. O estado
//! de cada gráfico (as curvas desligadas) fica guardado pelo título, entre um quadro e outro.
//!
//! Para gravar vários de uma vez, o mesmo menu marca o gráfico para a seleção (ele ganha uma marca no canto) ou marca
//! todos os da tela, e "Salvar os selecionados" grava cada um num arquivo, no formato da extensão escolhida (PNG, PDF
//! ou CSV), com o título do gráfico no nome.
const std = @import("std");
const system = @import("system.zig");
const rl = @import("raylib");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");
const numbers = @import("numbers.zig");
const dialogs = @import("dialogs.zig");
const export_file = @import("export.zig");
const tex = @import("tex.zig");

/// uma curva: x e y do mesmo tamanho
pub const Series = struct {
    name: [:0]const u8,
    xs: []const f64,
    ys: []const f64,
    dashed: bool = false,
    points: bool = false, // só os pontos, sem ligar
    color_index: ?usize = null, // cor fixa da paleta (senão, a ordem da curva)
    color: ?rl.Color = null, // a cor que o resultado pediu (vence a da paleta)
    width: f32 = 2.2,
    in_legend: bool = true, // falso: a reta repetida (o outro lado do fim do curso) não aparece de novo na legenda
    // região sombreada até a outra borda: `fill_ys` no mesmo x (sobra de potência, subida) ou `fill_xs` no mesmo y
    // (o envelope de voo, de V_min a V_max em cada altitude)
    fill_ys: []const f64 = &.{},
    fill_xs: []const f64 = &.{},
    strong: bool = false, // a sombra mais forte
    marker: Marker = .none, // um símbolo em cada ponto (a estrela do máximo)
    marker_size: f32 = 0, // 0: o padrão do símbolo
    marker_line: bool = false, // com marcador, liga os pontos também
    span: bool = false, // faixa vertical sombreada de xs[0] a xs[1] (o trecho do voo nivelado)
    // a escolha ligada entre gráficos: os pontos são itens do grupo `pick` (o hash do nome; 0: nenhum), o k-ésimo é o
    // item `ids[k]`; clicar num deles escolhe o item em todos os gráficos do grupo
    pick: u64 = 0,
    ids: []const f64 = &.{},
    // a curva só aparece com o item `shows` do grupo escolhido (-1: quando nenhum está; a asa do melhor)
    shows: ?f64 = null,

    /// a cor desta curva, sendo a `index`-ésima do gráfico
    pub fn colorAt(s: Series, index: usize) rl.Color {
        return theme.readable(s.color orelse theme.plotColor(s.color_index orelse index));
    }
};

/// os símbolos de ponto, os mesmos nomes da GUI PyQt (`_symbol`): "o", "star", "s", "t", "d", "+", "x"
pub const Marker = enum {
    none,
    circle,
    star,
    square,
    triangle,
    diamond,
    plus,
    cross,

    /// o símbolo pelo nome que vem do Python
    pub fn named(name: []const u8) Marker {
        const names = [_]struct { []const u8, Marker }{
            .{ "o", .circle },  .{ "star", .star },   .{ "s", .square }, .{ "t", .triangle }, .{ "^", .triangle },
            .{ "v", .triangle }, .{ "d", .diamond }, .{ "+", .plus },   .{ "x", .cross },
        };
        for (names) |entry| if (std.mem.eql(u8, entry[0], name)) return entry[1];
        return if (name.len > 0) .circle else .none;
    }
};

/// pontos coloridos por um valor (azul → laranja), sem legenda de curvas
pub const Cloud = struct {
    xs: []const f64,
    ys: []const f64,
    values: []const f64,
    value_name: [:0]const u8,
    highlight: ?usize = null, // um ponto marcado (o melhor)
};

/// um gráfico 2D do resultado de uma análise (o JSON `{"kind": "2d", "title", "xlabel", "ylabel", "curves": [...]}`
/// que as análises escrevem): os textos, as curvas e a escala pedida
pub const Chart = struct {
    title: [:0]const u8,
    x_label: [:0]const u8,
    y_label: [:0]const u8,
    series: []Series,
    x_limits: ?numbers.Range = null, // a escala que o resultado pediu (`_xlim`, `_ylim`)
    y_limits: ?numbers.Range = null,
};

/// lê um gráfico 2D do JSON de um resultado; nulo quando o item não é 2D ou não tem curvas
pub fn readChart(memory: std.mem.Allocator, item: std.json.Value) error{ OutOfMemory, BadReply }!?Chart {
    if (item != .object or !std.mem.eql(u8, jsonText(item, "kind"), "2d")) return null;
    const curves_value = item.object.get("curves") orelse return null;
    if (curves_value != .array or curves_value.array.items.len == 0) return null;
    const curves = curves_value.array.items;
    const series = try memory.alloc(Series, curves.len);
    for (curves, 0..) |curve, k| {
        if (curve != .object) return error.BadReply;
        const xs_value = curve.object.get("x") orelse return error.BadReply;
        const ys_value = curve.object.get("y") orelse return error.BadReply;
        if (xs_value != .array or ys_value != .array) return error.BadReply;
        const xs_json = xs_value.array.items;
        const ys_json = ys_value.array.items;
        // um valor que não é número fica NaN: corta a linha ali, como na GUI PyQt, e mantém os índices alinhados com
        // a outra borda da sombra
        const count = @min(xs_json.len, ys_json.len);
        const xs = try memory.alloc(f64, count);
        const ys = try memory.alloc(f64, count);
        for (0..count) |i| {
            xs[i] = jsonNumber(xs_json[i]) orelse std.math.nan(f64);
            ys[i] = jsonNumber(ys_json[i]) orelse std.math.nan(f64);
        }
        series[k] = .{
            .name = try memory.dupeZ(u8, jsonText(curve, "name")),
            .xs = xs,
            .ys = ys,
            .dashed = jsonFlag(curve, "dashed"),
            .in_legend = curve.object.get("legend") == null or jsonFlag(curve, "legend"),
            .color = hexColor(jsonText(curve, "color")),
            .width = if (curve.object.get("width")) |w| @floatCast(jsonNumber(w) orelse 2.2) else 2.2,
            .fill_ys = try jsonNumbers(memory, curve.object.get("fill"), count),
            .fill_xs = try jsonNumbers(memory, curve.object.get("fill_x"), count),
            .strong = jsonFlag(curve, "strong"),
            .marker = Marker.named(jsonText(curve, "marker")),
            .marker_size = if (curve.object.get("size")) |size| @floatCast(jsonNumber(size) orelse 0) else 0,
            .marker_line = jsonFlag(curve, "line"),
            .span = jsonFlag(curve, "vspan"),
            .pick = pickGroup(jsonText(curve, "pick")),
            .ids = try jsonNumbers(memory, curve.object.get("ids"), count),
            .shows = if (curve.object.get("shows")) |id| jsonNumber(id) else null,
        };
    }
    return .{ .title = try memory.dupeZ(u8, jsonText(item, "title")), .x_label = try memory.dupeZ(u8, jsonText(item, "xlabel")), .y_label = try memory.dupeZ(u8, jsonText(item, "ylabel")), .series = series, .x_limits = jsonLimits(item.object.get("xlim")), .y_limits = jsonLimits(item.object.get("ylim")) };
}

/// o gráfico lido, desenhado no cartão `rect`
pub fn drawChart(ui: *widgets.Ui, rect: rl.Rectangle, read: Chart) void {
    lines(ui, rect, .{ .title = read.title, .x_label = read.x_label, .y_label = read.y_label, .x_limits = read.x_limits, .y_limits = read.y_limits }, read.series);
}

fn jsonText(value: std.json.Value, key: []const u8) []const u8 {
    if (value != .object) return "";
    const found = value.object.get(key) orelse return "";
    return if (found == .string) found.string else "";
}

fn jsonFlag(value: std.json.Value, key: []const u8) bool {
    if (value != .object) return false;
    const found = value.object.get(key) orelse return false;
    return found == .bool and found.bool;
}

fn jsonNumber(value: std.json.Value) ?f64 {
    return switch (value) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => null,
    };
}

/// uma lista de números do JSON com `count` itens (o que não é número vira NaN); vazia se não veio
fn jsonNumbers(memory: std.mem.Allocator, value: ?std.json.Value, count: usize) ![]const f64 {
    const list = value orelse return &.{};
    if (list != .array) return &.{};
    const out = try memory.alloc(f64, count);
    for (out, 0..) |*v, i| v.* = if (i < list.array.items.len) jsonNumber(list.array.items[i]) orelse std.math.nan(f64) else std.math.nan(f64);
    return out;
}

/// [mín, máx] do JSON → faixa do eixo
fn jsonLimits(value: ?std.json.Value) ?numbers.Range {
    const list = value orelse return null;
    if (list != .array or list.array.items.len < 2) return null;
    const low = jsonNumber(list.array.items[0]) orelse return null;
    const high = jsonNumber(list.array.items[1]) orelse return null;
    return if (high > low) .{ .low = low, .high = high } else null;
}

fn hexColor(text: []const u8) ?rl.Color {
    if (text.len != 7 or text[0] != '#') return null;
    const value = std.fmt.parseInt(u32, text[1..], 16) catch return null;
    return .{ .r = @intCast(value >> 16), .g = @intCast((value >> 8) & 0xff), .b = @intCast(value & 0xff), .a = 255 };
}

pub const Axes = struct {
    title: [:0]const u8,
    x_label: [:0]const u8,
    y_label: [:0]const u8,
    equal_axes: bool = false, // a mesma escala em x e em y (um contorno de perfil)
    // a escala pedida pelo resultado (`_xlim`, `_ylim`): as curvas seguem inteiras, cortadas na borda
    x_limits: ?numbers.Range = null,
    y_limits: ?numbers.Range = null,
};

pub const Frame = struct {
    area: rl.Rectangle,
    x_range: numbers.Range,
    y_range: numbers.Range,

    /// pixel → ponto dos dados
    pub fn toData(frame: Frame, at: rl.Vector2) [2]f64 {
        const fx: f64 = (at.x - frame.area.x) / frame.area.width;
        const fy: f64 = (frame.area.y + frame.area.height - at.y) / frame.area.height;
        return .{ frame.x_range.low + fx * (frame.x_range.high - frame.x_range.low), frame.y_range.low + fy * (frame.y_range.high - frame.y_range.low) };
    }

    /// ponto dos dados → pixel
    pub fn toScreen(frame: Frame, x: f64, y: f64) rl.Vector2 {
        const fx = (x - frame.x_range.low) / (frame.x_range.high - frame.x_range.low);
        const fy = (y - frame.y_range.low) / (frame.y_range.high - frame.y_range.low);
        return .{ .x = frame.area.x + @as(f32, @floatCast(fx)) * frame.area.width, .y = frame.area.y + frame.area.height - @as(f32, @floatCast(fy)) * frame.area.height };
    }
};

/// cartão com o gráfico das curvas (com a legenda que liga e desliga e o menu do botão direito)
pub fn lines(ui: *widgets.Ui, rect: rl.Rectangle, axes: Axes, series: []const Series) void {
    const state = stateFor(axes.title);
    state.is_plot = true;
    state.seen = frame_count;
    if (state.pending) |kind| {
        state.pending = null;
        exportPlot(ui, rect, axes, series, state, kind);
    }
    drawLines(ui, rect, axes, series, state, true);
    // a caixa da seleção no canto do cartão, sempre à vista: clicar marca ou desmarca o gráfico (para salvar os
    // marcados juntos pelo botão direito); antes ela só aparecia depois de marcar pelo menu
    const box: rl.Rectangle = .{ .x = rect.x + rect.width - 30, .y = rect.y + 12, .width = 16, .height = 16 };
    const area: rl.Rectangle = .{ .x = box.x - 4, .y = box.y - 4, .width = box.width + 8, .height = box.height + 8 };
    if (ui.clickedIn(area)) state.selected = !state.selected;
    widgets.checkBox(box, state.selected);
    if (ui.hovering(area) and !state.selected) widgets.roundedLines(box, 4, theme.colors.accent);
    // o botão direito no cartão abre o menu deste gráfico
    if (ui.right_clicked and ui.hovering(rect)) {
        menu.open = true;
        menu.key = state.key;
        menu.at = ui.mouse;
        menu.is_table = false;
        ui.right_clicked = false;
    }
    if (menu.open and menu.key == state.key) menu.capture(axes, series, state);
}

fn drawLines(ui: *widgets.Ui, rect: rl.Rectangle, axes: Axes, series: []const Series, state: *State, interactive: bool) void {
    const inner = widgets.card(ui, rect, axes.title);
    var x_range: ?numbers.Range = null;
    var y_range: ?numbers.Range = null;
    const matched = hasShownCurve(series);
    legend_matched = matched;
    // as faixas juntam os dados das curvas ligadas; uma reta vertical (x igual) ou horizontal só entra com o
    // valor dela, sem a meia unidade de folga que `Range.of` dá a um valor único
    for (series) |s| {
        if (state.isHidden(s.name) or !present(s, matched)) continue;
        if (s.span) {
            if (extent(s.xs)) |rx| x_range = if (x_range) |r| r.merge(rx) else rx;
            continue;
        }
        var rx = extent(s.xs) orelse continue;
        var ry = extent(s.ys) orelse continue;
        if (extent(s.fill_xs)) |other| rx = rx.merge(other);
        if (extent(s.fill_ys)) |other| ry = ry.merge(other);
        x_range = if (x_range) |r| r.merge(rx) else rx;
        y_range = if (y_range) |r| r.merge(ry) else ry;
    }
    if (x_range) |r| x_range = numbers.Range.of(&.{ r.low, r.high }, 0);
    if (y_range) |r| y_range = numbers.Range.of(&.{ r.low, r.high }, 0.06);
    if (axes.x_limits) |limits| x_range = limits;
    if (axes.y_limits) |limits| y_range = limits;
    const legend_height = legendHeight(ui, inner.width, series);
    const frame = drawFrame(ui, inner, axes, x_range orelse .{ .low = 0, .high = 1 }, y_range orelse .{ .low = 0, .high = 1 }, legend_height, axes.equal_axes);
    ui.pushClip(.{ .x = frame.area.x, .y = frame.area.y - 1, .width = frame.area.width + 1, .height = frame.area.height + 2 });
    // as sombras primeiro, embaixo das linhas
    for (series, 0..) |s, i| {
        if (state.isHidden(s.name) or !present(s, matched)) continue;
        if (s.span and s.xs.len >= 2) {
            const a = frame.toScreen(s.xs[0], frame.y_range.high);
            const b = frame.toScreen(s.xs[1], frame.y_range.low);
            rl.drawRectangleRec(.{ .x = @min(a.x, b.x), .y = a.y, .width = @abs(b.x - a.x), .height = b.y - a.y }, shade(s.colorAt(i), false));
        }
        if (s.fill_ys.len > 0 or s.fill_xs.len > 0) fillBetween(frame, s, shade(s.colorAt(i), s.strong));
    }
    for (series, 0..) |s, i| {
        if (state.isHidden(s.name) or s.span or !present(s, matched)) continue;
        const color = s.colorAt(i);
        const n = @min(s.xs.len, s.ys.len);
        if (s.marker != .none) {
            if (s.marker_line) connect(frame, s, color);
            for (0..n) |k| if (std.math.isFinite(s.xs[k]) and std.math.isFinite(s.ys[k])) drawMarker(s.marker, frame.toScreen(s.xs[k], s.ys[k]), if (s.marker_size > 0) s.marker_size else defaultMarkerSize(s.marker), color);
            continue;
        }
        if (s.fill_ys.len > 0 or s.fill_xs.len > 0) { // a borda da sombra, fina
            var thin = s;
            thin.width = 1;
            connect(frame, thin, color);
            continue;
        }
        if (s.points) {
            for (0..n) |k| if (std.math.isFinite(s.ys[k])) rl.drawCircleV(frame.toScreen(s.xs[k], s.ys[k]), 3, color);
            continue;
        }
        connect(frame, s, color);
    }
    drawPicked(frame, series, state);
    if (interactive) updateProbe(ui, frame, series, state, matched);
    if (state.probe) |probe| if (interactive) drawProbe(ui, frame, series, probe);
    ui.popClip();
    drawLegend(ui, .{ .x = inner.x + 10, .y = inner.y + inner.height - legend_height + 4, .width = inner.width - 20, .height = legend_height }, series, state, interactive);
}

// ------------------------------------------------------------------ tabela de dados

/// uma célula: o texto da tela e, se for número, o valor inteiro (o que vai para o CSV)
pub const Cell = struct {
    text: [:0]const u8,
    value: ?f64 = null,
    color: ?rl.Color = null,
};

/// cartão com uma tabela de dados: cabeçalho e linhas, em colunas de larguras `widths` (frações da largura; a
/// última fica com o resto). O botão direito exporta a tabela em CSV, com os números inteiros
pub fn table(ui: *widgets.Ui, rect: rl.Rectangle, title: [:0]const u8, headers: []const [:0]const u8, rows: []const []const Cell, widths: []const f32) void {
    const state = stateFor(title);
    if (state.pending) |kind| {
        state.pending = null;
        if (kind == .xlsx) {
            if (ui.exporter) |exporter| exporter.handOver(.{ .title = title, .headers = headers, .rows = rows });
        } else exportTable(state, headers, rows);
    }
    const inner = widgets.labeledCard(ui, rect, title);
    var columns: [24]f32 = undefined;
    var x = inner.x;
    for (headers, 0..) |_, k| {
        if (k >= columns.len) break;
        columns[k] = x;
        x += inner.width * (if (k < widths.len) widths[k] else 0);
    }
    const count = @min(headers.len, columns.len);
    for (headers[0..count], 0..) |header, k| theme.text(ui.fonts.regular, header, columns[k], inner.y, 13, theme.colors.accent);
    var y = inner.y + 24;
    for (rows) |row| {
        for (row[0..@min(row.len, count)], 0..) |cell, k| {
            // o texto fica dentro da coluna (e do cartão): o que não cabe acaba em "…"
            const right = if (k + 1 < count) columns[k + 1] else inner.x + inner.width;
            var buffer: [256]u8 = undefined;
            const shown = widgets.fitted(ui.fonts.regular, cell.text, 14, right - columns[k] - 6, &buffer);
            theme.text(ui.fonts.regular, shown, columns[k], y, 14, cell.color orelse (if (k == 0) theme.colors.label else theme.colors.ink));
        }
        y += 24;
        rl.drawRectangleRec(.{ .x = inner.x, .y = y - 5, .width = inner.width, .height = 1 }, theme.colors.grid);
    }
    if (ui.right_clicked and ui.hovering(rect)) {
        menu.open = true;
        menu.key = state.key;
        menu.at = ui.mouse;
        menu.is_table = true;
        menu.count = 0;
        menu.title_len = @min(title.len, menu.title.len);
        @memcpy(menu.title[0..menu.title_len], title[0..menu.title_len]);
        ui.right_clicked = false;
    }
}

/// a altura de uma tabela com `rows` linhas (para quem arruma os cartões)
pub fn tableHeight(rows: usize) f32 {
    return 34 + 8 + 24 + 24 * @as(f32, @floatFromInt(rows)) + 12;
}

fn exportTable(state: *State, headers: []const [:0]const u8, rows: []const []const Cell) void {
    const path = state.path[0..state.path_len];
    var out: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
    defer out.deinit();
    writeTable(&out.writer, headers, rows) catch return setNote("não gravou {s}: sem memória", .{std.fs.path.basename(path)});
    std.Io.Dir.cwd().writeFile(fileIo(), .{ .sub_path = path, .data = out.written() }) catch |err| return setNote("não gravou {s}: {s}", .{ std.fs.path.basename(path), @errorName(err) });
    system.offerDownload(path);
    setNote("gravado: {s} ({d} linhas)", .{ path, rows.len });
}

/// a tabela em CSV: o cabeçalho e uma linha por linha, com o número inteiro onde a célula tem valor
fn writeTable(writer: *std.Io.Writer, headers: []const [:0]const u8, rows: []const []const Cell) !void {
    for (headers, 0..) |header, k| {
        if (k > 0) try writer.writeByte(',');
        try export_file.writeText(writer, header);
    }
    try writer.writeAll("\n");
    for (rows) |row| {
        for (row, 0..) |cell, k| {
            if (k > 0) try writer.writeByte(',');
            if (cell.value) |value| {
                if (std.math.isFinite(value)) try writer.print("{d}", .{value});
            } else try export_file.writeText(writer, cell.text);
        }
        try writer.writeAll("\n");
    }
}

// ------------------------------------------------------------------ o estado de cada gráfico

pub const ExportKind = enum { png, pdf, csv, xlsx };

/// pede a exportação do gráfico (ou tabela) de título `title`: sai no próximo quadro em que ele for desenhado (prints)
pub fn requestExport(title: []const u8, kind: ExportKind) void {
    stateFor(title).pending = kind;
}

/// os dados de um gráfico (as curvas à vista) ou de uma tabela, para "Exportar → Dados em Excel"
pub const DataExport = struct {
    title: []const u8,
    /// tabela: o cabeçalho e as linhas
    headers: []const [:0]const u8 = &.{},
    rows: []const []const Cell = &.{},
    /// gráfico: as curvas e os eixos (as colunas vão em pares x, y)
    curves: []const Series = &.{},
    axes: ?Axes = null,
};

/// a capacidade "exportar dados": quem monta a planilha dos dados e mostra a prévia antes de gravar. Cada janela
/// (`widgets.Ui.exporter`) recebe a sua do programa; sem nenhuma, os dados saem em CSV. Os dados valem só durante a
/// chamada: quem recebe copia o que precisa
pub const Exporter = struct {
    context: *anyopaque,
    data: *const fn (context: *anyopaque, data: DataExport) void,

    /// entrega os dados de um gráfico ou de uma tabela
    pub fn handOver(exporter: Exporter, data: DataExport) void {
        exporter.data(exporter.context, data);
    }
};

const max_hidden = 16;

const State = struct {
    key: u64 = 0,
    hidden: [max_hidden]u64 = undefined, // os nomes (o hash) das curvas desligadas
    hidden_count: usize = 0,
    pending: ?ExportKind = null, // exportar no próximo quadro, com os dados de então
    path: [600]u8 = undefined,
    path_len: usize = 0,
    selected: bool = false, // na seleção para salvar junto
    is_plot: bool = false, // um gráfico de linhas (as tabelas não entram na seleção)
    seen: u64 = 0, // o quadro em que foi desenhado por último (só os da tela entram em "todos")
    title: [128]u8 = undefined,
    title_len: usize = 0,
    probe: ?Probe = null, // o ponto clicado: o valor de x e y aparece ao lado (como no AeroDrive)
    dragging: bool = false, // o clique começou no gráfico: arrastar leva a leitura junto

    fn isHidden(state: *const State, name: []const u8) bool {
        const id = std.hash.Wyhash.hash(0, name);
        for (state.hidden[0..state.hidden_count]) |hidden| if (hidden == id) return true;
        return false;
    }

    fn toggle(state: *State, name: []const u8) void {
        const id = std.hash.Wyhash.hash(0, name);
        for (state.hidden[0..state.hidden_count], 0..) |hidden, k| if (hidden == id) {
            state.hidden[k] = state.hidden[state.hidden_count - 1];
            state.hidden_count -= 1;
            return;
        };
        if (state.hidden_count < max_hidden) {
            state.hidden[state.hidden_count] = id;
            state.hidden_count += 1;
        }
    }
};

/// a leitura de um gráfico: o ponto dos dados e, se caiu numa curva, qual e o índice do ponto nela
const Probe = struct { x: f64, y: f64, series: ?usize = null, index: usize = 0 };

/// o item escolhido de um grupo de escolha (um indivíduo do Mini-MDO): vale para todos os gráficos do grupo
const Pick = struct { group: u64, id: f64 };
var pick: ?Pick = null;

/// o hash do nome de um grupo de escolha (0: sem grupo)
pub fn pickGroup(name: []const u8) u64 {
    if (name.len == 0) return 0;
    return std.hash.Wyhash.hash(7, name) | 1;
}

/// esquece o item escolhido (um resultado novo)
pub fn clearPick() void {
    pick = null;
}

/// o item escolhido de um grupo
fn pickedIn(group: u64) ?f64 {
    const chosen = pick orelse return null;
    return if (chosen.group == group) chosen.id else null;
}

/// se o gráfico tem a curva do item escolhido (senão, as de "nenhum escolhido" seguem à vista)
fn hasShownCurve(series: []const Series) bool {
    for (series) |s| if (s.shows) |id| if (pickedIn(s.pick)) |chosen| if (id == chosen) return true;
    return false;
}

/// a curva aparece agora (as que dependem do item escolhido só com ele)
fn present(s: Series, matched: bool) bool {
    const id = s.shows orelse return true;
    if (matched) return if (pickedIn(s.pick)) |chosen| id == chosen else false;
    return id < 0;
}

var states: [128]State = undefined;
var state_count: usize = 0;
var spare_state: State = .{};

fn stateFor(title: []const u8) *State {
    const key = std.hash.Wyhash.hash(1, title);
    for (states[0..state_count]) |*state| if (state.key == key) return state;
    if (state_count == states.len) {
        spare_state = .{ .key = key };
        return &spare_state;
    }
    states[state_count] = .{ .key = key };
    const length = @min(title.len, states[state_count].title.len);
    @memcpy(states[state_count].title[0..length], title[0..length]);
    states[state_count].title_len = length;
    state_count += 1;
    return &states[state_count - 1];
}

fn findState(key: u64) ?*State {
    for (states[0..state_count]) |*state| if (state.key == key) return state;
    return null;
}

// ------------------------------------------------------------------ o menu do botão direito e a gravação

const max_menu_series = 16;

/// o menu aberto: guarda os nomes das curvas do gráfico (copiados a cada quadro), para desenhar por cima de tudo
const Menu = struct {
    open: bool = false,
    key: u64 = 0,
    at: rl.Vector2 = .{ .x = 0, .y = 0 },
    title: [128]u8 = undefined,
    title_len: usize = 0,
    names: [max_menu_series][64:0]u8 = undefined,
    checked: [max_menu_series]bool = undefined,
    count: usize = 0,
    is_table: bool = false, // uma tabela: só exportar em CSV
    export_open: bool = false, // o submenu de "Exportar" (PNG, PDF ou CSV) aberto

    fn capture(m: *Menu, axes: Axes, series: []const Series, state: *const State) void {
        m.title_len = @min(axes.title.len, m.title.len);
        @memcpy(m.title[0..m.title_len], axes.title[0..m.title_len]);
        m.count = @min(series.len, max_menu_series);
        for (series[0..m.count], 0..) |s, k| {
            _ = widgets.format(&m.names[k], "{s}", .{s.name});
            m.checked[k] = !state.isHidden(s.name);
        }
    }
};

var menu: Menu = .{};
var saver: dialogs.FilePicker = .{};
var saver_kind: ExportKind = .png;
var saver_key: u64 = 0;
var note: [200:0]u8 = [_:0]u8{0} ** 200; // o resultado da última gravação
var note_frames: u32 = 0;

const Action = enum { export_menu, all_curves, select, select_all, save_selected, clear_selection };
/// os tipos do submenu "Exportar"
const export_kinds = [_]ExportKind{ .png, .pdf, .csv };
const export_captions = [_][:0]const u8{ "Imagem PNG...", "PDF...", "Dados em CSV (curvas marcadas)..." };
const excel_caption: [:0]const u8 = "Dados em Excel (curvas marcadas)...";
const submenu_width: f32 = 250;
const action_count = std.meta.fields(Action).len;
var action_text: [action_count][80:0]u8 = undefined;
var action_list: [action_count][:0]const u8 = undefined;
var frame_count: u64 = 1; // conta os quadros (`overlay` avança)
var batch_total: usize = 0; // os gráficos da última gravação em grupo
var batch_done: usize = 0;
var batch_folder: [600]u8 = undefined;
var batch_folder_len: usize = 0;
var saving_batch = false;
const menu_row: f32 = 28;
const menu_width: f32 = 340;

const table_actions = [_][:0]const u8{"Exportar a tabela em CSV..."};
const table_excel_actions = [_][:0]const u8{"Exportar a tabela em Excel (.xlsx)..."};

/// os dados saem em Excel (com prévia) quando o programa sabe montar a planilha; senão, em CSV
fn dataKind(ui: *const widgets.Ui) ExportKind {
    return if (ui.exporter != null) .xlsx else .csv;
}

fn menuActions(ui: *const widgets.Ui) []const [:0]const u8 {
    if (menu.is_table) return if (ui.exporter != null) &table_excel_actions else &table_actions;
    const selected = selectedCount();
    const this = findState(menu.key);
    for (std.enums.values(Action)) |action| {
        const k = @intFromEnum(action);
        action_list[k] = switch (action) {
            .export_menu => "Exportar  ▸",
            .all_curves => "Marcar todas as curvas",
            .select => if (this != null and this.?.selected) "Tirar este gráfico da seleção" else "Selecionar este gráfico",
            .select_all => "Selecionar todos os gráficos da tela",
            .save_selected => std.fmt.bufPrintZ(&action_text[k], "Salvar os {d} selecionados (PNG, PDF ou CSV)...", .{selected}) catch "Salvar os selecionados...",
            .clear_selection => "Limpar a seleção",
        };
    }
    return &action_list;
}

fn selectedCount() usize {
    var count: usize = 0;
    for (states[0..state_count]) |*state| count += @intFromBool(state.selected);
    return count;
}

fn menuRect(ui: *const widgets.Ui, screen: rl.Rectangle) rl.Rectangle {
    const rows: f32 = @floatFromInt(menuActions(ui).len + menu.count);
    const label_height: f32 = if (menu.is_table) 0 else 26;
    const height = 12 + menu_row * rows + label_height;
    return .{ .x = @min(menu.at.x, screen.width - menu_width - 4), .y = @min(menu.at.y, screen.height - height - 4), .width = menu_width, .height = height };
}

/// verdadeiro enquanto o menu ou o seletor de arquivo está aberto (a tela de baixo não recebe o clique)
/// o submenu "Exportar", ao lado da linha dele (à direita, ou à esquerda se não cabe)
fn submenuRect(screen: rl.Rectangle, area: rl.Rectangle) rl.Rectangle {
    const height = 12 + menu_row * @as(f32, @floatFromInt(export_kinds.len));
    const right = area.x + area.width - 4;
    const x = if (right + submenu_width <= screen.width - 4) right else area.x - submenu_width + 4;
    return .{ .x = x, .y = @min(area.y + 6, screen.height - height - 4), .width = submenu_width, .height = height };
}

pub fn overlayActive() bool {
    return menu.open or saver.open;
}

/// desenha o menu aberto, o seletor de arquivo e o aviso da última gravação; chamar depois da tela
pub fn overlay(ui: *widgets.Ui, width: f32, height: f32) void {
    const screen: rl.Rectangle = .{ .x = 0, .y = 0, .width = width, .height = height };
    if (note_frames > 0) {
        note_frames -= 1;
        const text = std.mem.sliceTo(&note, 0);
        const w = theme.textWidth(ui.fonts.regular, text, 14) + 24;
        const box: rl.Rectangle = .{ .x = width - w - 16, .y = height - 46, .width = w, .height = 32 };
        widgets.rounded(box, 8, theme.colors.ink);
        theme.text(ui.fonts.regular, text, box.x + 12, box.y + 8, 14, theme.colors.on_accent);
    }
    frame_count += 1;
    if (saver.open) {
        if (saver.draw(ui, screen)) |path| {
            if (saving_batch) {
                saving_batch = false;
                return saveSelected(path);
            }
            if (findState(saver_key)) |state| {
                state.path_len = @min(path.len, state.path.len);
                @memcpy(state.path[0..state.path_len], path[0..state.path_len]);
                state.pending = saver_kind;
            }
        }
        return;
    }
    if (!menu.open) return;
    const area = menuRect(ui, screen);
    const submenu = submenuRect(screen, area);
    const in_submenu = menu.export_open and rl.checkCollisionPointRec(ui.mouse, submenu);
    if ((ui.clicked or ui.right_clicked) and !rl.checkCollisionPointRec(ui.mouse, area) and !in_submenu) {
        menu.open = false;
        menu.export_open = false;
        return;
    }
    if (rl.isKeyPressed(.escape)) {
        menu.open = false;
        return;
    }
    rl.drawRectangleRounded(.{ .x = area.x + 2, .y = area.y + 3, .width = area.width, .height = area.height }, 0.05, 6, .{ .r = 0, .g = 0, .b = 0, .a = 28 });
    widgets.rounded(area, 6, theme.colors.field);
    widgets.roundedLines(area, 6, theme.colors.line);
    var y = area.y + 6;
    for (menuActions(ui), 0..) |caption, k| {
        const row: rl.Rectangle = .{ .x = area.x + 4, .y = y, .width = area.width - 8, .height = menu_row };
        const over = rl.checkCollisionPointRec(ui.mouse, row);
        const is_export = !menu.is_table and @as(Action, @enumFromInt(k)) == .export_menu;
        // passar o mouse em "Exportar" abre o submenu; passar em outra linha do menu fecha
        if (over and !menu.is_table) menu.export_open = is_export;
        if (over or (is_export and menu.export_open)) widgets.rounded(row, 4, theme.colors.hover);
        theme.text(ui.fonts.regular, caption, row.x + 10, row.y + 6, 14, theme.colors.accent);
        if (ui.clicked and over) {
            if (menu.is_table) chooseExport(dataKind(ui)) else if (is_export) menu.export_open = true else chooseAction(@enumFromInt(k));
        }
        y += menu_row;
    }
    if (menu.is_table) {
        ui.click_taken = true;
        return;
    }
    theme.text(ui.fonts.regular, "curvas (marcadas = no gráfico e nos dados):", area.x + 12, y + 6, 12, theme.colors.muted);
    y += 26;
    for (0..menu.count) |k| {
        const row: rl.Rectangle = .{ .x = area.x + 4, .y = y, .width = area.width - 8, .height = menu_row };
        if (rl.checkCollisionPointRec(ui.mouse, row)) widgets.rounded(row, 4, theme.colors.hover);
        widgets.checkBox(.{ .x = row.x + 8, .y = row.y + 6, .width = 16, .height = 16 }, menu.checked[k]);
        theme.text(ui.fonts.regular, std.mem.sliceTo(&menu.names[k], 0), row.x + 32, row.y + 6, 13, theme.colors.ink);
        if (ui.clicked and rl.checkCollisionPointRec(ui.mouse, row)) {
            if (findState(menu.key)) |state| state.toggle(std.mem.sliceTo(&menu.names[k], 0));
            menu.checked[k] = !menu.checked[k];
        }
        y += menu_row;
    }
    if (menu.export_open) {
        rl.drawRectangleRounded(.{ .x = submenu.x + 2, .y = submenu.y + 3, .width = submenu.width, .height = submenu.height }, 0.05, 6, .{ .r = 0, .g = 0, .b = 0, .a = 28 });
        widgets.rounded(submenu, 6, theme.colors.field);
        widgets.roundedLines(submenu, 6, theme.colors.line);
        var row_y = submenu.y + 6;
        for (export_kinds, export_captions) |listed, listed_caption| {
            const kind = if (listed == .csv) dataKind(ui) else listed;
            const caption = if (kind == .xlsx) excel_caption else listed_caption;
            const row: rl.Rectangle = .{ .x = submenu.x + 4, .y = row_y, .width = submenu.width - 8, .height = menu_row };
            const over = rl.checkCollisionPointRec(ui.mouse, row);
            if (over) widgets.rounded(row, 4, theme.colors.hover);
            theme.text(ui.fonts.regular, caption, row.x + 10, row.y + 6, 14, theme.colors.accent);
            if (ui.clicked and over) chooseExport(kind);
            row_y += menu_row;
        }
    }
    ui.click_taken = true;
}

fn chooseAction(action: Action) void {
    menu.open = false;
    menu.export_open = false;
    switch (action) {
        .export_menu => return,
        .all_curves => {
            if (findState(menu.key)) |state| state.hidden_count = 0;
            return;
        },
        .select => {
            if (findState(menu.key)) |state| state.selected = !state.selected;
            return;
        },
        .select_all => {
            for (states[0..state_count]) |*state| {
                if (state.is_plot and state.seen + 2 >= frame_count) state.selected = true;
            }
            return;
        },
        .clear_selection => {
            for (states[0..state_count]) |*state| state.selected = false;
            return;
        },
        .save_selected => {
            if (selectedCount() == 0) return setNote("nenhum gráfico selecionado (botão direito: Selecionar este gráfico)", .{});
            var title_buffer: [96]u8 = undefined;
            const title = std.fmt.bufPrint(&title_buffer, "Salvar os {d} gráficos (a extensão escolhe o formato)", .{selectedCount()}) catch "Salvar os gráficos";
            var home_buffer: [512]u8 = undefined;
            saver.showSave(title, dialogs.home(&home_buffer), &.{ ".png", ".pdf", ".csv" }, "graficos.png");
            saving_batch = true;
            return;
        },
    }
}

/// um tipo do submenu "Exportar" (ou o CSV da tabela): pergunta onde gravar
fn chooseExport(kind: ExportKind) void {
    menu.open = false;
    menu.export_open = false;
    saving_batch = false;
    // Excel: a prévia vem antes, e é nela que se escolhe onde gravar
    if (kind == .xlsx) {
        if (findState(menu.key)) |state| state.pending = .xlsx;
        return;
    }
    const index: usize = switch (kind) {
        .png => 0,
        .pdf => 1,
        .csv, .xlsx => 2,
    };
    const kinds = export_kinds;
    const extensions = [_][]const []const u8{ &.{".png"}, &.{".pdf"}, &.{".csv"} };
    saver_kind = kinds[index];
    saver_key = menu.key;
    var name_buffer: [160]u8 = undefined;
    const name = export_file.fileName(&name_buffer, menu.title[0..menu.title_len], @tagName(saver_kind));
    const titles = [_][]const u8{ "Exportar o gráfico (PNG)", "Exportar o gráfico (PDF)", "Exportar os dados (CSV)" };
    // na pasta pessoal: a pasta do programa instalado pode não aceitar escrita
    var home_buffer: [512]u8 = undefined;
    saver.showSave(titles[index], dialogs.home(&home_buffer), extensions[index], name);
}

/// grava os gráficos selecionados: `path` dá a pasta, o começo do nome e o formato (pela extensão); cada gráfico vira
/// `<começo>_<título>.<ext>`, gravado no quadro seguinte, quando ele for desenhado de novo
fn saveSelected(path: []const u8) void {
    const extension = std.fs.path.extension(path);
    const kind: ExportKind = if (std.ascii.eqlIgnoreCase(extension, ".pdf")) .pdf else if (std.ascii.eqlIgnoreCase(extension, ".csv")) .csv else .png;
    const folder = std.fs.path.dirname(path) orelse ".";
    const stem = std.fs.path.stem(path);
    batch_folder_len = @min(folder.len, batch_folder.len);
    @memcpy(batch_folder[0..batch_folder_len], folder[0..batch_folder_len]);
    batch_total = 0;
    batch_done = 0;
    for (states[0..state_count]) |*state| {
        if (!state.selected) continue;
        var name_buffer: [160]u8 = undefined;
        const name = export_file.fileName(&name_buffer, state.title[0..state.title_len], @tagName(kind));
        const full = std.fmt.bufPrint(&state.path, "{s}/{s}_{s}", .{ folder, stem, name }) catch continue;
        state.path_len = full.len;
        state.pending = kind;
        batch_total += 1;
    }
    setNote("gravando {d} gráficos em {s}", .{ batch_total, folder });
}

/// o aviso de um arquivo gravado: sozinho, o caminho; na gravação em grupo, quantos já foram
fn noteSaved(path: []const u8) void {
    if (batch_total > 0 and batch_done < batch_total) {
        batch_done += 1;
        return setNote("gravados {d} de {d} em {s}", .{ batch_done, batch_total, batch_folder[0..batch_folder_len] });
    }
    setNote("gravado: {s}", .{path});
}

fn setNote(comptime format: []const u8, args: anytype) void {
    _ = std.fmt.bufPrintZ(&note, format, args) catch {};
    note_frames = 240;
}

fn fileIo() std.Io {
    return system.io();
}

/// grava o gráfico: CSV com as curvas marcadas; PNG e PDF com a imagem do cartão desenhada de novo numa textura,
/// em escala 2 (fica nítida impressa)
fn exportPlot(ui: *widgets.Ui, rect: rl.Rectangle, axes: Axes, series: []const Series, state: *State, kind: ExportKind) void {
    const path = state.path[0..state.path_len];
    const gpa = std.heap.page_allocator;
    if (kind == .xlsx) {
        var visible: [32]Series = undefined;
        var count: usize = 0;
        for (series) |s| {
            if (state.isHidden(s.name) or count == visible.len) continue;
            visible[count] = s;
            count += 1;
        }
        if (ui.exporter) |exporter| exporter.handOver(.{ .title = axes.title, .curves = visible[0..count], .axes = axes });
        return;
    }
    if (kind == .csv) {
        var columns: [2 * 32]export_file.Column = undefined;
        var headers: [2 * 32][160]u8 = undefined;
        var count: usize = 0;
        for (series) |s| {
            if (state.isHidden(s.name) or count + 2 > columns.len) continue;
            const n = @min(s.xs.len, s.ys.len);
            columns[count] = .{ .name = std.fmt.bufPrint(&headers[count], "{s} · {s}", .{ s.name, axes.x_label }) catch s.name, .values = s.xs[0..n] };
            columns[count + 1] = .{ .name = std.fmt.bufPrint(&headers[count + 1], "{s} · {s}", .{ s.name, axes.y_label }) catch s.name, .values = s.ys[0..n] };
            count += 2;
        }
        export_file.saveCsv(gpa, fileIo(), path, columns[0..count]) catch |err| return setNote("não gravou {s}: {s}", .{ std.fs.path.basename(path), @errorName(err) });
        system.offerDownload(path);
        return noteSaved(path);
    }
    const scale: f32 = 2;
    const width: i32 = @intFromFloat(@ceil(rect.width * scale));
    const height: i32 = @intFromFloat(@ceil(rect.height * scale));
    const target = rl.loadRenderTexture(width, height) catch return setNote("não gravou: sem memória de vídeo", .{});
    defer rl.unloadRenderTexture(target);
    // desenha o cartão de novo na textura: sem recorte da tela, sem mouse, com a câmera levando o cartão para (0, 0)
    const clips = ui.suspendClips();
    const mouse = ui.mouse;
    const clicked = ui.clicked;
    ui.mouse = .{ .x = -1e6, .y = -1e6 };
    ui.clicked = false;
    const screen_scale = ui.clip_scale;
    ui.clip_origin = .{ .x = rect.x, .y = rect.y };
    ui.clip_scale = scale;
    rl.beginTextureMode(target);
    rl.clearBackground(rl.Color.white);
    rl.beginMode2D(.{ .offset = .{ .x = 0, .y = 0 }, .target = .{ .x = rect.x, .y = rect.y }, .rotation = 0, .zoom = scale });
    drawLines(ui, rect, axes, series, state, false);
    rl.endMode2D();
    rl.endTextureMode();
    widgets.restoreDisplayScale();
    ui.clip_origin = .{ .x = 0, .y = 0 };
    ui.clip_scale = screen_scale;
    ui.mouse = mouse;
    ui.clicked = clicked;
    ui.resumeClips(clips);
    var image = rl.loadImageFromTexture(target.texture) catch return setNote("não gravou: não li a imagem", .{});
    defer rl.unloadImage(image);
    rl.imageFlipVertical(&image); // a textura sai de cabeça para baixo
    if (kind == .png) {
        var zero_path: [601]u8 = undefined;
        const text = std.fmt.bufPrintZ(&zero_path, "{s}", .{path}) catch return;
        if (!rl.exportImage(image, text)) return setNote("não gravou {s}", .{std.fs.path.basename(path)});
        system.offerDownload(path);
        return noteSaved(path);
    }
    rl.imageFormat(&image, .uncompressed_r8g8b8);
    const pixels: [*]const u8 = @ptrCast(image.data);
    const bytes = pixels[0..@as(usize, @intCast(width * height * 3))];
    // a página no tamanho do cartão na tela (1 pixel da tela = 0,75 pt, os 96 dpi de costume)
    export_file.savePdf(gpa, fileIo(), path, bytes, @intCast(width), @intCast(height), rect.width * 0.75, rect.height * 0.75) catch |err| return setNote("não gravou {s}: {s}", .{ std.fs.path.basename(path), @errorName(err) });
    system.offerDownload(path);
    noteSaved(path);
}

/// o menor e o maior valor finito (null se não houver)
/// a linha que liga os pontos de `s` (um ponto que não é número corta a linha, como o `connect="finite"` da PyQt)
/// tracejada, o traço segue de um trecho para o outro (`Dashes`): numa curva de muitos pontos cada trecho tem menos
/// de um pixel, e recomeçar o traço em cada um fazia a curva sair cheia (ou sumir, com trechos de menos de meio pixel)
fn connect(frame: Frame, s: Series, color: rl.Color) void {
    const n = @min(s.xs.len, s.ys.len);
    var dashes: Dashes = .{ .width = s.width };
    var k: usize = 1;
    while (k < n) : (k += 1) {
        if (!finite2(s.xs[k - 1], s.ys[k - 1]) or !finite2(s.xs[k], s.ys[k])) {
            dashes.travelled = 0;
            continue;
        }
        const a = frame.toScreen(s.xs[k - 1], s.ys[k - 1]);
        const b = frame.toScreen(s.xs[k], s.ys[k]);
        if (s.dashed) dashes.segment(a, b, color) else rl.drawLineEx(a, b, s.width, color);
    }
}

/// o traço de uma linha tracejada ao longo de vários trechos: `travelled` é quanto já se andou no padrão
/// (traço de `dash` pixels, vão do mesmo tamanho)
const Dashes = struct {
    width: f32,
    travelled: f32 = 0,
    const dash: f32 = 7;

    fn segment(dashes: *Dashes, a: rl.Vector2, b: rl.Vector2, color: rl.Color) void {
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const length = @sqrt(dx * dx + dy * dy);
        if (length <= 0) return;
        var at: f32 = 0;
        while (at < length) {
            const phase = @mod(dashes.travelled, 2 * dash);
            const drawing = phase < dash;
            const step = @min((if (drawing) dash else 2 * dash) - phase, length - at);
            if (drawing) rl.drawLineEx(
                .{ .x = a.x + dx * at / length, .y = a.y + dy * at / length },
                .{ .x = a.x + dx * (at + step) / length, .y = a.y + dy * (at + step) / length },
                @max(dashes.width, 1.2),
                color,
            );
            at += step;
            dashes.travelled += step;
        }
    }
};

fn finite2(x: f64, y: f64) bool {
    return std.math.isFinite(x) and std.math.isFinite(y);
}

/// a cor da sombra: a da curva, transparente (mais forte com `_strong`, como na GUI PyQt)
fn shade(color: rl.Color, strong: bool) rl.Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = if (strong) 110 else 45 };
}

/// a região entre a curva e a outra borda (`fill_ys` no mesmo x ou `fill_xs` no mesmo y), um quadrilátero por trecho
fn fillBetween(frame: Frame, s: Series, color: rl.Color) void {
    const along_x = s.fill_ys.len > 0;
    const other = if (along_x) s.fill_ys else s.fill_xs;
    const n = @min(@min(s.xs.len, s.ys.len), other.len);
    var k: usize = 1;
    while (k < n) : (k += 1) {
        if (!finite2(s.xs[k - 1], s.ys[k - 1]) or !finite2(s.xs[k], s.ys[k])) continue;
        if (!std.math.isFinite(other[k - 1]) or !std.math.isFinite(other[k])) continue;
        const a = frame.toScreen(s.xs[k - 1], s.ys[k - 1]);
        const b = frame.toScreen(s.xs[k], s.ys[k]);
        const c = if (along_x) frame.toScreen(s.xs[k], other[k]) else frame.toScreen(other[k], s.ys[k]);
        const d = if (along_x) frame.toScreen(s.xs[k - 1], other[k - 1]) else frame.toScreen(other[k - 1], s.ys[k - 1]);
        triangle(a, b, c, color);
        triangle(a, c, d, color);
    }
}

/// um triângulo cheio em qualquer ordem dos vértices (o raylib só desenha os de um sentido)
fn triangle(a: rl.Vector2, b: rl.Vector2, c: rl.Vector2, color: rl.Color) void {
    const turn = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    if (turn < 0) rl.drawTriangle(a, b, c, color) else rl.drawTriangle(a, c, b, color);
}

fn defaultMarkerSize(marker: Marker) f32 {
    return if (marker == .star) 18 else 11;
}

/// um símbolo de `size` pixels centrado em `at`, cheio na cor e com a borda escura (como na GUI PyQt)
pub fn drawMarker(marker: Marker, at: rl.Vector2, size: f32, color: rl.Color) void {
    const r = size / 2;
    const edge = theme.colors.ink;
    switch (marker) {
        .none => {},
        .circle => {
            rl.drawCircleV(at, r, color);
            rl.drawCircleLinesV(at, r, edge);
        },
        .square => {
            const box: rl.Rectangle = .{ .x = at.x - r, .y = at.y - r, .width = 2 * r, .height = 2 * r };
            rl.drawRectangleRec(box, color);
            rl.drawRectangleLinesEx(box, 1, edge);
        },
        .triangle, .diamond, .star => {
            // o contorno: 3 pontas (triângulo), 4 (losango) ou 5 com as reentrâncias (estrela)
            var corners: [10]rl.Vector2 = undefined;
            const count: usize = switch (marker) {
                .triangle => 3,
                .diamond => 4,
                else => 10,
            };
            for (0..count) |k| {
                const angle = -std.math.pi / 2.0 + 2.0 * std.math.pi * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(count));
                const radius = if (marker == .star and k % 2 == 1) r * 0.42 else r;
                corners[k] = .{ .x = at.x + radius * @cos(angle), .y = at.y + radius * @sin(angle) };
            }
            for (0..count) |k| triangle(at, corners[k], corners[(k + 1) % count], color);
            for (0..count) |k| rl.drawLineEx(corners[k], corners[(k + 1) % count], 1, edge);
        },
        .plus, .cross => {
            const d: f32 = if (marker == .cross) r * 0.7 else r;
            if (marker == .plus) {
                rl.drawLineEx(.{ .x = at.x - d, .y = at.y }, .{ .x = at.x + d, .y = at.y }, 2, color);
                rl.drawLineEx(.{ .x = at.x, .y = at.y - d }, .{ .x = at.x, .y = at.y + d }, 2, color);
            } else {
                rl.drawLineEx(.{ .x = at.x - d, .y = at.y - d }, .{ .x = at.x + d, .y = at.y + d }, 2, color);
                rl.drawLineEx(.{ .x = at.x - d, .y = at.y + d }, .{ .x = at.x + d, .y = at.y - d }, 2, color);
            }
        },
    }
}

fn extent(values: []const f64) ?numbers.Range {
    var low = std.math.inf(f64);
    var high = -std.math.inf(f64);
    for (values) |v| if (std.math.isFinite(v)) {
        low = @min(low, v);
        high = @max(high, v);
    };
    return if (low <= high) .{ .low = low, .high = high } else null;
}

/// cartão com a nuvem de pontos colorida pelo valor (com a barra de cores)
pub fn cloud(ui: *widgets.Ui, rect: rl.Rectangle, axes: Axes, points: Cloud) void {
    const inner = widgets.card(ui, rect, axes.title);
    const value_range = numbers.Range.of(points.values, 0);
    const frame = drawFrame(ui, .{ .x = inner.x, .y = inner.y, .width = inner.width - 64, .height = inner.height }, axes, numbers.Range.of(points.xs, 0.04), numbers.Range.of(points.ys, 0.06), 0, false);
    const n = @min(points.xs.len, @min(points.ys.len, points.values.len));
    for (0..n) |k| {
        const t = (points.values[k] - value_range.low) / (value_range.high - value_range.low);
        rl.drawCircleV(frame.toScreen(points.xs[k], points.ys[k]), 4, ramp(@floatCast(t)));
    }
    if (points.highlight) |best| if (best < n) {
        const center = frame.toScreen(points.xs[best], points.ys[best]);
        rl.drawCircleLinesV(center, 9, theme.colors.ink);
        rl.drawCircleLinesV(center, 10, theme.colors.ink);
    };
    colorBar(ui, .{ .x = inner.x + inner.width - 46, .y = frame.area.y, .width = 12, .height = frame.area.height }, value_range, points.value_name);
}

/// escala de cor contínua para um valor (0 = menor, 1 = maior): a viridis, que cresce em claridade de forma
/// uniforme e não inventa um "meio" que os dados não têm (cinco cores de referência, interpoladas)
pub fn ramp(fraction: f32) rl.Color {
    const stops = [_]rl.Color{ theme.hex(0x440154), theme.hex(0x3b528b), theme.hex(0x21918c), theme.hex(0x5ec962), theme.hex(0xfde725) };
    const t = std.math.clamp(fraction, 0, 1) * @as(f32, @floatFromInt(stops.len - 1));
    const k: usize = @min(@as(usize, @intFromFloat(@floor(t))), stops.len - 2);
    const s = t - @as(f32, @floatFromInt(k));
    const lerp = struct {
        fn f(a: u8, b: u8, w: f32) u8 {
            return @intFromFloat(@round(@as(f32, @floatFromInt(a)) + (@as(f32, @floatFromInt(b)) - @as(f32, @floatFromInt(a))) * w));
        }
    }.f;
    const a = stops[k];
    const b = stops[k + 1];
    return .{ .r = lerp(a.r, b.r, s), .g = lerp(a.g, b.g, s), .b = lerp(a.b, b.b, s), .a = 255 };
}

/// barra vertical da escala de cor, com marcas redondas e o nome do valor
pub fn colorBar(ui: *widgets.Ui, bar: rl.Rectangle, range: numbers.Range, name: [:0]const u8) void {
    const steps: usize = 64;
    const h = bar.height / @as(f32, @floatFromInt(steps));
    for (0..steps) |k| {
        const f = (@as(f32, @floatFromInt(k)) + 0.5) / @as(f32, @floatFromInt(steps));
        rl.drawRectangleRec(.{ .x = bar.x, .y = bar.y + bar.height - @as(f32, @floatFromInt(k + 1)) * h, .width = bar.width, .height = h + 0.5 }, ramp(f));
    }
    const step = numbers.niceStep(range.high - range.low, 4);
    var buffer: [32]u8 = undefined;
    var v = @ceil(range.low / step) * step;
    while (v <= range.high + step * 1e-9) : (v += step) {
        const f: f32 = @floatCast((v - range.low) / (range.high - range.low));
        const y = bar.y + bar.height - f * bar.height;
        rl.drawLineEx(.{ .x = bar.x + bar.width, .y = y }, .{ .x = bar.x + bar.width + 4, .y = y }, 1, theme.colors.muted);
        theme.text(ui.fonts.mono, tickText(&buffer, v, step), bar.x + bar.width + 6, y - 7, 12, theme.colors.muted);
    }
    theme.text(ui.fonts.regular, name, bar.x, bar.y + bar.height + 8, 12, theme.colors.label);
}

/// eixos, marcas, grade e rótulos; devolve onde desenhar
pub fn drawFrame(ui: *widgets.Ui, inner: rl.Rectangle, axes: Axes, x_data: numbers.Range, y_data: numbers.Range, legend_height: f32, equal_axes: bool) Frame {
    const area: rl.Rectangle = .{ .x = inner.x + 58, .y = inner.y + 6, .width = inner.width - 70, .height = inner.height - 52 - legend_height };
    var x_range_data = x_data;
    var y_range_data = y_data;
    if (equal_axes) { // o mesmo metro por pixel nos dois eixos (a geometria não deforma)
        const per_pixel = @max((x_data.high - x_data.low) / area.width, (y_data.high - y_data.low) / area.height);
        const cx = 0.5 * (x_data.low + x_data.high);
        const cy = 0.5 * (y_data.low + y_data.high);
        x_range_data = .{ .low = cx - per_pixel * area.width / 2, .high = cx + per_pixel * area.width / 2 };
        y_range_data = .{ .low = cy - per_pixel * area.height / 2, .high = cy + per_pixel * area.height / 2 };
    }
    const x_step = numbers.niceStep(x_range_data.high - x_range_data.low, 6);
    const y_step = numbers.niceStep(y_range_data.high - y_range_data.low, 5);
    const frame: Frame = .{ .area = area, .x_range = x_range_data, .y_range = y_range_data };
    var buffer: [32]u8 = undefined;
    // grade e marcas de x
    var x = @ceil(x_range_data.low / x_step) * x_step;
    while (x <= x_range_data.high + x_step * 1e-9) : (x += x_step) {
        const p = frame.toScreen(x, y_range_data.low);
        const is_zero = @abs(x) < x_step * 1e-6;
        rl.drawLineEx(.{ .x = p.x, .y = area.y }, .{ .x = p.x, .y = area.y + area.height }, 1, if (is_zero) theme.colors.line else theme.colors.grid);
        const tick = tickText(&buffer, x, x_step);
        const w = theme.textWidth(ui.fonts.mono, tick, 12);
        theme.text(ui.fonts.mono, tick, p.x - w / 2, area.y + area.height + 6, 12, theme.colors.muted);
    }
    // grade e marcas de y
    var y = @ceil(y_range_data.low / y_step) * y_step;
    while (y <= y_range_data.high + y_step * 1e-9) : (y += y_step) {
        const p = frame.toScreen(x_range_data.low, y);
        const is_zero = @abs(y) < y_step * 1e-6;
        rl.drawLineEx(.{ .x = area.x, .y = p.y }, .{ .x = area.x + area.width, .y = p.y }, 1, if (is_zero) theme.colors.line else theme.colors.grid);
        const tick = tickText(&buffer, y, y_step);
        const w = theme.textWidth(ui.fonts.mono, tick, 12);
        theme.text(ui.fonts.mono, tick, area.x - w - 8, p.y - 7, 12, theme.colors.muted);
    }
    // rótulos dos eixos
    const xw = tex.width(ui.fonts.regular, axes.x_label, 13);
    _ = tex.draw(ui.fonts.regular, axes.x_label, area.x + (area.width - xw) / 2, area.y + area.height + 24, 13, theme.colors.label);
    const yw = tex.width(ui.fonts.regular, axes.y_label, 13);
    tex.drawRotated(ui.fonts.regular, axes.y_label, inner.x + 2, area.y + (area.height + yw) / 2, 13, theme.colors.label);
    return frame;
}

fn tickText(buffer: []u8, value: f64, step: f64) [:0]const u8 {
    const decimals = numbers.decimalsFor(step);
    const v = if (@abs(value) < step * 1e-6) 0 else value;
    return switch (decimals) {
        0 => std.fmt.bufPrintZ(buffer, "{d:.0}", .{v}),
        1 => std.fmt.bufPrintZ(buffer, "{d:.1}", .{v}),
        2 => std.fmt.bufPrintZ(buffer, "{d:.2}", .{v}),
        3 => std.fmt.bufPrintZ(buffer, "{d:.3}", .{v}),
        // um passo pequeno em volta de um valor comum (0,2501; 0,2502) precisa das casas; perto de zero, a potência de dez
        else => if (decimals <= 6 and @abs(value) > 1e-2 and @abs(value) < 1e4)
            std.fmt.bufPrintZ(buffer, "{[value]d:.[decimals]}", .{ .value = v, .decimals = decimals })
        else
            std.fmt.bufPrintZ(buffer, "{e:.1}", .{v}),
    } catch "…";
}

test "os rótulos do eixo separam valores próximos" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0.25012", tickText(&buffer, 0.25012, 2e-5));
    try std.testing.expectEqualStrings("2.0e-5", tickText(&buffer, 2e-5, 2e-5));
    try std.testing.expectEqualStrings("0.25", tickText(&buffer, 0.25, 0.05));
}

/// uma reta tracejada sozinha (a amostra da legenda, as guias)
pub fn dashedLine(a: rl.Vector2, b: rl.Vector2, color: rl.Color) void {
    var dashes: Dashes = .{ .width = 2.2 };
    dashes.segment(a, b, color);
}

const legend_row: f32 = 18;
/// se o gráfico que se desenha agora tem a curva do item escolhido (a legenda segue as curvas à vista)
var legend_matched = false;

// ------------------------------------------------------------------ a leitura do ponto e a escolha ligada
/// o raio (pixels) em que um clique pega o ponto de uma curva
const probe_reach: f32 = 22;

/// clicar (ou arrastar) no gráfico lê o ponto da curva mais perto do mouse, ou o lugar do mouse se não há curva
/// perto; clicar de novo em cima da leitura a apaga. Um ponto de um grupo de escolha escolhe o item dele
fn updateProbe(ui: *widgets.Ui, frame: Frame, series: []const Series, state: *State, matched: bool) void {
    const inside = ui.hovering(frame.area) and !ui.click_taken and !menu.open;
    if (ui.clicked and inside) {
        if (state.probe) |probe| {
            const at = frame.toScreen(probe.x, probe.y);
            if (@abs(at.x - ui.mouse.x) < 6 and @abs(at.y - ui.mouse.y) < 6) {
                state.probe = null;
                state.dragging = false;
                return;
            }
        }
        state.dragging = true;
    }
    if (!ui.held) state.dragging = false;
    if (!state.dragging or !inside) return;
    var best: ?Probe = null;
    var best_distance: f32 = probe_reach * probe_reach;
    for (series, 0..) |s, i| {
        if (state.isHidden(s.name) or s.span or !present(s, matched)) continue;
        const count = @min(s.xs.len, s.ys.len);
        for (0..count) |k| {
            if (!finite2(s.xs[k], s.ys[k])) continue;
            const at = frame.toScreen(s.xs[k], s.ys[k]);
            const distance = (at.x - ui.mouse.x) * (at.x - ui.mouse.x) + (at.y - ui.mouse.y) * (at.y - ui.mouse.y);
            if (distance < best_distance) {
                best_distance = distance;
                best = .{ .x = s.xs[k], .y = s.ys[k], .series = i, .index = k };
            }
        }
    }
    if (best) |found| {
        state.probe = found;
        const s = series[found.series.?];
        if (s.pick != 0 and found.index < s.ids.len) pick = .{ .group = s.pick, .id = s.ids[found.index] };
    } else {
        const at = frame.toData(ui.mouse);
        state.probe = .{ .x = at[0], .y = at[1] };
    }
}

/// o item escolhido do grupo, maior e com um anel, em todo gráfico que tem os pontos dele
fn drawPicked(frame: Frame, series: []const Series, state: *State) void {
    for (series, 0..) |s, i| {
        if (s.pick == 0 or state.isHidden(s.name) or s.shows != null) continue;
        const chosen = pickedIn(s.pick) orelse continue;
        for (s.ids, 0..) |id, k| {
            if (id != chosen or k >= @min(s.xs.len, s.ys.len) or !finite2(s.xs[k], s.ys[k])) continue;
            const at = frame.toScreen(s.xs[k], s.ys[k]);
            rl.drawCircleV(at, 7, s.colorAt(i));
            rl.drawCircleLinesV(at, 10, theme.colors.ink);
        }
    }
}

/// um número para a leitura: 4 a 1 casas conforme o tamanho; em notação científica se for muito grande ou pequeno
fn probeNumber(buffer: []u8, value: f64) []const u8 {
    const magnitude = @abs(value);
    if (magnitude != 0 and (magnitude < 1e-3 or magnitude >= 1e5)) return std.fmt.bufPrint(buffer, "{e:.3}", .{value}) catch "";
    return (if (magnitude >= 1000)
        std.fmt.bufPrint(buffer, "{d:.1}", .{value})
    else if (magnitude >= 100)
        std.fmt.bufPrint(buffer, "{d:.2}", .{value})
    else if (magnitude >= 10)
        std.fmt.bufPrint(buffer, "{d:.3}", .{value})
    else
        std.fmt.bufPrint(buffer, "{d:.4}", .{value})) catch "";
}

/// a leitura: as linhas até os eixos, o anel no ponto e a caixa com o nome da curva e os valores
fn drawProbe(ui: *widgets.Ui, frame: Frame, series: []const Series, probe: Probe) void {
    const at = frame.toScreen(probe.x, probe.y);
    if (!rl.checkCollisionPointRec(at, .{ .x = frame.area.x - 1, .y = frame.area.y - 1, .width = frame.area.width + 2, .height = frame.area.height + 2 })) return;
    const guide = theme.colors.muted;
    rl.drawLineEx(at, .{ .x = at.x, .y = frame.area.y + frame.area.height }, 1, guide);
    rl.drawLineEx(.{ .x = frame.area.x, .y = at.y }, at, 1, guide);
    const color = if (probe.series) |i| series[i].colorAt(i) else theme.colors.ink;
    rl.drawCircleLinesV(at, 6, theme.colors.ink);
    rl.drawCircleV(at, 2.5, color);
    var x_text: [32]u8 = undefined;
    var y_text: [32]u8 = undefined;
    var line: [200]u8 = undefined;
    const values = std.fmt.bufPrintZ(&line, "x = {s}   y = {s}", .{ probeNumber(&x_text, probe.x), probeNumber(&y_text, probe.y) }) catch return;
    const name: [:0]const u8 = if (probe.series) |i| series[i].name else "";
    const width = @max(theme.textWidth(ui.fonts.mono, values, 12), tex.width(ui.fonts.regular, name, 12)) + 16;
    const height: f32 = if (name.len > 0) 40 else 24;
    var box_x = at.x + 12;
    var box_y = at.y - height - 8;
    if (box_x + width > frame.area.x + frame.area.width) box_x = at.x - width - 12;
    if (box_y < frame.area.y) box_y = at.y + 10;
    const box: rl.Rectangle = .{ .x = box_x, .y = box_y, .width = width, .height = height };
    widgets.rounded(box, 4, theme.colors.note);
    widgets.roundedLines(box, 4, theme.colors.line);
    var y = box_y + 5;
    if (name.len > 0) {
        _ = tex.draw(ui.fonts.regular, name, box_x + 8, y, 12, theme.colors.label);
        y += 16;
    }
    theme.text(ui.fonts.mono, values, box_x + 8, y, 12, theme.colors.ink);
}

fn legendItemWidth(ui: *widgets.Ui, name: [:0]const u8) f32 {
    return 28 + tex.width(ui.fonts.regular, name, 12) + 18;
}

fn legendHeight(ui: *widgets.Ui, width: f32, series: []const Series) f32 {
    if (series.len == 0) return 0;
    var rows: f32 = 1;
    var x: f32 = 0;
    for (series) |s| {
        if (!s.in_legend or !present(s, legend_matched)) continue;
        const w = legendItemWidth(ui, s.name);
        if (x > 0 and x + w > width - 20) {
            rows += 1;
            x = 0;
        }
        x += w;
    }
    return rows * legend_row + 6;
}

fn drawLegend(ui: *widgets.Ui, rect: rl.Rectangle, series: []const Series, state: *State, interactive: bool) void {
    var x = rect.x;
    var y = rect.y;
    for (series, 0..) |s, i| {
        if (!s.in_legend or !present(s, legend_matched)) continue;
        const w = legendItemWidth(ui, s.name);
        if (x > rect.x and x + w > rect.x + rect.width) {
            x = rect.x;
            y += legend_row;
        }
        const hidden = state.isHidden(s.name);
        const item: rl.Rectangle = .{ .x = x - 3, .y = y - 2, .width = w - 12, .height = legend_row };
        if (interactive and ui.hovering(item)) widgets.rounded(item, 4, theme.colors.hover);
        if (interactive and ui.clickedIn(item)) state.toggle(s.name);
        const color = if (hidden) theme.colors.line else s.colorAt(i);
        if (s.span or s.fill_ys.len > 0 or s.fill_xs.len > 0) {
            rl.drawRectangleRec(.{ .x = x + 2, .y = y + 2, .width = 18, .height = 10 }, shade(color, true));
        } else if (s.marker != .none) drawMarker(s.marker, .{ .x = x + 11, .y = y + 7 }, 11, color) else if (s.points) rl.drawCircleV(.{ .x = x + 11, .y = y + 7 }, 3.5, color) else if (s.dashed) dashedLine(.{ .x = x, .y = y + 7 }, .{ .x = x + 22, .y = y + 7 }, color) else rl.drawLineEx(.{ .x = x, .y = y + 7 }, .{ .x = x + 22, .y = y + 7 }, 2.2, color);
        _ = tex.draw(ui.fonts.regular, s.name, x + 28, y, 12, if (hidden) theme.colors.muted else theme.colors.label);
        if (hidden) rl.drawLineEx(.{ .x = x + 26, .y = y + 7 }, .{ .x = x + w - 16, .y = y + 7 }, 1, theme.colors.muted);
        x += w;
    }
}
