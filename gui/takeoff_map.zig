//! O mapa da Decolagem: duas réguas de arrastar (x_CG e z_CG) e, na hora, o MTOW e a decolagem daquele CG por cima das
//! outras, que ficam apagadas. Arrastar no gráfico do MTOW também troca o x_CG. Entre dois pontos calculados, o
//! desenho é o meio do caminho entre eles.
const std = @import("std");
const rl = @import("raylib");
const numbers = @import("numbers.zig");
const plot = @import("plot.zig");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

/// uma decolagem ao longo da pista, nos mesmos instantes em todos os pontos
pub const Curves = struct {
    distance: []const f32,
    height: []const f32,
    speed: []const f32,
    pitch: []const f32,
};

/// os números de um CG
pub const Values = struct {
    mtow: f32, // kg
    run: f32, // n_dec (m)
    trigger: f32, // m
    deflection: f32, // graus
    speed: f32, // ao sair do chão (m/s)
    margin: f32, // % CMA
    slope: f32, // C_mα (1/rad)
};

/// um CG calculado
pub const Point = struct { values: Values, curves: Curves };

/// o mapa inteiro: `points[z * ratios.len + x]`; null: não decola
pub const Map = struct {
    ratios: []const f32, // x_CG (razão da CMA), crescente
    heights: []const f32, // z_CG (m, do chão), crescente
    chord: f32,
    now: [2]f32, // o x_CG e o z_CG do avião
    x_warning: f32,
    z_warning: f32,
    table: ?[2]f32, // o comprimento e a altura da mesa (m); null: do chão
    points: []const ?Point,

    fn at(map: *const Map, x: usize, z: usize) ?Point {
        return map.points[z * map.ratios.len + x];
    }
};

const samples = 80;

/// a decolagem no CG escolhido
const Blend = struct {
    values: Values,
    distance: [samples]f32,
    height: [samples]f32,
    speed: [samples]f32,
    pitch: [samples]f32,
    count: usize,
};

/// o CG escolhido, que fica de um quadro para o outro
pub const State = struct {
    ratio: f32 = std.math.nan(f32), // NaN: ainda não escolheu (vale o do avião)
    height: f32 = std.math.nan(f32),
    held: enum { none, x, z, chart } = .none,

    fn settle(state: *State, map: *const Map) void {
        if (!std.math.isFinite(state.ratio)) state.ratio = map.now[0];
        if (!std.math.isFinite(state.height)) state.height = map.now[1];
        state.ratio = std.math.clamp(state.ratio, map.ratios[0], map.ratios[map.ratios.len - 1]);
        state.height = std.math.clamp(state.height, map.heights[0], map.heights[map.heights.len - 1]);
    }
};

/// a altura do cartão
pub fn cardHeight(width: f32) f32 {
    return if (width < narrow) 34 + 2 * slider_height + 2 * readout_height + 4 * (chart_height + gap) + 14 else 34 + slider_height + readout_height + 2 * (chart_height + gap) + 14;
}

const narrow: f32 = 720;
const slider_height: f32 = 62;
const readout_height: f32 = 58;
const chart_height: f32 = 290;
const gap: f32 = 10;

/// onde `value` cai numa lista crescente: o índice de baixo e a fração até o seguinte
fn bracket(list: []const f32, value: f32) struct { low: usize, share: f32 } {
    if (list.len < 2 or value <= list[0]) return .{ .low = 0, .share = 0 };
    for (list[1..], 0..) |next, k| if (value <= next) return .{ .low = k, .share = (value - list[k]) / (next - list[k]) };
    return .{ .low = list.len - 2, .share = 1 };
}

/// a decolagem no CG (`ratio`, `height`), entre os quatro pontos em volta; null se algum que pesa não decola
fn blend(map: *const Map, ratio: f32, height: f32) ?Blend {
    const x = bracket(map.ratios, ratio);
    const z = bracket(map.heights, height);
    var out: Blend = std.mem.zeroes(Blend);
    out.count = samples;
    for ([_][3]f32{
        .{ 0, 0, (1 - x.share) * (1 - z.share) },
        .{ 1, 0, x.share * (1 - z.share) },
        .{ 0, 1, (1 - x.share) * z.share },
        .{ 1, 1, x.share * z.share },
    }) |corner| {
        const weight = corner[2];
        if (weight < 1e-4) continue;
        const point = map.at(x.low + @as(usize, @intFromFloat(corner[0])), z.low + @as(usize, @intFromFloat(corner[1]))) orelse return null;
        inline for (@typeInfo(Values).@"struct".fields) |field| @field(out.values, field.name) += weight * @field(point.values, field.name);
        inline for (.{ "distance", "height", "speed", "pitch" }) |name| {
            const from = @field(point.curves, name);
            out.count = @min(out.count, from.len);
            for (from[0..out.count], @field(out, name)[0..out.count]) |value, *sum| sum.* += weight * value;
        }
    }
    return out;
}

/// o mapa num cartão que ocupa `rect`
pub fn draw(ui: *widgets.Ui, rect: rl.Rectangle, map: *const Map, state: *State) void {
    if (map.ratios.len == 0 or map.heights.len == 0 or map.points.len < map.ratios.len * map.heights.len) return;
    state.settle(map);
    if (!ui.held) state.held = .none;
    const inner = widgets.labeledCard(ui, rect, "MTOW em cada CG");
    const small = inner.width < narrow;
    var y = inner.y;
    var buffer: [96]u8 = undefined;

    // as réguas de arrastar
    const half = if (small) inner.width else (inner.width - 24) / 2;
    if (map.ratios.len > 1) {
        const caption = widgets.format(&buffer, "x_CG = {d:.3}  ({d:.4} m do bordo de ataque)", .{ state.ratio, state.ratio * map.chord });
        slider(ui, .{ .x = inner.x, .y = y, .width = half, .height = slider_height }, caption, .{ map.ratios[0], map.ratios[map.ratios.len - 1] }, map.now[0], &state.ratio, state, .x);
        if (small) y += slider_height;
    }
    if (map.heights.len > 1) {
        const caption = widgets.format(&buffer, "z_CG = {d:.3} m do chão", .{state.height});
        const left = if (small or map.ratios.len < 2) inner.x else inner.x + half + 24;
        slider(ui, .{ .x = left, .y = y, .width = half, .height = slider_height }, caption, .{ map.heights[0], map.heights[map.heights.len - 1] }, map.now[1], &state.height, state, .z);
    }
    y += slider_height;

    const chosen = blend(map, state.ratio, state.height);
    y = readouts(ui, inner, y, small, if (chosen) |*found| found.values else null);

    const wide = if (small) inner.width else (inner.width - gap) / 2;
    const second = if (small) inner.x else inner.x + wide + gap;
    mtowChart(ui, .{ .x = inner.x, .y = y, .width = wide, .height = chart_height }, map, state, if (chosen) |*found| found.values.mtow else null);
    if (small) y += chart_height + gap;
    runChart(ui, .{ .x = second, .y = y, .width = wide, .height = chart_height }, map, state, if (chosen) |*found| found else null, .height, "Decolagem", "altura (m)");
    y += chart_height + gap;
    runChart(ui, .{ .x = inner.x, .y = y, .width = wide, .height = chart_height }, map, state, if (chosen) |*found| found else null, .speed, "Velocidade", "V (m/s)");
    if (small) y += chart_height + gap;
    runChart(ui, .{ .x = second, .y = y, .width = wide, .height = chart_height }, map, state, if (chosen) |*found| found else null, .pitch, "Arfagem", "θ (°)");
}

/// uma régua de arrastar: o valor escrito em cima, as pontas embaixo e uma marca no valor do avião
fn slider(ui: *widgets.Ui, rect: rl.Rectangle, caption: [:0]const u8, range: [2]f32, now: f32, value: *f32, state: *State, name: @FieldType(State, "held")) void {
    _ = @import("tex.zig").draw(ui.fonts.bold, caption, rect.x, rect.y, 15, theme.colors.ink);
    const track: rl.Rectangle = .{ .x = rect.x + 9, .y = rect.y + 30, .width = rect.width - 18, .height = 6 };
    const grab: rl.Rectangle = .{ .x = rect.x, .y = rect.y + 20, .width = rect.width, .height = 26 };
    if (ui.pressed and ui.hovering(grab) and !ui.click_taken) state.held = name;
    const scale = track.width / @max(range[1] - range[0], 1e-9);
    if (state.held == name) {
        ui.drag_used = true;
        value.* = std.math.clamp(range[0] + (ui.mouse.x - track.x) / scale, range[0], range[1]);
        // perto do valor do avião, encaixa nele
        if (@abs(value.* - now) * scale < 5) value.* = now;
    }
    const at = track.x + (value.* - range[0]) * scale;
    widgets.rounded(track, 3, theme.colors.line);
    widgets.rounded(.{ .x = track.x, .y = track.y, .width = @max(at - track.x, 1), .height = track.height }, 3, theme.colors.accent);
    if (now >= range[0] and now <= range[1]) {
        const mark = track.x + (now - range[0]) * scale;
        rl.drawLineEx(.{ .x = mark, .y = track.y - 5 }, .{ .x = mark, .y = track.y + track.height + 5 }, 2, theme.colors.ink);
        const half = theme.textWidth(ui.fonts.regular, "avião", 11) / 2;
        theme.text(ui.fonts.regular, "avião", std.math.clamp(mark - half, track.x + 44, track.x + track.width - 44 - 2 * half), track.y + 13, 11, theme.colors.label);
    }
    const hot = state.held == name or ui.hovering(grab);
    if (hot) rl.drawCircleV(.{ .x = at, .y = track.y + 3 }, 14, theme.colors.glow);
    rl.drawCircleV(.{ .x = at, .y = track.y + 3 }, 9, theme.colors.accent);
    rl.drawCircleV(.{ .x = at, .y = track.y + 3 }, 4, theme.colors.on_accent);
    var buffer: [24]u8 = undefined;
    theme.text(ui.fonts.regular, widgets.format(&buffer, "{d:.3}", .{range[0]}), track.x, track.y + 13, 11, theme.colors.muted);
    const right = widgets.format(&buffer, "{d:.3}", .{range[1]});
    theme.text(ui.fonts.regular, right, track.x + track.width - theme.textWidth(ui.fonts.regular, right, 11), track.y + 13, 11, theme.colors.muted);
}

/// os números do CG escolhido, em caixas numa linha (duas no celular); devolve o y de baixo
fn readouts(ui: *widgets.Ui, inner: rl.Rectangle, top: f32, small: bool, values: ?Values) f32 {
    const Item = struct { [:0]const u8, []const u8, ?f32, u8 };
    const items = [_]Item{
        .{ "MTOW", "kg", if (values) |v| v.mtow else null, 2 },
        .{ "n_dec", "m", if (values) |v| v.run else null, 1 },
        .{ "acionamento", "m", if (values) |v| v.trigger else null, 1 },
        .{ "V ao sair do chão", "m/s", if (values) |v| v.speed else null, 1 },
        .{ "margem estática", "% CMA", if (values) |v| v.margin else null, 1 },
        .{ "C_mα", "1/rad", if (values) |v| v.slope else null, 3 },
    };
    const columns: usize = if (small) 3 else items.len;
    const width = (inner.width - gap * @as(f32, @floatFromInt(columns - 1))) / @as(f32, @floatFromInt(columns));
    for (items, 0..) |item, k| {
        const box: rl.Rectangle = .{
            .x = inner.x + @as(f32, @floatFromInt(k % columns)) * (width + gap),
            .y = top + @as(f32, @floatFromInt(k / columns)) * readout_height,
            .width = width,
            .height = readout_height - 10,
        };
        const main = k == 0;
        widgets.rounded(box, 7, if (main) theme.colors.selected else theme.colors.background);
        _ = @import("tex.zig").draw(ui.fonts.regular, item[0], box.x + 10, box.y + 5, 12, theme.colors.label);
        var buffer: [48]u8 = undefined;
        const text = if (item[2]) |value| (if (!std.math.isFinite(value)) "—" else switch (item[3]) {
            1 => widgets.format(&buffer, "{d:.1} {s}", .{ value, item[1] }),
            2 => widgets.format(&buffer, "{d:.2} {s}", .{ value, item[1] }),
            else => widgets.format(&buffer, "{d:.3} {s}", .{ value, item[1] }),
        }) else if (main) "não decola" else "—";
        theme.text(ui.fonts.bold, text, box.x + 10, box.y + 22, 17, if (main) (if (values == null) theme.colors.failure else theme.colors.accent) else theme.colors.ink);
    }
    return top + readout_height * @as(f32, if (small) 2 else 1);
}

fn faded(color: rl.Color, alpha: u8) rl.Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = alpha };
}

/// uma caixa de gráfico com o título no canto; devolve onde o desenho cabe
fn panel(ui: *widgets.Ui, rect: rl.Rectangle, title: [:0]const u8) rl.Rectangle {
    theme.text(ui.fonts.regular, title, rect.x + 4, rect.y + 2, 14, theme.colors.accent);
    return .{ .x = rect.x, .y = rect.y + 18, .width = rect.width, .height = rect.height - 18 };
}

/// MTOW × x_CG, uma curva por altura do CG; a da altura escolhida é a forte. Arrastar troca o x_CG
fn mtowChart(ui: *widgets.Ui, rect: rl.Rectangle, map: *const Map, state: *State, mtow: ?f32) void {
    const inner = panel(ui, rect, "MTOW");
    var low = std.math.inf(f64);
    var high = -std.math.inf(f64);
    for (map.points) |found| if (found) |point| {
        low = @min(low, point.values.mtow);
        high = @max(high, point.values.mtow);
    };
    if (!(high >= low)) {
        theme.text(ui.fonts.regular, "não decola em nenhum CG", inner.x + 70, inner.y + 60, 15, theme.colors.failure);
        return;
    }
    const spare = @max(0.12 * (high - low), 0.05);
    const count = map.ratios.len;
    const x_range: numbers.Range = if (count > 1) .{ .low = map.ratios[0], .high = map.ratios[count - 1] } else .{ .low = map.ratios[0] - 0.05, .high = map.ratios[0] + 0.05 };
    const frame = plot.drawFrame(ui, inner, .{ .title = "", .x_label = "x_CG (razão da CMA)", .y_label = "MTOW (kg)" }, x_range, .{ .low = low - spare, .high = high + spare }, 0, false);
    const area = frame.area;
    if (ui.pressed and ui.hovering(area) and !ui.click_taken and count > 1) state.held = .chart;
    if (state.held == .chart) {
        ui.drag_used = true;
        state.ratio = std.math.clamp(@as(f32, @floatCast(frame.toData(ui.mouse)[0])), map.ratios[0], map.ratios[count - 1]);
    }
    ui.pushClip(area);
    // onde não decola na altura escolhida: vermelho claro
    const steps = 200;
    const step = area.width / steps;
    var from: ?f32 = null;
    for (0..steps + 1) |k| {
        const x = area.x + step * @as(f32, @floatFromInt(k));
        const ratio: f32 = @floatCast(frame.toData(.{ .x = x + step / 2, .y = area.y })[0]);
        if (k < steps and mtowAt(map, ratio, state.height) == null) {
            if (from == null) from = x;
        } else if (from) |start| {
            rl.drawRectangleRec(.{ .x = start, .y = area.y, .width = x - start, .height = area.height }, faded(theme.colors.failure, 26));
            from = null;
        }
    }
    for (0..map.heights.len) |z| mtowCurve(frame, map, map.heights[z], faded(theme.colors.accent, 70), 2);
    mtowCurve(frame, map, state.height, theme.colors.accent, 3.5);
    const x = frame.toScreen(state.ratio, low).x;
    plot.dashedLine(.{ .x = x, .y = area.y }, .{ .x = x, .y = area.y + area.height }, theme.colors.label);
    if (mtow) |mass| {
        const at = frame.toScreen(state.ratio, mass);
        rl.drawCircleV(at, 8, theme.colors.glow);
        rl.drawCircleV(at, 6, theme.colors.accent);
        rl.drawCircleV(at, 2.5, theme.colors.on_accent);
    }
    ui.popClip();
    if (map.heights.len > 1) heightNames(ui, frame, map);
}

/// o nome de cada altura, na ponta direita da curva dela, sem um em cima do outro
fn heightNames(ui: *widgets.Ui, frame: plot.Frame, map: *const Map) void {
    const Name = struct { at: rl.Vector2, height: f32 };
    var names: [16]Name = undefined;
    var count: usize = 0;
    for (map.heights[0..@min(map.heights.len, names.len)], 0..) |height, z| {
        var k = map.ratios.len;
        while (k > 0) {
            k -= 1;
            const point = map.at(k, z) orelse continue;
            names[count] = .{ .at = frame.toScreen(map.ratios[k], point.values.mtow), .height = height };
            count += 1;
            break;
        }
    }
    std.mem.sort(Name, names[0..count], {}, struct {
        fn above(_: void, one: Name, other: Name) bool {
            return one.at.y < other.at.y;
        }
    }.above);
    var floor: f32 = frame.area.y;
    for (names[0..count], 0..) |name, k| {
        const crowded = @as(f32, @floatFromInt(count - 1)) / 2 - @as(f32, @floatFromInt(k));
        const near = count > 1 and @abs(names[count - 1].at.y - names[0].at.y) < 13 * @as(f32, @floatFromInt(count - 1));
        const y = @max(name.at.y - 7 - (if (near) crowded * 8 else 0), floor);
        floor = y + 13;
        var buffer: [32]u8 = undefined;
        theme.text(ui.fonts.regular, widgets.format(&buffer, "z {d:.3}", .{name.height}), @min(name.at.x + 8, frame.area.x + frame.area.width - 46), y, 11, theme.colors.label);
    }
}

fn mtowAt(map: *const Map, ratio: f32, height: f32) ?f32 {
    const x = bracket(map.ratios, ratio);
    const z = bracket(map.heights, height);
    var sum: f32 = 0;
    for ([_][3]f32{ .{ 0, 0, (1 - x.share) * (1 - z.share) }, .{ 1, 0, x.share * (1 - z.share) }, .{ 0, 1, (1 - x.share) * z.share }, .{ 1, 1, x.share * z.share } }) |corner| {
        if (corner[2] < 1e-4) continue;
        const point = map.at(x.low + @as(usize, @intFromFloat(corner[0])), z.low + @as(usize, @intFromFloat(corner[1]))) orelse return null;
        sum += corner[2] * point.values.mtow;
    }
    return sum;
}

fn mtowCurve(frame: plot.Frame, map: *const Map, height: f32, color: rl.Color, thick: f32) void {
    var before: ?rl.Vector2 = null;
    for (map.ratios) |ratio| {
        const mass = mtowAt(map, ratio, height) orelse {
            before = null;
            continue;
        };
        const at = frame.toScreen(ratio, mass);
        if (before) |from| rl.drawLineEx(from, at, thick, color);
        rl.drawCircleV(at, thick * 0.9, color);
        before = at;
    }
}

/// uma grandeza ao longo da pista: as decolagens de todos os x_CG apagadas e a do escolhido por cima
fn runChart(ui: *widgets.Ui, rect: rl.Rectangle, map: *const Map, state: *const State, chosen: ?*const Blend, comptime what: enum { height, speed, pitch }, title: [:0]const u8, label: [:0]const u8) void {
    const inner = panel(ui, rect, title);
    const name = @tagName(what);
    var far: f64 = map.x_warning;
    var low: f64 = if (what == .height) @min(0, map.z_warning) else 0;
    var high: f64 = if (what == .height) @max(0.5, map.z_warning) else 1;
    for (map.points) |found| if (found) |point| {
        const last = point.curves.distance.len;
        if (last > 0) far = @max(far, point.curves.distance[last - 1]);
        for (@field(point.curves, name)) |value| {
            low = @min(low, value);
            high = @max(high, value);
        }
    };
    if (what == .height) if (map.table) |size| {
        low = @min(low, -size[1]);
    };
    const spare = 0.06 * (high - low);
    const frame = plot.drawFrame(ui, inner, .{ .title = "", .x_label = "pista (m)", .y_label = label }, .{ .low = 0, .high = @min(far * 1.03, 1.6 * map.x_warning) }, .{ .low = low - spare, .high = high + spare }, 0, false);
    const area = frame.area;
    ui.pushClip(area);
    defer ui.popClip();
    if (what == .height) surface(frame, map);

    const near = bracket(map.heights, state.height);
    const level = @min(near.low + @as(usize, @intFromBool(near.share > 0.5)), map.heights.len - 1);
    for (0..map.ratios.len) |x| if (map.at(x, level)) |point| polyline(frame, point.curves.distance, @field(point.curves, name), faded(theme.colors.accent, 48), 1.5);

    const limit = frame.toScreen(map.x_warning, 0).x;
    plot.dashedLine(.{ .x = limit, .y = area.y }, .{ .x = limit, .y = area.y + area.height }, theme.colors.failure);
    var buffer: [48]u8 = undefined;
    const x_text = widgets.format(&buffer, "x_warning {d} m", .{map.x_warning});
    theme.text(ui.fonts.regular, x_text, limit + 6, if (what == .height) area.y + 4 else area.y + area.height - 18, 12, theme.colors.failure);
    if (what == .height) {
        const level_y = frame.toScreen(0, map.z_warning).y;
        plot.dashedLine(.{ .x = area.x, .y = level_y }, .{ .x = area.x + area.width, .y = level_y }, theme.colors.ok);
        theme.text(ui.fonts.regular, widgets.format(&buffer, "z_warning {d} m", .{map.z_warning}), area.x + 6, level_y - 16, 12, theme.colors.ok);
    }
    const run = chosen orelse return;
    const along = run.distance[0..run.count];
    const shown = @field(run, name)[0..run.count];
    polyline(frame, along, shown, theme.colors.accent, 3.5);
    if (std.math.isFinite(run.values.trigger)) dot(ui, frame, along, shown, run.values.trigger, theme.colors.warning, "acionamento");
    if (std.math.isFinite(run.values.run)) dot(ui, frame, along, shown, run.values.run, theme.colors.ink, "n_dec");
}

/// o chão hachurado, ou a mesa até a borda e o chão lá embaixo
fn surface(frame: plot.Frame, map: *const Map) void {
    const area = frame.area;
    const top = frame.toScreen(0, 0);
    const color = theme.colors.label;
    var edge = area.x + area.width;
    if (map.table) |size| {
        edge = @min(edge, frame.toScreen(size[0], 0).x);
        const ground = frame.toScreen(0, -size[1]).y;
        rl.drawLineEx(.{ .x = edge, .y = top.y }, .{ .x = edge, .y = ground }, 2, color);
        rl.drawLineEx(.{ .x = edge, .y = ground }, .{ .x = area.x + area.width, .y = ground }, 2, color);
    }
    rl.drawLineEx(.{ .x = area.x, .y = top.y }, .{ .x = edge, .y = top.y }, 2, color);
    var x = area.x;
    while (x < edge) : (x += 9) rl.drawLineEx(.{ .x = x, .y = top.y + 8 }, .{ .x = @min(x + 8, edge), .y = top.y }, 1, theme.colors.line);
}

fn polyline(frame: plot.Frame, xs: []const f32, ys: []const f32, color: rl.Color, thick: f32) void {
    const count = @min(xs.len, ys.len);
    if (count < 2) return;
    for (1..count) |k| rl.drawLineEx(frame.toScreen(xs[k - 1], ys[k - 1]), frame.toScreen(xs[k], ys[k]), thick, color);
}

/// um ponto com nome na curva, à distância `distance` da partida
fn dot(ui: *widgets.Ui, frame: plot.Frame, xs: []const f32, ys: []const f32, distance: f32, color: rl.Color, name: [:0]const u8) void {
    var value: ?f32 = null;
    for (1..xs.len) |k| if (xs[k] >= distance and xs[k] > xs[k - 1]) {
        value = ys[k - 1] + (ys[k] - ys[k - 1]) * (distance - xs[k - 1]) / (xs[k] - xs[k - 1]);
        break;
    };
    const at = frame.toScreen(distance, value orelse return);
    rl.drawCircleV(at, 5, color);
    _ = @import("tex.zig").draw(ui.fonts.regular, name, @max(at.x - theme.textWidth(ui.fonts.regular, name, 12) - 8, frame.area.x + 4), at.y - 20, 12, color);
}

fn flatPoint(comptime mtow: f32, comptime height: f32) Point {
    const Line = struct {
        const distance: [2]f32 = .{ 0, 10 };
        const heights: [2]f32 = .{ 0, height };
    };
    return .{
        .values = .{ .mtow = mtow, .run = 10, .trigger = 5, .deflection = -20, .speed = 10, .margin = 10, .slope = -1 },
        .curves = .{ .distance = &Line.distance, .height = &Line.heights, .speed = &Line.heights, .pitch = &Line.heights },
    };
}

test "entre dois CGs calculados vale o meio do caminho; ao lado de um que não decola, não decola" {
    const points = [_]?Point{ flatPoint(10, 1), flatPoint(12, 2), null, flatPoint(11, 1), flatPoint(13, 2), null };
    const map: Map = .{ .ratios = &.{ 0.2, 0.3, 0.4 }, .heights = &.{ 0.1, 0.2 }, .chord = 0.4, .now = .{ 0.25, 0.1 }, .x_warning = 60, .z_warning = 1, .table = null, .points = &points };
    const middle = blend(&map, 0.25, 0.15).?;
    try std.testing.expectApproxEqAbs(@as(f32, 11.5), middle.values.mtow, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), middle.height[1], 1e-4);
    try std.testing.expectEqual(@as(usize, 2), middle.count);
    try std.testing.expect(blend(&map, 0.35, 0.1) == null);
    try std.testing.expectApproxEqAbs(@as(f32, 12), mtowAt(&map, 0.3, 0.1).?, 1e-4);
}
