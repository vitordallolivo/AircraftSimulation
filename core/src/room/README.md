# core/src/room — a sala

A sala junta, na mesma rede local (o mesmo Wi-Fi, o laboratório), vários programas do projeto em volta de um mesmo
conjunto de elementos: as variantes de um avião no aerosim, as regras e a pontuação no aeroopt, ou o que mais um programa
quiser compartilhar. Quem abre a sala é o mestre; os outros acham a sala na lista, pedem para entrar e, se o mestre
aceita, recebem o estado inteiro. Cada pessoa muda o próprio programa à vontade. As mudanças vão para uma lista "a
transmitir", uma linha por campo, com o valor antes e depois. Quando a pessoa transmite, o mestre dá um número de ordem
e repassa a todos, e todos aplicam na mesma ordem e ficam iguais. Se duas pessoas mexem no mesmo campo, a que ainda não
transmitiu não é atropelada: a linha dela fica marcada como conflito para ela decidir. Quem está em outra versão do
programa não entra, e os dois lados ficam sabendo qual versão o outro tem.

A sala não sabe o que é uma variante ou uma regra. O programa entrega uma borda (`Border`) com quatro funções: ler um
campo, aplicar uma mudança, listar tudo (para quem entra) e dar o nome legível e a unidade de um campo. Tudo é memória
fixa, e o que chega pela rede é conferido (marca, versão do protocolo, tamanho máximo antes de ler, CRC-32) e só vira
dado, nunca código. Não há servidor de fora: o mestre anuncia a sala por UDP e as conexões são TCP direto. A senha
nunca anda pela rede: o mestre manda um número aleatório a cada pedido de entrada e quem pede devolve o HMAC dele com a
senha resumida, então copiar o pacote de outra pessoa não adianta. Cada senha errada faz aquele computador esperar o
dobro (1 s, 2 s, 4 s...), e depois de 10 erros ele fica bloqueado até a sala fechar. Uma conexão que não vira
participante em 10 s cai, e cada computador abre no máximo 8 conexões, para que conexões paradas não ocupem as vagas.

Quem não tem o programa instalado entra pelo navegador. Na mesma porta da sala, o mestre também responde HTTP: entrega
a página do programa (a pasta `site/` do pacote) e, em `/sala`, abre um WebSocket que leva os mesmos pacotes. Para a
sala, a página é um participante como outro qualquer. O endereço, com um QR code para a câmera do celular, aparece na
janela "Sala…" do mestre, e o WebSocket só aceita a página do próprio mestre (o `Origin` tem de ser o dele).

Além das mudanças campo a campo, a sala leva arquivos inteiros, como o `.aero` de um avião (com o projeto, os perfis e
as hélices dentro). O arquivo vai em pedaços, cada um com o SHA-256 do arquivo todo; quem recebe junta os pedaços e só
entrega o arquivo se o resumo bater. O mestre repassa o que um participante manda aos outros, e quem acaba de entrar
recebe dele o avião aberto.

```mermaid
flowchart TB
    P["programa (aerosim, aeroopt...)<br/>Border: ler, aplicar, listar, descrever"] --> S["Session<br/>achar, abrir, entrar, poll"]
    S --> R["Room<br/>participantes, versão e senha,<br/>ordem do mestre, conflito"]
    R --> C["changes<br/>a transmitir (antes → depois), histórico"]
    R --> T["Transport: mandar bytes"]
    T --> M["memory<br/>testes, sem rede"]
    T --> L["lan<br/>anúncio UDP + TCP, uma thread que só lê por conexão,<br/>prazo para entrar e limite por computador"]
    T --> B["browser<br/>a página no navegador (WebSocket)"]
    L --> W["web<br/>arquivos da página e WebSocket na mesma porta"]
    L --> K["packet<br/>cabeçalho conferido"]
    W --> B
```

| Pacote | De quem para quem |
|---|---|
| pedido de entrada (nome, programa, versão, impressão dos fontes) | participante → mestre |
| desafio (um número aleatório) e a prova (HMAC dele com a senha resumida) | mestre → participante → mestre |
| aceito / recusado (motivo, nome e versão do mestre) | mestre → participante |
| estado inteiro, em pedaços, e o fim dele | mestre → quem entrou |
| lote proposto | participante → mestre |
| lote em ordem (ordem, autor, mudanças) | mestre → todos |
| entrou / saiu | mestre → todos |

O mestre abre a sala com uma variante, a Ana acha a sala pelo anúncio, entra, muda dois campos e transmite (`exemplo.zig`;
sem argumento os dois rodam no mesmo processo; com `-- mestre` e `-- entrar`, em dois terminais ou dois computadores):

```zig
var host_session: room.Session = .{};
var host_table: Table = .{}; // a borda pronta dos testes: elementos e campos numa tabela

try host_table.applyChange(&.{ .action = .create, .kind = try .from("variante"), .element = try .from("Variante B") });
_ = try host_table.edit("variante", "Variante B", "envergadura", .{ .number = 1.5 });
try host_session.host(io, host_table.border(), "Laboratório", "asa", .{ .name = "Mestre", .program = "exemplo", .version = "0.3.2", .sources = sources });
// a cada quadro: host_session.poll(); while (host_session.nextEvent()) |event| ...
//   .join_request => host_session.room.accept(member_id)

// do outro lado: guest_session.find(io); ... guest_session.join(io, guest_session.finder.list()[0], ...)
// .snapshot_done => muda a tabela, room.record(mudança) para cada uma, room.transmit()
```

```
mestre: sala aberta na porta 47800
ana: achei a sala Laboratório de Mestre (exemplo 0.3.2); entrando
mestre: Ana pediu para entrar; aceito
ana: recebi a sala; envergadura = 1,5
ana: a transmitir:
  Variante B · envergadura: 1,5 → 1,62
  Variante B · corda: — → 0,32
mestre: lote 1 de 1, 2 mudança(s):
  Variante B · envergadura: 1,5 → 1,62
  Variante B · corda: — → 0,32
ana: lote 1 de 1, 2 mudança(s):
  Variante B · envergadura: 1,5 → 1,62
  Variante B · corda: — → 0,32
mestre: o participante 1 saiu
mestre: envergadura = 1,62, corda = 0,32
```

As linhas "a transmitir" e as do histórico saem de `changes.formatLine`, o mesmo texto que os popups dos programas
mostram. A sala é a base do compartilhamento de variantes ao vivo no aerosim, das regras e da pontuação do aeroopt e,
depois, da divisão das contas de uma otimização entre os computadores da sala; no navegador, quem entra abre a página
servida pelo próprio mestre e fala com ele pelo mesmo protocolo.
