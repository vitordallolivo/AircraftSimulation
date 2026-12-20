//! A física do voo numa thread própria (no PC). A thread acorda a cada tique (`Numerics.drive_tick_rate`, 120 por
//! segundo) pelo relógio monotônico, lê a última mensagem do controle, avança o `DriveManager` um tique e publica o
//! estado num buffer triplo. A tela nunca espera a física: pega o último par de tiques publicado e desenha entre os
//! dois, um tique atrás, pelo próprio relógio. Os comandos (trocar o modo, soltar a carga) e as linhas da gravação
//! passam por mensagens; enquanto a thread roda, só ela mexe no `DriveManager`.
//!
//! No navegador (sem threads) e nas fotos (`--shot`, que precisam do mesmo voo sempre) o voo usa o mesmo acumulador
//! no laço da tela (`DriveManager.advance`).
//!
//! Fonte: "Fix Your Timestep", Glenn Fiedler, Gaffer on Games, 2004 (o tique fixo e a interpolação do estado).
const std = @import("std");
const builtin = @import("builtin");
const types = @import("aerosim").types;
const dm_mod = @import("drive_manager.zig");
const ch = @import("../input/channels.zig");

const Frame = dm_mod.Frame;

/// verdadeiro onde há threads (o PC); no navegador o voo fica no laço da tela
pub const available = !builtin.single_threaded and builtin.os.tag != .emscripten;

/// linhas do registro guardadas entre dois quadros da tela (a 120 tiques por segundo, 4 s de tela travada)
pub const max_rows = 512;

/// um buffer triplo sem trava: quem escreve preenche o de trás e troca com o do meio; quem lê troca o da frente com o
/// do meio quando há um novo. Cada lado só toca o próprio, e o do meio passa pela troca atômica
pub fn TripleBuffer(comptime T: type) type {
    return struct {
        const Self = @This();
        /// o bit que marca o do meio como novo (os dois bits de baixo são o índice dele)
        const fresh: u8 = 4;
        const index_mask: u8 = 3;

        slots: [3]T,
        middle: std.atomic.Value(u8) = .init(1),
        back: u8 = 0, // só de quem escreve
        front: u8 = 2, // só de quem lê

        /// os três com o mesmo valor
        pub fn init(value: T) Self {
            return .{ .slots = .{ value, value, value } };
        }

        /// onde quem escreve monta o próximo valor
        pub fn writing(buffer: *Self) *T {
            return &buffer.slots[buffer.back];
        }

        /// entrega o valor montado em `writing`
        pub fn publish(buffer: *Self) void {
            const old = buffer.middle.swap(buffer.back | fresh, .acq_rel);
            buffer.back = old & index_mask;
        }

        /// o último valor entregue (o mesmo de antes, se nada novo chegou)
        pub fn latest(buffer: *Self) *const T {
            if (buffer.middle.load(.acquire) & fresh != 0) {
                const old = buffer.middle.swap(buffer.front, .acq_rel);
                buffer.front = old & index_mask;
            }
            return &buffer.slots[buffer.front];
        }
    };
}

/// o que a física publica a cada volta: os dois últimos tiques e quando o último devia acontecer
pub const Snapshot = struct {
    previous: Frame = .{},
    current: Frame = .{},
    due: std.Io.Timestamp = .zero, // o instante (relógio monotônico) do tique de `current`
    behind_at: ?f64 = null, // o tempo da física do último atraso descartado
};

/// a mensagem do controle: o que o jogador fez no último quadro da tela
pub const Input = struct {
    raw: ch.Raw = .{},
    profile: ch.Profile = .{},
};

/// a thread da física e as mensagens entre ela e a tela
pub const Realtime = struct {
    /// falso: o voo fica no laço da tela (o navegador, as fotos)
    threaded: bool = available,
    thread: ?std.Thread = null,
    running: std.atomic.Value(bool) = .init(false),
    io: std.Io = undefined,
    manager: *dm_mod.DriveManager = undefined,
    channels: *ch.State = undefined,
    tick: std.Io.Duration = .zero,
    snapshots: TripleBuffer(Snapshot) = .init(.{}),
    // da tela para a física (com `lock`)
    lock: std.atomic.Mutex = .unlocked,
    input: Input = .{},
    toggle_mode: bool = false,
    drop_payload: bool = false,
    // da física para a tela (com `lock`): as linhas de cada tique, para o rastro e a gravação
    rows: [max_rows]types.LogRow = undefined,
    row_start: usize = 0,
    row_count: usize = 0,

    /// liga a thread para `manager` se ainda não estiver rodando; os comandos passam por `channels` (que a thread usa
    /// a cada tique). Falso se não há thread (o voo segue no laço da tela)
    pub fn ensure(realtime: *Realtime, io: std.Io, manager: *dm_mod.DriveManager, channels: *ch.State) bool {
        if (comptime !available) return false; // nem compila a thread onde não há (o navegador)
        if (!realtime.threaded) return false;
        if (realtime.thread != null) return true;
        realtime.io = io;
        realtime.manager = manager;
        realtime.channels = channels;
        realtime.tick = .{ .nanoseconds = @intFromFloat(@round(manager.tick_seconds * std.time.ns_per_s)) };
        realtime.snapshots = .init(.{ .previous = manager.frame, .current = manager.frame, .due = std.Io.Clock.awake.now(io), .behind_at = manager.behind_at });
        realtime.toggle_mode = false;
        realtime.drop_payload = false;
        realtime.row_start = 0;
        realtime.row_count = 0;
        realtime.running.store(true, .release);
        realtime.thread = std.Thread.spawn(.{}, loop, .{realtime}) catch {
            realtime.running.store(false, .release);
            realtime.threaded = false; // sem thread: o laço da tela
            return false;
        };
        return true;
    }

    /// para a thread (a pausa, outra tela, o fim do voo); o `DriveManager` volta a ser só da tela
    pub fn stop(realtime: *Realtime) void {
        if (comptime !available) return;
        const thread = realtime.thread orelse return;
        realtime.running.store(false, .release);
        thread.join();
        realtime.thread = null;
    }

    /// a mensagem do controle deste quadro (a física usa a última em cada tique)
    pub fn post(realtime: *Realtime, input: Input) void {
        realtime.acquire();
        defer realtime.lock.unlock();
        realtime.input = input;
    }

    /// pede a troca de quem pilota no próximo tique
    pub fn requestToggleMode(realtime: *Realtime) void {
        realtime.acquire();
        defer realtime.lock.unlock();
        realtime.toggle_mode = true;
    }

    /// pede a soltura da carga no próximo tique
    pub fn requestDrop(realtime: *Realtime) void {
        realtime.acquire();
        defer realtime.lock.unlock();
        realtime.drop_payload = true;
    }

    /// o último par de tiques publicado
    pub fn latest(realtime: *Realtime) *const Snapshot {
        return realtime.snapshots.latest();
    }

    /// a fração do tique entre `snapshot.previous` e `snapshot.current` a desenhar agora (um tique atrás)
    pub fn fraction(realtime: *const Realtime, snapshot: *const Snapshot) f64 {
        const now = std.Io.Clock.awake.now(realtime.io);
        const since: f64 = @floatFromInt(snapshot.due.durationTo(now).nanoseconds);
        const tick: f64 = @floatFromInt(realtime.tick.nanoseconds);
        return std.math.clamp(since / tick, 0, 1);
    }

    /// entrega a `sink` as linhas dos tiques desde a última chamada, em ordem
    pub fn drainRows(realtime: *Realtime, context: anytype, comptime sink: fn (@TypeOf(context), *const types.LogRow) void) void {
        var copied: [max_rows]types.LogRow = undefined;
        var count: usize = 0;
        {
            realtime.acquire();
            defer realtime.lock.unlock();
            for (0..realtime.row_count) |k| copied[k] = realtime.rows[(realtime.row_start + k) % max_rows];
            count = realtime.row_count;
            realtime.row_start = 0;
            realtime.row_count = 0;
        }
        for (copied[0..count]) |*row| sink(context, row);
    }

    fn acquire(realtime: *Realtime) void {
        while (!realtime.lock.tryLock()) std.atomic.spinLoopHint();
    }

    /// a volta da thread: os tiques que venceram (no máximo `max_ticks`), a publicação e o sono até o próximo
    fn loop(realtime: *Realtime) void {
        const manager = realtime.manager;
        var next = std.Io.Clock.awake.now(realtime.io).addDuration(realtime.tick);
        while (realtime.running.load(.acquire)) {
            const now = std.Io.Clock.awake.now(realtime.io);
            var ticks: usize = 0;
            while (next.nanoseconds <= now.nanoseconds and !manager.finished()) : (ticks += 1) {
                if (ticks == manager.max_ticks) { // a máquina não aguenta: o atraso se perde, o voo não acelera
                    next = now.addDuration(realtime.tick);
                    manager.behind_at = manager.t;
                    break;
                }
                realtime.tickOnce();
                next = next.addDuration(realtime.tick);
            }
            if (ticks > 0) {
                const snapshot = realtime.snapshots.writing();
                snapshot.* = .{ .previous = manager.previous, .current = manager.frame, .due = .{ .nanoseconds = next.nanoseconds - realtime.tick.nanoseconds }, .behind_at = manager.behind_at };
                realtime.snapshots.publish();
            }
            if (manager.finished()) next = now.addDuration(realtime.tick); // parado (pousou, caiu): só espera
            const wait = now.durationTo(next);
            if (wait.nanoseconds > 0) realtime.io.sleep(wait, .awake) catch {};
        }
    }

    /// um tique: a última mensagem do controle, os pedidos, um passo do núcleo e a linha para a tela
    fn tickOnce(realtime: *Realtime) void {
        const manager = realtime.manager;
        var input: Input = undefined;
        var toggle = false;
        var drop = false;
        {
            realtime.acquire();
            defer realtime.lock.unlock();
            input = realtime.input;
            toggle = realtime.toggle_mode;
            drop = realtime.drop_payload;
            realtime.toggle_mode = false;
            realtime.drop_payload = false;
        }
        if (toggle) manager.toggleMode();
        if (drop) manager.dropPayload();
        // no automático o controle fica parado, mas a rampa acompanha
        const commands = realtime.channels.step(input.profile, input.raw, manager.tick_seconds);
        if (manager.mode == .manual) manager.setCommands(.{ .de = commands.de, .da = commands.da, .dr = commands.dr, .thr = commands.thr });
        manager.previous = manager.frame;
        _ = manager.step(manager.tick_seconds);
        if (manager.last) |row| {
            realtime.acquire();
            defer realtime.lock.unlock();
            if (realtime.row_count == max_rows) { // a tela não buscou: perde a mais velha
                realtime.row_start = (realtime.row_start + 1) % max_rows;
                realtime.row_count -= 1;
            }
            realtime.rows[(realtime.row_start + realtime.row_count) % max_rows] = row;
            realtime.row_count += 1;
        }
    }
};
