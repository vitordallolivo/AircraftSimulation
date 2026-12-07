//! Calcular em rede: a sala de cálculo do aeroopt. Quem otimiza abre a sala; os outros computadores da mesma rede
//! entram para ajudar (pela tela, "Ajudar", ou sem janela, `aeroopt --ajudar`) e recebem o contexto da rodada (o
//! problema, o avião de partida, as listas e as pontuações) e, depois, um avião por vez para avaliar. A rodada
//! (`run.Remote`) reparte as avaliações entre as threads daqui e os ajudantes, e o que um ajudante não devolve
//! (saiu da sala) é refeito aqui. Só entra quem está na mesma versão dos fontes (a sala confere).
//!
//! A sessão da sala não é segura entre threads: tudo o que mexe nela passa por `lock` (a tela a cada quadro, a
//! rodada quando reparte). Quem ajuda mexe na sessão só na thread dele.
const std = @import("std");
const builtin = @import("builtin");
const core = @import("aerosim");
const build_info = @import("build_info");
const run_mod = @import("../run/run.zig");
const context_mod = @import("../run/context.zig");

const room = core.room;
const Message = room.work.Message;

/// verdadeiro nos programas de PC (no navegador não há rede local nem threads)
pub const available = !builtin.target.cpu.arch.isWasm();

/// o trabalho especial com que um ajudante avisa que está pronto: o número do contexto e quantas contas faz de uma vez
pub const ready_job: u32 = std.math.maxInt(u32);


/// a borda vazia: a sala de cálculo não compartilha elementos, só a fila de trabalho
const Empty = room.border.SimpleTable(1, 1);

/// quem você é na sala; sem nome, o do usuário do sistema
pub fn identity(name: []const u8) room.Identity {
    var sources: [32]u8 = undefined;
    if (std.fmt.hexToBytes(&sources, build_info.fontes_sha256)) |_| {} else |_| @memset(&sources, 0);
    const system: []const u8 = if (builtin.link_libc) if (std.c.getenv("USER") orelse std.c.getenv("USERNAME")) |user| std.mem.span(user) else "aeroopt" else "aeroopt";
    const chosen = if (name.len > 0) name else system;
    return .{ .name = chosen[0..@min(chosen.len, 31)], .program = "aeroopt", .version = build_info.versao, .sources = sources };
}

fn acquire(lock: *std.atomic.Mutex) void {
    while (!lock.tryLock()) std.atomic.spinLoopHint();
}

/// a pasta com a página do aeroopt para o navegador: `site/` ao lado do programa (no pacote) ou `../web` (o
/// `zig build -Dtarget=wasm32-emscripten` em desenvolvimento); nula se não há
fn openSite(io: std.Io) ?std.Io.Dir {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = std.process.executableDirPath(io, &buffer) catch return null;
    for ([_][]const u8{ "site", "../web" }) |folder| {
        var path: [std.fs.max_path_bytes + 16]u8 = undefined;
        const full = std.fmt.bufPrint(&path, "{s}/{s}", .{ buffer[0..length], folder }) catch continue;
        const dir = std.Io.Dir.cwd().openDir(io, full, .{}) catch continue;
        if (dir.statFile(io, "aeroopt.html", .{})) |_| return dir else |_| dir.close(io);
    }
    return null;
}

// ------------------------------------------------------------------------------------------------ quem otimiza

/// a sala aberta por quem otimiza
pub const Host = struct {
    session: room.Session = .{},
    empty: Empty = .{},
    lock: std.atomic.Mutex = .unlocked,
    /// o contexto da rodada de agora e o número dele (sobe a cada rodada)
    context: []u8 = &.{},
    serial: u32 = 0,
    /// por participante: quantas contas faz de uma vez (0 = ainda não está pronto com o contexto de agora)
    capacity: [room.max_members]u16 = @splat(0),
    in_flight: [room.max_members]u16 = @splat(0),
    /// os pedidos que estão com algum ajudante
    outstanding: [max_outstanding]Outstanding = @splat(.{}),
    /// os resultados que chegaram e a rodada ainda não leu
    results: [max_outstanding]Message = undefined,
    result_head: usize = 0,
    result_count: usize = 0,
    /// os pedidos de quem saiu (a rodada refaz aqui)
    lost: [max_outstanding]u32 = undefined,
    lost_count: usize = 0,
    /// aviões que voltaram de algum ajudante desde que a sala abriu
    done: usize = 0,

    const max_outstanding = 512;
    const Outstanding = struct { used: bool = false, job: u32 = 0, member: u16 = 0 };

    /// verdadeiro com a sala aberta
    pub fn open(host: *const Host) bool {
        return host.session.status == .hosting;
    }

    /// abre a sala `name` na rede local; só entra quem souber a senha
    pub fn start(host: *Host, io: std.Io, name: []const u8, password: []const u8, own_name: []const u8) !void {
        acquire(&host.lock);
        defer host.lock.unlock();
        host.capacity = @splat(0);
        host.in_flight = @splat(0);
        try host.session.host(io, host.empty.border(), name, password, identity(own_name));
        if (openSite(io)) |site| host.session.lan.serveSite(site);
    }

    /// o endereço que o navegador abre para ajudar: o IP desta máquina vem do anúncio da própria sala, que a
    /// procura da janela também ouve (`found`); nulo se a página do navegador não está junto do programa. `encoded`:
    /// o nome da sala em %XX (o QR code), senão como se lê (a linha na janela)
    pub fn pageAddress(host: *const Host, buffer: []u8, found: []const room.lan.FoundRoom, encoded: bool) ?[:0]const u8 {
        if (host.session.lan.site == null) return null;
        const own = &host.session.room;
        // o nome vai codificado (%C3%A7...), para a câmera do celular abrir o endereço como ele é
        var name: [3 * 32]u8 = undefined;
        var name_length: usize = 0;
        for (own.name.slice()) |byte| {
            if (!encoded or std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or byte == '.') {
                name[name_length] = byte;
                name_length += 1;
            } else {
                _ = std.fmt.bufPrint(name[name_length..][0..3], "%{X:0>2}", .{byte}) catch return null;
                name_length += 3;
            }
        }
        for (found) |item| {
            if (item.address.getPort() != host.session.lan.port or !std.mem.eql(u8, item.room_name.slice(), own.name.slice())) continue;
            const bytes = switch (item.address) {
                .ip4 => |ip4| ip4.bytes,
                else => continue,
            };
            return std.fmt.bufPrintZ(buffer, "http://{d}.{d}.{d}.{d}:{d}/aeroopt.html#sala={s}", .{ bytes[0], bytes[1], bytes[2], bytes[3], host.session.lan.port, name[0..name_length] }) catch null;
        }
        return std.fmt.bufPrintZ(buffer, "http://<IP deste computador>:{d}/aeroopt.html#sala={s}", .{ host.session.lan.port, name[0..name_length] }) catch null;
    }

    /// fecha a sala (os ajudantes saem)
    pub fn stop(host: *Host) void {
        acquire(&host.lock);
        defer host.lock.unlock();
        host.session.leave();
        if (host.session.lan.site) |site| site.close(host.session.lan.io);
        host.session.lan.site = null;
        host.capacity = @splat(0);
        host.in_flight = @splat(0);
        host.outstanding = @splat(.{});
        host.result_count = 0;
        host.lost_count = 0;
    }

    /// quantos computadores ajudam agora e quantas contas eles fazem de uma vez
    pub fn helpers(host: *const Host) struct { count: usize, slots: usize } {
        var count: usize = 0;
        var slots: usize = 0;
        for (host.capacity[1..]) |capacity| if (capacity > 0) {
            count += 1;
            slots += capacity;
        };
        return .{ .count = count, .slots = slots };
    }

    /// a cada quadro da tela: recebe o que chegou, aceita quem entra e manda o contexto
    pub fn tick(host: *Host) void {
        if (!host.open()) return;
        acquire(&host.lock);
        defer host.lock.unlock();
        host.pump();
    }

    /// o contexto de uma rodada nova: vai para todos, e cada um avisa quando estiver pronto
    pub fn setContext(host: *Host, bytes: []const u8) void {
        acquire(&host.lock);
        defer host.lock.unlock();
        if (host.context.len > 0) std.heap.page_allocator.free(host.context);
        host.context = std.heap.page_allocator.dupe(u8, bytes) catch &.{};
        host.serial +%= 1;
        host.capacity = @splat(0);
        host.in_flight = @splat(0);
        host.outstanding = @splat(.{});
        host.result_count = 0;
        host.lost_count = 0;
        for (host.session.room.members[1..], 1..) |member, member_id| if (member.state == .accepted) host.sendContext(@intCast(member_id));
    }

    fn sendContext(host: *Host, member_id: u16) void {
        if (host.context.len == 0) return;
        // o número do contexto vai no começo: o ajudante devolve ele no aviso de pronto
        host.session.room.sendJob(member_id, ready_job, std.mem.asBytes(&host.serial)) catch return;
        host.session.room.sendContext(member_id, host.context) catch {};
    }

    /// (com a trava) recebe e trata tudo o que chegou
    fn pump(host: *Host) void {
        host.session.poll();
        while (host.session.nextEvent()) |event| switch (event) {
            .join_request => |member_id| host.session.room.accept(member_id) catch {},
            .member_joined => |member_id| host.sendContext(member_id),
            .member_left => |member_id| host.forget(member_id),
            else => {},
        };
        var message: Message = .{};
        while (host.session.room.work.take(&message)) {
            if (message.member == 0 or message.member >= room.max_members) continue;
            if (message.job == ready_job) {
                if (message.length < 6) continue;
                const serial = std.mem.readInt(u32, message.bytes[0..4], .little);
                const threads = std.mem.readInt(u16, message.bytes[4..6], .little);
                if (serial == host.serial) host.capacity[message.member] = @max(threads, 1);
                continue;
            }
            for (&host.outstanding) |*entry| if (entry.used and entry.job == message.job and entry.member == message.member) {
                entry.used = false;
                host.in_flight[message.member] -|= 1;
                host.done += 1;
                if (host.result_count < host.results.len) {
                    host.results[(host.result_head + host.result_count) % host.results.len] = message;
                    host.result_count += 1;
                }
                break;
            };
        }
    }

    fn forget(host: *Host, member_id: u16) void {
        if (member_id >= room.max_members) return;
        host.capacity[member_id] = 0;
        host.in_flight[member_id] = 0;
        for (&host.outstanding) |*entry| if (entry.used and entry.member == member_id) {
            entry.used = false;
            if (host.lost_count < host.lost.len) {
                host.lost[host.lost_count] = entry.job;
                host.lost_count += 1;
            }
        };
    }

    /// o que a rodada usa para repartir as contas
    pub fn remote(host: *Host) run_mod.Remote {
        return .{ .context = host, .vtable = &.{ .helping = helping, .send = send, .receive = receive, .lost = lostJob, .machines = machines } };
    }

    fn helping(context: *anyopaque) bool {
        const host: *Host = @ptrCast(@alignCast(context));
        if (!host.open()) return false;
        acquire(&host.lock);
        defer host.lock.unlock();
        host.pump();
        return host.helpers().count > 0;
    }

    fn machines(context: *anyopaque) usize {
        const host: *Host = @ptrCast(@alignCast(context));
        if (!host.open()) return 0;
        acquire(&host.lock);
        defer host.lock.unlock();
        return host.helpers().count;
    }

    fn send(context: *anyopaque, job: u32, bytes: []const u8) bool {
        const host: *Host = @ptrCast(@alignCast(context));
        acquire(&host.lock);
        defer host.lock.unlock();
        // quem tem mais vaga sobrando
        var chosen: ?u16 = null;
        var room_left: u16 = 0;
        for (host.capacity[1..], 1..) |capacity, member_id| {
            const left = capacity -| host.in_flight[member_id];
            if (left > room_left) {
                room_left = left;
                chosen = @intCast(member_id);
            }
        }
        const member_id = chosen orelse return false;
        const slot = for (&host.outstanding) |*entry| {
            if (!entry.used) break entry;
        } else return false;
        host.session.room.sendJob(member_id, job, bytes) catch {
            host.forget(member_id);
            return false;
        };
        slot.* = .{ .used = true, .job = job, .member = member_id };
        host.in_flight[member_id] += 1;
        return true;
    }

    fn receive(context: *anyopaque, job: *u32, bytes: []u8, length: *usize) bool {
        const host: *Host = @ptrCast(@alignCast(context));
        acquire(&host.lock);
        defer host.lock.unlock();
        host.pump();
        if (host.result_count == 0) return false;
        const message = &host.results[host.result_head];
        host.result_head = (host.result_head + 1) % host.results.len;
        host.result_count -= 1;
        job.* = message.job;
        const count = @min(message.length, bytes.len);
        @memcpy(bytes[0..count], message.bytes[0..count]);
        length.* = count;
        return true;
    }

    fn lostJob(context: *anyopaque, job: *u32) bool {
        const host: *Host = @ptrCast(@alignCast(context));
        acquire(&host.lock);
        defer host.lock.unlock();
        if (host.lost_count == 0) return false;
        host.lost_count -= 1;
        job.* = host.lost[host.lost_count];
        return true;
    }
};

// ------------------------------------------------------------------------------------------------ quem ajuda

/// em que pé está quem ajuda (a tela e a linha de comando mostram)
pub const HelperStatus = enum(u8) { looking, joining, preparing, working, refused, stopped };

/// quem ajuda: acha a sala, entra, prepara a rodada com o contexto e avalia os aviões pedidos, com uma thread por
/// núcleo. Tudo numa thread só (`help`), que a tela ou a linha de comando chamam
pub const Helper = struct {
    session: room.Session = .{},
    empty: Empty = .{},
    stop: std.atomic.Value(bool) = .init(false),
    status: std.atomic.Value(HelperStatus) = .init(.stopped),
    /// aviões avaliados desde que começou
    done: std.atomic.Value(usize) = .init(0),
    run: ?*run_mod.Run = null,
    /// a sala escolhida (nula: a primeira sala do aeroopt que aparecer), a senha e o nome de quem ajuda
    target: ?room.lan.FoundRoom = null,
    password: [32]u8 = undefined,
    password_len: usize = 0,
    name: [32]u8 = undefined,
    name_len: usize = 0,
    /// o nome da sala em que está ajudando (para a tela)
    room_name: room.Name = .{},
    refusal: room.RefuseReason = .host,
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    serial: u32 = 0,
    /// os pedidos que esperam uma thread, e os resultados que esperam ir
    queue_lock: std.atomic.Mutex = .unlocked,
    jobs: [queue_size]Message = undefined,
    job_count: usize = 0,
    results: [queue_size]Message = undefined,
    result_count: usize = 0,
    working: std.atomic.Value(usize) = .init(0),

    const queue_size = 64;
    const max_threads = 16;

    /// escolhe a sala, a senha e o nome antes de `help` (sala nula: a primeira do aeroopt que aparecer)
    pub fn choose(helper: *Helper, target: ?room.lan.FoundRoom, password: []const u8, name: []const u8) void {
        helper.target = target;
        helper.password_len = @min(password.len, helper.password.len);
        @memcpy(helper.password[0..helper.password_len], password[0..helper.password_len]);
        helper.name_len = @min(name.len, helper.name.len);
        @memcpy(helper.name[0..helper.name_len], name[0..helper.name_len]);
        helper.room_name = if (target) |found| found.room_name else .{};
    }

    /// ajuda até `stop` (bloqueia; rodar numa thread)
    pub fn help(helper: *Helper, io: std.Io, say: ?*const fn ([]const u8) void) void {
        helper.stop.store(false, .release);
        helper.status.store(.looking, .release);
        defer helper.status.store(.stopped, .release);
        defer helper.session.deinit();
        if (helper.target == null) helper.session.find(io) catch return report(say, "não deu para procurar salas nesta rede");
        const password = helper.password[0..helper.password_len];
        const own = identity(helper.name[0..helper.name_len]);
        const threads = std.math.clamp(std.Thread.getCpuCount() catch 1, 1, max_threads);
        var pool: [max_threads]?std.Thread = @splat(null);
        defer {
            helper.stop.store(true, .release);
            for (pool[0..threads]) |thread| if (thread) |started| started.join();
        }
        for (pool[0..threads], 0..) |*thread, slot| thread.* = core.parallel.spawn(worker, .{ helper, io, slot });
        var pending_serial: ?u32 = null;
        while (!helper.stop.load(.acquire)) {
            helper.session.poll();
            if (helper.session.status == .idle and helper.status.load(.acquire) != .refused) {
                helper.status.store(.looking, .release);
                if (helper.target) |found| {
                    if (helper.session.join(io, found, helper.empty.border(), password, own)) {
                        helper.status.store(.joining, .release);
                    } else |_| io.sleep(.fromMilliseconds(500), .awake) catch {};
                } else for (helper.session.finder.list()) |found| {
                    if (!std.mem.eql(u8, found.program.slice(), "aeroopt")) continue;
                    helper.session.join(io, found, helper.empty.border(), password, own) catch continue;
                    helper.room_name = found.room_name;
                    helper.status.store(.joining, .release);
                    report(say, "entrando na sala de cálculo");
                    break;
                }
            }
            while (helper.session.nextEvent()) |event| switch (event) {
                .refused => |reason| {
                    helper.refusal = reason;
                    helper.status.store(.refused, .release);
                    report(say, if (reason == .password) "senha errada" else if (reason == .version) "a sala está em outra versão do aeroopt" else "a sala recusou");
                },
                .member_left => |member_id| if (member_id == 0) report(say, "a sala foi fechada"),
                else => {},
            };
            if (helper.status.load(.acquire) == .refused) {
                io.sleep(.fromMilliseconds(20), .awake) catch {};
                continue;
            }
            var message: Message = .{};
            while (helper.session.room_ready and helper.session.room.work.take(&message)) {
                if (message.job == ready_job) {
                    if (message.length >= 4) pending_serial = std.mem.readInt(u32, message.bytes[0..4], .little);
                    continue;
                }
                helper.enqueue(message);
            }
            // o contexto chegou inteiro: espera as contas em andamento e prepara a rodada
            if (pending_serial) |serial| if (helper.session.room_ready and helper.session.room.work.context_ready and helper.idle()) {
                helper.status.store(.preparing, .release);
                if (helper.prepare(io)) {
                    helper.serial = serial;
                    var ready: [6]u8 = undefined;
                    std.mem.writeInt(u32, ready[0..4], serial, .little);
                    std.mem.writeInt(u16, ready[4..6], @intCast(threads), .little);
                    helper.session.room.sendResult(ready_job, &ready) catch {};
                    helper.status.store(.working, .release);
                    report(say, "pronto: avaliando os aviões da sala");
                } else report(say, "o contexto da rodada não abriu aqui");
                pending_serial = null;
            };
            helper.flush();
            io.sleep(.fromMilliseconds(1), .awake) catch {};
        }
        helper.session.leave();
    }

    fn report(say: ?*const fn ([]const u8) void, text: []const u8) void {
        if (say) |function| function(text);
    }

    fn idle(helper: *Helper) bool {
        acquire(&helper.queue_lock);
        defer helper.queue_lock.unlock();
        return helper.job_count == 0 and helper.working.load(.acquire) == 0;
    }

    fn prepare(helper: *Helper, io: std.Io) bool {
        if (helper.run == null) {
            helper.run = std.heap.page_allocator.create(run_mod.Run) catch return false;
            helper.run.?.* = .{};
        }
        _ = helper.arena.reset(.free_all);
        const memory = helper.arena.allocator();
        const bytes = memory.dupe(u8, helper.session.room.work.contextBytes()) catch return false;
        context_mod.prepareHelper(helper.run.?, io, memory, bytes) catch return false;
        return true;
    }

    fn enqueue(helper: *Helper, message: Message) void {
        acquire(&helper.queue_lock);
        defer helper.queue_lock.unlock();
        if (helper.job_count == queue_size) return; // não cabe: o mestre percebe pela falta e refaz
        helper.jobs[helper.job_count] = message;
        helper.job_count += 1;
    }

    /// manda os resultados prontos (só a thread de `help` mexe na sala)
    fn flush(helper: *Helper) void {
        if (!helper.session.room_ready) return;
        acquire(&helper.queue_lock);
        defer helper.queue_lock.unlock();
        for (helper.results[0..helper.result_count]) |*message| helper.session.room.sendResult(message.job, message.data()) catch {};
        helper.result_count = 0;
    }

    fn worker(helper: *Helper, io: std.Io, slot: usize) void {
        var out: [run_mod.max_message]u8 = undefined;
        while (!helper.stop.load(.acquire)) {
            var job: Message = undefined;
            const got = blk: {
                acquire(&helper.queue_lock);
                defer helper.queue_lock.unlock();
                const run = helper.run orelse break :blk false;
                if (helper.status.load(.acquire) != .working) break :blk false;
                // só pedidos da busca de agora; o primeiro de outra busca troca a busca quando ninguém está fazendo conta
                for (helper.jobs[0..helper.job_count], 0..) |*candidate, index| {
                    const phase = run_mod.phaseOfJob(candidate.data()) orelse continue;
                    if (phase != run.current_phase) {
                        if (index == 0 and helper.working.load(.acquire) == 0 and phase < run.phase_count) run_mod.usePhase(run, phase) else continue;
                    }
                    job = candidate.*;
                    std.mem.copyForwards(Message, helper.jobs[index .. helper.job_count - 1], helper.jobs[index + 1 .. helper.job_count]);
                    helper.job_count -= 1;
                    _ = helper.working.fetchAdd(1, .acq_rel);
                    break :blk true;
                }
                break :blk false;
            };
            if (!got) {
                io.sleep(.fromMilliseconds(2), .awake) catch {};
                continue;
            }
            defer _ = helper.working.fetchSub(1, .acq_rel);
            // um pedido que não serve volta vazio: o mestre refaz a conta em casa
            const result = run_mod.evaluateJob(helper.run.?, io, slot, job.data(), &out) orelse &.{};
            _ = helper.done.fetchAdd(1, .monotonic);
            acquire(&helper.queue_lock);
            defer helper.queue_lock.unlock();
            if (helper.result_count == queue_size) continue;
            helper.results[helper.result_count] = .{ .job = job.job, .length = @intCast(result.len) };
            @memcpy(helper.results[helper.result_count].bytes[0..result.len], result);
            helper.result_count += 1;
        }
    }
};

/// a sala de quem otimiza e a de quem ajuda (memória estática: as filas da sala são grandes)
pub var own_room: if (available) Host else void = if (available) .{} else {};
pub var assistant: if (available) Helper else void = if (available) .{} else {};

// ------------------------------------------------------------------------------------------- ajudar pela página

/// verdadeiro na página do navegador: ali se ajuda a sala do app que serviu a página (`core.room.browser`)
pub const in_page = room.browser.in_page;

/// quem ajuda pela página: o mesmo trabalho do `Helper`, mas sem threads. A tela chama `step` a cada quadro, e cada
/// quadro avalia no máximo um avião, para a página continuar respondendo
pub const PageHelper = struct {
    session: room.browser.PageSession = .{},
    empty: Empty = .{},
    status: HelperStatus = .stopped,
    refusal: room.RefuseReason = .host,
    room_name: room.Name = .{},
    /// aviões avaliados desde que começou
    done: usize = 0,
    run: ?*run_mod.Run = null,
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    serial: u32 = 0,
    pending_serial: ?u32 = null,
    jobs: [queue_size]Message = undefined,
    job_count: usize = 0,
    out: [run_mod.max_message]u8 = undefined,

    const queue_size = 64;

    /// o nome da sala no endereço da página (nulo: a página não veio de um app mestre)
    pub fn pageRoom(buffer: []u8) ?[]const u8 {
        return room.browser.PageSession.roomNameFromPage(buffer);
    }

    /// entra na sala que serviu a página
    pub fn start(helper: *PageHelper, password: []const u8, name: []const u8) bool {
        var buffer: [64]u8 = undefined;
        const room_name = pageRoom(&buffer) orelse return false;
        helper.room_name = room.Name.from(room_name) catch return false;
        helper.session.join(helper.empty.border(), room_name, password, identity(name)) catch return false;
        helper.status = .joining;
        helper.job_count = 0;
        helper.pending_serial = null;
        return true;
    }

    /// sai da sala
    pub fn stop(helper: *PageHelper) void {
        helper.session.leave();
        helper.status = .stopped;
    }

    /// (a cada quadro) recebe, prepara a rodada quando o contexto chega e avalia um avião pedido
    pub fn step(helper: *PageHelper, io: std.Io) void {
        if (helper.status == .stopped) return;
        helper.session.poll();
        while (helper.session.nextEvent()) |event| switch (event) {
            .refused => |reason| {
                helper.refusal = reason;
                helper.status = .refused;
            },
            else => {},
        };
        if (helper.session.status == .idle) {
            if (helper.status != .refused) helper.status = .stopped; // o mestre fechou a sala ou a conexão caiu
            return;
        }
        if (!helper.session.room_ready) return; // o WebSocket ainda está abrindo
        var message: Message = .{};
        while (helper.session.room_ready and helper.session.room.work.take(&message)) {
            if (message.job == ready_job) {
                if (message.length >= 4) helper.pending_serial = std.mem.readInt(u32, message.bytes[0..4], .little);
                continue;
            }
            if (helper.job_count == queue_size) continue; // não cabe: o mestre percebe pela falta e refaz
            helper.jobs[helper.job_count] = message;
            helper.job_count += 1;
        }
        if (helper.pending_serial) |serial| if (helper.session.room.work.context_ready) {
            helper.status = .preparing;
            if (helper.prepare(io)) {
                helper.serial = serial;
                var ready: [6]u8 = undefined;
                std.mem.writeInt(u32, ready[0..4], serial, .little);
                std.mem.writeInt(u16, ready[4..6], 1, .little); // uma conta de cada vez
                helper.session.room.sendResult(ready_job, &ready) catch {};
                helper.status = .working;
            }
            helper.pending_serial = null;
            helper.job_count = 0;
        };
        if (helper.status != .working or helper.job_count == 0) return;
        const run = helper.run orelse return;
        const job = helper.jobs[0];
        std.mem.copyForwards(Message, helper.jobs[0 .. helper.job_count - 1], helper.jobs[1..helper.job_count]);
        helper.job_count -= 1;
        if (run_mod.phaseOfJob(job.data())) |phase| if (phase != run.current_phase and phase < run.phase_count) run_mod.usePhase(run, phase);
        // um pedido que não serve volta vazio: o mestre refaz a conta em casa
        const result = run_mod.evaluateJob(run, io, 0, job.data(), &helper.out) orelse &.{};
        helper.done += 1;
        helper.session.room.sendResult(job.job, result) catch {};
    }

    fn prepare(helper: *PageHelper, io: std.Io) bool {
        if (helper.run == null) {
            helper.run = std.heap.page_allocator.create(run_mod.Run) catch return false;
            helper.run.?.* = .{};
        }
        _ = helper.arena.reset(.free_all);
        const memory = helper.arena.allocator();
        const bytes = memory.dupe(u8, helper.session.room.work.contextBytes()) catch return false;
        context_mod.prepareHelper(helper.run.?, io, memory, bytes) catch return false;
        return true;
    }
};

/// quem ajuda pela página (só existe no navegador)
pub var page_helper: if (in_page) PageHelper else void = if (in_page) .{} else {};

test "sala de cálculo pela rede local: o ajudante dá o mesmo resultado que fazer tudo aqui" {
    const io = std.testing.io;
    const design = @import("design");
    const problem_mod = @import("../problem/problem.zig");
    var project = design.store.open(std.heap.page_allocator, io, "../data/sprint/projeto_s1223.json") catch return error.SkipZigTest;
    defer project.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const memory = arena.allocator();
    var variables = [_]problem_mod.Variable{
        .{ .key = "wing.span", .lower = 1.8, .upper = 2.4, .free = true },
        .{ .key = "wing.taper", .lower = 0.5, .upper = 0.9, .free = true },
    };
    const params = try std.json.parseFromSliceLeaky(std.json.Value, memory,
        \\{"etapas":{"voa":"desligada","superfícies":"desligada","decolagem":"pista","população":8,"gerações":2}}
    , .{});
    const problem: problem_mod.Problem = .{ .variables = &variables, .params = params };
    const NoLists = struct {
        pub fn optionsOf(_: @This(), _: std.mem.Allocator, _: []const u8) ![]const []const u8 {
            return &.{};
        }
    };
    // a rodada só aqui
    const alone = try std.heap.page_allocator.create(run_mod.Run);
    defer std.heap.page_allocator.destroy(alone);
    alone.* = .{};
    defer alone.arena.deinit();
    try run_mod.prepare(alone, io, &problem, project.root, NoLists{});
    alone.workers = 1;
    run_mod.execute(alone, io);

    // a mesma rodada com um ajudante na sala (na mesma máquina, pela rede local)
    const host_room = try std.heap.page_allocator.create(Host);
    defer std.heap.page_allocator.destroy(host_room);
    host_room.* = .{};
    host_room.start(io, "Laboratório", "asa", "mestre") catch return error.SkipZigTest; // sem rede no ambiente do teste
    defer host_room.stop();
    const helping = try std.heap.page_allocator.create(Helper);
    defer std.heap.page_allocator.destroy(helping);
    helping.* = .{};
    helping.choose(null, "asa", "ajudante");
    const thread = try std.Thread.spawn(.{}, Helper.help, .{ helping, io, null });
    defer {
        helping.stop.store(true, .release);
        thread.join();
    }
    // espera o ajudante entrar (o anúncio da sala sai a cada segundo)
    var waited: usize = 0;
    while (host_room.session.room.members[1].state != .accepted and waited < 5000) : (waited += 1) {
        host_room.tick();
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
    if (waited == 5000) return error.SkipZigTest;
    const shared = try std.heap.page_allocator.create(run_mod.Run);
    defer std.heap.page_allocator.destroy(shared);
    shared.* = .{};
    defer shared.arena.deinit();
    try run_mod.prepare(shared, io, &problem, project.root, NoLists{});
    shared.workers = 1;
    host_room.setContext(try context_mod.write(memory, io, shared, &problem, project.root));
    waited = 0;
    while (host_room.helpers().count == 0 and waited < 20000) : (waited += 1) {
        host_room.tick();
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
    try std.testing.expect(host_room.helpers().count == 1);
    shared.remote = host_room.remote();
    run_mod.execute(shared, io);
    const count = alone.evaluated.load(.acquire);
    try std.testing.expectEqual(count, shared.evaluated.load(.acquire));
    const Same = struct {
        fn check(first: f64, second: f64) !void {
            if (std.math.isNan(first) and std.math.isNan(second)) return;
            try std.testing.expectEqual(first, second);
        }
    };
    var assembled: usize = 0;
    for (0..count) |i| {
        try Same.check(alone.nota[i], shared.nota[i]);
        try Same.check(alone.mtow[i], shared.mtow[i]);
        try std.testing.expectEqual(alone.ok[i], shared.ok[i]);
        assembled += @intFromBool(!std.math.isNan(alone.mtow[i]));
    }
    try std.testing.expect(assembled > 0);
    try std.testing.expect(host_room.done > 0); // o ajudante fez parte das contas
}

test "ajudar pela página: fora do navegador não entra e não quebra" {
    const helper = try std.testing.allocator.create(PageHelper);
    defer std.testing.allocator.destroy(helper);
    helper.* = .{};
    try std.testing.expect(!helper.start("", "Ana"));
    helper.step(std.testing.io);
    try std.testing.expectEqual(HelperStatus.stopped, helper.status);
    helper.stop();
}
