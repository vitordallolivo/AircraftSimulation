//! A pasta do projeto da equipe: o projeto como um repositório git (braço Projetos), no mesmo formato que a linha de
//! comando `teams_project/aircraftsim_repo.py` grava. O `.aero` é a mesma coisa num arquivo só: `fromAero` abre o `.aero`
//! numa pasta e `toAero` faz o `.aero` da pasta.
//!
//!   aircraftsim.zon            a marca: formato "aircraftsim-projeto", versão, id, nome, dono, programas
//!   .aircraftsim/assinantes    as chaves públicas da equipe (allowed_signers do git)
//!   aerosim/aviao.zon          o avião
//!   aerosim/projeto/<etapa>.zon  uma etapa do `projeto.zon` por arquivo (o merge do git fica por etapa)
//!   aerosim/projeto/ordem.txt  a ordem das etapas (o `.aero` volta igual)
//!   aerosim/<outras partes>    `cargas.zon`, `manifesto.zon`, perfis, polares, entregas...
//!
//! Só lê dados: nenhum caminho com `..`, absoluto ou com `\` entra nem sai.
//!
//!     try project_folder.fromAero(memory, io, bytes_do_aero, "Albatroz", .{ .nome = "Albatroz 2027", ... });
//!     const bytes = try project_folder.toAero(memory, io, "Albatroz", "2026-12-20T12:00:00Z");
const std = @import("std");
const core = @import("aerosim");
const aero_file = @import("aero_file.zig");
const templates = @import("templates.zig");

const zip = core.zip;

/// o arquivo que marca a raiz de um projeto (o "número mágico")
pub const marker_name = "aircraftsim.zon";
/// o `formato` da marca
pub const marker_format = "aircraftsim-projeto";
/// a versão do formato da pasta que este código lê e grava
pub const format_version: u32 = 1;
/// a lista de quem assina as entregas
pub const signers_path = ".aircraftsim/assinantes";
/// a pasta das partes do aerosim (o conteúdo do `.aero`)
pub const aerosim_folder = "aerosim";
/// a pasta das etapas do projeto, dentro de `aerosim/`
pub const stages_folder = "projeto";
/// a ordem das etapas, dentro de `aerosim/projeto/`
pub const stage_order_name = "ordem.txt";
/// o tamanho máximo de um arquivo do projeto
pub const max_file_size = 64 << 20;
/// as pastas de cada programa que a pasta nova já traz
pub const program_folders = [_][]const u8{ "aerosim", "aeroopt", "aerodrive", "gestao" };

/// o que a pasta do projeto pode dar de errado
pub const Error = error{ NotProject, NewerFormat, BadMarker, UnsafePath, NoAircraft };

/// a marca do projeto (`aircraftsim.zon`)
pub const Marker = struct {
    formato: []const u8 = marker_format,
    versao: u32 = format_version,
    id: []const u8 = "",
    nome: []const u8 = "",
    dono: []const u8 = "",
    programas: []const []const u8 = &.{ "aerosim", "aeroopt" },
};

/// um arquivo da pasta: o caminho relativo (com `/`) e o conteúdo
pub const File = struct { path: []const u8, data: []const u8 };

/// uma etapa do projeto: o nome do campo e o valor dele em ZON (sem o recuo do primeiro nível)
pub const Stage = struct { name: []const u8, body: []const u8 };

/// lê e confere a marca
pub fn readMarker(memory: std.mem.Allocator, text: []const u8) (Error || std.mem.Allocator.Error)!Marker {
    @setEvalBranchQuota(100_000);
    const source = try memory.dupeZ(u8, text);
    const marker = std.zon.parse.fromSliceAlloc(Marker, memory, source, null, .{ .ignore_unknown_fields = true }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return error.BadMarker;
    };
    if (!std.mem.eql(u8, marker.formato, marker_format)) return error.NotProject;
    if (marker.versao > format_version) return error.NewerFormat;
    return marker;
}

/// o texto da marca, campo por linha, igual ao da linha de comando
pub fn markerText(memory: std.mem.Allocator, marker: Marker) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    const writer = &out.writer;
    try writer.print(".{{\n    .formato = \"{f}\",\n    .versao = {d},\n", .{ std.zig.fmtString(marker.formato), marker.versao });
    try writer.print("    .id = \"{f}\",\n    .nome = \"{f}\",\n    .dono = \"{f}\",\n    .programas = .{{ ", .{ std.zig.fmtString(marker.id), std.zig.fmtString(marker.nome), std.zig.fmtString(marker.dono) });
    for (marker.programas, 0..) |program, i| {
        if (i > 0) try writer.writeAll(", ");
        try writer.print("\"{f}\"", .{std.zig.fmtString(program)});
    }
    try writer.writeAll(" },\n}\n");
    return out.written();
}

fn isIdentifier(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (name) |char| if (!(std.ascii.isAlphanumeric(char) or char == '_')) return false;
    return true;
}

/// divide o `projeto.zon` (como o núcleo escreve, `zon_json.toZon`) em uma etapa por campo de primeiro nível; nulo
/// se o texto não está nesse jeito (aí ele vai inteiro para `aerosim/projeto.zon`)
pub fn splitProject(memory: std.mem.Allocator, text: []const u8) !?[]const Stage {
    const trimmed = std.mem.trimEnd(u8, text, "\n");
    var lines = std.mem.splitScalar(u8, trimmed, '\n');
    const first = lines.next() orelse return null;
    if (!std.mem.eql(u8, first, ".{")) return null;
    var stages: std.ArrayList(Stage) = .empty;
    var name: ?[]const u8 = null;
    var body: std.ArrayList(u8) = .empty;
    var closed = false;
    while (lines.next()) |line| {
        if (closed) return null;
        if (std.mem.eql(u8, line, "}")) {
            closed = true;
            continue;
        }
        if (std.mem.startsWith(u8, line, "    .") and !std.mem.startsWith(u8, line, "     ")) {
            const equals = std.mem.indexOf(u8, line, " = ") orelse return null;
            const field = line[5..equals];
            if (!isIdentifier(field)) return null;
            if (name) |previous| try stages.append(memory, try finishStage(memory, previous, &body));
            name = field;
            try body.appendSlice(memory, line[equals + 3 ..]);
        } else if (name != null and (std.mem.startsWith(u8, line, "        ") or std.mem.startsWith(u8, line, "    }"))) {
            try body.append(memory, '\n');
            try body.appendSlice(memory, line[4..]);
        } else return null;
    }
    if (!closed) return null;
    if (name) |last| try stages.append(memory, try finishStage(memory, last, &body));
    for (stages.items) |stage| if (stage.body.len == 0) return null;
    return stages.items;
}

fn finishStage(memory: std.mem.Allocator, name: []const u8, body: *std.ArrayList(u8)) !Stage {
    const text = body.items;
    body.* = .empty;
    if (text.len == 0 or text[text.len - 1] != ',') return .{ .name = name, .body = "" };
    return .{ .name = name, .body = try std.mem.concat(memory, u8, &.{ text[0 .. text.len - 1], "\n" }) };
}

/// o inverso de `splitProject`: as etapas de volta num `projeto.zon`
pub fn joinProject(memory: std.mem.Allocator, stages: []const Stage) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(memory);
    const writer = &out.writer;
    try writer.writeAll(".{\n");
    for (stages) |stage| {
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, stage.body, "\n"), '\n');
        try writer.print("    .{s} = {s}", .{ stage.name, lines.first() });
        while (lines.next()) |line| try writer.print("\n    {s}", .{line});
        try writer.writeAll(",\n");
    }
    try writer.writeAll("}");
    return out.written();
}

/// verdadeiro se o caminho relativo é seguro para ler e gravar (sem `..`, sem ser absoluto, sem `\` nem `:`)
pub fn safePath(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfAny(u8, path, "\\:\x00") != null) return false;
    var pieces = std.mem.splitScalar(u8, path, '/');
    while (pieces.next()) |piece| if (piece.len == 0 or std.mem.eql(u8, piece, "..") or std.mem.eql(u8, piece, ".")) return false;
    return true;
}

/// as partes de um `.aero` (`aviao.zon`, `manifesto.zon` e as outras, como estão no zip) viram os arquivos de
/// `aerosim/`; o `projeto.zon` vira uma etapa por arquivo
pub fn partsToFiles(memory: std.mem.Allocator, parts: []const aero_file.Part) (Error || std.mem.Allocator.Error)![]const File {
    var files: std.ArrayList(File) = .empty;
    for (parts) |part| {
        if (!safePath(part.name)) return error.UnsafePath;
        if (std.mem.eql(u8, part.name, aero_file.project_part)) {
            if (try splitProject(memory, part.data)) |stages| {
                var order: std.ArrayList(u8) = .empty;
                for (stages) |stage| {
                    try files.append(memory, .{ .path = try std.fmt.allocPrint(memory, "{s}/{s}/{s}.zon", .{ aerosim_folder, stages_folder, stage.name }), .data = stage.body });
                    try order.print(memory, "{s}\n", .{stage.name});
                }
                try files.append(memory, .{ .path = aerosim_folder ++ "/" ++ stages_folder ++ "/" ++ stage_order_name, .data = order.items });
                continue;
            }
        }
        try files.append(memory, .{ .path = try std.fmt.allocPrint(memory, "{s}/{s}", .{ aerosim_folder, part.name }), .data = part.data });
    }
    return files.items;
}

/// os arquivos de `aerosim/` de volta nas partes do `.aero` (as etapas juntas no `projeto.zon`, na ordem guardada);
/// só o `.gitkeep` fica de fora: as entregas de todas as áreas vão junto, senão o "Salvar" de uma apagaria as outras
pub fn filesToParts(memory: std.mem.Allocator, files: []const File) ![]const aero_file.Part {
    const prefix = aerosim_folder ++ "/";
    const stage_prefix = prefix ++ stages_folder ++ "/";
    var parts: std.ArrayList(aero_file.Part) = .empty;
    var stages: std.ArrayList(Stage) = .empty;
    var order: []const u8 = "";
    var has_aircraft = false;
    for (files) |file| {
        if (!std.mem.startsWith(u8, file.path, prefix)) continue;
        if (!safePath(file.path)) return error.UnsafePath;
        const name = file.path[prefix.len..];
        if (std.mem.eql(u8, name, ".gitkeep")) continue;
        if (std.mem.startsWith(u8, file.path, stage_prefix)) {
            const stage_name = file.path[stage_prefix.len..];
            if (std.mem.eql(u8, stage_name, stage_order_name)) {
                order = file.data;
            } else if (std.mem.endsWith(u8, stage_name, ".zon") and std.mem.indexOfScalar(u8, stage_name, '/') == null) {
                try stages.append(memory, .{ .name = stage_name[0 .. stage_name.len - 4], .body = file.data });
            }
            continue;
        }
        has_aircraft = has_aircraft or std.mem.eql(u8, name, "aviao.zon");
        try parts.append(memory, .{ .name = name, .data = file.data });
    }
    if (!has_aircraft) return error.NoAircraft;
    if (stages.items.len > 0) {
        // primeiro a ordem guardada, depois as etapas novas em ordem de nome
        var ordered: std.ArrayList(Stage) = .empty;
        var lines = std.mem.tokenizeAny(u8, order, "\r\n ");
        while (lines.next()) |wanted| for (stages.items) |stage| if (std.mem.eql(u8, stage.name, wanted)) try ordered.append(memory, stage);
        std.mem.sort(Stage, stages.items, {}, struct {
            fn less(_: void, left: Stage, right: Stage) bool {
                return std.mem.lessThan(u8, left.name, right.name);
            }
        }.less);
        for (stages.items) |stage| {
            var listed = false;
            for (ordered.items) |taken| listed = listed or std.mem.eql(u8, taken.name, stage.name);
            if (!listed) try ordered.append(memory, stage);
        }
        try parts.append(memory, .{ .name = aero_file.project_part, .data = try joinProject(memory, ordered.items) });
    }
    return parts.items;
}

/// lê a marca da pasta `root`
pub fn openMarker(memory: std.mem.Allocator, io: std.Io, root: []const u8) !Marker {
    const path = try std.fs.path.join(memory, &.{ root, marker_name });
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, memory, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound => return error.NotProject,
        else => return err,
    };
    return readMarker(memory, text);
}

/// todos os arquivos de `aerosim/` da pasta `root` (caminhos relativos à raiz, com `/`), em ordem de nome
pub fn readFiles(memory: std.mem.Allocator, io: std.Io, root: []const u8) ![]const File {
    var files: std.ArrayList(File) = .empty;
    try collect(memory, io, root, aerosim_folder, &files);
    std.mem.sort(File, files.items, {}, struct {
        fn less(_: void, left: File, right: File) bool {
            return std.mem.lessThan(u8, left.path, right.path);
        }
    }.less);
    return files.items;
}

fn collect(memory: std.mem.Allocator, io: std.Io, root: []const u8, relative: []const u8, files: *std.ArrayList(File)) !void {
    const full = try std.fs.path.join(memory, &.{ root, relative });
    var dir = std.Io.Dir.cwd().openDir(io, full, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(io);
    var walker = dir.iterate();
    while (try walker.next(io)) |item| {
        if (item.name.len > 0 and item.name[0] == '.' and !std.mem.eql(u8, item.name, ".gitkeep")) continue;
        const path = try std.fmt.allocPrint(memory, "{s}/{s}", .{ relative, item.name });
        if (!safePath(path)) continue;
        switch (item.kind) {
            .directory => try collect(memory, io, root, path, files),
            .file => try files.append(memory, .{
                .path = path,
                .data = try dir.readFileAlloc(io, item.name, memory, .limited(max_file_size)),
            }),
            else => {}, // links e o resto não entram (a pasta pode vir de qualquer lugar)
        }
    }
}

/// grava `files` dentro de `root` (cria as pastas que faltam)
pub fn writeFiles(memory: std.mem.Allocator, io: std.Io, root: []const u8, files: []const File) !void {
    for (files) |file| {
        if (!safePath(file.path)) return error.UnsafePath;
        const path = try std.fs.path.join(memory, &.{ root, file.path });
        if (std.fs.path.dirname(path)) |parent| try std.Io.Dir.cwd().createDirPath(io, parent);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = file.data });
    }
}

/// o `.aero` da pasta `root`: as partes de `aerosim/`, com o manifesto refeito (nome da marca, criado como estava,
/// modificado = `now`)
pub fn toAero(memory: std.mem.Allocator, io: std.Io, root: []const u8, now: []const u8) ![]const u8 {
    const marker = try openMarker(memory, io, root);
    const parts = try filesToParts(memory, try readFiles(memory, io, root));
    var created: []const u8 = now;
    var program: []const u8 = "aerosim";
    for (parts) |part| if (std.mem.eql(u8, part.name, aero_file.manifest_name)) {
        var diagnosis: @import("aircraft.zig").Diag = .{};
        if (aero_file.parseManifest(memory, part.data, &diagnosis)) |old| {
            if (old.criado_em.len > 0) created = old.criado_em;
            if (old.programa.len > 0) program = old.programa;
        } else |_| {}
    };
    const manifest: aero_file.Manifest = .{ .programa = program, .criado_em = created, .modificado_em = now, .nome = marker.nome };
    var zip_out: zip.Writer = .{};
    try zip_out.add(memory, aero_file.manifest_name, try aero_file.manifestText(memory, manifest));
    for (parts) |part| if (std.mem.eql(u8, part.name, aero_file.aircraft_name)) try zip_out.add(memory, part.name, part.data);
    for (parts) |part| {
        if (std.mem.eql(u8, part.name, aero_file.aircraft_name) or std.mem.eql(u8, part.name, aero_file.manifest_name)) continue;
        try zip_out.add(memory, part.name, part.data);
    }
    return zip_out.finish(memory);
}

/// abre o `.aero` em `bytes` na pasta `root`: a marca (se a pasta ainda não é um projeto), as pastas dos programas e
/// os arquivos de `aerosim/`; devolve a marca da pasta
pub fn fromAero(memory: std.mem.Allocator, io: std.Io, bytes: []const u8, root: []const u8, new_marker: Marker) !Marker {
    const archive = zip.Archive.open(memory, bytes) catch return error.NotAero;
    var parts: std.ArrayList(aero_file.Part) = .empty;
    for (archive.entries) |entry| {
        if (entry.size > max_file_size) return error.FileTooBig;
        try parts.append(memory, .{ .name = entry.name, .data = try archive.extract(memory, entry) });
    }
    var has_aircraft = false;
    for (parts.items) |part| has_aircraft = has_aircraft or std.mem.eql(u8, part.name, aero_file.aircraft_name);
    if (!has_aircraft) return error.NoAircraft;
    const files = try partsToFiles(memory, parts.items);
    const marker = openMarker(memory, io, root) catch |err| switch (err) {
        error.NotProject => blk: {
            var created: std.ArrayList(File) = .empty;
            try created.append(memory, .{ .path = marker_name, .data = try markerText(memory, new_marker) });
            for (program_folders) |folder| try created.append(memory, .{ .path = try std.fmt.allocPrint(memory, "{s}/.gitkeep", .{folder}), .data = "" });
            try created.append(memory, .{ .path = ".gitattributes", .data = "*.zon text eol=lf\n*.csv text eol=lf\n*.dat text eol=lf\n" });
            try writeFiles(memory, io, root, created.items);
            break :blk new_marker;
        },
        else => return err,
    };
    try writeFiles(memory, io, root, files);
    return marker;
}

/// o `.aero` do avião com que um projeto novo começa: o primeiro modelo padrão, com o nome `name` (o do projeto)
pub fn startingAero(memory: std.mem.Allocator, io: std.Io, name: []const u8) ![]const u8 {
    var plane = try std.json.parseFromSliceLeaky(std.json.Value, memory, templates.all[0].json, .{});
    if (plane == .object) try plane.object.put(memory, "name", .{ .string = name });
    var out: std.Io.Writer.Allocating = .init(memory);
    try std.json.Stringify.value(plane, .{}, &out.writer);
    return aero_file.writeDocument(memory, out.written(), .{ .program = "aerosim", .now = try aero_file.isoNow(memory, io) }, &.{});
}

/// a variante aberta na pasta `root` (o nome curto, sem `variante/`), lida do `.git/HEAD` sem chamar o git;
/// `null` se a pasta não é um repositório
pub fn currentBranch(memory: std.mem.Allocator, io: std.Io, root: []const u8) ?[]const u8 {
    const head_path = std.fs.path.join(memory, &.{ root, ".git", "HEAD" }) catch return null;
    const head = std.Io.Dir.cwd().readFileAlloc(io, head_path, memory, .limited(4096)) catch return null;
    const prefix = "ref: refs/heads/";
    const line = std.mem.trim(u8, head, " \r\n");
    if (!std.mem.startsWith(u8, line, prefix)) return null;
    const branch = line[prefix.len..];
    const variant_prefix = "variante/";
    return if (std.mem.startsWith(u8, branch, variant_prefix)) branch[variant_prefix.len..] else branch;
}

/// a pasta `root` já tem avião (`aerosim/aviao.zon`)?
pub fn hasAircraft(io: std.Io, root: []const u8) bool {
    var dir = std.Io.Dir.cwd().openDir(io, root, .{}) catch return false;
    defer dir.close(io);
    dir.access(io, aerosim_folder ++ "/" ++ aero_file.aircraft_name, .{}) catch return false;
    return true;
}

/// a variável de ambiente que troca a pasta dos projetos da equipe
pub const folder_env = "AIRCRAFTSIM_PROJETOS";

/// a pasta dos projetos da equipe: `chosen` (a variável `AIRCRAFTSIM_PROJETOS`), senão
/// `<home>/Documentos|Documents/AircraftSimulation/projetos`; sem `home`, `projetos`
pub fn defaultBase(memory: std.mem.Allocator, io: std.Io, home: ?[]const u8, chosen: ?[]const u8) ![]const u8 {
    if (chosen) |folder| if (folder.len > 0) return memory.dupe(u8, folder);
    const user_home = home orelse return memory.dupe(u8, "projetos");
    for ([_][]const u8{ "Documents", "Documentos" }) |documents| {
        const folder = try std.fs.path.join(memory, &.{ user_home, documents });
        std.Io.Dir.cwd().access(io, folder, .{}) catch continue;
        return std.fs.path.join(memory, &.{ folder, "AircraftSimulation", "projetos" });
    }
    return std.fs.path.join(memory, &.{ user_home, "AircraftSimulation", "projetos" });
}

/// um id novo de projeto (o relógio em hexadecimal)
pub fn newId(memory: std.mem.Allocator, io: std.Io) ![]const u8 {
    const stamp = std.Io.Clock.real.now(io).toNanoseconds();
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, @truncate(@as(u96, @bitCast(stamp))), .little);
    return memory.dupe(u8, &std.fmt.bytesToHex(bytes, .lower));
}

/// o `.aero` de trabalho de um projeto da equipe: o aerosim e o aeroopt abrem o projeto por ele, e ao salvar ele volta
/// para a pasta (fica fora do git)
pub const working_name = ".aircraftsim/aberto.aero";

/// a pasta do projeto se `path` é o `.aero` de trabalho de um projeto, senão `null`
pub fn rootOfWorking(path: []const u8) ?[]const u8 {
    const tail = "/" ++ working_name;
    var normal_buffer: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len > normal_buffer.len) return null;
    const normal = normal_buffer[0..path.len];
    for (path, 0..) |char, i| normal[i] = if (char == '\\') '/' else char;
    if (!std.mem.endsWith(u8, normal, tail)) return null;
    return path[0 .. path.len - tail.len];
}

/// a pasta do projeto que `path` aponta: a própria pasta, a marca ou o `.aero` de trabalho; `null` se não é projeto
pub fn projectRoot(memory: std.mem.Allocator, io: std.Io, path: []const u8) ?[]const u8 {
    if (rootOfWorking(path)) |root| return root;
    if (std.mem.eql(u8, std.fs.path.basename(path), marker_name)) return std.fs.path.dirname(path) orelse ".";
    _ = openMarker(memory, io, path) catch return null;
    return path;
}

/// grava o `.aero` de trabalho da pasta `root` (feito agora a partir da pasta) e devolve o caminho dele
pub fn openWorking(memory: std.mem.Allocator, io: std.Io, root: []const u8, now: []const u8) ![]const u8 {
    const bytes = try toAero(memory, io, root, now);
    const path = try std.fs.path.join(memory, &.{ root, working_name });
    try writeFiles(memory, io, root, &.{.{ .path = working_name, .data = bytes }});
    try excludeWorking(memory, io, root);
    return path;
}

/// põe o `.aero` de trabalho no `.git/info/exclude` (se a pasta é um repositório), para ele nunca entrar no git
fn excludeWorking(memory: std.mem.Allocator, io: std.Io, root: []const u8) !void {
    const git = try std.fs.path.join(memory, &.{ root, ".git" });
    var git_dir = std.Io.Dir.cwd().openDir(io, git, .{}) catch return;
    git_dir.close(io);
    const exclude = try std.fs.path.join(memory, &.{ git, "info", "exclude" });
    const old = std.Io.Dir.cwd().readFileAlloc(io, exclude, memory, .limited(1 << 20)) catch "";
    const line = "/" ++ working_name;
    var lines = std.mem.splitScalar(u8, old, '\n');
    while (lines.next()) |item| if (std.mem.eql(u8, std.mem.trim(u8, item, " \r"), line)) return;
    const separator: []const u8 = if (old.len > 0 and old[old.len - 1] != '\n') "\n" else "";
    const text = try std.fmt.allocPrint(memory, "{s}{s}{s}\n", .{ old, separator, line });
    try writeFiles(memory, io, git, &.{.{ .path = "info/exclude", .data = text }});
}

/// leva o `.aero` de trabalho salvo em `working_path` de volta para a pasta do projeto: grava os arquivos de
/// `aerosim/` e apaga os que saíram do avião (ex.: uma variante removida); a marca fica como está
pub fn saveWorking(memory: std.mem.Allocator, io: std.Io, working_path: []const u8) !void {
    const root = rootOfWorking(working_path) orelse return error.NotProject;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, working_path, memory, .limited(max_file_size));
    try replaceAircraft(memory, io, root, bytes);
}

/// troca o avião da pasta `root` pelo `.aero` em `bytes`: grava os arquivos de `aerosim/` e apaga os que não estão
/// nele; a marca fica como está
pub fn replaceAircraft(memory: std.mem.Allocator, io: std.Io, root: []const u8, bytes: []const u8) !void {
    const marker = try openMarker(memory, io, root);
    const before = try readFiles(memory, io, root);
    _ = try fromAero(memory, io, bytes, root, marker);
    const after = try partsOf(memory, bytes);
    for (before) |file| {
        if (std.mem.endsWith(u8, file.path, ".gitkeep")) continue;
        var kept = false;
        for (after) |item| kept = kept or std.mem.eql(u8, item.path, file.path);
        if (kept) continue;
        const path = try std.fs.path.join(memory, &.{ root, file.path });
        std.Io.Dir.cwd().deleteFile(io, path) catch {};
    }
}

fn partsOf(memory: std.mem.Allocator, bytes: []const u8) ![]const File {
    const archive = zip.Archive.open(memory, bytes) catch return error.NotAero;
    var parts: std.ArrayList(aero_file.Part) = .empty;
    for (archive.entries) |entry| try parts.append(memory, .{ .name = entry.name, .data = try archive.extract(memory, entry) });
    return partsToFiles(memory, parts.items);
}

test "o .aero de trabalho aponta para a pasta do projeto" {
    try std.testing.expectEqualStrings("/home/ana/albatroz", rootOfWorking("/home/ana/albatroz/.aircraftsim/aberto.aero").?);
    try std.testing.expectEqualStrings("C:\\p\\albatroz", rootOfWorking("C:\\p\\albatroz\\.aircraftsim\\aberto.aero").?);
    try std.testing.expect(rootOfWorking("/home/ana/albatroz.aero") == null);
}

test "o projeto.zon dividido por etapa volta igual" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const text = ".{\n    .requisitos = .{\n        .massa = 3.5,\n        .lista = .{\n            \"a\",\n        },\n    },\n    .perfis = .{ 1.0, 2.0 },\n    .nome = \"x\",\n}";
    const stages = (try splitProject(memory, text)).?;
    try std.testing.expectEqual(@as(usize, 3), stages.len);
    try std.testing.expectEqualStrings("requisitos", stages[0].name);
    try std.testing.expectEqualStrings(".{\n    .massa = 3.5,\n    .lista = .{\n        \"a\",\n    },\n}\n", stages[0].body);
    try std.testing.expectEqualStrings(text, try joinProject(memory, stages));
    try std.testing.expect(try splitProject(memory, ".{ .a = 1 }") == null);
}

test "a marca vai para texto e volta; outro formato não é projeto" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const marker: Marker = .{ .id = "1234", .nome = "Albatroz \"2027\"", .dono = "vitor" };
    const back = try readMarker(memory, try markerText(memory, marker));
    try std.testing.expectEqualStrings("Albatroz \"2027\"", back.nome);
    try std.testing.expectEqualStrings("vitor", back.dono);
    try std.testing.expectEqual(@as(usize, 2), back.programas.len);
    try std.testing.expectError(error.NotProject, readMarker(memory, ".{ .formato = \"aero\" }"));
    try std.testing.expectError(error.NewerFormat, readMarker(memory, ".{ .formato = \"aircraftsim-projeto\", .versao = 99 }"));
}

test "caminhos perigosos não entram" {
    try std.testing.expect(safePath("aerosim/aviao.zon"));
    try std.testing.expect(!safePath("../fora"));
    try std.testing.expect(!safePath("/etc/passwd"));
    try std.testing.expect(!safePath("aerosim\\x"));
    try std.testing.expect(!safePath("C:/x"));
    try std.testing.expect(!safePath("a//b"));
}

test "um .aero vai para a pasta do projeto e volta com as mesmas partes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const root = try std.fmt.allocPrint(memory, ".zig-cache/tmp/{s}/projeto", .{temporary.sub_path});
    const project = ".{\n    .requisitos = .{\n        .massa = 3.5,\n    },\n    .nome = \"x\",\n}";
    const original = try aero_file.writeDocument(memory, "{\"name\": \"teste\"}", .{ .program = "aerosim", .now = "2026-12-20T10:00:00Z" }, &.{
        .{ .name = aero_file.project_part, .data = project },
        .{ .name = "cargas.zon", .data = ".{}" },
        .{ .name = "variantes/01.zon", .data = ".{ .name = \"leve\" }" },
        .{ .name = "entregas/cargas.zon", .data = ".{}" },
        .{ .name = "entregas/cargas/fletor.csv", .data = "x,y\n" },
    });
    const marker = try fromAero(memory, io, original, root, .{ .id = "abc", .nome = "Teste", .dono = "vitor" });
    try std.testing.expectEqualStrings("Teste", marker.nome);
    const stage = try std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(memory, &.{ root, "aerosim/projeto/requisitos.zon" }), memory, .limited(1 << 16));
    try std.testing.expectEqualStrings(".{\n    .massa = 3.5,\n}\n", stage);

    const again = try toAero(memory, io, root, "2026-12-20T11:00:00Z");
    var diagnosis: @import("aircraft.zig").Diag = .{};
    const document = try aero_file.readDocument(memory, again, &diagnosis);
    try std.testing.expectEqualStrings("Teste", document.manifest.nome);
    try std.testing.expectEqualStrings("2026-12-20T10:00:00Z", document.manifest.criado_em);
    try std.testing.expectEqualStrings("2026-12-20T11:00:00Z", document.manifest.modificado_em);
    var found: usize = 0;
    for (document.parts) |part| {
        if (std.mem.eql(u8, part.name, aero_file.project_part)) {
            try std.testing.expectEqualStrings(project, part.data);
            found += 1;
        }
        if (std.mem.eql(u8, part.name, "variantes/01.zon")) found += 1;
        if (std.mem.eql(u8, part.name, "cargas.zon")) found += 1;
        if (std.mem.startsWith(u8, part.name, "entregas/")) found += 1;
    }
    try std.testing.expectEqual(@as(usize, 5), found);
}
