//! A sala: compartilhar elementos (variantes, regras, pontuação...) entre programas na rede local. Ver o README.md
//! desta pasta. As peças, de baixo para cima:
//! - `packet`: o pacote conferido (marca, versão, tipo, tamanho máximo, CRC-32);
//! - `changes`: a mudança "elemento · campo: antes → depois", a lista "a transmitir" e o histórico;
//! - `border`: o que um programa implementa para compartilhar (ler, aplicar, listar, descrever);
//! - `room`: quem está, quem entra, a ordem do mestre (sem rede: fala com um `Transport`);
//! - `memory` e `lan`: os transportes (na memória, para testes; TCP + anúncio UDP, para o app);
//! - `files`: um arquivo inteiro (o `.aero`) em pedaços, conferido pelo SHA-256 na chegada;
//! - `session`: tudo junto, pronto para um programa usar.
pub const packet = @import("packet.zig");
pub const changes = @import("changes.zig");
pub const border = @import("border.zig");
pub const memory = @import("memory.zig");
pub const lan = @import("lan.zig");
pub const session = @import("session.zig");
pub const work = @import("work.zig");
pub const files = @import("files.zig");
pub const web = @import("web.zig");
pub const browser = @import("browser.zig");

const room_module = @import("room.zig");
pub const Room = room_module.Room;
pub const Transport = room_module.Transport;
pub const Event = room_module.Event;
pub const Identity = room_module.Identity;
pub const Refusal = room_module.Refusal;
pub const RefuseReason = room_module.RefuseReason;
pub const Service = room_module.Service;
pub const Services = room_module.Services;
pub const Member = room_module.Member;
pub const Applied = room_module.Applied;
pub const max_members = room_module.max_members;
pub const Name = room_module.Name;
pub const passwordHash = room_module.passwordHash;
pub const Border = border.Border;
pub const Change = changes.Change;
pub const Value = changes.Value;
pub const Session = session.Session;
