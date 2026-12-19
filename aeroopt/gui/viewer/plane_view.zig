//! O avião selecionado em 3D: o candidato é montado de novo (`evaluate.assemble`) fora do laço da tela, as peças saem
//! do esqueleto do AeroDrive (`aircraft_model.skeleton`, as mesmas cores do aerosim e do simulador) e a tela só
//! desenha os triângulos na vista 3D comum (`ui.view3d`): arrastar gira, a roda aproxima.
const std = @import("std");
const rl = @import("raylib");
const ui_kit = @import("ui");
const aircraft_model = @import("aircraft_model");
const evaluate = @import("../../evaluate/evaluate.zig");
const run_mod = @import("../../run/run.zig");

const view3d = ui_kit.view3d;
const widgets = ui_kit.widgets;
const theme = ui_kit.theme;
const jobs = ui_kit.jobs;
const skeleton = aircraft_model.skeleton;

const Triangle = struct { a: view3d.Body, b: view3d.Body, c: view3d.Body, color: rl.Color };

/// o avião montado e as peças dele (a memória é da montagem)
pub const Built = struct {
    designed: evaluate.Designed,
    arena: std.heap.ArenaAllocator,
    triangles: []Triangle = &.{},
    low: view3d.Body = .{ -0.5, -0.5, -0.1 },
    high: view3d.Body = .{ 0.5, 0.5, 0.1 },

    /// libera tudo
    pub fn deinit(built: *Built) void {
        built.arena.deinit();
        built.designed.deinit();
    }
};

pub const PlaneView = struct {
    view: view3d.View = .{},
    job: jobs.Job = .{},
    built: ?*Built = null, // o que a tela desenha
    pending: ?*Built = null, // o que a conta acabou de montar
    shown: ?usize = null, // a avaliação mostrada
    wanted: ?usize = null, // a avaliação pedida (enquanto monta)
    failed: bool = false,

    /// pede o avião da avaliação `index` (monta numa thread; o anterior fica na tela até o novo chegar)
    pub fn show(plane_view: *PlaneView, run: *const run_mod.Run, index: usize) void {
        if (plane_view.wanted == index or plane_view.job.running()) return;
        plane_view.wanted = index;
        plane_view.failed = false;
        _ = plane_view.job.start(work, .{ plane_view, run, index, ui_kit.system.io() });
    }

    fn work(plane_view: *PlaneView, run: *const run_mod.Run, index: usize, io: std.Io) void {
        plane_view.pending = build(run, index, io) catch null;
    }

    /// recolhe a montagem que acabou (chamar a cada quadro)
    pub fn update(plane_view: *PlaneView) void {
        if (!plane_view.job.finished()) return;
        if (plane_view.pending) |fresh| {
            if (plane_view.built) |old| {
                old.deinit();
                std.heap.page_allocator.destroy(old);
            }
            plane_view.built = fresh;
            plane_view.pending = null;
            plane_view.shown = plane_view.wanted;
        } else plane_view.failed = true;
    }

    /// verdadeiro enquanto monta
    pub fn busy(plane_view: *const PlaneView) bool {
        return plane_view.job.running();
    }

    /// o avião montado agora (nulo: nenhum)
    pub fn current(plane_view: *const PlaneView) ?*const Built {
        return plane_view.built;
    }

    /// desenha a vista no cartão `rect`
    pub fn draw(plane_view: *PlaneView, ui: *widgets.Ui, rect: rl.Rectangle, title: [:0]const u8) void {
        const inner = widgets.card(ui, rect, title);
        const built = plane_view.built orelse {
            const note: [:0]const u8 = if (plane_view.busy()) "montando o avião..." else if (plane_view.failed) "o avião não se montou" else "clique num avião da tabela ou do mapa";
            theme.text(ui.fonts.regular, note, inner.x + 8, inner.y + 10, 14, theme.colors.muted);
            return;
        };
        plane_view.view.handleInput(ui, inner);
        const center: view3d.Body = .{ (built.low[0] + built.high[0]) / 2, (built.low[1] + built.high[1]) / 2, (built.low[2] + built.high[2]) / 2 };
        var size: f64 = 0.2;
        for (0..3) |k| size = @max(size, built.high[k] - built.low[k]);
        // a textura do 3D não pode herdar o recorte da página rolada: senão só a parte dela que cai dentro do
        // recorte (em coordenadas da tela) é desenhada, e o avião aparece cortado
        const clips = ui.suspendClips();
        if (plane_view.view.begin(inner, center, 1.6 * size)) {
            for (built.triangles) |triangle| view3d.triangle(triangle.a, triangle.b, triangle.c, triangle.color);
            plane_view.view.end();
        }
        ui.resumeClips(clips);
        plane_view.view.blit(ui, inner);
        if (plane_view.busy()) theme.text(ui.fonts.regular, "montando o avião...", inner.x + 8, inner.y + 6, 13, theme.colors.muted);
    }
};

/// monta o candidato `index` e as peças dele
fn build(run: *const run_mod.Run, index: usize, io: std.Io) !*Built {
    var listed: [run_mod.max_genes]evaluate.Assignment = undefined;
    var designed = try evaluate.assemble(run.items, std.heap.page_allocator, io, run.base, run_mod.assignments(run, index, &listed));
    errdefer designed.deinit();
    const assembled = designed.plane orelse return error.NotAssembled;
    const built = try std.heap.page_allocator.create(Built);
    errdefer std.heap.page_allocator.destroy(built);
    built.* = .{ .designed = designed, .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator) };
    errdefer built.arena.deinit();
    const memory = built.arena.allocator();
    var diagnosis: aircraft_model.aircraft.Diag = .{};
    var pieces = try skeleton.build(memory, &assembled.plane, &diagnosis);
    defer pieces.deinit();
    var triangles: std.ArrayList(Triangle) = .empty;
    var low: view3d.Body = .{ std.math.inf(f64), std.math.inf(f64), std.math.inf(f64) };
    var high: view3d.Body = .{ -std.math.inf(f64), -std.math.inf(f64), -std.math.inf(f64) };
    for (pieces.pieces) |piece| {
        const rgba = skeleton.rgba(piece.color);
        const color: rl.Color = .{ .r = @intFromFloat(rgba[0] * 255), .g = @intFromFloat(rgba[1] * 255), .b = @intFromFloat(rgba[2] * 255), .a = @intFromFloat(rgba[3] * 255) };
        for (piece.mesh.f) |face| {
            const a = piece.mesh.v[face[0]];
            const b = piece.mesh.v[face[1]];
            const c = piece.mesh.v[face[2]];
            try triangles.append(memory, .{ .a = a, .b = b, .c = c, .color = view3d.shaded(a, b, c, color) });
        }
        for (piece.mesh.v) |vertex| for (0..3) |k| {
            low[k] = @min(low[k], vertex[k]);
            high[k] = @max(high[k], vertex[k]);
        };
    }
    built.triangles = triangles.items;
    if (triangles.items.len > 0) {
        built.low = low;
        built.high = high;
    }
    return built;
}
