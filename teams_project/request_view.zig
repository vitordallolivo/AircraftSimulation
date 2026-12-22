//! O que muda num pedido, desenhado: a planta e a vista de lado da principal e do pedido sobrepostas, e os gráficos
//! das entregas que mudaram, com a curva da principal tracejada e a do pedido cheia. Não roda conta nenhuma: lê o avião
//! e os CSV das entregas (`aerosim/entregas/<área>/<gráfico>.csv`) nos dois commits.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const aircraft_model = @import("aircraft");
const team = @import("team_overview.zig");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const plot = ui_kit.plot;
const aircraft_mesh = ui_kit.aircraft_mesh;
const delivery = aircraft_model.delivery;
const versioning = aircraft_model.versioning;
const project_folder = aircraft_model.project_folder;

/// as três leituras de um pedido
pub const Tab = enum(usize) { plane, graphs, values };

/// uma coluna de um CSV de entrega, com os x dela
pub const Column = struct { name: []const u8, xs: []const f64, ys: []const f64 };

/// um gráfico que mudou; as curvas só são lidas quando ele aparece na tela
const Graph = struct {
    path: []const u8,
    title: [:0]const u8,
    x_label: [:0]const u8,
    y_label: [:0]const u8,
    series: ?[]const plot.Series = null,
};

const Side = enum { top, lateral };

pub const RequestView = struct {
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    tab: usize = @intFromEnum(Tab.plane),
    before: []const u8 = "",
    after: []const u8 = "",
    graphs: []Graph = &.{},
    scroll: f32 = 0,
    meshes: [2]?aircraft_mesh.Mesh = .{ null, null },
    /// as silhuetas da principal e do pedido, na planta e na vista de lado
    silhouettes: [2][2]?rl.RenderTexture2D = .{ .{ null, null }, .{ null, null } },

    /// passa a mostrar o que muda de `before` para `after`; `files` são os arquivos diferentes entre os dois
    pub fn show(view: *RequestView, repo: versioning.Versioning, io: std.Io, before: []const u8, after: []const u8, files: []const []const u8) !void {
        view.clear();
        const memory = view.arena.allocator();
        view.before = try memory.dupe(u8, before);
        view.after = try memory.dupe(u8, after);
        for ([2][]const u8{ before, after }, &view.meshes) |commit, *mesh| {
            const text = (repo.fileAt(commit, team.aircraft_path) catch null) orelse continue;
            const read = team.aircraftOf(memory, text) catch continue;
            var diagnosis: aircraft_model.aircraft.Diag = .{};
            mesh.* = aircraft_mesh.buildMesh(std.heap.page_allocator, &read.plane, &diagnosis) catch null;
        }
        const old = team.deliveriesAt(memory, io, repo, before, "") catch &.{};
        const new = team.deliveriesAt(memory, io, repo, after, "") catch &.{};
        view.graphs = try changedGraphs(memory, files, old, new);
    }

    /// larga o pedido mostrado (as peças, as silhuetas e os textos)
    pub fn clear(view: *RequestView) void {
        for (&view.meshes) |*mesh| if (mesh.*) |*found| {
            found.deinit();
            mesh.* = null;
        };
        view.dropSilhouettes();
        view.graphs = &.{};
        view.before = "";
        view.after = "";
        view.scroll = 0;
        _ = view.arena.reset(.free_all);
    }

    fn dropSilhouettes(view: *RequestView) void {
        for (&view.silhouettes) |*pair| for (pair) |*texture| if (texture.*) |found| {
            rl.unloadRenderTexture(found);
            texture.* = null;
        };
    }

    /// as abas "Avião", "Gráficos" e "Valores" em `rect`
    pub fn drawTabs(view: *RequestView, ui: *widgets.Ui, rect: rl.Rectangle) void {
        var buffer: [40:0]u8 = undefined;
        const caption: [:0]const u8 = if (view.graphs.len > 0) widgets.format(&buffer, "Gráficos ({d})", .{view.graphs.len}) else "Gráficos";
        if (widgets.tabBar(ui, rect, &.{ "Avião", caption, "Valores" }, &view.tab, 15)) view.scroll = 0;
    }

    /// a planta e a vista de lado, com a principal e o pedido sobrepostos
    pub fn drawPlane(view: *RequestView, ui: *widgets.Ui, rect: rl.Rectangle) void {
        if (view.meshes[0] == null and view.meshes[1] == null) {
            theme.text(ui.fonts.regular, "sem avião", rect.x + 6, rect.y + 8, 14, theme.colors.muted);
            return;
        }
        var x = rect.x + 6;
        for ([3][:0]const u8{ "só na principal", "só no pedido", "nos dois" }, 0..) |name, index| {
            const swatch: rl.Rectangle = .{ .x = x, .y = rect.y + 8, .width = 14, .height = 14 };
            for (0..2) |layer| if (index == layer or index == 2) rl.drawRectangleRec(swatch, silhouetteColor(layer));
            theme.text(ui.fonts.regular, name, x + 20, rect.y + 7, 14, theme.colors.ink);
            x += 40 + theme.textWidth(ui.fonts.regular, name, 14);
        }
        const area: rl.Rectangle = .{ .x = rect.x, .y = rect.y + 30, .width = rect.width, .height = rect.height - 30 };
        // a mesma escala nas duas vistas e nos dois aviões: a caixa que envolve os dois
        var low: [3]f64 = @splat(std.math.inf(f64));
        var high: [3]f64 = @splat(-std.math.inf(f64));
        for (view.meshes) |mesh| if (mesh) |found| for (0..3) |axis| {
            low[axis] = @min(low[axis], found.low[axis]);
            high[axis] = @max(high[axis], found.high[axis]);
        };
        const length = high[0] - low[0];
        const span = high[1] - low[1];
        const tall = high[2] - low[2];
        const scale: f64 = @min((area.width - 40) / @max(@max(length, span), 1e-6), (area.height - 60) / @max(length + tall, 1e-6));
        const top: rl.Rectangle = .{ .x = area.x, .y = area.y, .width = area.width, .height = @floatCast(length * scale + 30) };
        const lateral: rl.Rectangle = .{ .x = area.x, .y = top.y + top.height, .width = area.width, .height = @floatCast(tall * scale + 30) };
        for ([2]Side{ .top, .lateral }, [2]rl.Rectangle{ top, lateral }) |side, box| view.drawSilhouettes(side, box, scale, low, high);
    }

    fn drawSilhouettes(view: *RequestView, side: Side, box: rl.Rectangle, scale: f64, low: [3]f64, high: [3]f64) void {
        const width: i32 = @intFromFloat(@max(box.width * theme.display_scale, 0));
        const height: i32 = @intFromFloat(@max(box.height * theme.display_scale, 0));
        if (width < 8 or height < 8) return;
        for (&view.meshes, 0..) |*mesh, index| {
            const found = if (mesh.*) |*item| item else continue;
            const slot = &view.silhouettes[index][@intFromEnum(side)];
            if (slot.*) |texture| if (texture.texture.width != width or texture.texture.height != height) {
                rl.unloadRenderTexture(texture);
                slot.* = null;
            };
            if (slot.* == null) {
                slot.* = rl.loadRenderTexture(width, height) catch continue;
                rl.beginTextureMode(slot.*.?);
                rl.clearBackground(.blank);
                rl.gl.rlDisableBackfaceCulling();
                const pixels = scale * theme.display_scale;
                for (found.solid) |piece| {
                    var corners: [3]rl.Vector2 = undefined;
                    for ([3][3]f64{ piece.a, piece.b, piece.c }, &corners) |point, *corner| corner.* = onScreen(side, point, low, high, pixels, @floatFromInt(width), @floatFromInt(height));
                    rl.drawTriangle(corners[0], corners[1], corners[2], .white);
                }
                rl.gl.rlDrawRenderBatchActive();
                rl.gl.rlEnableBackfaceCulling();
                rl.endTextureMode();
                widgets.restoreDisplayScale();
                rl.setTextureFilter(slot.*.?.texture, .bilinear);
            }
            // a textura do raylib vem de cabeça para baixo
            const source: rl.Rectangle = .{ .x = 0, .y = 0, .width = @floatFromInt(width), .height = -@as(f32, @floatFromInt(height)) };
            rl.drawTexturePro(slot.*.?.texture, source, box, .{ .x = 0, .y = 0 }, 0, silhouetteColor(index));
        }
    }

    /// os gráficos que mudaram, em duas colunas; as curvas de cada um são lidas quando ele aparece
    pub fn drawGraphs(view: *RequestView, ui: *widgets.Ui, rect: rl.Rectangle, repo: versioning.Versioning) void {
        if (view.graphs.len == 0) {
            theme.text(ui.fonts.regular, "nenhum gráfico mudou", rect.x + 6, rect.y + 8, 14, theme.colors.muted);
            return;
        }
        const columns: usize = if (rect.width > 760) 2 else 1;
        const gap: f32 = 12;
        const width = (rect.width - gap * @as(f32, @floatFromInt(columns - 1))) / @as(f32, @floatFromInt(columns));
        const height: f32 = std.math.clamp(rect.height - gap, 260, 340);
        const rows = std.math.divCeil(usize, view.graphs.len, columns) catch unreachable;
        const content = @as(f32, @floatFromInt(rows)) * (height + gap);
        if (ui.hovering(rect)) view.scroll -= ui.wheel * 60;
        view.scroll = std.math.clamp(view.scroll, 0, @max(0, content - rect.height));
        ui.pushClip(rect);
        defer ui.popClip();
        var read_one = false; // um gráfico por quadro: cada leitura chama o git duas vezes
        for (view.graphs, 0..) |*graph, index| {
            const x = rect.x + @as(f32, @floatFromInt(index % columns)) * (width + gap);
            const y = rect.y + @as(f32, @floatFromInt(index / columns)) * (height + gap) - view.scroll;
            if (y + height < rect.y or y > rect.y + rect.height) continue;
            const box: rl.Rectangle = .{ .x = x, .y = y, .width = width, .height = height };
            if (graph.series == null and !read_one) {
                read_one = true;
                graph.series = view.readSeries(repo, graph.path) catch &.{};
            }
            if (graph.series) |series| {
                plot.lines(ui, box, .{ .title = graph.title, .x_label = graph.x_label, .y_label = graph.y_label }, series);
            } else _ = widgets.card(ui, box, graph.title);
        }
    }

    /// ainda há gráfico à vista por ler (para o print da tela esperar)
    pub fn loading(view: *const RequestView) bool {
        if (view.tab != @intFromEnum(Tab.graphs)) return false;
        for (view.graphs[0..@min(view.graphs.len, 4)]) |graph| if (graph.series == null) return true;
        return false;
    }

    fn readSeries(view: *RequestView, repo: versioning.Versioning, path: []const u8) ![]const plot.Series {
        const memory = view.arena.allocator();
        const old = try readCsv(memory, (repo.fileAt(view.before, path) catch null) orelse "");
        const new = try readCsv(memory, (repo.fileAt(view.after, path) catch null) orelse "");
        return overlay(memory, old, new);
    }
};

fn silhouetteColor(index: usize) rl.Color {
    return if (index == 0) theme.colors.warning else theme.colors.accent.alpha(0.6);
}

/// onde um ponto do avião (x para a frente, y para a direita, z para baixo) cai na vista, com o avião no centro
fn onScreen(side: Side, point: [3]f64, low: [3]f64, high: [3]f64, pixels: f64, width: f64, height: f64) rl.Vector2 {
    const forward = point[0] - 0.5 * (low[0] + high[0]);
    const right = point[1] - 0.5 * (low[1] + high[1]);
    const down = point[2] - 0.5 * (low[2] + high[2]);
    const place: [2]f64 = switch (side) {
        .top => .{ right, -forward },
        .lateral => .{ -forward, down },
    };
    return .{ .x = @floatCast(0.5 * width + place[0] * pixels), .y = @floatCast(0.5 * height + place[1] * pixels) };
}

/// os gráficos entre os arquivos que mudaram, com os textos que a entrega guardou (ou o nome do arquivo, nas antigas).
/// A polar em CSV fica de fora quando a área tem os gráficos dela
fn changedGraphs(memory: std.mem.Allocator, files: []const []const u8, old: []const delivery.Delivery, new: []const delivery.Delivery) ![]Graph {
    const folder = project_folder.aerosim_folder ++ "/" ++ delivery.folder ++ "/";
    var out: std.ArrayList(Graph) = .empty;
    for (std.enums.values(delivery.Area)) |area| {
        const start = out.items.len;
        var polar: ?[]const u8 = null;
        for (files) |path| {
            if (!std.mem.startsWith(u8, path, folder) or !std.mem.endsWith(u8, path, ".csv")) continue;
            const rest = path[folder.len .. path.len - ".csv".len];
            const cut = std.mem.indexOfScalar(u8, rest, '/') orelse continue;
            if (!std.mem.eql(u8, rest[0..cut], @tagName(area))) continue;
            const name = rest[cut + 1 ..];
            if (std.mem.eql(u8, name, "polar")) {
                polar = path;
                continue;
            }
            const texts = textsOf(new, area, name) orelse textsOf(old, area, name) orelse delivery.Graph{ .nome = name };
            try out.append(memory, .{
                .path = try memory.dupe(u8, path),
                .title = if (texts.titulo.len > 0) try memory.dupeZ(u8, texts.titulo) else try plainTitle(memory, name),
                .x_label = try memory.dupeZ(u8, texts.x),
                .y_label = try memory.dupeZ(u8, texts.y),
            });
        }
        if (out.items.len == start) if (polar) |path| try out.append(memory, .{ .path = try memory.dupe(u8, path), .title = "Polar", .x_label = "α (°)", .y_label = "" });
    }
    return out.items;
}

fn textsOf(deliveries: []const delivery.Delivery, area: delivery.Area, name: []const u8) ?delivery.Graph {
    const item = delivery.find(deliveries, area) orelse return null;
    return item.graph(name);
}

/// "carga_na_envergadura" → "Carga na envergadura"
fn plainTitle(memory: std.mem.Allocator, name: []const u8) ![:0]const u8 {
    const title = try memory.dupeZ(u8, name);
    std.mem.replaceScalar(u8, title, '_', ' ');
    if (title.len > 0) title[0] = std.ascii.toUpper(title[0]);
    return title;
}

/// lê o CSV de uma entrega: a primeira coluna, e cada coluna chamada "x", são os x das que vêm depois; uma célula vazia
/// é um ponto que a curva não tem
pub fn readCsv(memory: std.mem.Allocator, text: []const u8) ![]const Column {
    var rows = std.mem.tokenizeAny(u8, text, "\r\n");
    const header = rows.next() orelse return &.{};
    var names: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    while (at <= header.len) {
        const quoted = at < header.len and header[at] == '"';
        const start = if (quoted) at + 1 else at;
        const end = std.mem.indexOfScalarPos(u8, header, start, if (quoted) '"' else ',') orelse header.len;
        try names.append(memory, header[start..end]);
        at = (std.mem.indexOfScalarPos(u8, header, end, ',') orelse break) + 1;
    }
    const values = try memory.alloc(std.ArrayList(f64), names.items.len);
    @memset(values, .empty);
    while (rows.next()) |row| {
        var cells = std.mem.splitScalar(u8, row, ',');
        for (values) |*column| {
            const cell = cells.next() orelse "";
            try column.append(memory, std.fmt.parseFloat(f64, cell) catch std.math.nan(f64));
        }
    }
    var out: std.ArrayList(Column) = .empty;
    var axis: usize = 0;
    for (names.items, 0..) |name, index| {
        if (index == 0 or std.mem.eql(u8, name, "x")) {
            axis = index;
        } else try out.append(memory, .{ .name = try memory.dupe(u8, name), .xs = values[axis].items, .ys = values[index].items });
    }
    return out.items;
}

/// as curvas que mudaram, uma cor por curva: tracejada na principal, cheia no pedido. Uma curva que só existe num dos
/// lados aparece só nele
pub fn overlay(memory: std.mem.Allocator, old: []const Column, new: []const Column) ![]const plot.Series {
    var out: std.ArrayList(plot.Series) = .empty;
    var color: usize = 0;
    for (new) |curve| {
        const before = find(old, curve.name);
        if (before) |found| if (same(found.xs, curve.xs) and same(found.ys, curve.ys)) continue;
        if (before) |found| try out.append(memory, try seriesOf(memory, found, "principal", color));
        try out.append(memory, try seriesOf(memory, curve, "pedido", color));
        color += 1;
    }
    for (old) |curve| if (find(new, curve.name) == null) {
        try out.append(memory, try seriesOf(memory, curve, "principal", color));
        color += 1;
    };
    return out.items;
}

fn seriesOf(memory: std.mem.Allocator, curve: Column, side: []const u8, color: usize) !plot.Series {
    return .{
        .name = try std.fmt.allocPrintSentinel(memory, "{s} · {s}", .{ curve.name, side }, 0),
        .xs = curve.xs,
        .ys = curve.ys,
        .dashed = std.mem.eql(u8, side, "principal"),
        .color_index = color,
    };
}

fn find(columns: []const Column, name: []const u8) ?Column {
    for (columns) |column| if (std.mem.eql(u8, column.name, name)) return column;
    return null;
}

fn same(a: []const f64, b: []const f64) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| if (left != right and !(std.math.isNan(left) and std.math.isNan(right))) return false;
    return true;
}

test "gráfico de um pedido: só a curva que mudou entra, com a principal tracejada" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const old = try readCsv(memory, "x,\"asa, faixas\",\"EH\"\n0,1,5\n1,2,6\n");
    const new = try readCsv(memory, "x,\"asa, faixas\",x,\"EH\"\n0,1.5,0,5\n1,2.5,1,6\n");
    try std.testing.expectEqual(2, new.len);
    try std.testing.expectEqualStrings("asa, faixas", new[0].name);
    const series = try overlay(memory, old, new);
    try std.testing.expectEqual(2, series.len);
    try std.testing.expect(series[0].dashed and !series[1].dashed);
    try std.testing.expectEqual(2.5, series[1].ys[1]);
}
