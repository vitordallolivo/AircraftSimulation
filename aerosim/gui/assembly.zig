//! O avião da Montagem: lê o `.json` pela capacidade "aircraft" do núcleo (`core/src/aircraft`, a mesma que o simulador
//! usa), completa os perfis que o arquivo só aponta (um `.dat` em `airfoil.path`, como a GUI em Python faz em
//! `Airfoil.outline`) e monta as peças pelo esqueleto do AeroDrive: superfícies pelo perfil, comandos,
//! dispositivos, fuselagem, tubos, motores e hélices, tanques e líquido, carga, lastro e trem, nas cores da GUI.
//! Cada triângulo já sai com a cor e a sombra da vista 3D; a tela só desenha.
const std = @import("std");
const rl = @import("raylib");
const aircraft_model = @import("aircraft_model");
const view3d = @import("ui").view3d;
const aircraft_mesh = @import("ui").aircraft_mesh;
const undo = @import("ui").undo;
const jobs = @import("ui").jobs;
const design = @import("design");
const data_sources = @import("document");
const organizer = @import("organizer");

const model = aircraft_model.aircraft;
const skeleton = aircraft_model.skeleton;

/// as peças do avião na vista 3D (a mesma de `gui/aircraft_mesh.zig`)
pub const Triangle = aircraft_mesh.Triangle;
pub const Mesh = aircraft_mesh.Mesh;
pub const buildMesh = aircraft_mesh.buildMesh;

/// o avião aberto: o que o arquivo diz e as peças dele
pub const Assembly = struct {
    loaded: model.Loaded,
    mesh: Mesh,
    name: [:0]const u8,
    source: []const u8, // o texto do arquivo: como foi lido ou, depois de uma edição, o que "Salvar" grava
    path: []const u8,
    document_arena: *std.heap.ArenaAllocator, // a árvore do arquivo, que a edição muda (guarda o que o modelo não lê); fora
    // da struct, porque as listas da árvore guardam o ponteiro do alocador e a `Assembly` muda de lugar
    document: std.json.Value,
    original: []const u8, // o texto do arquivo como foi aberto ("Restaurar" volta a ele)
    history: undo.History = .{}, // os textos de antes de cada mudança (o Ctrl+Z da Montagem)
    variant: bool = false, // uma variante (as mudanças ficam nela); falso: o avião montado, que a primeira mudança não toca
    shared_dirty: bool = false, // a sala gravou folhas na árvore: falta ler o avião de novo (`Screen.refreshShared`)
    box: ?BoxView = null, // a caixa de transporte, montada na primeira vez que a vista "Caixa" abre
    box_run: ?*BoxRun = null, // a arrumação rodando fora da tela

    /// a caixa de transporte deste avião (arrumada uma vez, fora da tela; uma edição refaz). Null enquanto arruma
    pub fn boxView(assembly: *Assembly, gpa: std.mem.Allocator, io: std.Io) ?*const BoxView {
        if (assembly.box) |*shown| return shown;
        if (assembly.box_run) |run| {
            if (!run.finished()) return null;
            assembly.box = run.result;
            run.release();
            assembly.box_run = null;
            return if (assembly.box) |*shown| shown else null;
        }
        const run = BoxRun.start(gpa, io, assembly.path, assembly.source) catch return null;
        assembly.box_run = run;
        return assembly.boxView(gpa, io);
    }

    /// verdadeiro enquanto a caixa está sendo arrumada
    pub fn boxPending(assembly: *const Assembly) bool {
        return assembly.box_run != null;
    }

    /// joga fora a caixa (e a arrumação que roda, que acaba sozinha e se libera)
    fn dropBox(assembly: *Assembly) void {
        if (assembly.box) |*shown| shown.deinit();
        assembly.box = null;
        if (assembly.box_run) |run| run.abandon();
        assembly.box_run = null;
    }

    /// libera tudo
    pub fn deinit(assembly: *Assembly) void {
        assembly.dropBox();
        assembly.history.clear();
        assembly.mesh.deinit();
        assembly.loaded.deinit();
        const gpa = assembly.document_arena.child_allocator;
        assembly.document_arena.deinit();
        gpa.destroy(assembly.document_arena);
    }

    /// lê de novo o avião do texto `bytes` (a árvore editada) e refaz as peças; se o texto não vale, fica o avião
    /// anterior e o motivo vai em `diagnosis`
    pub fn reload(assembly: *Assembly, gpa: std.mem.Allocator, io: std.Io, bytes: []const u8, diagnosis: *Diagnosis) !void {
        var loaded = try model.parse(gpa, bytes, diagnosis);
        errdefer loaded.deinit();
        const allocator = loaded.arena.allocator();
        try fillAirfoilFiles(allocator, io, assembly.path, bytes, &loaded.ac);
        var mesh = try buildMesh(gpa, &loaded.ac, diagnosis);
        errdefer mesh.deinit();
        const name = try allocator.dupeZ(u8, loaded.ac.name);
        const source = try allocator.dupe(u8, bytes);
        const path = try allocator.dupe(u8, assembly.path);
        assembly.mesh.deinit();
        assembly.dropBox();
        assembly.loaded.deinit();
        assembly.loaded = loaded;
        assembly.mesh = mesh;
        assembly.name = name;
        assembly.source = source;
        assembly.path = path;
    }
};

/// o centro de massa do avião montado, sem e com o que vai a bordo
pub const Balance = struct {
    empty_mass: f64,
    empty_cg: [3]f64, // a massa seca do AeroDrive: base, itens, lastro e, se o arquivo pede, motores e estrutura
    mass: f64,
    cg: [3]f64, // com o líquido dos tanques e a carga (sem eles, igual ao vazio)
};

/// o CG pela soma das massas de `params.dryMass` (a mesma do AeroDrive e do núcleo), mais o líquido de cada tanque
/// (densidade × volume, parado no ponto do tanque, como o núcleo o põe em `mass.initTanks`) e a carga, como massas
/// pontuais. É a "massa total" e o "CG" da Montagem em Python (`info_html`)
pub fn balance(ac: *const model.Aircraft) Balance {
    const dry = aircraft_model.params.dryMass(ac);
    const loaded = design.balance.fullCg(ac, true);
    return .{ .empty_mass = dry.m, .empty_cg = dry.cg, .mass = loaded.mass, .cg = loaded.cg };
}

pub const max_file_bytes = 1 << 24;

/// a mensagem do último erro (o nome do componente com problema, como o AeroDrive dá)
pub const Diagnosis = model.Diag;

/// lê o avião em `path` com os perfis que o arquivo só aponta (as análises em Zig usam este, sem as malhas)
pub fn loadAircraft(gpa: std.mem.Allocator, io: std.Io, path: []const u8, diagnosis: *Diagnosis) !model.Loaded {
    const bytes = try readAircraftText(gpa, io, path, diagnosis);
    defer gpa.free(bytes);
    return loadAircraftText(gpa, io, path, bytes, diagnosis);
}

/// lê o avião do texto `bytes` (o da Montagem, com as edições), com os perfis que ele só aponta achados a partir de
/// `path`, o arquivo de onde ele veio
pub fn loadAircraftText(gpa: std.mem.Allocator, io: std.Io, path: []const u8, bytes: []const u8, diagnosis: *Diagnosis) !model.Loaded {
    var loaded = try model.parse(gpa, bytes, diagnosis);
    errdefer loaded.deinit();
    try fillAirfoilFiles(loaded.arena.allocator(), io, path, bytes, &loaded.ac);
    return loaded;
}

/// o texto `.json` do avião em `path` (memória de `gpa`): o `.json` como está; o `.aero` aberto (o avião de dentro,
/// em JSON); o `.cfg`, o `.ini` e a planilha `.xlsx` antigos convertidos para o `.json` (`data/sources.zig`)
pub fn readAircraftText(gpa: std.mem.Allocator, io: std.Io, path: []const u8, diagnosis: *Diagnosis) ![]u8 {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_file_bytes)) catch |err| {
        diagnosis.set("não consegui abrir '{s}' ({s})", .{ path, @errorName(err) });
        return err;
    };
    const format = data_sources.Format.fromPath(path);
    if (format == .json) return bytes;
    defer gpa.free(bytes);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    if (format == .aero or aircraft_model.aero_file.looksLike(bytes) and format != .xlsx) {
        const document = try aircraft_model.aero_file.readDocument(arena.allocator(), bytes, diagnosis);
        return gpa.dupe(u8, document.json);
    }
    const text = data_sources.aircraftJson(arena.allocator(), path, bytes) catch |err| {
        diagnosis.set("não consegui ler '{s}' como avião ({s})", .{ std.fs.path.basename(path), @errorName(err) });
        return err;
    };
    return gpa.dupe(u8, text);
}

/// lê o avião em `path` e monta as peças
pub fn load(gpa: std.mem.Allocator, io: std.Io, path: []const u8, diagnosis: *Diagnosis) !Assembly {
    const bytes = try readAircraftText(gpa, io, path, diagnosis);
    defer gpa.free(bytes);
    return fromBytes(gpa, io, path, bytes, diagnosis);
}

/// monta o avião do texto `bytes` (de um arquivo em `path`, de onde se acham os perfis): a variante nova sai assim,
/// do texto do avião atual
pub fn fromBytes(gpa: std.mem.Allocator, io: std.Io, path: []const u8, bytes: []const u8, diagnosis: *Diagnosis) !Assembly {
    var loaded = try model.parse(gpa, bytes, diagnosis);
    errdefer loaded.deinit();
    const allocator = loaded.arena.allocator();
    try fillAirfoilFiles(allocator, io, path, bytes, &loaded.ac);
    var mesh = try buildMesh(gpa, &loaded.ac, diagnosis);
    errdefer mesh.deinit();
    const document_arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(document_arena);
    document_arena.* = std.heap.ArenaAllocator.init(gpa);
    errdefer document_arena.deinit();
    const document = try std.json.parseFromSliceLeaky(std.json.Value, document_arena.allocator(), bytes, .{});
    const original = try document_arena.allocator().dupe(u8, bytes);
    return .{ .loaded = loaded, .mesh = mesh, .name = try allocator.dupeZ(u8, loaded.ac.name), .source = try allocator.dupe(u8, bytes), .path = try allocator.dupe(u8, path), .document_arena = document_arena, .document = document, .original = original };
}

/// os perfis das superfícies que o arquivo só aponta (`airfoil.path`, sem `coords`): lê o `.dat`. O caminho é
/// relativo à raiz do repositório (como `data/airfoils/s1223.dat`), então procura subindo a partir do `.json`
pub fn fillAirfoilFiles(allocator: std.mem.Allocator, io: std.Io, json_path: []const u8, bytes: []const u8, ac: *model.Aircraft) !void {
    const root = std.json.parseFromSliceLeaky(std.json.Value, allocator, bytes, .{}) catch return;
    if (root != .object) return;
    const node = root.object.get("aeronave") orelse root;
    if (node != .object) return;
    const surfaces_node = node.object.get("surfaces") orelse return;
    if (surfaces_node != .array) return;
    const surfaces = @constCast(ac.surfaces); // a memória é a da leitura (arena), só desta aeronave
    for (surfaces_node.array.items, 0..) |item, i| {
        if (i >= surfaces.len or surfaces[i].airfoil.coords.len > 0 or item != .object) continue;
        const airfoil = item.object.get("airfoil") orelse continue;
        if (airfoil != .object) continue;
        const path_node = airfoil.object.get("path") orelse continue;
        if (path_node != .string or path_node.string.len == 0) continue;
        const text = readNear(allocator, io, json_path, path_node.string) orelse continue;
        surfaces[i].airfoil.coords = parseDat(allocator, text) catch continue;
    }
}

/// lê `relative` tal como está ou a partir de cada pasta acima do `.json` (até a raiz do repositório)
fn readNear(allocator: std.mem.Allocator, io: std.Io, json_path: []const u8, relative: []const u8) ?[]u8 {
    if (std.Io.Dir.cwd().readFileAlloc(io, relative, allocator, .limited(1 << 20))) |text| return text else |_| {}
    var folder: ?[]const u8 = std.fs.path.dirname(json_path);
    var level: usize = 0;
    while (folder) |dir| : (level += 1) {
        if (level > 5) break;
        const candidate = std.fs.path.join(allocator, &.{ dir, relative }) catch return null;
        if (std.Io.Dir.cwd().readFileAlloc(io, candidate, allocator, .limited(1 << 20))) |text| return text else |_| {}
        folder = std.fs.path.dirname(dir);
    }
    return null;
}

/// contorno de um `.dat`: Selig (um contorno contínuo) ou Lednicer (a primeira linha de números é a contagem de
/// pontos das duas metades); igual a `read_dat` de `aerosim/model/airfoil.py`
pub fn parseDat(allocator: std.mem.Allocator, text: []const u8) ![]const [2]f64 {
    var points: std.ArrayList([2]f64) = .empty;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    _ = lines.next(); // o nome
    while (lines.next()) |raw| {
        var fields = std.mem.tokenizeAny(u8, raw, " \t,");
        const first = fields.next() orelse continue;
        const second = fields.next() orelse continue;
        const x = std.fmt.parseFloat(f64, first) catch continue;
        const y = std.fmt.parseFloat(f64, second) catch continue;
        try points.append(allocator, .{ x, y });
    }
    const all = points.items;
    if (all.len > 0 and all[0][0] > 1.5) { // Lednicer
        const upper_count: usize = @intFromFloat(all[0][0]);
        const lower_count: usize = @intFromFloat(all[0][1]);
        if (1 + upper_count + lower_count > all.len or upper_count == 0 or lower_count == 0) return error.InvalidAirfoil;
        const upper = all[1 .. 1 + upper_count];
        const lower = all[1 + upper_count .. 1 + upper_count + lower_count];
        var outline = try allocator.alloc([2]f64, upper_count + lower_count - 1);
        for (upper, 0..) |point, k| outline[upper_count - 1 - k] = point;
        @memcpy(outline[upper_count..], lower[1..]);
        return outline;
    }
    if (all.len < 3) return error.InvalidAirfoil;
    return all;
}

/// o avião de exemplo que a Montagem abre sozinha, procurado a partir da pasta atual e das de cima
pub const example_file = "data/aircraft/Convencional_original.aero";

/// o caminho do avião de exemplo, se ele existir perto da pasta atual
pub fn findExample(allocator: std.mem.Allocator, io: std.Io) ?[]const u8 {
    var prefix: []const u8 = "";
    for (0..4) |_| {
        const candidate = std.mem.concat(allocator, u8, &.{ prefix, example_file }) catch return null;
        if (std.Io.Dir.cwd().access(io, candidate, .{})) |_| return candidate else |_| {}
        prefix = std.mem.concat(allocator, u8, &.{ prefix, "../" }) catch return null;
    }
    return null;
}

test "perfil .dat: Selig e Lednicer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const selig = try parseDat(arena.allocator(), "NACA 0012\n1.0 0.0\n0.5 0.05\n0.0 0.0\n0.5 -0.05\n1.0 0.0\n");
    try std.testing.expectEqual(@as(usize, 5), selig.len);
    try std.testing.expectEqual(@as(f64, 0.05), selig[1][1]);
    // Lednicer: metades do bordo de ataque para trás; vira bordo de fuga -> extradorso -> intradorso
    const lednicer = try parseDat(arena.allocator(), "perfil\n3. 3.\n\n0.0 0.0\n0.5 0.05\n1.0 0.0\n\n0.0 0.0\n0.5 -0.05\n1.0 0.0\n");
    try std.testing.expectEqual(@as(usize, 5), lednicer.len);
    try std.testing.expectEqual(@as(f64, 1.0), lednicer[0][0]);
    try std.testing.expectEqual(@as(f64, 0.0), lednicer[2][0]);
    try std.testing.expectEqual(@as(f64, -0.05), lednicer[3][1]);
}

test "a massa e o CG da Montagem são os do Python: seca, líquido e carga" {
    var diagnosis: Diagnosis = .{};
    var loaded = try loadAircraft(std.testing.allocator, std.testing.io, "../data/aircraft/Convencional_original.aero", &diagnosis);
    defer loaded.deinit();
    const weights = balance(&loaded.ac);
    // a Montagem em Python: massa total 12,390 kg (8,390 seca, 2,000 de líquido, 2,000 de LAPES), CG (0,008; 0; 0,021) m
    try std.testing.expectApproxEqAbs(@as(f64, 8.390), weights.empty_mass, 5e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 12.390), weights.mass, 5e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 0.008), weights.cg[0], 5e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), weights.cg[1], 5e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 0.021), weights.cg[2], 5e-4);
}

test "a análise lê o avião editado na Montagem, sem salvar: o texto da tela vale, não o arquivo" {
    const gpa = std.testing.allocator;
    const path = "../data/aircraft/Convencional_original.aero";
    var diagnosis: Diagnosis = .{};
    var saved = try loadAircraft(gpa, std.testing.io, path, &diagnosis);
    defer saved.deinit();
    // a edição da Montagem: 1 kg a mais na massa base, só no texto da tela
    var edited = saved.ac;
    edited.mass.base_mass += 1;
    const text = try std.json.Stringify.valueAlloc(gpa, edited, .{ .emit_null_optional_fields = false });
    defer gpa.free(text);
    var on_screen = try loadAircraftText(gpa, std.testing.io, path, text, &diagnosis);
    defer on_screen.deinit();
    try std.testing.expectApproxEqAbs(balance(&saved.ac).empty_mass + 1, balance(&on_screen.ac).empty_mass, 1e-9);
    // o arquivo continua o de antes
    var again = try loadAircraft(gpa, std.testing.io, path, &diagnosis);
    defer again.deinit();
    try std.testing.expectApproxEqAbs(balance(&saved.ac).empty_mass, balance(&again.ac).empty_mass, 1e-12);
}

/// a caixa de transporte pronta para o 3D: as peças arrumadas (`organizer.arrange`) em triângulos no referencial do
/// corpo (z para baixo; a caixa vai de z = 0 a z = −altura), as que não couberam ao lado da caixa, as medidas e a linha
/// do que deu
pub const BoxView = struct {
    arena: std.heap.ArenaAllocator,
    triangles: []Triangle,
    owners: []const u16 = &.{}, // de qual peça (de `labels`) é cada triângulo
    container: [3]f64,
    used: [3]f64,
    fits: bool,
    message: [:0]const u8,
    labels: []const BoxLabel = &.{}, // o nome de cada peça, no centro dela
    findings: []const organizer.arrange.Finding = &.{}, // o diagnóstico: a ocupação e o que ficou de fora, com o que fazer
    low: view3d.Body = .{ 0, 0, 0 }, // o que a vista tem que mostrar: a caixa e as peças que ficaram ao lado
    high: view3d.Body = .{ 0, 0, 0 },

    /// libera tudo
    pub fn deinit(view: *BoxView) void {
        view.arena.deinit();
    }
};

/// a arrumação da caixa numa thread própria (leva segundos): com uma cópia do avião, então a tela pode editar, trocar
/// ou fechar o avião enquanto ela roda. Quem pediu e já não quer (`abandon`) não espera: a thread acaba e se libera
pub const BoxRun = struct {
    gpa: std.mem.Allocator,
    loaded: model.Loaded,
    result: ?BoxView = null,
    thread: ?std.Thread = null,
    state: std.atomic.Value(u8) = .init(running),

    const running = 0;
    const done = 1;
    const abandoned = 2;

    /// lê a cópia do avião do texto `source` e começa a arrumar (na hora, sem thread, no print e na web)
    pub fn start(gpa: std.mem.Allocator, io: std.Io, path: []const u8, source: []const u8) !*BoxRun {
        var diagnosis: Diagnosis = .{};
        var loaded = try model.parse(gpa, source, &diagnosis);
        errdefer loaded.deinit();
        try fillAirfoilFiles(loaded.arena.allocator(), io, path, source, &loaded.ac);
        const run = try gpa.create(BoxRun);
        run.* = .{ .gpa = gpa, .loaded = loaded };
        if (jobs.synchronous or !jobs.threads_available) {
            run.work();
            return run;
        }
        run.thread = std.Thread.spawn(.{}, work, .{run}) catch null;
        if (run.thread == null) run.work();
        return run;
    }

    fn work(run: *BoxRun) void {
        run.result = buildBox(run.gpa, &run.loaded.ac) catch null;
        // quem pediu desistiu no meio: ninguém mais vai ler, então a própria thread libera
        if (run.state.swap(done, .acq_rel) == abandoned) run.destroy();
    }

    /// verdadeiro quando a arrumação acabou (a thread já foi recolhida)
    pub fn finished(run: *BoxRun) bool {
        if (run.state.load(.acquire) != done) return false;
        if (run.thread) |thread| thread.join();
        run.thread = null;
        return true;
    }

    /// libera a cópia do avião depois que o resultado foi pego
    pub fn release(run: *BoxRun) void {
        const gpa = run.gpa;
        run.loaded.deinit();
        gpa.destroy(run);
    }

    /// não quer mais o resultado: se já acabou, libera agora; se não, a thread libera quando acabar
    pub fn abandon(run: *BoxRun) void {
        if (run.state.swap(abandoned, .acq_rel) == done) {
            if (run.thread) |thread| thread.join();
            run.destroy();
            return;
        }
        if (run.thread) |thread| thread.detach();
    }

    fn destroy(run: *BoxRun) void {
        if (run.result) |*shown| shown.deinit();
        run.release();
    }
};

/// o nome de uma peça na vista da caixa
/// o nome e o centro de uma peça; `placed`: ela coube na caixa (as outras ficam ao lado)
pub const BoxLabel = struct { name: [:0]const u8, at: view3d.Body, placed: bool = true };

fn boxPoint(point: [3]f64) view3d.Body {
    return .{ point[0], point[1], -point[2] };
}

/// arruma o avião na caixa e vira os triângulos das peças para a vista
pub fn buildBox(gpa: std.mem.Allocator, ac: *const model.Aircraft) !BoxView {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const memory = arena.allocator();
    var diagnosis: model.Diag = .{};
    var report: organizer.arrange.Report = .{};
    var arrangement = organizer.arrange.attempt(gpa, ac, &diagnosis, &report) catch |err| {
        defer if (report.group) |name| gpa.free(name);
        const message: [:0]const u8 = switch (err) {
            error.ItemTooBig => try std.fmt.allocPrintSentinel(memory, "Não cabe: {s} é maior que a caixa", .{report.group orelse "uma peça"}, 0),
            error.VolumeTooBig => "Não cabe: as peças passam do volume da caixa",
            else => try std.fmt.allocPrintSentinel(memory, "Não deu para arrumar ({s})", .{@errorName(err)}, 0),
        };
        const found = try memory.alloc(organizer.arrange.Finding, 1);
        found[0] = try organizer.arrange.proofFinding(memory, err, report.group, ac.transport);
        return .{ .arena = arena, .triangles = &.{}, .container = .{ ac.transport.length, ac.transport.width, ac.transport.height }, .used = .{ 0, 0, 0 }, .fits = false, .message = message, .findings = found };
    };
    defer arrangement.deinit();
    var triangles: std.ArrayList(Triangle) = .empty;
    var owners: std.ArrayList(u16) = .empty;
    var labels: std.ArrayList(BoxLabel) = .empty;
    var low: view3d.Body = .{ 0, 0, -arrangement.container[2] };
    var high: view3d.Body = .{ arrangement.container[0], arrangement.container[1], 0 };
    // as que não couberam ficam deitadas ao lado da caixa, uma depois da outra
    var aside: f64 = arrangement.container[1] + 0.05;
    for (arrangement.groups, 0..) |group, index| {
        const placement = arrangement.placements[index] orelse blk: {
            const bounds = organizer.packing.rotatedBounds(group.item, 0);
            const spot: organizer.packing.Placement = .{ .rotation = 0, .position = .{ 0, aside, 0 } };
            aside += bounds.size[1] + 0.03;
            break :blk spot;
        };
        var piece_low: view3d.Body = @splat(std.math.inf(f64));
        var piece_high: view3d.Body = @splat(-std.math.inf(f64));
        for (group.members) |member| for (arrangement.pieces[member].triangles) |triangle| {
            var points: [3]view3d.Body = undefined;
            for (triangle.points, &points) |point, *out| {
                out.* = boxPoint(group.placedPoint(placement, point));
                for (0..3) |i| {
                    piece_low[i] = @min(piece_low[i], out.*[i]);
                    piece_high[i] = @max(piece_high[i], out.*[i]);
                }
            }
            const rgba = skeleton.painted(triangle.color, triangle.tint);
            const color: rl.Color = .{ .r = @intFromFloat(rgba[0] * 255), .g = @intFromFloat(rgba[1] * 255), .b = @intFromFloat(rgba[2] * 255), .a = 255 };
            try triangles.append(memory, .{ .a = points[0], .b = points[1], .c = points[2], .color = view3d.shaded(points[0], points[1], points[2], color) });
            try owners.append(memory, @intCast(labels.items.len));
        };
        if (!(piece_low[0] <= piece_high[0])) continue;
        for (0..3) |i| {
            low[i] = @min(low[i], piece_low[i]);
            high[i] = @max(high[i], piece_high[i]);
        }
        try labels.append(memory, .{ .name = try memory.dupeZ(u8, group.name), .at = .{ 0.5 * (piece_low[0] + piece_high[0]), 0.5 * (piece_low[1] + piece_high[1]), 0.5 * (piece_low[2] + piece_high[2]) }, .placed = arrangement.placements[index] != null });
    }
    const fits = arrangement.unplaced.len == 0;
    const message: [:0]const u8 = if (fits) blk: {
        const box_volume = arrangement.container[0] * arrangement.container[1] * arrangement.container[2];
        break :blk try std.fmt.allocPrintSentinel(memory, "Caixa {d:.0} × {d:.0} × {d:.0} mm ({d:.1} L), peças {d:.1} L", .{ 1000 * arrangement.container[0], 1000 * arrangement.container[1], 1000 * arrangement.container[2], 1000 * box_volume, 1000 * arrangement.piecesVolume() }, 0);
    } else blk: {
        var names: std.ArrayList(u8) = .empty;
        for (arrangement.unplaced, 0..) |index, k| {
            if (k > 0) try names.appendSlice(memory, ", ");
            try names.appendSlice(memory, arrangement.groups[index].name);
        }
        break :blk try std.fmt.allocPrintSentinel(memory, "Não cabe: {s}", .{names.items}, 0);
    };
    const found = try organizer.arrange.findings(memory, &arrangement);
    return .{ .arena = arena, .triangles = triangles.items, .owners = owners.items, .container = arrangement.container, .used = arrangement.used, .fits = fits, .message = message, .labels = labels.items, .low = low, .high = high, .findings = found };
}
