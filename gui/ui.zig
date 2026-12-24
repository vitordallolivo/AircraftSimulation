//! As peças comuns das telas do aerosim e do aeroopt em Zig: cores e fontes, formas, widgets, formulário, gráfico
//! e o laço do programa. O aeroopt usa este módulo tirado daqui (`aeroopt/build.zig`).
pub const theme = @import("theme.zig");
pub const blueprint = @import("blueprint.zig");
pub const widgets = @import("widgets.zig");
pub const form = @import("form.zig");
pub const plot = @import("plot.zig");
pub const ruler = @import("ruler.zig");
/// o mapa do MTOW por x_CG e z_CG, com as réguas que trocam de CG na hora
pub const takeoff_map = @import("takeoff_map.zig");
/// o desenho da pista da Decolagem, para arrastar o x_warning, o z_warning e a mesa
pub const runway_editor = @import("runway_editor.zig");
pub const numbers = @import("numbers.zig");
pub const app = @import("app.zig");
pub const view3d = @import("view3d.zig");
/// as peças de um avião em triângulos para a vista 3D, com o clique que escolhe a peça; precisa do módulo
/// "aircraft_model" do núcleo
pub const aircraft_mesh = @import("aircraft_mesh.zig");
pub const dialogs = @import("dialogs.zig");
pub const room_lobby = @import("room_lobby.zig");
pub const native_dialog = @import("native_dialog.zig");
pub const menus = @import("menus.zig");
pub const jobs = @import("jobs.zig");
pub const panes = @import("panes.zig");
pub const scroll = @import("scroll.zig");
pub const export_file = @import("export.zig");
pub const table = @import("table.zig");
pub const checks = @import("checks.zig");
pub const stage = @import("stage.zig");
pub const system = @import("system.zig");
pub const tex = @import("tex.zig");
pub const undo = @import("undo.zig");
pub const toast = @import("toast.zig");
/// a janela "Planilha…" (importar blocos de um .xlsx) e a prévia de "Exportar → Dados em Excel"; precisa do módulo
/// "design" do núcleo
pub const sheet_window = @import("sheet_window.zig");
/// a regra dos popups: título, gravidade, linhas (texto ou antes → depois), botões e uma fila de um por vez
pub const popup = @import("popup.zig");
/// a janela de início dos programas ("Continuar <projeto>", Abrir…, Projetos da equipe, Novo projeto)
pub const start_window = @import("start_window.zig");
/// escolher datas: dia, mês e ano separados (dd/mm/aaaa), a hora e o calendário de um mês
pub const date_picker = @import("date_picker.zig");
pub const phone = @import("phone.zig");
pub const pointer = @import("pointer.zig");
/// o editor de blocos (qualquer biblioteca do `core.blocks`), quase em tela cheia; precisa do núcleo no módulo
pub const blocks_editor = @import("blocks_editor.zig");
/// o raygui do mesmo build (para os programas que só importam a interface comum)
pub const raygui = @import("raygui");

test {
    _ = numbers;
    _ = takeoff_map;
    _ = runway_editor;
    _ = tex;
    _ = undo;
    _ = popup;
    _ = date_picker;
    _ = export_file;
    _ = phone;
    _ = pointer;
}
