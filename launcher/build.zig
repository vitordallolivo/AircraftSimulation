//! A tela inicial do programa instalado (o menu do site, no PC), em Zig com raylib. Usa as peças comuns das telas
//! (a capacidade `gui`, na raiz), como o aeroopt.
//!
//!   zig build run                                abre a tela inicial
//!   zig build test                               testes (sem janela)
//!
//! O executável se chama `aircraftsimulation`: é ele que o pacote (o .exe do Windows, o AppImage) abre primeiro.
//!
//! A cada compilação, o build gera o módulo `build_info` (o papel de um .h gerado): a versão do `build.zig.zon` da
//! raiz, o `git describe` (ou `-Dversao=<tag>`, que o pacote passa ao montar uma versão publicada) e o SHA-256 dos
//! fontes dos programas (`fontes_sha256`). A tela mostra os três, e com eles se sabe de qual código o executável saiu.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });

    // ---- a capacidade "platform" do núcleo (onde estão os programas e os dados)
    const core_package = b.dependency("aerosim", .{ .target = target, .release = true });
    const platform = core_package.module("platform");
    // a capacidade "aircraft" (a pasta do projeto da equipe, as entregas e o git): a aba Projetos
    const aircraft = core_package.module("aircraft");

    // ---- testes: só o que não abre janela (onde estão os programas e os dados)
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "platform", .module = platform }},
    }) });
    const info = @import("aerosim").build_info.module(b); // a mesma conta nos quatro programas
    // a visão do projeto da equipe (o braço Projetos, em `teams_project/` na raiz) também tem teste sem janela
    const team_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("../teams_project/team_overview.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aerosim", .module = core_package.module("aerosim") },
            .{ .name = "aircraft", .module = aircraft },
        },
    }) });
    const test_step = b.step("test", "Testes (sem janela)");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(team_tests).step);
    // o cronograma, a equipe e as rodadas do aeroopt (só a biblioteca padrão)
    const plan_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("../teams_project/team_plan.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    test_step.dependOn(&b.addRunArtifact(plan_tests).step);
    // o versionamento pelo GitHub dos Projetos no navegador (o sha dos blobs igual ao do git)
    const web_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("../teams_project/web_github.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "aircraft", .module = aircraft }},
    }) });
    test_step.dependOn(&b.addRunArtifact(web_tests).step);
    // as contas do GitHub e do Google dos Projetos (endereços, PKCE, horários livres), sem rede
    for ([_][]const u8{ "../core/src/aircraft/team_account.zig", "../core/src/aircraft/google_calendar.zig" }) |path| {
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = target,
            .optimize = optimize,
        }) })).step);
    }

    // ---- o programa
    const display = b.option(enum { X11, Wayland, Both }, "display", "Linux: X11 (padrão), Wayland ou Both") orelse .X11;
    const raylib_zig = (if (target.result.os.tag == .emscripten)
        b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .opengl_version = .gles_3 }) // WebGL 2
    else
        b.lazyDependency("raylib_zig", .{ .target = target, .optimize = .ReleaseFast, .linux_display_backend = display })) orelse return;
    const raylib = raylib_zig.module("raylib");
    const raygui = raylib_zig.module("raygui");
    const ui = b.createModule(.{
        .root_source_file = b.path("../gui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "raygui", .module = raygui },
            .{ .name = "aerosim", .module = core_package.module("aerosim") }, // o QR code do servidor na rede
            .{ .name = "aircraft_model", .module = aircraft }, // o avião em 3D na Visão dos Projetos
        },
    });
    // o braço Projetos (a gestão do projeto da equipe): tela e visão em `teams_project/`, na raiz
    const teams_project = b.createModule(.{
        .root_source_file = b.path("../teams_project/projects_screen.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "platform", .module = platform },
            .{ .name = "aircraft", .module = aircraft },
            .{ .name = "aerosim", .module = core_package.module("aerosim") },
        },
    });
    // a janela de preencher do Cronograma e da Equipe, com as datas em dd/mm/aaaa, também tem teste sem janela
    const form_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("../teams_project/plan_form.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "aircraft", .module = aircraft },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(form_tests).step);
    // a Visão: as peças do avião em 3D, a lista e os números de cada peça
    const plane_view_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("../teams_project/plane_view.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "aircraft", .module = aircraft },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(plane_view_tests).step);
    // o que muda num pedido: a leitura dos CSV das entregas e as curvas sobrepostas
    const request_view_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("../teams_project/request_view.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "aircraft", .module = aircraft },
            .{ .name = "aerosim", .module = core_package.module("aerosim") },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(request_view_tests).step);
    // no navegador: a tela inicial do site (`index.html`), com os Projetos da equipe lidos e gravados pela API do GitHub
    if (target.result.os.tag == .emscripten) return buildWeb(b, raylib_zig, b.createModule(.{
        .root_source_file = b.path("web_main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "platform", .module = platform },
            .{ .name = "aircraft", .module = aircraft },
            .{ .name = "build_info", .module = info },
            .{ .name = "teams_project", .module = teams_project },
        },
    }));
    const program = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "raylib", .module = raylib },
            .{ .name = "ui", .module = ui },
            .{ .name = "platform", .module = platform },
            .{ .name = "aircraft", .module = aircraft },
            .{ .name = "build_info", .module = info },
            .{ .name = "teams_project", .module = teams_project },
        },
    });
    const exe = b.addExecutable(.{
        .name = "aircraftsimulation",
        .root_module = program,
        // o LLD acusa como erro as .so que o Zig 0.16 põe dentro do libraylib.a; o ligador do próprio Zig não
        // (é o que os exemplos do raylib fazem fora do Windows)
        .use_lld = target.result.os.tag == .windows,
    });
    exe.root_module.linkLibrary(raylib_zig.artifact("raylib"));
    // no Windows, sem a janela preta do console atrás da tela inicial
    if (target.result.os.tag == .windows) exe.subsystem = .windows;
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Abre a tela inicial").dependOn(&run.step);
}


/// a tela inicial do site: o wasm `index` (a tela inicial e os Projetos da equipe) com a página
/// (`teams_project/web/projetos.html`, que fala com o GitHub) e as fontes
fn buildWeb(b: *std.Build, raylib_zig: *std.Build.Dependency, program: *std.Build.Module) void {
    const raylib_zig_build = b.lazyImport(@This(), "raylib_zig") orelse return;
    const emsdk = raylib_zig_build.emsdk;
    const wasm = b.addLibrary(.{ .name = "index", .root_module = program });
    const flags = emsdk.emccDefaultFlags(b.allocator, .{ .optimize = .ReleaseFast, .asyncify = false });
    var settings = emsdk.emccDefaultSettings(b.allocator, .{ .optimize = .ReleaseFast, .es3 = true, .memory_growth = true });
    settings.put("EXPORTED_RUNTIME_METHODS", "['FS','HEAPU8','stringToNewUTF8','UTF8ToString']") catch @panic("sem memória");
    settings.put("EXPORTED_FUNCTIONS", "['_main','_malloc','_free','_app_open_file','_projetos_pronto']") catch @panic("sem memória");
    settings.put("ENVIRONMENT", "web") catch @panic("sem memória");
    settings.put("STACK_SIZE", "8388608") catch @panic("sem memória");
    const FilePath = EmccFilePath(emsdk);
    var files: std.ArrayList(FilePath) = .empty;
    for ([_][]const u8{ "DejaVuSans.ttf", "DejaVuSans-Bold.ttf", "DejaVuSansMono.ttf" }) |font| for ([_][]const u8{ "/usr/share/fonts/truetype/dejavu", "/usr/share/fonts/TTF", "/usr/share/fonts/dejavu" }) |folder| {
        const path = b.fmt("{s}/{s}", .{ folder, font });
        std.Io.Dir.cwd().access(b.graph.io, path, .{}) catch continue;
        files.append(b.allocator, .{ .src_path = path, .virtual_path = b.fmt("/fonts/{s}", .{font}) }) catch @panic("sem memória");
        break;
    };
    const install = emsdk.emccStep(raylib_zig.builder, raylib_zig.artifact("raylib"), wasm, .{
        .optimize = .ReleaseFast,
        .flags = flags,
        .settings = settings,
        .shell_file_path = b.path("../teams_project/web/projetos.html"),
        .install_dir = .{ .custom = "web" },
        .preload_paths = files.items,
    });
    const emcc_output: *std.Build.Step.InstallDir = @fieldParentPtr("step", install);
    b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = emcc_output.options.source_dir, .install_dir = .{ .custom = "web" }, .install_subdir = "" }).step);
}

/// o tipo de um arquivo do pacote no zemscripten (só alcançável pela assinatura do `emccStep`)
fn EmccFilePath(comptime emsdk: type) type {
    const Options = @typeInfo(@TypeOf(emsdk.emccStep)).@"fn".params[3].type.?;
    return @typeInfo(@typeInfo(@FieldType(Options, "preload_paths")).optional.child).pointer.child;
}
