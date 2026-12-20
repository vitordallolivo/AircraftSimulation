//! O exemplo do README de `room/`: um mestre abre a sala, a Ana acha a sala na rede, entra, muda a envergadura e
//! transmite; os dois terminam iguais. Sem argumento, os dois rodam no mesmo processo (pela rede da máquina).
//! Em dois terminais (ou dois computadores na mesma rede): `-- mestre` num e `-- entrar` no outro.
//!
//!   cd core && python -m ziglang build exemplo -Dexemplo=room
//!   cd core && python -m ziglang build exemplo -Dexemplo=room -- mestre
//!   cd core && python -m ziglang build exemplo -Dexemplo=room -- entrar
const std = @import("std");
const room = @import("aerosim").room;

const Table = room.border.SimpleTable(8, 16);
/// a impressão dos fontes: num programa de verdade, o `fontes_sha256` do build
const sources: [32]u8 = @splat(42);

var host_session: room.Session = .{};
var guest_session: room.Session = .{};
var host_table: Table = .{};
var guest_table: Table = .{};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const mode = if (args.len > 1) args[1] else "os dois";
    const as_host = !std.mem.eql(u8, mode, "entrar");
    const as_guest = !std.mem.eql(u8, mode, "mestre");

    if (as_host) {
        try host_table.applyChange(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("Variante B") });
        _ = try host_table.edit("variante", "Variante B", "envergadura", .{ .number = 1.5 });
        try host_session.host(io, host_table.border(), "Laboratório", "asa", .{ .name = "Mestre", .program = "exemplo", .version = "0.3.2", .sources = sources, .services = .initOne(.aircraft_state) });
        std.debug.print("mestre: sala aberta na porta {d}\n", .{host_session.lan.port});
    }
    if (as_guest) try guest_session.find(io);

    var transmitted = false;
    // sozinho (mestre ou entrar) roda até a pessoa fechar com Ctrl+C; os dois juntos acabam sozinhos, no máximo em 30 s
    var steps: usize = 0;
    const limit: usize = if (as_host and as_guest) 30_000 else std.math.maxInt(usize);
    while (steps < limit) : (steps += 1) {
        if (as_host) {
            host_session.poll();
            while (host_session.nextEvent()) |event| switch (event) {
                .join_request => |member_id| {
                    std.debug.print("mestre: {s} pediu para entrar; aceito\n", .{host_session.room.members[member_id].name.slice()});
                    try host_session.room.accept(member_id);
                },
                .version_mismatch => {
                    const refusal = &host_session.room.last_refusal;
                    std.debug.print("mestre: {s} tentou entrar com a {s} ({s})\n", .{ refusal.name.slice(), refusal.version.slice(), refusal.shortSources() });
                },
                .changes_applied => |applied| try printHistory("mestre", &host_session, applied),
                .member_left => |member_id| {
                    std.debug.print("mestre: o participante {d} saiu\n", .{member_id});
                    if (!as_guest) return host_session.deinit();
                },
                else => {},
            };
        }
        if (as_guest) {
            guest_session.poll();
            if (guest_session.status == .idle and guest_session.finder.count > 0 and !transmitted) {
                const found = guest_session.finder.list()[0];
                std.debug.print("ana: achei a sala {s} de {s} ({s} {s}); entrando\n", .{ found.room_name.slice(), found.host_name.slice(), found.program.slice(), found.version.slice() });
                try guest_session.join(io, found, guest_table.border(), "asa", .{ .name = "Ana", .program = "exemplo", .version = "0.3.2", .sources = sources, .services = .initOne(.aircraft_state) });
            }
            while (guest_session.nextEvent()) |event| switch (event) {
                .snapshot_done => {
                    std.debug.print("ana: recebi a sala; envergadura = {f}\n", .{fmt(guest_table.get("variante", "Variante B", "envergadura") orelse .none)});
                    try guest_session.room.record(try guest_table.edit("variante", "Variante B", "envergadura", .{ .number = 1.62 }));
                    try guest_session.room.record(try guest_table.edit("variante", "Variante B", "corda", .{ .number = 0.32 }));
                    try printPending(&guest_session);
                    try guest_session.room.transmit();
                    transmitted = true;
                },
                .refused => |reason| {
                    const refusal = &guest_session.room.last_refusal;
                    std.debug.print("ana: recusada ({t}); o mestre está na {s} ({s})\n", .{ reason, refusal.version.slice(), refusal.shortSources() });
                    return;
                },
                .changes_applied => |applied| {
                    try printHistory("ana", &guest_session, applied);
                    guest_session.leave();
                    if (!as_host) return;
                },
                else => {},
            };
        }
        if (as_host and as_guest and transmitted and guest_session.status == .idle and host_session.room.members[1].state == .free) break;
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
    if (as_host) {
        std.debug.print("mestre: envergadura = {f}, corda = {f}\n", .{
            fmt(host_table.get("variante", "Variante B", "envergadura") orelse .none),
            fmt(host_table.get("variante", "Variante B", "corda") orelse .none),
        });
        host_session.deinit();
    }
    guest_session.deinit();
}

/// a lista "a transmitir", como o popup mostra
fn printPending(session: *room.Session) !void {
    std.debug.print("ana: a transmitir:\n", .{});
    for (session.room.pending.slice()) |line| try printLine("  ", session, &line.change);
}

/// as linhas do histórico que este lote trouxe
fn printHistory(who: []const u8, session: *room.Session, applied: room.Applied) !void {
    std.debug.print("{s}: lote {d} de {d}, {d} mudança(s):\n", .{ who, applied.order, applied.author, applied.count });
    const history = &session.room.history;
    for (history.len() - applied.count..history.len()) |index| try printLine("  ", session, &history.at(index).change);
}

fn printLine(prefix: []const u8, session: *room.Session, change: *const room.Change) !void {
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try room.changes.formatLine(change, session.room.border.describe(change.kind.slice(), change.field.slice()), &writer);
    std.debug.print("{s}{s}\n", .{ prefix, writer.buffered() });
}

const Formatted = struct {
    value: room.Value,
    pub fn format(formatted: Formatted, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try room.changes.formatValue(formatted.value, writer);
    }
};

fn fmt(value: room.Value) Formatted {
    return .{ .value = value };
}
