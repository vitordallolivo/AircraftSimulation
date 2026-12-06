//! Interface do aeroopt em Zig (raylib e raygui). As peças comuns das telas vêm da interface do aerosim
//! (`aerosim/gui/ui`), para os dois programas terem o mesmo visual.
//!
//!   zig build run                                abre o aeroopt
//!   zig build shot -- <saída.png> [LxA]          desenha a tela e salva uma imagem (sem interação)
//!   zig build test                               testes (sem janela)
//!   zig build -Dtarget=wasm32-emscripten         versão para o navegador em zig-out/web/ (aeroopt.html, .js, .wasm, .data)
//!
//! O raylib vem pelo raylib-zig (build.zig.zon), compilado junto, como no AeroDrive.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });

    // ---- o projeto da sprint e as etapas dele (../aerosim/design), com o que elas pedem: o núcleo, o modelo do
    // avião do AeroDrive, o contrato das análises, o manager, o catálogo e os modelos padrão (como no aerosim)
    const design = designModule(b, target, optimize);
    const catalog = design.import_table.get("catalog").?;
    const core = design.import_table.get("aerosim").?;
    const aircraft_model = design.import_table.get("aircraft_model").?;
    const manager = design.import_table.get("manager").?;

    // ---- testes: só o que não abre janela (a rodada, o problema, o catálogo e os resumos)
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "design", .module = design }, .{ .name = "catalog", .module = catalog }, .{ .name = "aerosim", .module = core }, .{ .name = "aircraft_model", .module = aircraft_model }, .{ .name = "manager", .module = manager } },
    }) });
    b.step("test", "Testes (sem janela)").dependOn(&b.addRunArtifact(tests).step);

    // ---- o programa
    const display = b.option(enum { X11, Wayland, Both }, "display", "Linux: X11 (padrão), Wayland ou Both") orelse .X11;
    const rlz = if (target.result.os.tag == .emscripten)
        b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .opengl_version = .gles_3 }) // WebGL 2
    else
        b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .linux_display_backend = display });
    const raylib_zig = rlz orelse return;
    const raylib = raylib_zig.module("raylib");
    const raygui = raylib_zig.module("raygui");
    // as peças comuns das telas (../../aerosim/gui/ui/ui.zig)
    const ui = b.createModule(.{
        .root_source_file = b.path("../aerosim/gui/ui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "raygui", .module = raygui },
            .{ .name = "aerosim", .module = core },
        },
    });
    // onde estão os programas (o aerosim, para "Abrir no aerosim"), o mesmo da tela inicial
    const places = b.createModule(.{ .root_source_file = b.path("../launcher/places.zig"), .target = target, .optimize = optimize });
    const program = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "design", .module = design },
            .{ .name = "catalog", .module = catalog },
            .{ .name = "aerosim", .module = core },
            .{ .name = "aircraft_model", .module = aircraft_model },
            .{ .name = "manager", .module = manager },
            .{ .name = "places", .module = places },
        },
    });
    if (target.result.os.tag == .emscripten) return buildWeb(b, raylib_zig, program);

    const exe = b.addExecutable(.{
        .name = "aeroopt",
        .root_module = program,
        // o LLD acusa como erro as .so que o Zig 0.16 põe dentro do libraylib.a; o ligador do próprio Zig não
        // (é o que os exemplos do raylib fazem fora do Windows)
        .use_lld = target.result.os.tag == .windows,
    });
    exe.root_module.linkLibrary(raylib_zig.artifact("raylib"));
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Abre o aeroopt").dependOn(&run.step);

    const shot = b.addRunArtifact(exe);
    shot.addArg("--shot");
    if (b.args) |args| shot.addArgs(args);
    b.step("shot", "Desenha a tela e salva uma imagem").dependOn(&shot.step);
}

/// o módulo `design` do aerosim (design/dims.zig: o projeto, o registro e as etapas), montado como no
/// `aerosim/build.zig`
fn designModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const core = b.dependency("aerosim", .{ .target = target, .release = true }).module("aerosim");
    const fuzz_options = b.addOptions(); // o módulo de fuzzing do AeroDrive pede estas opções
    fuzz_options.addOption(usize, "fuzz_iterations", 2000);
    fuzz_options.addOption(u64, "fuzz_seed", 1);
    const aircraft_model = b.createModule(.{ .root_source_file = b.path("../aerodrive/src/aircraft_model.zig"), .target = target, .optimize = optimize });
    aircraft_model.addOptions("build_options", fuzz_options);
    aircraft_model.addImport("aerosim", core);
    const simulation = b.createModule(.{ .root_source_file = b.path("../aerosim/interfaces/simulation.zig"), .target = target, .optimize = optimize, .imports = &.{
        .{ .name = "aerosim", .module = core },
        .{ .name = "aircraft_model", .module = aircraft_model },
    } });
    const catalog = b.createModule(.{ .root_source_file = b.path("../aerosim/model/catalog.zig"), .target = target, .optimize = optimize });
    const manager = b.createModule(.{ .root_source_file = b.path("../aerosim/manager/manager.zig"), .target = target, .optimize = optimize, .imports = &.{
        .{ .name = "aerosim", .module = core },
        .{ .name = "aircraft_model", .module = aircraft_model },
        .{ .name = "simulation", .module = simulation },
        .{ .name = "catalog", .module = catalog },
    } });
    const test_options = b.addOptions();
    test_options.addOption(bool, "slow", false);
    manager.addOptions("test_options", test_options);
    const data_sources = b.createModule(.{ .root_source_file = b.path("../aerosim/data/sources.zig"), .target = target, .optimize = optimize, .imports = &.{
        .{ .name = "aerosim", .module = core },
        .{ .name = "catalog", .module = catalog },
        .{ .name = "aircraft_model", .module = aircraft_model },
    } });
    const templates = b.createModule(.{ .root_source_file = b.path("../aerosim/model/templates.zig"), .target = target, .optimize = optimize });
    return b.createModule(.{ .root_source_file = b.path("../aerosim/design/dims.zig"), .target = target, .optimize = optimize, .imports = &.{
        .{ .name = "aerosim", .module = core },
        .{ .name = "aircraft_model", .module = aircraft_model },
        .{ .name = "manager", .module = manager },
        .{ .name = "simulation", .module = simulation },
        .{ .name = "catalog", .module = catalog },
        .{ .name = "templates", .module = templates },
        .{ .name = "data_sources", .module = data_sources },
    } });
}

/// Navegador: o programa vira uma biblioteca estática em wasm e o emcc (do emsdk que vem com o raylib-zig) liga tudo
/// em zig-out/web/aeroopt.{html,js,wasm,data}, com a página `aerosim/gui/web/shell.html`. O .data leva as fontes
/// (/fonts).
fn buildWeb(b: *std.Build, raylib_zig: *std.Build.Dependency, program: *std.Build.Module) void {
    const raylib_zig_build = b.lazyImport(@This(), "raylib_zig") orelse return;
    const emsdk = raylib_zig_build.emsdk;
    const wasm = b.addLibrary(.{ .name = "aeroopt", .root_module = program });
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
        .shell_file_path = b.path("../aerosim/gui/web/shell.html"),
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

/// o que vai no .data: as fontes em /fonts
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

/// o aeroopt não lê nada de `data/`
const web_data_folders = [_][]const u8{};
