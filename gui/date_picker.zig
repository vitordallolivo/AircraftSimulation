//! Escolher datas do jeito brasileiro: os campos dia, mês e ano separados (dd/mm/aaaa), a hora e o minuto, e o
//! calendário de um mês, em que as setas trocam o mês e um clique escolhe o dia. O calendário também mostra uma faixa
//! (do início ao fim de uma tarefa) e marca os dias que têm algo (reuniões, prazos). Os dias contam desde 1970-01-01,
//! como no resto do programa; a conta dos dias civis é a de Howard Hinnant ("chrono-Compatible Low-Level Date
//! Algorithms": days_from_civil e civil_from_days).
const std = @import("std");
const rl = @import("raylib");
const rg = @import("raygui");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

/// uma data civil
pub const Date = struct { year: i64, month: u8, day: u8 };

pub const month_names = [_][]const u8{ "janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro" };
/// as iniciais dos dias da semana, de domingo a sábado
pub const weekday_initials = [_][:0]const u8{ "D", "S", "T", "Q", "Q", "S", "S" };
pub const weekday_names = [_][]const u8{ "dom", "seg", "ter", "qua", "qui", "sex", "sáb" };

/// os dias desde 1970-01-01 de `date` (days_from_civil)
pub fn daysOf(date: Date) i64 {
    const month: i64 = date.month;
    const year = if (month <= 2) date.year - 1 else date.year;
    const era = @divFloor(year, 400);
    const year_of_era = year - era * 400;
    const shifted_month = if (month > 2) month - 3 else month + 9;
    const day_of_year = @divFloor(153 * shifted_month + 2, 5) + @as(i64, date.day) - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100) + day_of_year;
    return era * 146097 + day_of_era - 719468;
}

/// a data civil do dia `days` desde 1970-01-01 (civil_from_days)
pub fn civil(days: i64) Date {
    const shifted = days + 719468;
    const era = @divFloor(shifted, 146097);
    const day_of_era = shifted - era * 146097;
    const year_of_era = @divFloor(day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36524) - @divFloor(day_of_era, 146096), 365);
    const day_of_year = day_of_era - (365 * year_of_era + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100));
    const shifted_month = @divFloor(5 * day_of_year + 2, 153);
    const day = day_of_year - @divFloor(153 * shifted_month + 2, 5) + 1;
    const month = if (shifted_month < 10) shifted_month + 3 else shifted_month - 9;
    return .{ .year = year_of_era + era * 400 + @as(i64, if (month <= 2) 1 else 0), .month = @intCast(month), .day = @intCast(day) };
}

/// quantos dias tem o mês `month` (1 a 12) do ano `year`
pub fn daysInMonth(year: i64, month: u8) u8 {
    return switch (month) {
        4, 6, 9, 11 => 30,
        2 => if (@mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0)) 29 else 28,
        else => 31,
    };
}

/// o dia da semana de `days` (0 = domingo); 1970-01-01 foi uma quinta-feira
pub fn weekday(days: i64) usize {
    return @intCast(@mod(days + 4, 7));
}

/// `dd/mm/aaaa`
pub fn brazilian(buffer: []u8, days: i64) []const u8 {
    const date = civil(days);
    return std.fmt.bufPrint(buffer, "{d:0>2}/{d:0>2}/{d:0>4}", .{ date.day, date.month, @as(u64, @intCast(@max(date.year, 0))) }) catch "";
}

/// a data de dia, mês e ano soltos, se formam uma data que existe
pub fn validDays(year: i64, month: i64, day: i64) ?i64 {
    if (year < 1900 or year > 2200 or month < 1 or month > 12 or day < 1) return null;
    if (day > daysInMonth(year, @intCast(month))) return null;
    return daysOf(.{ .year = year, .month = @intCast(month), .day = @intCast(day) });
}

test "dias civis ida e volta, dia da semana e dd/mm/aaaa" {
    try std.testing.expectEqual(@as(i64, 0), daysOf(.{ .year = 1970, .month = 1, .day = 1 }));
    const christmas = daysOf(.{ .year = 2026, .month = 12, .day = 25 });
    try std.testing.expectEqual(Date{ .year = 2026, .month = 12, .day = 25 }, civil(christmas));
    try std.testing.expectEqual(@as(usize, 5), weekday(christmas)); // 25/12/2026 é uma sexta
    var buffer: [16]u8 = undefined;
    try std.testing.expectEqualStrings("25/12/2026", brazilian(&buffer, christmas));
    try std.testing.expectEqual(@as(u8, 29), daysInMonth(2028, 2));
    try std.testing.expectEqual(@as(u8, 28), daysInMonth(2100, 2));
    try std.testing.expect(validDays(2027, 2, 29) == null);
    try std.testing.expect(validDays(2027, 13, 1) == null);
    var day: i64 = -800;
    while (day < 80000) : (day += 37) try std.testing.expectEqual(day, daysOf(civil(day)));
}

/// o calendário de um mês
pub const Calendar = struct {
    /// o mês mostrado; 0 até a primeira vez que se mostra um dia
    year: i64 = 0,
    month: u8 = 0,

    /// mostra o mês do dia `days`
    pub fn showDay(calendar: *Calendar, days: i64) void {
        const date = civil(days);
        calendar.year = date.year;
        calendar.month = date.month;
    }

    /// a altura que o calendário ocupa numa largura `width`
    pub fn height(width: f32) f32 {
        return 34 + 22 + 6 * @min(width / 7, 34);
    }

    /// desenha o mês em `rect`: hoje com contorno, a faixa de `start` a `end` (ou só `start`) cheia e os dias de
    /// `marked` com um ponto. Devolve o dia clicado
    pub fn draw(calendar: *Calendar, ui: *widgets.Ui, rect: rl.Rectangle, today: i64, start: ?i64, end: ?i64, marked: []const i64) ?i64 {
        if (calendar.month == 0) calendar.showDay(start orelse today);
        const font = ui.fonts.regular;
        // o mês e as setas
        var title_buffer: [40:0]u8 = undefined;
        const title = widgets.format(&title_buffer, "{s} de {d}", .{ month_names[calendar.month - 1], @as(u64, @intCast(@max(calendar.year, 0))) });
        const title_width = theme.textWidth(ui.fonts.bold, title, 16);
        theme.text(ui.fonts.bold, title, rect.x + (rect.width - title_width) / 2, rect.y + 7, 16, theme.colors.ink);
        const back: rl.Rectangle = .{ .x = rect.x, .y = rect.y + 2, .width = 30, .height = 28 };
        const forward: rl.Rectangle = .{ .x = rect.x + rect.width - 30, .y = rect.y + 2, .width = 30, .height = 28 };
        for ([_]rl.Rectangle{ back, forward }, [_][:0]const u8{ "‹", "›" }, [_]i8{ -1, 1 }) |arrow, caption, step| {
            if (ui.hovering(arrow)) widgets.rounded(arrow, 6, theme.colors.selected);
            const caption_width = theme.textWidth(ui.fonts.bold, caption, 22);
            theme.text(ui.fonts.bold, caption, arrow.x + (arrow.width - caption_width) / 2, arrow.y + 1, 22, theme.colors.accent);
            if (ui.clickedIn(arrow)) {
                var month: i64 = @as(i64, calendar.month) + step;
                if (month < 1) {
                    month = 12;
                    calendar.year -= 1;
                } else if (month > 12) {
                    month = 1;
                    calendar.year += 1;
                }
                calendar.month = @intCast(month);
            }
        }
        // os dias da semana
        const cell = @min(rect.width / 7, 34);
        const left = rect.x + (rect.width - cell * 7) / 2;
        var top = rect.y + 34;
        for (weekday_initials, 0..) |initial, index| {
            const column: f32 = @floatFromInt(index);
            const initial_width = theme.textWidth(font, initial, 12);
            theme.text(font, initial, left + column * cell + (cell - initial_width) / 2, top + 2, 12, theme.colors.muted);
        }
        top += 22;
        // os dias
        const first = daysOf(.{ .year = calendar.year, .month = calendar.month, .day = 1 });
        const offset = weekday(first);
        const count = daysInMonth(calendar.year, calendar.month);
        var clicked: ?i64 = null;
        for (0..count) |index| {
            const day = first + @as(i64, @intCast(index));
            const slot = offset + index;
            const box: rl.Rectangle = .{ .x = left + @as(f32, @floatFromInt(slot % 7)) * cell + 2, .y = top + @as(f32, @floatFromInt(slot / 7)) * cell + 2, .width = cell - 4, .height = cell - 4 };
            const in_range = if (start) |from| (if (end) |to| day >= @min(from, to) and day <= @max(from, to) else day == from) else false;
            const edge = (start != null and day == start.?) or (end != null and day == end.?);
            const hovered = ui.hovering(box);
            if (edge) widgets.rounded(box, 6, theme.colors.accent) else if (in_range) widgets.rounded(box, 6, theme.colors.selected) else if (hovered) widgets.rounded(box, 6, theme.colors.field);
            if (day == today and !edge) widgets.roundedLines(box, 6, theme.colors.accent);
            var number: [4:0]u8 = undefined;
            const text = widgets.format(&number, "{d}", .{index + 1});
            const text_width = theme.textWidth(font, text, 14);
            const weekend = slot % 7 == 0 or slot % 7 == 6;
            const color = if (edge) theme.colors.on_accent else if (weekend) theme.colors.muted else theme.colors.ink;
            theme.text(font, text, box.x + (box.width - text_width) / 2, box.y + (box.height - 14) / 2 - 2, 14, color);
            for (marked) |mark| if (mark == day) {
                rl.drawCircleV(.{ .x = box.x + box.width / 2, .y = box.y + box.height - 5 }, 2.2, if (edge) theme.colors.on_accent else theme.colors.warning);
                break;
            };
            if (ui.clickedIn(box)) clicked = day;
        }
        return clicked;
    }
};

/// um campo de número curto (dia, mês, ano, hora, minuto): só dígitos, até `buffer.len` deles
fn numberBox(rect: rl.Rectangle, buffer: [:0]u8, editing: bool) bool {
    const toggled = rg.textBox(rect, buffer, editing);
    // o que não é dígito sai
    var kept: usize = 0;
    for (std.mem.sliceTo(buffer, 0)) |char| if (std.ascii.isDigit(char)) {
        buffer[kept] = char;
        kept += 1;
    };
    @memset(buffer[kept..], 0);
    return toggled;
}

fn parsed(buffer: [:0]const u8) ?i64 {
    return std.fmt.parseInt(i64, std.mem.sliceTo(buffer, 0), 10) catch null;
}

/// os três campos dia / mês / ano
pub const DateFields = struct {
    day: [2:0]u8 = .{ 0, 0 },
    month: [2:0]u8 = .{ 0, 0 },
    year: [4:0]u8 = .{ 0, 0, 0, 0 },
    /// o campo em edição: 0 nenhum, 1 dia, 2 mês, 3 ano
    editing: u2 = 0,

    /// põe nos campos o dia `days`
    pub fn set(fields: *DateFields, days: i64) void {
        const date = civil(days);
        _ = std.fmt.bufPrint(&fields.day, "{d:0>2}", .{date.day}) catch {};
        _ = std.fmt.bufPrint(&fields.month, "{d:0>2}", .{date.month}) catch {};
        _ = std.fmt.bufPrint(&fields.year, "{d:0>4}", .{@as(u64, @intCast(@max(date.year, 0)))}) catch {};
    }

    /// a data dos campos, se ela existe
    pub fn value(fields: *const DateFields) ?i64 {
        return validDays(parsed(&fields.year) orelse return null, parsed(&fields.month) orelse return null, parsed(&fields.day) orelse return null);
    }

    /// desenha `dd / mm / aaaa` a partir de (`x`, `y`); devolve a largura
    pub fn draw(fields: *DateFields, ui: *widgets.Ui, x: f32, y: f32) f32 {
        const boxes = [_]rl.Rectangle{
            .{ .x = x, .y = y, .width = 44, .height = 30 },
            .{ .x = x + 62, .y = y, .width = 44, .height = 30 },
            .{ .x = x + 124, .y = y, .width = 64, .height = 30 },
        };
        const buffers = [_][:0]u8{ &fields.day, &fields.month, &fields.year };
        for (boxes, buffers, 1..) |box, buffer, index| {
            if (numberBox(box, buffer, fields.editing == index)) fields.editing = if (fields.editing == index) 0 else @intCast(index);
            if (index < 3) theme.text(ui.fonts.regular, "/", box.x + box.width + 5, y + 6, 17, theme.colors.muted);
        }
        if (fields.value() == null and fields.year[0] != 0) rl.drawRectangleLinesEx(.{ .x = x - 2, .y = y - 2, .width = 192, .height = 34 }, 1, theme.colors.failure);
        return 188;
    }
};

/// os campos hora : minuto
pub const TimeFields = struct {
    hour: [2:0]u8 = .{ '1', '4' },
    minute: [2:0]u8 = .{ '0', '0' },
    editing: u2 = 0,

    /// os minutos desde a meia-noite, se a hora existe
    pub fn value(fields: *const TimeFields) ?i64 {
        const hour = parsed(&fields.hour) orelse return null;
        const minute = parsed(&fields.minute) orelse return null;
        if (hour < 0 or hour > 23 or minute < 0 or minute > 59) return null;
        return hour * 60 + minute;
    }

    /// desenha `hh : mm` a partir de (`x`, `y`); devolve a largura
    pub fn draw(fields: *TimeFields, ui: *widgets.Ui, x: f32, y: f32) f32 {
        const boxes = [_]rl.Rectangle{ .{ .x = x, .y = y, .width = 44, .height = 30 }, .{ .x = x + 62, .y = y, .width = 44, .height = 30 } };
        const buffers = [_][:0]u8{ &fields.hour, &fields.minute };
        for (boxes, buffers, 1..) |box, buffer, index| {
            if (numberBox(box, buffer, fields.editing == index)) fields.editing = if (fields.editing == index) 0 else @intCast(index);
        }
        theme.text(ui.fonts.regular, ":", x + 50, y + 5, 17, theme.colors.muted);
        if (fields.value() == null) rl.drawRectangleLinesEx(.{ .x = x - 2, .y = y - 2, .width = 110, .height = 34 }, 1, theme.colors.failure);
        return 106;
    }
};
