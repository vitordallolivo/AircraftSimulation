//! A tela inicial do AircraftSimulation instalado (o mesmo menu do site): escolhe e abre o aerosim, o aeroopt ou
//! o AeroDrive.
//!
//!   aircraftsimulation [LxA]
//!   aircraftsimulation --shot <saída.png> [LxA]
//!
//! O git dos projetos da equipe também chama este programa, sem abrir janela:
//!
//!   aircraftsimulation -Y sign|verify|find-principals|check-novalidate ...   assina e confere as entregas
//!   aircraftsimulation credencial get                                        entrega o token do cofre ao git
const std = @import("std");
const ui = @import("ui");
const aircraft_model = @import("aircraft");
const screen_mod = @import("screen.zig");

pub const std_options_debug_io: std.Io = std.Io.Threaded.global_single_threaded.io();
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = std.Io.Threaded.global_single_threaded;

/// abre a tela inicial (ou responde ao git, sem janela)
pub fn main(init: std.process.Init) !void {
    const memory = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(memory);
    if (arguments.len > 1 and (std.mem.eql(u8, arguments[1], "-Y") or std.mem.eql(u8, arguments[1], "credencial"))) {
        const code = answerGit(memory, init.io, init.environ_map, arguments[1..]) catch 1;
        std.process.exit(code);
    }
    var screen: screen_mod.Screen = .{ .environ = init.environ_map };
    try ui.app.run(init, "AircraftSimulation", &screen);
}

/// o git chamou o programa: a assinatura (`-Y ...`, como o `ssh-keygen`) ou o "credential helper"
fn answerGit(memory: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map, arguments: []const [:0]const u8) !u8 {
    var plain: std.ArrayList([]const u8) = .empty;
    for (arguments) |argument| try plain.append(memory, argument);
    const needs_input = std.mem.eql(u8, plain.items[0], "credencial") or for (plain.items) |argument| {
        if (std.mem.eql(u8, argument, "verify") or std.mem.eql(u8, argument, "check-novalidate")) break true;
    } else false;
    var input: []const u8 = "";
    if (needs_input) {
        var buffer: [4096]u8 = undefined;
        var reader = std.Io.File.stdin().reader(io, &buffer);
        input = try reader.interface.allocRemaining(memory, .limited(1 << 30));
    }
    const stdout = std.Io.File.stdout();
    if (std.mem.eql(u8, plain.items[0], "credencial")) {
        const where = try aircraft_model.team_account.paths(memory, environ);
        const operation = if (plain.items.len > 1) plain.items[1] else "";
        try stdout.writeStreamingAll(io, try aircraft_model.team_account.credentialReply(memory, io, where, operation, input));
        return 0;
    }
    const outcome = try aircraft_model.ssh_signature.run(memory, io, plain.items, input);
    if (outcome.code == 0) {
        try stdout.writeStreamingAll(io, outcome.output);
    } else {
        try std.Io.File.stderr().writeStreamingAll(io, outcome.output);
    }
    return outcome.code;
}
