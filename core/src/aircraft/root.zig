//! A capacidade "aircraft": o avião como o usuário descreve e tudo o que sai dele sem desenhar nada.
//!
//! - `aircraft`: o formato do avião (leitura e escrita do `.json`/`.aero`) e as variáveis dele;
//! - `aero_file`: o arquivo `.aero` (avião e projeto juntos);
//! - `delivery`: as entregas entre as áreas e o que cada análise lê e usa;
//! - `team_crypto`: os dados da equipe cifrados no git (a chave da equipe lacrada para cada membro);
//! - `versioning`: o versionamento do projeto da equipe (entregar, variantes, atualizar, enviar, juntar);
//! - `field_merge`: a junção campo a campo de dois ZON;
//! - `team_account`: a conta no GitHub, o cofre do token e a chave do PC;
//! - `google_calendar`: a agenda do Google de quem está no PC (a conta e os e-mails nunca vão para o repositório);
//! - `ssh_signature`: a assinatura SSHSIG das entregas (o git chama o programa como chamaria o `ssh-keygen -Y`);
//! - `project_folder`: a pasta do projeto da equipe (repositório git) e a conversão pasta ↔ `.aero`;
//! - `airfoil`: os perfis;
//! - `skeleton`: o esqueleto e as malhas de cada peça;
//! - `features`: o que o avião tem (estol de cada superfície, comandos);
//! - `params`, `mission`, `modifiers`, `methods`: o tradutor do avião para os `Params` do núcleo;
//! - `derived`: o avião derivado uma vez (a CMA, as referências, a massa e o CG), lido por todas as contas;
//! - `catalog`: o catálogo de motores, hélices e baterias;
//! - `templates`: os modelos padrão do avião.
//!
//! O aerosim, o aeroopt e o AeroDrive leem o avião só por aqui (`@import("aircraft")`); nenhum programa importa o
//! outro para isso.
pub const aircraft = @import("aircraft.zig");
pub const aero_file = @import("aero_file.zig");
/// a pasta do projeto da equipe (o repositório git do braço Projetos) e a conversão pasta ↔ `.aero`
pub const project_folder = @import("project_folder.zig");
/// as entregas entre as áreas (resultado + impressão SHA-256 do que leu) e o que cada análise lê e usa
pub const delivery = @import("delivery.zig");
/// o versionamento do projeto da equipe (git como processo filho, ou nenhum)
pub const versioning = @import("versioning.zig");
/// o versionamento do projeto da equipe no navegador, sem git: a página lê e grava no GitHub
pub const web_github = @import("web_github.zig");
/// os papéis do projeto da equipe: capitães, áreas e subáreas, e quem pode pôr o quê na principal
pub const roles = @import("roles.zig");
/// a junção campo a campo de dois ZON (o "Juntar" das variantes)
pub const field_merge = @import("field_merge.zig");
pub const team_account = @import("team_account.zig");
/// a agenda do Google de quem está no PC (login no navegador, reunião com Meet, horários ocupados)
pub const google_calendar = @import("google_calendar.zig");
pub const ssh_signature = @import("ssh_signature.zig");
pub const team_crypto = @import("team_crypto.zig");
pub const airfoil = @import("airfoil.zig");
pub const skeleton = @import("skeleton.zig");
/// o que anda junto com um motor (massas, compartimentos e corpos presos a ele) e a massa do próprio motor
pub const follow = @import("follow.zig");
/// a fuselagem livre: blocos, volumes retos e ligações, escritos no avião como corpos, compartimentos, massas e tubos
pub const free_body = @import("free_body.zig");
pub const arrangements = @import("arrangements.zig");
pub const mold = @import("mold.zig");
pub const features = @import("features.zig");
pub const vec3 = @import("vec3.zig");
pub const fuzz = @import("fuzz.zig");
pub const params = @import("params.zig");
pub const mission = @import("mission.zig");
pub const modifiers = @import("modifiers.zig");
pub const methods = @import("methods.zig");
/// o avião derivado uma vez: a CMA de cada superfície, as referências, a massa e o CG
pub const derived = @import("derived.zig");
/// o catálogo de motores, hélices e baterias
pub const catalog = @import("catalog.zig");
/// os modelos padrão do avião (o "Restaurar" da Montagem e o projeto novo)
pub const templates = @import("templates.zig");

test {
    _ = aircraft;
    _ = aero_file;
    _ = project_folder;
    _ = delivery;
    _ = versioning;
    _ = web_github;
    _ = roles;
    _ = field_merge;
    _ = team_account;
    _ = google_calendar;
    _ = ssh_signature;
    _ = team_crypto;
    _ = airfoil;
    _ = skeleton;
    _ = follow;
    _ = free_body;
    _ = arrangements;
    _ = mold;
    _ = features;
    _ = vec3;
    _ = params;
    _ = mission;
    _ = modifiers;
    _ = methods;
    _ = derived;
    _ = catalog;
}
