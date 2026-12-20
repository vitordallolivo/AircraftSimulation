//! Configurações do jogador, guardadas entre uma vez e outra: avião escolhido, sessão (cenário,
//! modo, vento, sloshing, LAPES), curvas do controle, câmera, som e quadros por segundo.
//! Arquivo `.aerocfg` em ZON (`paths.config`; o `config.json` antigo ainda é lido); arquivo ausente, quebrado ou
//! com valores absurdos = padrões.
const std = @import("std");
const session = @import("../sim/session.zig");
const ch = @import("../input/channels.zig");
const storage = @import("storage.zig");
const store_mod = @import("store.zig");
const fz = @import("aircraft").fuzz;

pub const CameraKind = enum { chase, ground, orbit };

pub const CameraSettings = struct {
    start: CameraKind = .chase,
    chase_distance: f64 = 3.5, // × envergadura, atrás
    chase_height: f64 = 0.8, // × envergadura, acima
    fov: f64 = 55, // graus

    pub fn sanitize(c: *CameraSettings) void {
        c.chase_distance = fix(c.chase_distance, 0.8, 15, 3.5);
        c.chase_height = fix(c.chase_height, -0.5, 5, 0.8);
        c.fov = fix(c.fov, 25, 100, 55);
    }
};

pub const max_path = 1024;
/// quantos modos de controle a pessoa pode guardar, e o tamanho do nome de cada um
pub const max_modes = 8;
pub const mode_name_size = 32;

/// um modo de controle guardado: um nome e o perfil inteiro (esquema, curvas, botões e teclas)
pub const ControlMode = struct {
    name_buffer: [mode_name_size + 1]u8 = @splat(0),
    name_length: usize = 0,
    profile: ch.Profile = .{},

    pub fn name(mode: *const ControlMode) [:0]const u8 {
        return mode.name_buffer[0..mode.name_length :0];
    }

    pub fn setName(mode: *ControlMode, text: []const u8) void {
        mode.name_length = @min(text.len, mode_name_size);
        @memcpy(mode.name_buffer[0..mode.name_length], text[0..mode.name_length]);
        mode.name_buffer[mode.name_length] = 0;
    }
};

pub const Settings = struct {
    aircraft_buf: [max_path]u8 = undefined,
    aircraft_len: usize = 0,
    session: session.Session = .{},
    profile: ch.Profile = .{},
    camera: CameraSettings = .{},
    volume: f64 = 0.7, // 0..1
    dev_overlay: bool = false,
    fullscreen: bool = false,
    dark_mode: bool = false, // o modo escuro das telas (o mesmo da gui)
    /// os modos de controle guardados; o "Padrão" não fica aqui (é o perfil de fábrica)
    modes: [max_modes]ControlMode = @splat(.{}),
    mode_count: usize = 0,
    /// o modo em uso (o perfil foi tirado dele); nulo: o Padrão, ou um perfil mexido sem guardar
    active_mode: ?usize = null,

    /// guarda `profile` como um modo novo ("Modo N"); devolve o número dele, ou nulo se já há `max_modes`
    pub fn addMode(s: *Settings, profile: ch.Profile) ?usize {
        if (s.mode_count == max_modes) return null;
        const index = s.mode_count;
        var name_buffer: [mode_name_size]u8 = undefined;
        var number: usize = 1; // o nome livre mais baixo
        const chosen = while (true) : (number += 1) {
            const candidate = std.fmt.bufPrint(&name_buffer, "Modo {d}", .{number}) catch unreachable;
            if (s.findMode(candidate) == null) break candidate;
        };
        s.modes[index] = .{ .profile = profile };
        s.modes[index].setName(chosen);
        s.mode_count += 1;
        s.active_mode = index;
        return index;
    }

    /// apaga o modo `index` (os de depois sobem uma posição)
    pub fn removeMode(s: *Settings, index: usize) void {
        if (index >= s.mode_count) return;
        for (index..s.mode_count - 1) |i| s.modes[i] = s.modes[i + 1];
        s.mode_count -= 1;
        s.active_mode = null;
    }

    fn findMode(s: *const Settings, wanted: []const u8) ?usize {
        for (s.modes[0..s.mode_count], 0..) |*mode, index| if (std.mem.eql(u8, mode.name(), wanted)) return index;
        return null;
    }

    pub fn aircraft(s: *const Settings) []const u8 {
        return s.aircraft_buf[0..s.aircraft_len];
    }

    pub fn setAircraft(s: *Settings, path: []const u8) void {
        const n = @min(path.len, max_path);
        // `path` pode ser o próprio `aircraft()` (reabrir o último avião): cópia que aceita sobreposição
        std.mem.copyForwards(u8, s.aircraft_buf[0..n], path[0..n]);
        s.aircraft_len = n;
    }

    pub fn sanitize(s: *Settings) void {
        s.session.sanitize();
        s.camera.sanitize();
        s.volume = fix(s.volume, 0, 1, 0.7);
        sanitizeProfile(&s.profile);
        s.mode_count = @min(s.mode_count, max_modes);
        for (s.modes[0..s.mode_count]) |*mode| sanitizeProfile(&mode.profile);
        if (s.active_mode) |index| if (index >= s.mode_count) {
            s.active_mode = null;
        };
    }

    /// o texto do arquivo (ZON, ou o JSON antigo) → configurações (o que faltar fica no padrão; texto quebrado = erro)
    pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) !Settings {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const d = store_mod.decode(Disk, arena.allocator(), bytes) catch return error.BadSettings;
        var s: Settings = .{ .session = d.session, .profile = d.profile, .camera = d.camera, .volume = d.volume, .dev_overlay = d.dev_overlay, .fullscreen = d.fullscreen, .dark_mode = d.dark_mode };
        s.setAircraft(d.aircraft);
        for (d.modes[0..@min(d.modes.len, max_modes)]) |saved| {
            s.modes[s.mode_count] = .{ .profile = saved.profile };
            s.modes[s.mode_count].setName(saved.name);
            s.mode_count += 1;
        }
        s.active_mode = d.active_mode;
        s.sanitize();
        return s;
    }

    /// configurações → o texto do arquivo, em ZON (o chamador libera)
    pub fn toText(s: *const Settings, gpa: std.mem.Allocator) ![]u8 {
        var saved: [max_modes]DiskMode = undefined;
        for (s.modes[0..s.mode_count], 0..) |*mode, index| saved[index] = .{ .name = mode.name(), .profile = mode.profile };
        const d: Disk = .{ .aircraft = s.aircraft(), .session = s.session, .profile = s.profile, .camera = s.camera, .volume = s.volume, .dev_overlay = s.dev_overlay, .fullscreen = s.fullscreen, .dark_mode = s.dark_mode, .modes = saved[0..s.mode_count], .active_mode = s.active_mode };
        return store_mod.encode(gpa, d);
    }

    /// lê de `files` (ausente ou quebrado = padrões); sem o `.aerocfg`, lê o `config.json` antigo da mesma pasta
    pub fn load(files: storage.Storage, gpa: std.mem.Allocator, path: []const u8) Settings {
        var legacy_buf: [1200]u8 = undefined;
        const legacy = std.fmt.bufPrint(&legacy_buf, "{s}/config.json", .{std.fs.path.dirname(path) orelse "."}) catch path;
        const bytes = files.read(gpa, path, 1 << 20) catch files.read(gpa, legacy, 1 << 20) catch return .{};
        defer gpa.free(bytes);
        return parse(gpa, bytes) catch .{};
    }

    /// grava (cria a pasta); falha calada — perder a configuração não pode parar o jogo
    pub fn save(s: *const Settings, files: storage.Storage, gpa: std.mem.Allocator, path: []const u8) void {
        const text = s.toText(gpa) catch return;
        defer gpa.free(text);
        files.write(path, text) catch {};
    }
};

/// o formato do arquivo (o caminho do avião como texto)
const Disk = struct {
    aircraft: []const u8 = "",
    session: session.Session = .{},
    profile: ch.Profile = .{},
    camera: CameraSettings = .{},
    volume: f64 = 0.7,
    dev_overlay: bool = false,
    fullscreen: bool = false,
    dark_mode: bool = false, // o modo escuro das telas (o mesmo da gui)
    modes: []const DiskMode = &.{},
    active_mode: ?usize = null,
};

/// um modo de controle no arquivo
const DiskMode = struct {
    name: []const u8 = "",
    profile: ch.Profile = .{},
};

fn fix(v: f64, lo: f64, hi: f64, d: f64) f64 {
    return if (std.math.isFinite(v)) std.math.clamp(v, lo, hi) else d;
}

fn sanitizeCurve(k: *ch.Curve) void {
    k.deadzone = fix(k.deadzone, 0, 0.5, 0.05);
    k.expo = fix(k.expo, 0, 1, 0.3);
    k.rate = fix(k.rate, 0.05, 1, 1);
    k.trim = fix(k.trim, -0.25, 0.25, 0);
}

pub fn sanitizeProfile(p: *ch.Profile) void {
    inline for (.{ "elevator", "aileron", "rudder", "throttle" }) |f| sanitizeCurve(&@field(p, f));
    // um valor estragado volta ao padrão: o curso inteiro do avião
    const lim = ch.deflection_ceiling;
    p.de_max = fix(p.de_max, 0.01, lim, lim);
    p.da_max = fix(p.da_max, 0.01, lim, lim);
    p.dr_max = fix(p.dr_max, 0.01, lim, lim);
    p.button_rate = fix(p.button_rate, 0.2, 20, 4);
}

// ------------------------------------------------------------------ testes
const testing = std.testing;

test "modos de controle: guardar, gravar no arquivo, ler de volta e apagar" {
    var s: Settings = .{};
    var custom: ch.Profile = .{};
    custom.keys.set(.camera, 0, 86); // V
    custom.buttons.bind(.drop, null);
    try testing.expectEqual(@as(?usize, 0), s.addMode(custom));
    _ = s.addMode(.{});
    try testing.expectEqualStrings("Modo 2", s.modes[1].name());
    const text = try s.toText(testing.allocator);
    defer testing.allocator.free(text);
    const back = try Settings.parse(testing.allocator, text);
    try testing.expectEqual(@as(usize, 2), back.mode_count);
    try testing.expectEqualStrings("Modo 1", back.modes[0].name());
    try testing.expectEqual(@as(ch.KeyCode, 86), back.modes[0].profile.keys.camera[0]);
    try testing.expectEqual(@as(?ch.Pad, null), back.modes[0].profile.buttons.drop);
    try testing.expectEqual(@as(?usize, 1), back.active_mode);
    var edited = back;
    edited.removeMode(0);
    try testing.expectEqualStrings("Modo 2", edited.modes[0].name());
    try testing.expectEqual(@as(?usize, 1), edited.addMode(.{}));
    try testing.expectEqualStrings("Modo 1", edited.modes[1].name()); // o nome livre mais baixo
}

test "reabrir o último avião: o caminho vem do próprio buffer" {
    var s: Settings = .{};
    s.setAircraft("../data/aircraft/Asa_voadora.aero");
    s.setAircraft(s.aircraft());
    try testing.expectEqualStrings("../data/aircraft/Asa_voadora.aero", s.aircraft());
    s.setAircraft(s.aircraft()[3..]);
    try testing.expectEqualStrings("data/aircraft/Asa_voadora.aero", s.aircraft());
}

test "ida e volta pelo .aerocfg; o JSON antigo ainda lê; campos faltando ficam no padrão" {
    var s: Settings = .{ .volume = 0.3 };
    s.setAircraft("../data/aircraft/Asa_voadora.aero");
    s.session.scenario = .table;
    s.profile.elevator.expo = 0.6;
    s.camera.chase_distance = 5;
    const j = try s.toText(testing.allocator);
    defer testing.allocator.free(j);
    const r = try Settings.parse(testing.allocator, j);
    try testing.expectEqualStrings("../data/aircraft/Asa_voadora.aero", r.aircraft());
    try testing.expectEqual(session.Scenario.table, r.session.scenario);
    try testing.expectEqual(@as(f64, 0.6), r.profile.elevator.expo);
    try testing.expectEqual(@as(f64, 5), r.camera.chase_distance);
    const p = try Settings.parse(testing.allocator, "{\"volume\": 7, \"fps\": 144, \"outra\": 1}");
    try testing.expectEqual(@as(f64, 1), p.volume);
    try testing.expectError(error.BadSettings, Settings.parse(testing.allocator, "{volume"));
    const zon = try Settings.parse(testing.allocator, ".{ .volume = 7, .fps = 30, .outra = 1 }");
    try testing.expectEqual(@as(f64, 1), zon.volume);
}

test "sem o .aerocfg, lê o config.json antigo da mesma pasta; gravar cria o .aerocfg" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [512]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    var disk: storage.DiskStorage = .{ .io = testing.io };
    const files = disk.storage();
    var path_buf: [600]u8 = undefined;
    try files.write(try std.fmt.bufPrint(&path_buf, "{s}/config.json", .{root}), "{\"volume\": 0.2, \"fps\": 30}");
    const path = try std.fmt.bufPrint(&path_buf, "{s}/aerodrive.aerocfg", .{root});
    const old = Settings.load(files, testing.allocator, path);
    try testing.expectEqual(@as(f64, 0.2), old.volume);
    old.save(files, testing.allocator, path);
    const again = Settings.load(files, testing.allocator, path);
    try testing.expectEqual(@as(f64, 0.2), again.volume); // o "fps" dos arquivos antigos é ignorado
}

fn fuzzParse(_: void, src: *fz.Src) anyerror!void {
    // bytes quaisquer, ou JSON válido com números quaisquer: nunca trava, sempre dentro das faixas
    var buf: [512]u8 = undefined;
    var text: []const u8 = undefined;
    var tbuf: [512]u8 = undefined;
    if (src.boolean()) {
        text = buf[0..src.bytes(&buf)];
    } else {
        text = std.fmt.bufPrint(&tbuf, "{{\"volume\":{d},\"camera\":{{\"fov\":{d},\"chase_distance\":{d}}},\"profile\":{{\"elevator\":{{\"expo\":{d}}}}},\"session\":{{\"wind_from\":{d}}}}}", .{ src.range(-1e9, 1e9), src.range(-1e3, 1e3), src.range(-50, 50), src.range(-5, 5), src.range(-1e6, 1e6) }) catch unreachable;
    }
    const s = Settings.parse(testing.allocator, text) catch |e| {
        try testing.expect(e == error.BadSettings);
        return;
    };
    try testing.expect(s.volume >= 0 and s.volume <= 1);
    try testing.expect(s.camera.fov >= 25 and s.camera.fov <= 100);
    try testing.expect(s.profile.elevator.expo >= 0 and s.profile.elevator.expo <= 1);
    try testing.expect(s.session.wind_from >= 0 and s.session.wind_from < 360);
}

test "fuzz: configurações" {
    try fz.check({}, fuzzParse, .{});
}
