//! O mesmo avião em até quatro variantes, uma por cima da outra: as três vistas, os gráficos das entregas, os números
//! e os campos que mudam, e a evolução de cada uma. A aba Pedidos põe a principal e o pedido; a aba Evolução, as
//! variantes que a pessoa marcar; a aba Variantes, a principal e a bolinha escolhida. Não roda conta nenhuma: lê o
//! avião e as entregas nos commits, numa thread, e cada parte aparece na tela assim que é lida.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const aircraft_model = @import("aircraft");
const team = @import("team_overview.zig");
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const plot = ui_kit.plot;
const jobs = ui_kit.jobs;
const panes = ui_kit.panes;
const aircraft_mesh = ui_kit.aircraft_mesh;
const delivery = aircraft_model.delivery;
const versioning = aircraft_model.versioning;
const field_merge = aircraft_model.field_merge;
const project_folder = aircraft_model.project_folder;

/// quantas variantes cabem numa comparação
pub const max_sides = 4;

/// as leituras de uma comparação
pub const Tab = enum(usize) { plane, numbers, graphs, values };

/// uma versão do avião na comparação: o nome na legenda, o commit e a variante de onde ele vem
pub const Side = struct { name: []const u8, commit: []const u8, branch: []const u8 = "" };

/// uma coluna de um CSV de entrega, com os x dela
pub const Column = struct { name: []const u8, xs: []const f64, ys: []const f64 };

/// um gráfico das entregas, com as curvas de cada lado
const Graph = struct { area: delivery.Area, title: [:0]const u8, x_label: [:0]const u8, y_label: [:0]const u8, series: []const plot.Series };

/// uma linha da tabela: o nome e o valor em cada lado
pub const Row = struct { name: []const u8, cells: [max_sides][]const u8 = @splat("—"), changed: bool = false };

/// o que comparar além do avião e dos valores
pub const Options = struct {
    /// os gráficos das entregas; com `only_changed`, só os que mudam
    graphs: bool = true,
    only_changed: bool = false,
    /// o primeiro lado é o commit de onde o segundo saiu (o que um pedido muda, sem o que a principal andou depois)
    from_fork: bool = false,
    /// o histórico do projeto, para a evolução de cada variante (vazio: sem a evolução)
    history: []const versioning.Commit = &.{},
};

/// o quanto já foi lido
const Stage = enum(u8) { reading, plane, lines, all };

/// uma comparação: a thread preenche e anuncia cada parte em `stage`
const Data = struct {
    arena: std.heap.ArenaAllocator,
    key: u64,
    io: std.Io,
    root: []const u8 = "",
    program: []const u8 = "",
    options: Options = .{},
    sides: []const Side = &.{},
    stage: std.atomic.Value(Stage) = .init(.reading),
    cancel: std.atomic.Value(bool) = .init(false),
    meshes: [max_sides]?aircraft_mesh.Mesh = @splat(null),
    fields: []const Row = &.{},
    numbers: []const Row = &.{},
    /// as áreas em dia no primeiro lado que ficam desatualizadas no segundo
    outdated: []const []const u8 = &.{},
    lines: [max_sides][]const team.EvolutionPoint = @splat(&.{}),
    /// os gráficos já lidos são os primeiros `graph_count` (a thread vai pondo os outros)
    graphs: []Graph = &.{},
    graph_count: std.atomic.Value(usize) = .init(0),

    fn destroy(data: *Data) void {
        for (&data.meshes) |*mesh| if (mesh.*) |*found| found.deinit();
        data.arena.deinit();
        std.heap.page_allocator.destroy(data);
    }

    fn reached(data: *const Data, stage: Stage) bool {
        return @intFromEnum(data.stage.load(.acquire)) >= @intFromEnum(stage);
    }
};

const Projection = enum { top, lateral, front };

/// o que muda entre as versões, na tela
pub const Comparison = struct {
    job: jobs.Job = .{},
    shown: ?*Data = null,
    /// a comparação pedida enquanto a thread ainda lia a de antes
    next: ?*Data = null,
    tab: usize = @intFromEnum(Tab.plane),
    scroll: panes.ScrollBar = .{},
    /// os lados que a pessoa apagou na legenda
    hidden: [max_sides]bool = @splat(false),
    /// a área dos gráficos na tela (nula: a primeira que tem algum)
    area: ?delivery.Area = null,
    /// as silhuetas de cada lado em cada vista
    silhouettes: [max_sides][3]?rl.RenderTexture2D = @splat(@splat(null)),

    /// compara `sides` (chamar a cada quadro: só lê de novo quando muda alguma coisa). A leitura é numa thread
    pub fn show(view: *Comparison, io: std.Io, program: []const u8, root: []const u8, sides: []const Side, options: Options) void {
        if (view.job.finished()) view.startNext();
        var hash = std.hash.Wyhash.init(0);
        hash.update(root);
        for (sides) |side| {
            hash.update(side.name);
            hash.update(side.commit);
        }
        hash.update(&.{ @intFromBool(options.graphs), @intFromBool(options.only_changed) });
        const key = hash.final();
        const newest = view.next orelse view.shown;
        if (newest) |data| if (data.key == key) return;
        const gpa = std.heap.page_allocator;
        const data = gpa.create(Data) catch return;
        data.* = .{ .arena = .init(gpa), .key = key, .io = io };
        copyRequest(data, program, root, sides[0..@min(sides.len, max_sides)], options) catch return data.destroy();
        if (view.next) |old| old.destroy();
        view.next = data;
        if (view.shown) |old| old.cancel.store(true, .release);
        if (!view.job.active) view.startNext();
    }

    fn copyRequest(data: *Data, program: []const u8, root: []const u8, sides: []const Side, options: Options) !void {
        const memory = data.arena.allocator();
        data.program = try memory.dupe(u8, program);
        data.root = try memory.dupe(u8, root);
        const copy = try memory.alloc(Side, sides.len);
        for (copy, sides) |*slot, side| slot.* = .{ .name = try memory.dupe(u8, side.name), .commit = try memory.dupe(u8, side.commit), .branch = try memory.dupe(u8, side.branch) };
        data.sides = copy;
        data.options = options;
        const history = try memory.dupe(versioning.Commit, options.history);
        for (history) |*commit| {
            commit.hash = try memory.dupe(u8, commit.hash);
            commit.date = try memory.dupe(u8, commit.date);
            commit.author = "";
            commit.subject = "";
            commit.signer = "";
            commit.parents = try copyTexts(memory, commit.parents);
            commit.refs = try copyTexts(memory, commit.refs);
        }
        data.options.history = history;
    }

    fn startNext(view: *Comparison) void {
        const data = view.next orelse return;
        view.next = null;
        view.dropSilhouettes();
        // um lado que virou outra variante volta a aparecer
        for (&view.hidden, 0..) |*hidden, index| {
            const before = if (view.shown) |old| (if (index < old.sides.len) old.sides[index].name else "") else "";
            const now = if (index < data.sides.len) data.sides[index].name else "";
            if (!std.mem.eql(u8, before, now)) hidden.* = false;
        }
        if (view.shown) |old| old.destroy();
        view.shown = data;
        view.scroll.offset = 0;
        _ = view.job.start(read, .{data});
        _ = jobs.synchronous and view.job.finished();
    }

    /// larga o que está na tela
    pub fn clear(view: *Comparison) void {
        if (view.shown) |old| old.cancel.store(true, .release);
        view.job.cancel();
        view.dropSilhouettes();
        if (view.next) |old| old.destroy();
        if (view.shown) |old| old.destroy();
        view.next = null;
        view.shown = null;
    }

    fn dropSilhouettes(view: *Comparison) void {
        for (&view.silhouettes) |*row| for (row) |*texture| if (texture.*) |found| {
            rl.unloadRenderTexture(found);
            texture.* = null;
        };
    }

    /// ainda há coisa sendo lida?
    pub fn loading(view: *const Comparison) bool {
        return view.job.active or view.next != null;
    }

    /// as áreas que ficam desatualizadas no segundo lado
    pub fn outdated(view: *const Comparison) []const []const u8 {
        const data = view.ready(.plane) orelse return &.{};
        return data.outdated;
    }

    /// os números (massa e entregas) e os campos do avião de cada lado
    pub fn rows(view: *const Comparison) struct { numbers: []const Row, fields: []const Row } {
        const data = view.ready(.plane) orelse return .{ .numbers = &.{}, .fields = &.{} };
        return .{ .numbers = data.numbers, .fields = data.fields };
    }

    fn ready(view: *const Comparison, stage: Stage) ?*Data {
        const data = view.shown orelse return null;
        return if (data.reached(stage)) data else null;
    }

    /// as abas em `rect`; sem a evolução, sem a aba Números
    pub fn drawTabs(view: *Comparison, ui: *widgets.Ui, rect: rl.Rectangle, with_evolution: bool) void {
        const all = [_][:0]const u8{ "Avião", "Números", "Gráficos", "Valores" };
        const some = [_][:0]const u8{ "Avião", "Gráficos", "Valores" };
        var chosen = if (!with_evolution and view.tab > 0) view.tab - 1 else view.tab;
        if (widgets.tabBar(ui, rect, if (with_evolution) &all else &some, &chosen, 15)) view.scroll.offset = 0;
        view.tab = if (!with_evolution and chosen > 0) chosen + 1 else chosen;
    }

    /// a aba escolhida em `rect`
    pub fn draw(view: *Comparison, ui: *widgets.Ui, rect: rl.Rectangle) void {
        if (rect.width < 60 or rect.height < 60) return;
        switch (@as(Tab, @enumFromInt(view.tab))) {
            .plane => view.drawPlane(ui, rect),
            .numbers => view.drawNumbers(ui, rect),
            .graphs => view.drawGraphs(ui, rect),
            .values => view.drawValues(ui, rect),
        }
    }

    fn note(ui: *widgets.Ui, rect: rl.Rectangle, text: [:0]const u8) void {
        theme.text(ui.fonts.regular, text, rect.x + 6, rect.y + 8, 14, theme.colors.muted);
    }

    /// a planta, a vista de lado e a de frente, com os lados sobrepostos
    pub fn drawPlane(view: *Comparison, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const data = view.ready(.plane) orelse return note(ui, rect, "lendo…");
        var low: [3]f64 = @splat(std.math.inf(f64));
        var high: [3]f64 = @splat(-std.math.inf(f64));
        for (data.meshes) |mesh| if (mesh) |found| for (0..3) |axis| {
            low[axis] = @min(low[axis], found.low[axis]);
            high[axis] = @max(high[axis], found.high[axis]);
        };
        if (low[0] > high[0]) return note(ui, rect, "sem avião");
        view.drawLegend(ui, .{ .x = rect.x + 6, .y = rect.y + 7, .width = rect.width - 12, .height = 16 });
        // a mesma escala nas três vistas: a planta em cima; a de lado e a de frente embaixo, lado a lado
        const area: rl.Rectangle = .{ .x = rect.x, .y = rect.y + 30, .width = rect.width, .height = rect.height - 30 };
        const length = high[0] - low[0];
        const span = high[1] - low[1];
        const tall = high[2] - low[2];
        const label: f32 = 22;
        const scale: f64 = @min((area.width - 40) / @max(span, 1e-6), (area.width - 60) / @max(length + span, 1e-6), (area.height - 2 * label - 40) / @max(length + tall, 1e-6));
        const top: rl.Rectangle = .{ .x = area.x, .y = area.y + label, .width = area.width, .height = @floatCast(length * scale + 20) };
        const lower = top.y + top.height + label;
        const lateral_width: f32 = @floatCast(area.width * (length + 0.05 * span) / @max(length + span, 1e-6));
        const height: f32 = @floatCast(tall * scale + 20);
        const boxes = [3]rl.Rectangle{
            top,
            .{ .x = area.x, .y = lower, .width = lateral_width, .height = height },
            .{ .x = area.x + lateral_width, .y = lower, .width = area.width - lateral_width, .height = height },
        };
        for (std.enums.values(Projection), [_][:0]const u8{ "planta", "de lado", "de frente" }, boxes) |projection, name, box| {
            theme.text(ui.fonts.regular, name, box.x + 6, box.y - label + 3, 13, theme.colors.muted);
            view.drawSilhouettes(data, projection, box, scale, low, high);
        }
    }

    /// o nome de cada lado, com a cor dele: um clique apaga ou mostra o lado
    fn drawLegend(view: *Comparison, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const data = view.shown orelse return;
        var x = rect.x;
        var cell: [160:0]u8 = undefined;
        for (data.sides, 0..) |side, index| {
            const name = widgets.format(&cell, "{s}", .{side.name});
            const width = theme.textWidth(ui.fonts.regular, name, 14);
            if (x + 20 + width > rect.x + rect.width) break;
            view.legendMark(ui, .{ .x = x - 4, .y = rect.y - 3, .width = width + 28, .height = 22 }, index);
            theme.text(ui.fonts.regular, name, x + 20, rect.y, 14, if (view.hidden[index]) theme.colors.muted else theme.colors.ink);
            x += 40 + width;
        }
    }

    /// o quadrado da cor do lado `index` (vazado se está apagado); um clique em `area` apaga ou mostra
    fn legendMark(view: *Comparison, ui: *widgets.Ui, area: rl.Rectangle, index: usize) void {
        if (!panes.frozen and ui.hovering(area)) widgets.rounded(area, 5, theme.colors.hover);
        const mark: rl.Rectangle = .{ .x = area.x + 4, .y = area.y + (area.height - 14) / 2, .width = 14, .height = 14 };
        if (view.hidden[index]) rl.drawRectangleLinesEx(mark, 1.5, sideColor(index)) else rl.drawRectangleRec(mark, sideColor(index));
        if (!panes.frozen and ui.clickedIn(area)) view.hidden[index] = !view.hidden[index];
    }

    fn drawSilhouettes(view: *Comparison, data: *Data, projection: Projection, box: rl.Rectangle, scale: f64, low: [3]f64, high: [3]f64) void {
        const width: i32 = @intFromFloat(@max(box.width * theme.display_scale, 0));
        const height: i32 = @intFromFloat(@max(box.height * theme.display_scale, 0));
        if (width < 8 or height < 8) return;
        for (&data.meshes, 0..) |*mesh, index| {
            if (view.hidden[index]) continue;
            const found = if (mesh.*) |*item| item else continue;
            const slot = &view.silhouettes[index][@intFromEnum(projection)];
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
                    for ([3][3]f64{ piece.a, piece.b, piece.c }, &corners) |point, *corner| corner.* = onScreen(projection, point, low, high, pixels, @floatFromInt(width), @floatFromInt(height));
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
            rl.drawTexturePro(slot.*.?.texture, source, box, .{ .x = 0, .y = 0 }, 0, if (index == 0) sideColor(0) else sideColor(index).alpha(0.55));
        }
    }

    /// a massa e os números das entregas ao longo dos commits de cada variante
    fn drawNumbers(view: *Comparison, ui: *widgets.Ui, whole: rl.Rectangle) void {
        const data = view.ready(.lines) orelse return note(ui, whole, "lendo…");
        const rect = view.belowLegend(ui, whole);
        const charts = [_]struct { title: [:0]const u8, label: [:0]const u8, keyword: ?[]const u8 }{
            .{ .title = "Massa vazia", .label = "massa (kg)", .keyword = null },
            .{ .title = "Margem estática", .label = "margem", .keyword = "margem" },
            .{ .title = "C_L máximo", .label = "C_L", .keyword = "máx" },
            .{ .title = "Pontuação", .label = "pontos", .keyword = "pontua" },
        };
        var frame_buffer: [1 << 16]u8 = undefined;
        var frame: std.heap.FixedBufferAllocator = .init(&frame_buffer);
        const gap: f32 = 12;
        const width = (rect.width - gap) / 2;
        const height = (rect.height - gap) / 2;
        for (charts, 0..) |chart, place| {
            frame.reset();
            const memory = frame.allocator();
            const box: rl.Rectangle = .{ .x = rect.x + @as(f32, @floatFromInt(place % 2)) * (width + gap), .y = rect.y + @as(f32, @floatFromInt(place / 2)) * (height + gap), .width = width, .height = height };
            var series: [max_sides]plot.Series = undefined;
            var count: usize = 0;
            for (data.sides, 0..) |side, index| {
                if (view.hidden[index]) continue;
                const points = data.lines[index];
                var xs: std.ArrayList(f64) = .empty;
                var ys: std.ArrayList(f64) = .empty;
                for (points, 1..) |point, position| {
                    const value = if (chart.keyword) |keyword| point.valueLike(keyword) else point.empty_mass;
                    xs.append(memory, @floatFromInt(position)) catch break;
                    ys.append(memory, value orelse std.math.nan(f64)) catch break;
                }
                // só os commits que têm o número
                var kept: usize = 0;
                for (0..@min(xs.items.len, ys.items.len)) |from| if (!std.math.isNan(ys.items[from])) {
                    xs.items[kept] = xs.items[from];
                    ys.items[kept] = ys.items[from];
                    kept += 1;
                };
                if (kept == 0) continue;
                series[count] = .{ .name = memory.dupeZ(u8, side.name) catch continue, .xs = xs.items[0..kept], .ys = ys.items[0..kept], .color = sideColor(index), .marker = .circle, .marker_line = true };
                count += 1;
            }
            if (count == 0) {
                const inner = widgets.card(ui, box, chart.title);
                theme.text(ui.fonts.regular, "sem dados", inner.x + 6, inner.y + 6, 14, theme.colors.muted);
                continue;
            }
            // de trás para a frente: o trecho comum fica com a cor da primeira
            std.mem.reverse(plot.Series, series[0..count]);
            plot.lines(ui, box, .{ .title = chart.title, .x_label = "entrega", .y_label = chart.label }, series[0..count]);
        }
    }

    /// a legenda no alto de `rect`; devolve o que sobra embaixo
    fn belowLegend(view: *Comparison, ui: *widgets.Ui, rect: rl.Rectangle) rl.Rectangle {
        view.drawLegend(ui, .{ .x = rect.x + 6, .y = rect.y + 7, .width = rect.width - 12, .height = 16 });
        return .{ .x = rect.x, .y = rect.y + 32, .width = rect.width, .height = rect.height - 32 };
    }

    /// os gráficos das entregas, uma aba por área do aerosim, em duas colunas
    fn drawGraphs(view: *Comparison, ui: *widgets.Ui, whole: rl.Rectangle) void {
        const data = view.ready(.lines) orelse return note(ui, whole, "lendo…");
        const reading = !data.reached(.all);
        const graphs = data.graphs[0..data.graph_count.load(.acquire)];
        if (graphs.len == 0) return if (reading) note(ui, whole, "lendo…") else note(ui, whole, if (data.options.only_changed) "nenhum gráfico mudou" else "sem gráficos");
        const areas = comptime std.enums.values(delivery.Area);
        const captions = comptime blk: {
            var out: [areas.len][:0]const u8 = undefined;
            for (&out, areas) |*caption, area| caption.* = area.label() ++ "";
            break :blk out;
        };
        var chosen: usize = @intFromEnum(view.area orelse graphs[0].area);
        if (widgets.tabBar(ui, .{ .x = whole.x, .y = whole.y, .width = whole.width, .height = 36 }, &captions, &chosen, 14)) {
            view.area = @enumFromInt(chosen);
            view.scroll.offset = 0;
        }
        const area: delivery.Area = @enumFromInt(chosen);
        const rect = view.belowLegend(ui, .{ .x = whole.x, .y = whole.y + 38, .width = whole.width, .height = whole.height - 38 });
        var frame_buffer: [1 << 15]u8 = undefined;
        var frame: std.heap.FixedBufferAllocator = .init(&frame_buffer);
        var total: usize = 0;
        for (graphs) |graph| total += @intFromBool(graph.area == area);
        if (total == 0) return note(ui, rect, if (reading) "lendo…" else if (data.options.only_changed) "nenhum gráfico mudou" else "sem gráficos");
        const columns: usize = if (rect.width > 760) 2 else 1;
        const gap: f32 = 12;
        const height: f32 = std.math.clamp(rect.height - gap, 260, 340);
        const lines = std.math.divCeil(usize, total, columns) catch unreachable;
        const room = view.scroll.update(ui, rect, @as(f32, @floatFromInt(lines)) * (height + gap) - gap);
        const width = (room.width - gap * @as(f32, @floatFromInt(columns - 1))) / @as(f32, @floatFromInt(columns));
        ui.pushClip(room);
        defer ui.popClip();
        var place: usize = 0;
        for (graphs) |graph| {
            if (graph.area != area) continue;
            defer place += 1;
            const x = room.x + @as(f32, @floatFromInt(place % columns)) * (width + gap);
            const y = room.y + @as(f32, @floatFromInt(place / columns)) * (height + gap) - view.scroll.offset;
            if (y + height < room.y or y > room.y + room.height) continue;
            frame.reset();
            const shown = frame.allocator().alloc(plot.Series, graph.series.len) catch continue;
            var count: usize = 0;
            for (graph.series) |series| {
                // a curva igual em todos os lados não é de nenhum: fica
                if (series.color_index) |side| if (side < data.sides.len and view.hidden[side]) continue;
                shown[count] = series;
                count += 1;
            }
            const box: rl.Rectangle = .{ .x = x, .y = y, .width = width, .height = height };
            if (count == 0) _ = widgets.card(ui, box, graph.title) else plot.lines(ui, box, .{ .title = graph.title, .x_label = graph.x_label, .y_label = graph.y_label }, shown[0..count]);
        }
    }

    /// a tabela com o que muda: os números e os campos, uma coluna por lado
    pub fn drawValues(view: *Comparison, ui: *widgets.Ui, rect: rl.Rectangle) void {
        const data = view.ready(.plane) orelse return note(ui, rect, "lendo…");
        const row_height: f32 = 24;
        var total: usize = data.fields.len;
        for (data.numbers) |row| total += @intFromBool(row.changed);
        if (total == 0) return note(ui, rect, "nada mudou");
        const body = view.scroll.update(ui, .{ .x = rect.x, .y = rect.y + row_height + 4, .width = rect.width, .height = rect.height - row_height - 4 }, @as(f32, @floatFromInt(total)) * row_height + 10);
        const name_width = @min(body.width * 0.4, 420);
        const step = (body.width - name_width) / @as(f32, @floatFromInt(@max(data.sides.len, 1)));
        var cell: [220:0]u8 = undefined;
        var fitted: [220]u8 = undefined;
        for (data.sides, 0..) |side, index| {
            const x = body.x + name_width + step * @as(f32, @floatFromInt(index));
            view.legendMark(ui, .{ .x = x - 4, .y = rect.y, .width = step - 2, .height = row_height }, index);
            theme.text(ui.fonts.regular, widgets.fitted(ui.fonts.regular, widgets.format(&cell, "{s}", .{side.name}), 14, step - 28, &fitted), x + 20, rect.y + 4, 14, if (view.hidden[index]) theme.colors.muted else theme.colors.ink);
        }
        ui.pushClip(body);
        defer ui.popClip();
        var y = body.y - view.scroll.offset;
        for ([2][]const Row{ data.numbers, data.fields }) |list| {
            const start = y;
            for (list) |row| {
                if (!row.changed) continue;
                defer y += row_height;
                if (y + row_height < body.y or y > body.y + body.height) continue;
                var visible = row;
                for (visible.cells[0..data.sides.len], view.hidden[0..data.sides.len]) |*value, hidden| if (hidden) {
                    value.* = "";
                };
                drawRow(ui, visible, data.sides.len, body.x, y, name_width, step);
            }
            if (y > start and list.ptr == data.numbers.ptr and data.fields.len > 0) {
                rl.drawLineEx(.{ .x = body.x, .y = y + 2 }, .{ .x = body.x + body.width, .y = y + 2 }, 1, theme.colors.line);
                y += 8;
            }
        }
    }
};

/// uma linha da tabela: o nome em `x` e um valor por lado, a partir de `x + name_width`
pub fn drawRow(ui: *widgets.Ui, row: Row, sides: usize, x: f32, y: f32, name_width: f32, step: f32) void {
    var cell: [220:0]u8 = undefined;
    var fitted: [220]u8 = undefined;
    const font = ui.fonts.regular;
    theme.text(font, widgets.fitted(font, widgets.format(&cell, "{s}", .{row.name}), 14, name_width - 14, &fitted), x + 6, y + 2, 14, theme.colors.ink);
    for (row.cells[0..sides], 0..) |value, index| {
        const different = row.changed and index > 0 and !std.mem.eql(u8, value, row.cells[0]);
        theme.text(font, widgets.fitted(font, widgets.format(&cell, "{s}", .{value}), 14, step - 8, &fitted), x + name_width + step * @as(f32, @floatFromInt(index)), y + 2, 14, if (different) theme.colors.accent else theme.colors.ink);
    }
}

/// a cor de um lado, a mesma nas vistas, nas curvas e na tabela
pub fn sideColor(index: usize) rl.Color {
    return theme.readable(theme.plotColor(index));
}

/// onde um ponto do avião (x para a frente, y para a direita, z para baixo) cai na vista, com o avião no centro
fn onScreen(projection: Projection, point: [3]f64, low: [3]f64, high: [3]f64, pixels: f64, width: f64, height: f64) rl.Vector2 {
    const forward = point[0] - 0.5 * (low[0] + high[0]);
    const right = point[1] - 0.5 * (low[1] + high[1]);
    const down = point[2] - 0.5 * (low[2] + high[2]);
    const place: [2]f64 = switch (projection) {
        .top => .{ right, -forward },
        .lateral => .{ -forward, down },
        .front => .{ -right, down },
    };
    return .{ .x = @floatCast(0.5 * width + place[0] * pixels), .y = @floatCast(0.5 * height + place[1] * pixels) };
}

fn copyTexts(memory: std.mem.Allocator, items: []const []const u8) ![]const []const u8 {
    const out = try memory.alloc([]const u8, items.len);
    for (out, items) |*slot, item| slot.* = try memory.dupe(u8, item);
    return out;
}

// ------------------------------------------------------------------ a leitura, na thread

fn read(data: *Data) void {
    readAll(data) catch {};
    data.stage.store(.all, .release);
}

fn readAll(data: *Data) !void {
    const memory = data.arena.allocator();
    var git: versioning.GitProcess = .{ .io = data.io, .memory = memory, .root = data.root, .program = data.program, .remember = true };
    const repo = git.versioning();
    const count = data.sides.len;
    const sides = try memory.dupe(Side, data.sides);
    if (data.options.from_fork and count == 2) sides[0].commit = git.baseOf(sides[1].commit) catch sides[0].commit;
    var texts: [max_sides][]const u8 = @splat(".{}");
    var jsons: [max_sides][]const u8 = @splat("");
    var masses: [max_sides]?f64 = @splat(null);
    var deliveries: [max_sides][]const delivery.Delivery = @splat(&.{});
    for (sides, 0..) |side, index| {
        if (data.cancel.load(.acquire)) return;
        deliveries[index] = team.deliveriesAt(memory, data.io, repo, side.commit, "") catch &.{};
        texts[index] = (repo.fileAt(side.commit, team.aircraft_path) catch null) orelse continue;
        const found = team.aircraftOf(memory, texts[index]) catch continue;
        jsons[index] = found.json;
        masses[index] = team.emptyMass(&found.plane);
        var diagnosis: aircraft_model.aircraft.Diag = .{};
        data.meshes[index] = aircraft_mesh.buildMesh(std.heap.page_allocator, &found.plane, &diagnosis) catch null;
    }
    data.numbers = try numberRows(memory, masses[0..count], deliveries[0..count]);
    data.fields = try fieldRows(memory, texts[0..count], jsons[0..count]);
    if (count == 2) data.outdated = outdatedAreas(memory, deliveries[0..2].*, jsons[0..2].*) catch &.{};
    data.stage.store(.plane, .release);
    if (data.options.history.len > 0) for (sides, 0..) |side, index| {
        if (data.cancel.load(.acquire)) return;
        data.lines[index] = team.evolution(memory, data.io, repo, data.options.history, side.branch) catch &.{};
    };
    data.stage.store(.lines, .release);
    if (!data.options.graphs) return;
    const areas = comptime std.enums.values(delivery.Area);
    var most: usize = 0;
    for (areas) |area| most += (try curveNames(memory, area, deliveries[0..count])).len;
    data.graphs = try memory.alloc(Graph, most);
    var done: usize = 0;
    for (areas) |area| for (try curveNames(memory, area, deliveries[0..count])) |name| {
        if (data.cancel.load(.acquire)) return;
        const path = try std.fmt.allocPrint(memory, "{s}/{s}", .{ project_folder.aerosim_folder, try delivery.curvePartName(memory, area, name) });
        var columns: [max_sides][]const Column = @splat(&.{});
        for (sides, 0..) |side, index| columns[index] = try readCsv(memory, (repo.fileAt(side.commit, path) catch null) orelse "");
        const series = try overlay(memory, data.sides, columns[0..count], data.options.only_changed);
        if (series.len == 0) continue;
        const words = for (deliveries[0..count]) |list| {
            if (delivery.find(list, area)) |item| if (item.graph(name)) |found| break found;
        } else delivery.Graph{ .nome = name };
        data.graphs[done] = .{
            .area = area,
            .title = if (words.titulo.len > 0) try memory.dupeZ(u8, words.titulo) else try plainTitle(memory, name),
            .x_label = try memory.dupeZ(u8, words.x),
            .y_label = try memory.dupeZ(u8, words.y),
            .series = series,
        };
        done += 1;
        data.graph_count.store(done, .release);
    };
}

/// os gráficos que a área entregou em algum dos lados. A polar em CSV fica de fora quando a área tem os gráficos dela
fn curveNames(memory: std.mem.Allocator, area: delivery.Area, deliveries: []const []const delivery.Delivery) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var polar = false;
    for (deliveries) |list| {
        const item = delivery.find(list, area) orelse continue;
        for (item.curvas) |name| {
            if (std.mem.eql(u8, name, "polar")) {
                polar = true;
                continue;
            }
            for (out.items) |known| {
                if (std.mem.eql(u8, known, name)) break;
            } else try out.append(memory, name);
        }
    }
    if (polar and out.items.len == 0) try out.append(memory, "polar");
    return out.items;
}

/// a massa vazia e os números das entregas, um valor por lado
fn numberRows(memory: std.mem.Allocator, masses: []const ?f64, deliveries: []const []const delivery.Delivery) ![]const Row {
    var out: std.ArrayList(Row) = .empty;
    var mass: Row = .{ .name = "Massa vazia (kg)" };
    for (masses, 0..) |value, index| if (value) |number| {
        mass.cells[index] = try numberText(memory, number);
    };
    try out.append(memory, mass);
    for (deliveries, 0..) |list, index| for (list) |item| for (item.valores) |entry| {
        const row = for (out.items) |*known| {
            if (std.mem.eql(u8, known.name, entry.name)) break known;
        } else blk: {
            try out.append(memory, .{ .name = entry.name });
            break :blk &out.items[out.items.len - 1];
        };
        row.cells[index] = try numberText(memory, entry.value);
    };
    // o número que um lado não tem (a análise não rodou nele) não é mudança
    for (out.items) |*row| {
        var reference: ?[]const u8 = null;
        for (row.cells[0..masses.len]) |cell| {
            if (std.mem.eql(u8, cell, "—")) continue;
            if (reference) |known| row.changed = row.changed or !std.mem.eql(u8, cell, known) else reference = cell;
        }
    }
    return out.items;
}

fn numberText(memory: std.mem.Allocator, value: f64) ![]const u8 {
    var buffer: [48]u8 = undefined;
    return memory.dupe(u8, ui_kit.numbers.significant(&buffer, value, 4));
}

/// os campos do avião que algum lado tem diferente do primeiro
fn fieldRows(memory: std.mem.Allocator, texts: []const []const u8, planes: []const []const u8) ![]const Row {
    var out: std.ArrayList(Row) = .empty;
    if (texts.len < 2) return &.{};
    for (texts[1..], 1..) |text, index| for (changesOf(memory, .{ texts[0], text }, .{ planes[0], planes[index] })) |change| {
        const row = for (out.items) |*known| {
            if (std.mem.eql(u8, known.name, change.path)) break known;
        } else blk: {
            const before = field_merge.valueText(memory, change.before) catch "?";
            // os lados que não mudam este campo têm o valor do primeiro
            try out.append(memory, .{ .name = change.path, .cells = @splat(before), .changed = true });
            break :blk &out.items[out.items.len - 1];
        };
        row.cells[index] = field_merge.valueText(memory, change.after) catch "?";
    };
    return out.items;
}

/// o que muda entre os dois aviões lidos; se algum não abre, entre os textos dos arquivos
fn changesOf(memory: std.mem.Allocator, texts: [2][]const u8, planes: [2][]const u8) []const field_merge.Change {
    if (planes[0].len > 0 and planes[1].len > 0) if (field_merge.diffJson(memory, planes[0], planes[1])) |changes| return changes else |_| {};
    return field_merge.diffText(memory, texts[0], texts[1]) catch &.{};
}

/// as áreas com a entrega em dia no primeiro lado que ficam desatualizadas no segundo
fn outdatedAreas(memory: std.mem.Allocator, deliveries: [2][]const delivery.Delivery, jsons: [2][]const u8) ![]const []const u8 {
    const before = try team.areaStates(memory, deliveries[0], jsons[0]);
    const after = try team.areaStates(memory, deliveries[1], jsons[1]);
    var out: std.ArrayList([]const u8) = .empty;
    for (before, after) |old, new| if (old.state == .definido and new.state == .desatualizado) try out.append(memory, new.area.label());
    return out.items;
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

/// as curvas de um gráfico em cada lado, sempre na cor do lado; quando o gráfico tem várias (um método cada), o traço
/// as separa: cheia, tracejada, e as seguintes mais finas. Uma curva igual à do primeiro não se repete (e, com `only_changed`, a que
/// ninguém mudou sai)
pub fn overlay(memory: std.mem.Allocator, sides: []const Side, columns: []const []const Column, only_changed: bool) ![]const plot.Series {
    var names: std.ArrayList([]const u8) = .empty;
    for (columns) |list| for (list) |curve| {
        for (names.items) |known| {
            if (std.mem.eql(u8, known, curve.name)) break;
        } else try names.append(memory, curve.name);
    };
    var out: std.ArrayList(plot.Series) = .empty;
    var kind: usize = 0;
    for (names.items) |name| {
        const first = find(columns[0], name);
        var changed = false;
        for (columns[1..]) |list| {
            const other = find(list, name);
            changed = changed or (other == null) != (first == null) or (other != null and !equal(other.?, first.?));
        }
        if (only_changed and !changed) continue;
        for (columns, sides, 0..) |list, side, index| {
            const curve = find(list, name) orelse continue;
            if (index > 0) if (first) |reference| if (equal(curve, reference)) continue;
            try out.append(memory, .{
                .name = if (sides.len == 1 or !changed) try memory.dupeZ(u8, name) else try std.fmt.allocPrintSentinel(memory, "{s} · {s}", .{ name, side.name }, 0),
                .xs = curve.xs,
                .ys = curve.ys,
                .dashed = kind % 2 == 1,
                .width = if (kind < 2) 2.2 else 1.2,
                .color_index = if (changed) index else sides.len,
            });
        }
        kind += 1;
    }
    return out.items;
}

fn equal(a: Column, b: Column) bool {
    return same(a.xs, b.xs) and same(a.ys, b.ys);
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

test "gráfico de um pedido: só a curva que mudou entra, na cor de cada lado" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const old = try readCsv(memory, "x,\"asa, faixas\",\"EH\"\n0,1,5\n1,2,6\n");
    const new = try readCsv(memory, "x,\"asa, faixas\",x,\"EH\"\n0,1.5,0,5\n1,2.5,1,6\n");
    try std.testing.expectEqual(2, new.len);
    try std.testing.expectEqualStrings("asa, faixas", new[0].name);
    const series = try overlay(memory, &.{ .{ .name = "principal", .commit = "" }, .{ .name = "pedido", .commit = "" } }, &.{ old, new }, true);
    try std.testing.expectEqual(2, series.len);
    try std.testing.expect(series[0].color_index.? == 0 and series[1].color_index.? == 1);
    try std.testing.expectEqual(2.5, series[1].ys[1]);
}
