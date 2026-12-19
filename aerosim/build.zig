//! Interface do aerosim em Zig (raylib e raygui), com o núcleo como módulo. O código Zig fica junto do Python, na
//! pasta da interface (`gui/`); as peças comuns das telas ficam em `gui/ui` e servem também ao aeroopt. Da raiz do
//! repositório, `zig build aerosim` faz o mesmo que `zig build run` aqui.
//!
//!   zig build run                                abre o aerosim
//!   zig build run -- <avião.json>                abre um avião na Montagem
//!   zig build shot -- <saída.png> [LxA]          desenha a tela e salva uma imagem (sem interação)
//!   zig build test                               testes (sem janela); -Dlento inclui os lentos, -Dfiltro=<nome> escolhe
//!   zig build -Dtarget=wasm32-emscripten         versão para o navegador em zig-out/web/ (aerosim.html, .js, .wasm, .data)
//!
//! O raylib vem pelo raylib-zig (build.zig.zon), compilado junto, como no AeroDrive.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });

    // ---- o núcleo de física (core/) como módulo Zig, sempre otimizado
    const core = b.dependency("aerosim", .{ .target = target, .release = true }).module("aerosim");

    // ---- o modelo do avião do AeroDrive (leitura do .json e as malhas das peças), para a Montagem
    const fuzz_options = b.addOptions(); // o módulo de fuzzing do AeroDrive pede estas opções
    fuzz_options.addOption(usize, "fuzz_iterations", 2000);
    fuzz_options.addOption(u64, "fuzz_seed", 1);
    const aircraft_model = b.createModule(.{
        .root_source_file = b.path("../aerodrive/src/aircraft_model.zig"),
        .target = target,
        .optimize = optimize,
    });
    aircraft_model.addOptions("build_options", fuzz_options);
    aircraft_model.addImport("aerosim", core);

    // ---- o contrato das análises em Zig (interfaces/simulation.zig) e o manager com as análises (manager/manager.zig)
    const simulation = b.createModule(.{
        .root_source_file = b.path("interfaces/simulation.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = core },
            .{ .name = "aircraft_model", .module = aircraft_model },
        },
    });
    // o catálogo de motores, hélices e baterias (model/catalog.zig, o par de `catalog.py`)
    const catalog = b.createModule(.{ .root_source_file = b.path("model/catalog.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "aerosim", .module = core }} });
    const manager = b.createModule(.{
        .root_source_file = b.path("manager/manager.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = core },
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "simulation", .module = simulation },
            .{ .name = "catalog", .module = catalog },
        },
    });

    // os modelos padrão do avião (gerados de `model/templates.py`), para o "Restaurar" da Montagem
    const templates = b.createModule(.{ .root_source_file = b.path("model/templates.zig"), .target = target, .optimize = optimize });
    // os formatos antigos do avião e do catálogo (.cfg, .xlsx e o mapa de células; data/sources.zig)
    const data_sources = b.createModule(.{
        .root_source_file = b.path("data/sources.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = core },
            .{ .name = "catalog", .module = catalog },
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "templates", .module = templates },
        },
    });
    const data_tests = b.addRunArtifact(b.addTest(.{ .root_module = data_sources }));
    data_tests.setCwd(b.path("."));

    // ---- o que o design calcula para a tela (design/dims.zig: as dimensões a partir do CG)
    const design = b.createModule(.{
        .root_source_file = b.path("design/dims.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = core },
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "manager", .module = manager },
            .{ .name = "simulation", .module = simulation },
            .{ .name = "catalog", .module = catalog },
            .{ .name = "templates", .module = templates },
            .{ .name = "data_sources", .module = data_sources },
        },
    });

    // os testes lentos dos managers (o MTOW da Missão, minutos) só rodam com -Dlento; -Dfiltro=<nome> escolhe os testes
    const test_options = b.addOptions();
    test_options.addOption(bool, "slow", b.option(bool, "lento", "roda também os testes lentos dos managers") orelse false);
    manager.addOptions("test_options", test_options);
    const filter = b.option([]const u8, "filtro", "só os testes dos managers com este texto no nome");

    // ---- o raylib e as peças comuns das telas (os testes também as usam, para os popups da sala)
    const display = b.option(enum { X11, Wayland, Both }, "display", "Linux: X11 (padrão), Wayland ou Both") orelse .X11;
    const rlz = if (target.result.os.tag == .emscripten)
        b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .opengl_version = .gles_3 }) // WebGL 2
    else
        b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .linux_display_backend = display });
    const raylib_zig = rlz orelse return;
    const raylib = raylib_zig.module("raylib");
    const raygui = raylib_zig.module("raygui");
    // as peças comuns das telas (gui/ui/ui.zig)
    const ui = b.createModule(.{
        .root_source_file = b.path("gui/ui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "raygui", .module = raygui },
            .{ .name = "aerosim", .module = core },
        },
    });
    // a versão e a impressão dos fontes deste programa (o que a sala confere ao entrar)
    const info = buildInfo(b);

    // ---- testes: só o que não abre janela (escalas dos gráficos, a asa de exemplo)
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("gui/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = core },
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "manager", .module = manager },
            .{ .name = "design", .module = design },
            .{ .name = "data_sources", .module = data_sources },
            .{ .name = "build_info", .module = info },
            .{ .name = "raylib", .module = raylib },
            .{ .name = "raygui", .module = raygui },
            .{ .name = "ui", .module = ui },
        },
    }) });
    const test_step = b.step("test", "Testes (sem janela)");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    // as peças comuns das telas são outro módulo (`ui`): os testes delas rodam à parte
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = ui })).step);
    // os managers em Zig são outro módulo: os testes deles rodam à parte, da pasta do aerosim (os aviões em ../data)
    const manager_tests = b.addRunArtifact(b.addTest(.{ .root_module = manager, .filters = if (filter) |text| &.{text} else &.{} }));
    manager_tests.setCwd(b.path("."));
    test_step.dependOn(&manager_tests.step);
    // o design (dimensões, Acertar o CG), da pasta do aerosim (os aviões em ../data)
    const design_tests = b.addRunArtifact(b.addTest(.{ .root_module = design }));
    design_tests.setCwd(b.path("."));
    test_step.dependOn(&design_tests.step);
    const simulation_tests = b.addRunArtifact(b.addTest(.{ .root_module = simulation }));
    test_step.dependOn(&simulation_tests.step);
    // o catálogo e os arquivos da biblioteca do usuário
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = catalog })).step);
    test_step.dependOn(&data_tests.step);

    // ---- o retrato dos aviões de exemplo para a regressão bit a bit (`tools/retrato.zig`, chamado pelo `zig build check`)
    const portrait = b.addExecutable(.{ .name = "retrato", .root_module = b.createModule(.{
        .root_source_file = b.path("../tools/retrato.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
        .imports = &.{
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "manager", .module = manager },
            .{ .name = "simulation", .module = simulation },
            .{ .name = "data_sources", .module = data_sources },
        },
    }) });
    const portrait_run = b.addRunArtifact(portrait);
    portrait_run.setCwd(b.path("."));
    if (b.args) |args| portrait_run.addArgs(args);
    b.step("retrato", "Retrata os aviões de exemplo (regressão bit a bit)").dependOn(&portrait_run.step);

    // ---- o exemplo do README de uma pasta (<pasta>/exemplo.zig): um programa curto com o núcleo, o avião e as análises
    const example_imports: []const std.Build.Module.Import = &.{
        .{ .name = "aerosim", .module = core },
        .{ .name = "aircraft_model", .module = aircraft_model },
        .{ .name = "simulation", .module = simulation },
        .{ .name = "manager", .module = manager },
        .{ .name = "design", .module = design },
        .{ .name = "data_sources", .module = data_sources },
        .{ .name = "templates", .module = templates },
    };
    if (b.option([]const u8, "exemplo", "a pasta do exemplo do README: manager, interfaces, data, design")) |folder| {
        const example = b.addExecutable(.{ .name = "exemplo", .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("{s}/exemplo.zig", .{folder})),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = example_imports,
        }) });
        const example_run = b.addRunArtifact(example);
        example_run.setCwd(b.path("."));
        b.step("exemplo", "Roda o exemplo do README de uma pasta (-Dexemplo=manager)").dependOn(&example_run.step);
    } else b.step("exemplo", "Roda o exemplo do README de uma pasta (-Dexemplo=manager)").dependOn(&b.addFail("falta -Dexemplo=<pasta> (manager, interfaces, data, design)").step);

    // ---- o programa (gui/main.zig)
    const program = b.createModule(.{
        .root_source_file = b.path("gui/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "templates", .module = templates },
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "raygui", .module = raygui },
            .{ .name = "aerosim", .module = core },
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "manager", .module = manager },
            .{ .name = "design", .module = design },
            .{ .name = "data_sources", .module = data_sources },
            .{ .name = "build_info", .module = info },
        },
    });
    if (target.result.os.tag == .emscripten) return buildWeb(b, raylib_zig, program);

    const exe = b.addExecutable(.{
        .name = "aerosim",
        .root_module = program,
        // o LLD acusa como erro as .so que o Zig 0.16 põe dentro do libraylib.a; o ligador do próprio Zig não
        // (é o que os exemplos do raylib fazem fora do Windows)
        .use_lld = target.result.os.tag == .windows,
    });
    exe.root_module.linkLibrary(raylib_zig.artifact("raylib"));
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Abre o aerosim").dependOn(&run.step);

    const shot = b.addRunArtifact(exe);
    shot.addArg("--shot");
    if (b.args) |args| shot.addArgs(args);
    b.step("shot", "Desenha a tela e salva uma imagem").dependOn(&shot.step);
}

/// Navegador: o programa vira uma biblioteca estática em wasm e o emcc (do emsdk que vem com o raylib-zig) liga tudo
/// em zig-out/web/aerosim.{html,js,wasm,data}, com a página `aerosim/gui/web/shell.html`. O .data leva as fontes
/// (/fonts) e os dados do repositório que a tela lê (aviões de exemplo e perfis), nas mesmas pastas, só lidos.
fn buildWeb(b: *std.Build, raylib_zig: *std.Build.Dependency, program: *std.Build.Module) void {
    const raylib_zig_build = b.lazyImport(@This(), "raylib_zig") orelse return;
    const emsdk = raylib_zig_build.emsdk;
    const wasm = b.addLibrary(.{ .name = "aerosim", .root_module = program });
    // ReleaseFast no emcc: o ReleaseSafe dele liga SAFE_HEAP e ASSERTIONS (lento demais); as verificações do Zig
    // seguem o `-Doptimize` do programa
    const flags = emsdk.emccDefaultFlags(b.allocator, .{ .optimize = .ReleaseFast, .asyncify = false });
    var settings = emsdk.emccDefaultSettings(b.allocator, .{ .optimize = .ReleaseFast, .es3 = true, .memory_growth = true });
    settings.put("EXPORTED_RUNTIME_METHODS", "['FS','HEAPU8','stringToNewUTF8']") catch @panic("sem memória");
    settings.put("EXPORTED_FUNCTIONS", "['_main','_malloc','_free','_app_open_file']") catch @panic("sem memória");
    settings.put("ENVIRONMENT", "web") catch @panic("sem memória");
    // a pilha do emscripten é de 64 KB; o programa nativo conta com os 8 MB do sistema (o núcleo guarda estruturas
    // grandes na pilha)
    settings.put("STACK_SIZE", "8388608") catch @panic("sem memória");
    const files = webFiles(b, EmccFilePath(emsdk));
    const install = emsdk.emccStep(raylib_zig.builder, raylib_zig.artifact("raylib"), wasm, .{
        .optimize = .ReleaseFast,
        .flags = flags,
        .settings = settings,
        .shell_file_path = b.path("gui/web/shell.html"),
        .install_dir = .{ .custom = "web" },
        .preload_paths = files,
    });
    // o passo do zemscripten instala na pasta do builder do raylib-zig (dentro do cache): a saída do emcc é copiada
    // daqui para zig-out/web
    const emcc_output: *std.Build.Step.InstallDir = @fieldParentPtr("step", install);
    b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = emcc_output.options.source_dir, .install_dir = .{ .custom = "web" }, .install_subdir = "" }).step);
    const emcc: *std.Build.Step.Run = @fieldParentPtr("step", install.dependencies.items[0]);
    for (files) |file| emcc.addFileInput(.{ .cwd_relative = file.src_path });
}

/// as fontes livres que vão no pacote (as mesmas que o nativo procura no sistema; `ui/theme.zig`)
const web_fonts = [_][]const u8{ "DejaVuSans.ttf", "DejaVuSans-Bold.ttf", "DejaVuSansMono.ttf" };
const web_font_folders = [_][]const u8{ "/usr/share/fonts/truetype/dejavu", "/usr/share/fonts/TTF", "/usr/share/fonts/dejavu" };

/// o que vai no .data: as fontes em /fonts e as pastas de `web_data_folders`, no mesmo caminho a partir da raiz (`/data/aircraft`...)
fn webFiles(b: *std.Build, comptime FilePath: type) []const FilePath {
    const io = b.graph.io;
    var files: std.ArrayList(FilePath) = .empty;
    for (web_fonts) |font| for (web_font_folders) |folder| {
        const path = b.fmt("{s}/{s}", .{ folder, font });
        std.Io.Dir.cwd().access(io, path, .{}) catch continue;
        files.append(b.allocator, .{ .src_path = path, .virtual_path = b.fmt("/fonts/{s}", .{font}) }) catch @panic("sem memória");
        break;
    };
    for (web_data_folders) |folder| {
        var dir = b.build_root.handle.openDir(io, b.fmt("../{s}", .{folder}), .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var entries = dir.iterate();
        while (entries.next(io) catch null) |entry| {
            if (entry.kind != .file) continue;
            files.append(b.allocator, .{
                .src_path = b.pathFromRoot(b.fmt("../{s}/{s}", .{ folder, entry.name })),
                .virtual_path = b.fmt("/{s}/{s}", .{ folder, entry.name }),
            }) catch @panic("sem memória");
        }
    }
    return files.items;
}

/// o tipo de um arquivo do pacote no zemscripten (só alcançável pela assinatura do `emccStep`)
fn EmccFilePath(comptime emsdk: type) type {
    const Options = @typeInfo(@TypeOf(emsdk.emccStep)).@"fn".params[3].type.?;
    return @typeInfo(@typeInfo(@FieldType(Options, "preload_paths")).optional.child).pointer.child;
}

/// as pastas de `data/` que vão no pacote, em /data (só lidas; nada é gravado nelas)
const web_data_folders = [_][]const u8{ "data/aircraft", "data/airfoils" };

/// as pastas cujos fontes entram no `fontes_sha256` (os mesmos da tela inicial: os quatro programas e o núcleo)
const source_folders = [_][]const u8{ "core", "aerosim", "aeroopt", "aerodrive", "launcher" };

/// o módulo `build_info`: versão do `build.zig.zon` da raiz, `git describe` e o SHA-256 dos fontes. É a mesma conta da
/// tela inicial (`launcher/build.zig`), então os dois dão o mesmo `fontes_sha256` para o mesmo código; a sala usa ele
/// para não deixar entrar quem está em outra versão. (Está copiado do `launcher/build.zig`: um build só para os dois
/// fica para depois.)
fn buildInfo(b: *std.Build) *std.Build.Module {
    const io = b.graph.io;
    const root = b.build_root.handle.openDir(io, "..", .{}) catch @panic("sem a pasta da raiz");
    const zon = root.readFileAlloc(io, "build.zig.zon", b.allocator, .limited(64 * 1024)) catch "";
    const package_version = zonVersion(zon) orelse "0.0.0";
    const forced = b.option([]const u8, "versao", "a tag da versão publicada (o pacote passa; sem ela, o git describe)");
    var code: u8 = 0;
    const described = b.runAllowFail(&.{ "git", "-C", b.pathFromRoot(".."), "describe", "--tags", "--always", "--dirty" }, &code, .ignore) catch "";
    const options = b.addOptions();
    options.addOption([]const u8, "versao", package_version);
    options.addOption([]const u8, "tag", forced orelse std.mem.trim(u8, described, " \r\n"));
    options.addOption([]const u8, "fontes_sha256", &sourcesChecksum(b, root));
    return options.createModule();
}

/// o `.version = "..."` do build.zig.zon
fn zonVersion(zon: []const u8) ?[]const u8 {
    const key = ".version = \"";
    const start = (std.mem.indexOf(u8, zon, key) orelse return null) + key.len;
    const end = std.mem.indexOfScalarPos(u8, zon, start, '"') orelse return null;
    return zon[start..end];
}

/// SHA-256 (em hexadecimal) de todos os .zig e .zon de `source_folders`, na ordem dos caminhos: para cada arquivo
/// entra o caminho, um byte zero e o conteúdo. Fica de fora o que o build gera ou baixa (zig-out, zig-pkg, caches)
fn sourcesChecksum(b: *std.Build, root: std.Io.Dir) [64]u8 {
    const io = b.graph.io;
    var paths: std.ArrayList([]const u8) = .empty;
    for (source_folders) |folder| {
        var dir = root.openDir(io, folder, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var walker = dir.walkSelectively(b.allocator) catch continue;
        defer walker.deinit();
        while (walker.next(io) catch null) |entry| {
            if (entry.kind == .directory) {
                if (std.mem.eql(u8, entry.basename, "zig-out") or std.mem.eql(u8, entry.basename, "zig-pkg") or
                    std.mem.eql(u8, entry.basename, ".zig-cache")) continue;
                walker.enter(io, entry) catch {};
                continue;
            }
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.basename, ".zig") and !std.mem.endsWith(u8, entry.basename, ".zon")) continue;
            const relative = b.fmt("{s}/{s}", .{ folder, entry.path });
            std.mem.replaceScalar(u8, @constCast(relative), '\\', '/');
            paths.append(b.allocator, relative) catch @panic("sem memória");
        }
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn less(_: void, left: []const u8, right: []const u8) bool {
            return std.mem.lessThan(u8, left, right);
        }
    }.less);
    var hasher: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (paths.items) |path| {
        const content = root.readFileAlloc(io, path, b.allocator, .unlimited) catch continue;
        hasher.update(path);
        hasher.update(&.{0});
        hasher.update(content);
    }
    return std.fmt.bytesToHex(hasher.finalResult(), .lower);
}
