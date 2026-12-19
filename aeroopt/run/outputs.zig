//! O que sai de uma rodada, gravado sozinho na pasta dela (`<pasta das rodadas>/<problema>_<data>/`; a pasta das
//! rodadas é a que a pessoa escolhe ao abrir o aeroopt, ou a padrão de `defaultRoot`):
//!
//! - `otimizacao_<problema>_<data>.csv`: cada avião avaliado pela busca (as variáveis, as massas, as entradas e os
//!   fatores da nota, a nota e por que não fecha), regravado durante a rodada e no fim;
//! - `tentativas_<problema>_<data>.csv`: todos os aviões que as etapas (Voa, Superfícies) e as partes otimizadas
//!   tentaram dentro de cada avião da busca, linha a linha enquanto a rodada anda (o avião da busca fica só com o
//!   melhor deles);
//! - `sensibilidade_<problema>_aviao<N>_<método>_<data>.csv`: uma linha por variável, cada vez que a sensibilidade
//!   termina. Os prefixos diferentes deixam separar os dois mesmo fora da pasta;
//! - o projeto da sprint com o avião escolhido (os valores dele nos rascunhos das etapas, a asa e o conjunto já
//!   guardados), que o aerosim abre com todas as análises.
const std = @import("std");
const evaluate = @import("../evaluate/evaluate.zig");
const run_mod = @import("run.zig");
const sensitivity = @import("sensitivity.zig");

/// escreve o CSV das `count` primeiras avaliações da rodada
pub fn writeCsv(writer: *std.Io.Writer, run: *const run_mod.Run, count: usize) !void {
    const scoring = &run.scoring;
    try writer.writeAll("nº,geração");
    for (run.genes[0..run.gene_count]) |gene| {
        try writer.writeByte(',');
        var name: [96]u8 = undefined;
        try csvText(writer, if (gene.unit.len > 0) std.fmt.bufPrint(&name, "{s} ({s})", .{ gene.label, gene.unit }) catch gene.label else gene.label);
    }
    try writer.writeAll(",MTOW (kg),PV (kg),carga paga (kg),envergadura (m),baterias (kg)");
    for (scoring.slot_names, 0..) |name, k| if (shownSlot(scoring, k)) {
        try writer.writeByte(',');
        try csvText(writer, name);
    };
    try writer.writeAll(",nota,nota com penalidade,fecha,motivo\n");
    var value_text: [64]u8 = undefined;
    for (0..count) |i| {
        try writer.print("{d},{d}", .{ i + 1, run.generation_of[i] + 1 });
        for (0..run.gene_count) |j| {
            try writer.writeByte(',');
            if (run.genes[j].kind == .list) try csvText(writer, run.valueText(&value_text, i, j)) else try writer.print("{d}", .{run.values[i][j]});
        }
        for ([_]f64{ run.mtow[i], run.empty[i], run.mtow[i] - run.empty[i], run.span[i], run.battery[i] }) |value| try number(writer, value);
        for (0..scoring.slot_names.len) |k| if (shownSlot(scoring, k)) try number(writer, run.slots[i][k]);
        try number(writer, run.nota[i]);
        try number(writer, run.score[i]);
        try writer.writeAll(if (run.ok[i]) ",sim," else ",não,");
        try csvText(writer, run.reason(i));
        try writer.writeByte('\n');
    }
}

/// a pasta padrão das rodadas: `<Documentos>/AircraftSimulation/rodadas_aeroopt` (`Documents` ou `Documentos` na
/// pasta pessoal; sem nenhuma das duas, a própria pasta pessoal). `home` é a pasta pessoal; vazia: a pasta atual
pub fn defaultRoot(io: std.Io, buffer: []u8, home: []const u8) []const u8 {
    if (home.len == 0) return "rodadas_aeroopt";
    var probe: [std.fs.max_path_bytes]u8 = undefined;
    for ([_][]const u8{ "Documents", "Documentos" }) |documents| {
        const folder = std.fmt.bufPrint(&probe, "{s}{c}{s}", .{ home, std.fs.path.sep, documents }) catch continue;
        std.Io.Dir.cwd().access(io, folder, .{}) catch continue;
        return std.fmt.bufPrint(buffer, "{s}{c}AircraftSimulation{c}rodadas_aeroopt", .{ folder, std.fs.path.sep, std.fs.path.sep }) catch "rodadas_aeroopt";
    }
    return std.fmt.bufPrint(buffer, "{s}{c}AircraftSimulation{c}rodadas_aeroopt", .{ home, std.fs.path.sep, std.fs.path.sep }) catch "rodadas_aeroopt";
}

/// a pasta da rodada e o carimbo da data nos nomes
pub const RunFolder = struct {
    path: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    name: [96]u8 = undefined, // o nome do problema, só com letras, números, - e _
    name_len: usize = 0,
    stamp: [20]u8 = undefined, // AAAA-MM-DD_HHMMSS
    stamp_len: usize = 0,

    /// a pasta (vazia: nenhuma rodada ainda)
    pub fn folder(run_folder: *const RunFolder) []const u8 {
        return run_folder.path[0..run_folder.path_len];
    }

    /// cria a pasta da rodada do problema `problem_name` dentro de `root` (a pasta das rodadas), com a hora de agora
    pub fn begin(run_folder: *RunFolder, io: std.Io, root: []const u8, problem_name: []const u8) !void {
        const nanoseconds = std.Io.Clock.real.now(io).nanoseconds;
        const epoch: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(@divFloor(nanoseconds, std.time.ns_per_s), 0)) };
        const year_day = epoch.getEpochDay().calculateYearDay();
        const month_day = year_day.calculateMonthDay();
        const day = epoch.getDaySeconds();
        run_folder.stamp_len = (try std.fmt.bufPrint(&run_folder.stamp, "{d}-{d:0>2}-{d:0>2}_{d:0>2}{d:0>2}{d:0>2}", .{ year_day.year, month_day.month.numeric(), month_day.day_index + 1, day.getHoursIntoDay(), day.getMinutesIntoHour(), day.getSecondsIntoMinute() })).len;
        run_folder.name_len = 0;
        for (if (problem_name.len > 0) problem_name else "rodada") |byte| {
            if (run_folder.name_len == 60) break;
            const ascii = std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_';
            run_folder.name[run_folder.name_len] = if (ascii) byte else '_';
            run_folder.name_len += 1;
        }
        run_folder.path_len = (try std.fmt.bufPrint(&run_folder.path, "{s}/{s}_{s}", .{ if (root.len > 0) root else "rodadas_aeroopt", run_folder.name[0..run_folder.name_len], run_folder.stamp[0..run_folder.stamp_len] })).len;
        try std.Io.Dir.cwd().createDirPath(io, run_folder.folder());
    }

    /// o caminho de um arquivo da rodada: `<pasta>/<prefixo>_<problema>[_<meio>]_<data>.csv`
    pub fn file(run_folder: *const RunFolder, buffer: []u8, prefix: []const u8, middle: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "{s}/{s}_{s}{s}{s}_{s}.csv", .{ run_folder.folder(), prefix, run_folder.name[0..run_folder.name_len], if (middle.len > 0) "_" else "", middle, run_folder.stamp[0..run_folder.stamp_len] });
    }
};

/// os aviões tentados dentro das etapas e das partes (`tentativas_*.csv`): as threads da rodada escrevem as linhas
/// aqui (`sink`), e a tela as passa para o arquivo a cada quadro (`flush`)
pub const TrialsLog = struct {
    lock: std.atomic.Mutex = .unlocked,
    pending: std.ArrayList(u8) = .empty, // as linhas que ainda não foram para o arquivo
    file: ?std.Io.File = null,
    count: usize = 0, // quantas linhas já houve
    path: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,

    /// cria o arquivo na pasta da rodada, com o cabeçalho (as colunas dos genes de `run`)
    pub fn begin(log: *TrialsLog, io: std.Io, run_folder: *const RunFolder, run: *const run_mod.Run) !void {
        log.end(io);
        log.count = 0;
        log.pending.clearRetainingCapacity();
        log.path_len = (try run_folder.file(&log.path, "tentativas", "")).len;
        const file = try std.Io.Dir.cwd().createFile(io, log.path[0..log.path_len], .{});
        log.file = file;
        var header: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
        defer header.deinit();
        const writer = &header.writer;
        try writer.writeAll("tentativa,avião da busca,etapa");
        for (run.genes[0..run.gene_count]) |gene| {
            try writer.writeByte(',');
            var name: [96]u8 = undefined;
            try csvText(writer, if (gene.unit.len > 0) std.fmt.bufPrint(&name, "{s} ({s})", .{ gene.label, gene.unit }) catch gene.label else gene.label);
        }
        try writer.writeAll(",MTOW (kg),PV (kg),nota,nota com penalidade,fecha,motivo\n");
        try file.writeStreamingAll(io, header.written());
    }

    /// o arquivo (vazio: nenhum)
    pub fn filePath(log: *const TrialsLog) []const u8 {
        return log.path[0..log.path_len];
    }

    /// o que a rodada chama a cada avião tentado
    pub fn sink(log: *TrialsLog) run_mod.TrialSink {
        return .{ .context = log, .record = record };
    }

    fn record(context: *anyopaque, run: *const run_mod.Run, trial: run_mod.Trial) void {
        const log: *TrialsLog = @ptrCast(@alignCast(context));
        var line: [8192]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&line);
        writeTrial(&writer, run, trial) catch return;
        while (!log.lock.tryLock()) std.atomic.spinLoopHint();
        defer log.lock.unlock();
        log.count += 1;
        log.pending.print(std.heap.page_allocator, "{d},", .{log.count}) catch return;
        log.pending.appendSlice(std.heap.page_allocator, writer.buffered()) catch {};
    }

    /// passa as linhas novas para o arquivo (da thread da tela)
    pub fn flush(log: *TrialsLog, io: std.Io) void {
        const file = log.file orelse return;
        while (!log.lock.tryLock()) std.atomic.spinLoopHint();
        var taken = log.pending;
        log.pending = .empty;
        log.lock.unlock();
        defer taken.deinit(std.heap.page_allocator);
        if (taken.items.len > 0) file.writeStreamingAll(io, taken.items) catch {};
    }

    /// passa o resto e fecha o arquivo
    pub fn end(log: *TrialsLog, io: std.Io) void {
        log.flush(io);
        if (log.file) |file| file.close(io);
        log.file = null;
    }
};

/// uma linha de `tentativas_*.csv`, sem o número da tentativa (o `TrialsLog` põe)
fn writeTrial(writer: *std.Io.Writer, run: *const run_mod.Run, trial: run_mod.Trial) !void {
    try writer.print("{d},", .{trial.candidate + 1});
    try csvText(writer, trial.stage.label());
    for (run.genes[0..run.gene_count], trial.values[0..run.gene_count]) |gene, value| {
        try writer.writeByte(',');
        if (std.math.isNan(value)) continue;
        if (gene.kind == .list and gene.options.len > 0)
            try csvText(writer, gene.options[@min(@as(usize, @intFromFloat(@max(value, 0))), gene.options.len - 1)])
        else
            try writer.print("{d}", .{value});
    }
    for ([_]f64{ trial.mtow, trial.empty, trial.nota, trial.score }) |value| try number(writer, value);
    try writer.writeAll(if (trial.ok) ",sim," else ",não,");
    try csvText(writer, trial.why);
    try writer.writeByte('\n');
}

fn writeFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

/// um texto numa célula do CSV: entre aspas (com as aspas dobradas) quando tem vírgula, aspas ou quebra de linha
fn csvText(writer: *std.Io.Writer, text: []const u8) !void {
    if (std.mem.indexOfAny(u8, text, ",\"\n\r") == null) return writer.writeAll(text);
    try writer.writeByte('"');
    for (text) |byte| {
        if (byte == '"') try writer.writeByte('"');
        try writer.writeByte(byte);
    }
    try writer.writeByte('"');
}

/// grava o CSV da rodada na pasta dela; devolve o caminho (em `buffer`)
pub fn saveRunCsv(io: std.Io, run_folder: *const RunFolder, buffer: []u8, run: *const run_mod.Run, count: usize) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
    defer out.deinit();
    try writeCsv(&out.writer, run, count);
    const path = try run_folder.file(buffer, "otimizacao", "");
    try writeFile(io, path, out.written());
    return path;
}

/// escreve o CSV da sensibilidade: uma linha por variável
pub fn writeSensitivityCsv(writer: *std.Io.Writer, run: *const run_mod.Run, result: *const sensitivity.Result) !void {
    try writer.writeAll("avião,método,nota do avião,voo válido,variável,unidade,valor,dN/dx,d2N/dx2,mu*,sigma,x em -h,nota em -h,x em +h,nota em +h,fecha em -h,fecha em +h,motivo,tolerância,dN com -tolerância,dN com +tolerância,elasticidade,pontos perto,pontos novos,dispersão da nota\n");
    for (result.rows[0..result.row_count]) |*row| {
        const gene = run.genes[row.gene];
        try writer.print("{d},", .{result.index + 1});
        try csvText(writer, result.method.label());
        try number(writer, result.base_nota);
        try writer.writeAll(if (result.base_ok) ",sim," else ",não,");
        try csvText(writer, gene.label);
        try writer.writeByte(',');
        try csvText(writer, gene.unit);
        for ([_]f64{ row.x0, row.slope, row.curvature, row.mustar, row.sigma, row.x_minus, row.minus, row.x_plus, row.plus }) |value| try number(writer, value);
        try writer.writeAll(if (row.blocked[0]) ",não" else ",sim");
        try writer.writeAll(if (row.blocked[1]) ",não," else ",sim,");
        try csvText(writer, row.why());
        for ([_]f64{ row.tol_delta, row.tol_minus, row.tol_plus, row.elasticity }) |value| try number(writer, value);
        try writer.print(",{d},{d}", .{ row.near, row.fresh });
        try number(writer, result.sigma);
        try writer.writeByte('\n');
    }
}

/// grava o CSV da sensibilidade na pasta da rodada; devolve o caminho (em `buffer`)
pub fn saveSensitivityCsv(io: std.Io, run_folder: *const RunFolder, buffer: []u8, run: *const run_mod.Run, result: *const sensitivity.Result) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
    defer out.deinit();
    try writeSensitivityCsv(&out.writer, run, result);
    var middle: [48]u8 = undefined;
    const method: []const u8 = switch (result.method) {
        .local => "modelo-local",
        .eixos => "um-por-vez",
        .morris => "morris",
    };
    const path = try run_folder.file(buffer, "sensibilidade", try std.fmt.bufPrint(&middle, "aviao{d}_{s}", .{ result.index + 1, method }));
    try writeFile(io, path, out.written());
    return path;
}

/// as vagas da nota que vão para o CSV: as entradas e os fatores (as contas do meio e a validade, não)
fn shownSlot(scoring: anytype, k: usize) bool {
    if (k == scoring.score_slot) return false;
    if (k < scoring.inputs.len) return true;
    for (scoring.terms) |slot| if (slot == k) return true;
    return false;
}

fn number(writer: *std.Io.Writer, value: f64) !void {
    try writer.writeByte(',');
    if (std.math.isFinite(value)) try writer.print("{d}", .{value});
}

/// grava o projeto da sprint com o avião `index` na pasta `folder` (o `sprint.json` e um arquivo por asa) e devolve
/// o caminho do `sprint.json` (em `memory`)
pub fn saveProject(memory: std.mem.Allocator, io: std.Io, run: *const run_mod.Run, index: usize, folder: []const u8) ![]const u8 {
    var listed: [run_mod.max_genes]evaluate.Assignment = undefined;
    var designed = try evaluate.assemble(run.items, std.heap.page_allocator, io, run.base, run_mod.assignments(run, index, &listed));
    defer designed.deinit();
    designed.project.folder = folder;
    try designed.project.save(io);
    return std.fs.path.join(memory, &.{ folder, "sprint.json" });
}

test "o CSV de uma rodada curta tem uma linha por avião e as colunas do cabeçalho" {
    const design = @import("design");
    const problem_mod = @import("../problem/problem.zig");
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "wing.area", .lower = 0.5, .upper = 0.9, .free = true },
    };
    // só a montagem e a nota (as etapas de cada avião têm o teste delas)
    var quick = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer quick.deinit();
    const quick_params = try std.json.parseFromSliceLeaky(std.json.Value, quick.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista"}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = quick_params };
    const NoLists = struct {
        pub fn optionsOf(_: @This(), _: std.mem.Allocator, _: []const u8) ![]const []const u8 {
            return &.{};
        }
    };
    const run = try std.testing.allocator.create(run_mod.Run);
    defer std.testing.allocator.destroy(run);
    run.* = .{};
    defer run.arena.deinit();
    try run_mod.prepare(run, io, &problem, project.root, NoLists{});
    run.population = 4;
    run.generations = 1;
    run_mod.execute(run, io);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeCsv(&out.writer, run, 4);
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out.written(), "\n"), '\n');
    const header = lines.next().?;
    try std.testing.expect(std.mem.startsWith(u8, header, "nº,geração,envergadura (m),área da asa (m²),MTOW (kg)"));
    var rows: usize = 0;
    while (lines.next()) |line| : (rows += 1) try std.testing.expect(std.mem.startsWith(u8, line, std.fmt.comptimePrint("{d},1,", .{1})) or rows > 0);
    try std.testing.expectEqual(@as(usize, 4), rows);

    // o projeto com o primeiro avião: abre de novo com a envergadura dele no rascunho da asa
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const folder = "zig-cache-teste-projeto";
    defer std.Io.Dir.cwd().deleteTree(io, folder) catch {};
    const path = try saveProject(arena.allocator(), io, run, 0, folder);
    var reopened = try design.store.open(std.heap.page_allocator, io, path);
    defer reopened.deinit();
    const draft = design.store.child(&reopened.root.object, "wing_draft").?;
    try std.testing.expectApproxEqAbs(run.values[0][0], design.store.number(draft, "span", 0), 1e-9);
}

test "os aviões tentados dentro da etapa Superfícies vão todos para o tentativas_*.csv" {
    const design = @import("design");
    const problem_mod = @import("../problem/problem.zig");
    const io = std.testing.io;
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "wing.area", .lower = 0.5, .upper = 0.9, .free = true },
    };
    var quick = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer quick.deinit();
    const quick_params = try std.json.parseFromSliceLeaky(std.json.Value, quick.allocator(),
        \\{"etapas":{"voa":"desligada","superfícies":"gerações","decolagem":"pista","população":4,"gerações":2}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = quick_params };
    const NoLists = struct {
        pub fn optionsOf(_: @This(), _: std.mem.Allocator, _: []const u8) ![]const []const u8 {
            return &.{};
        }
    };
    const run = try std.testing.allocator.create(run_mod.Run);
    defer std.testing.allocator.destroy(run);
    run.* = .{};
    defer run.arena.deinit();
    try run_mod.prepare(run, io, &problem, project.root, NoLists{});
    run.population = 2;
    run.generations = 1;
    run.workers = 1;

    const root = "zig-cache-teste-tentativas";
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};
    var run_folder: RunFolder = .{};
    try run_folder.begin(io, root, "teste");
    try std.testing.expect(std.mem.startsWith(u8, run_folder.folder(), root ++ "/teste_"));
    var log: TrialsLog = .{};
    try log.begin(io, &run_folder, run);
    run.trials = log.sink();
    run_mod.execute(run, io);
    log.end(io);

    // a etapa tentou mais de um avião por candidato, e cada linha tem as colunas do cabeçalho
    try std.testing.expect(log.count > run.population);
    var buffer: [1 << 20]u8 = undefined;
    const text = try std.Io.Dir.cwd().readFile(io, log.filePath(), &buffer);
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    const header = lines.next().?;
    try std.testing.expect(std.mem.startsWith(u8, header, "tentativa,avião da busca,etapa,envergadura (m),área da asa (m²),MTOW (kg)"));
    var rows: usize = 0;
    while (lines.next()) |line| : (rows += 1) {
        try std.testing.expect(std.mem.indexOf(u8, line, ",Superfícies,") != null);
        if (std.mem.indexOfScalar(u8, line, '"') == null) try std.testing.expectEqual(std.mem.count(u8, header, ","), std.mem.count(u8, line, ","));
    }
    try std.testing.expectEqual(log.count, rows);
}

test "a pasta padrão das rodadas fica nos Documentos, ou na pasta pessoal sem eles" {
    const io = std.testing.io;
    const home = "zig-cache-teste-casa";
    defer std.Io.Dir.cwd().deleteTree(io, home) catch {};
    try std.Io.Dir.cwd().createDirPath(io, home);
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const separator = [_]u8{std.fs.path.sep};
    try std.testing.expectEqualStrings(home ++ separator ++ "AircraftSimulation" ++ separator ++ "rodadas_aeroopt", defaultRoot(io, &buffer, home));
    try std.Io.Dir.cwd().createDirPath(io, home ++ "/Documentos");
    try std.testing.expectEqualStrings(home ++ separator ++ "Documentos" ++ separator ++ "AircraftSimulation" ++ separator ++ "rodadas_aeroopt", defaultRoot(io, &buffer, home));
    try std.testing.expectEqualStrings("rodadas_aeroopt", defaultRoot(io, &buffer, ""));
}
