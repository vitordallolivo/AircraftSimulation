# A tela inicial (`launcher/`)

Esta é a primeira tela do programa instalado, a mesma do site (o `index` que `web_main.zig` compila para o
navegador): um desenho de planta, com fundo azul quadriculado, as logos dos programas, os projetos do PC e o carimbo
com versão, canal e conta. No site ela abre as páginas de cada programa e diz o que muda no navegador; aqui ela abre os
programas do PC, o aerosim (projetar), o aeroopt (otimizar) e o AeroDrive (pilotar), cada um num processo próprio,
"Carregar avião (.json)" abre o AeroDrive já com o avião escolhido e "Documentação" abre no navegador o site da
documentação: o livro com todos os .md do projeto, o mapa do código e o tracking.

A pasta tem duas partes. Em `core/src/platform/places.zig` (a capacidade "platform" do núcleo) fica a procura de onde estão os programas e os dados, e em `screen.zig` a
tela. O laço do programa, as fontes e o seletor de arquivo vêm das peças comuns das telas (a capacidade `gui`, na raiz do repositório).

## Onde estão os programas (`platform.places`)

No pacote instalado tudo fica numa pasta só: a tela inicial, os três programas e `data/` com os aviões de exemplo e
os perfis. No repositório cada programa está em `<pasta>/zig-out/bin`. A tela inicial procura primeiro ao lado
dela e depois na pasta do programa no repositório, e a pasta dos dados subindo a partir dela até achar
`data/aircraft`. Os programas abrem com essa pasta como pasta de trabalho, que é onde eles procuram os exemplos.
A documentação segue a mesma ideia: primeiro `site/livro.html` ao lado da tela inicial (o pacote) e depois
`zig-out/site/livro.html` na raiz do repositório, que é onde o `zig build docs` a monta. Ela abre com o programa
padrão do sistema (`xdg-open` no Linux, `start` no Windows, `open` no macOS), direto do disco, sem servidor; por isso
o mapa do código leva o grafo embutido na página.

## A tela (`screen.zig`)

Escolhe-se com as setas ou passando o mouse, e abre-se com Enter ou clique. Esc volta ao primeiro item e "Sair"
fecha a tela inicial (os programas abertos continuam). As cores são as do site.

## As versões (`updater.zig`, `versions_screen.zig`)

O item "Versões" troca a versão do programa sem reinstalar. As versões vêm dos Releases do GitHub: a tag `vX.Y.Z` é
oficial e `vX.Y.Z-beta.N` é beta. No canal oficial aparecem só as oficiais, no beta aparecem todas. Escolher uma versão
baixa o zip dela, confere o SHA-256 contra o `.sha256` publicado, extrai numa pasta própria e passa a usá-la. As versões
ficam na pasta do usuário (`%LOCALAPPDATA%\AircraftSimulation\versoes` no Windows, `~/.local/share/AircraftSimulation/versoes`
no Linux), e o arquivo `versao_ativa.txt` ao lado diz qual delas abre. Para voltar a uma anterior, ou à que veio com o
instalador, basta escolhê-la de novo, porque nada é apagado. Cada versão traz um `manifesto.sha256` com o SHA-256 de
cada arquivo. Ele é conferido inteiro ao baixar, e antes de abrir um programa a tela confere o executável dele contra o
manifesto. Isso pega um arquivo corrompido ou trocado, mas não é uma assinatura. A cada compilação, o build gera
o módulo `build_info` com a versão, o `git describe` e o SHA-256 dos fontes, e a tela mostra esses dados para dizer de que
código o programa saiu. Para publicar, basta empurrar a tag: o `.github/workflows/pacotes.yml` monta os zips e cria o
Release (beta se a tag tiver `-beta`).

```mermaid
flowchart LR
    tag[tag vX.Y.Z ou vX.Y.Z-beta.N] --> ci[pacote: zip + .sha256 + manifesto] --> rel[Release no GitHub]
    rel --> lista[Versões: lista do canal] --> baixa[baixa e confere o SHA-256] --> pasta["versoes/&lt;tag&gt;"] --> ativa[versao_ativa.txt]
    ativa --> abre[tela inicial confere o executável e abre]
```

## Como chamar

```sh
python -m ziglang build launcher       # da raiz: monta a documentação, compila e abre
python -m ziglang build docs           # só a documentação, em zig-out/site (-Ddocs=false a tira do build)
cd launcher && python -m ziglang build test         # inclui o fluxo das versões contra um servidor local
cd launcher && AIRCRAFTSIMULATION_RELEASES=http://127.0.0.1:8765/releases python -m ziglang build run   # outra lista de versões (teste)
git tag v0.3.3-beta.1 && git push origin v0.3.3-beta.1   # publica uma beta (o Actions monta e cria o Release)
python -m ziglang build pacote         # o AppImage (Linux); -- --alvo windows faz o instalador .exe
```

O pacote (`zig build pacote`, `tools/pacote.zig`) compila os quatro programas em ReleaseSafe, junta numa pasta com `data/aircraft`,
`data/airfoils`, a página do site e a documentação em `site/`, e daí faz o AppImage (com o `appimagetool`) ou o instalador do
Windows (com o `makensis`, do NSIS), que instala na pasta do usuário, sem pedir administrador, com atalhos no menu Iniciar e na área de trabalho e o desinstalador. O
instalador não tem assinatura digital, então o Windows avisa na primeira vez.

O aerosim faz todas as contas em Zig. Só os métodos de fora do núcleo (lltdrek, AeroSandbox, AVL) são bibliotecas em
Python, chamadas pelo adaptador `aerosim/bridge.py`. Para eles o pacote leva o Python junto, na pasta `app/`: um
Python portátil (`app/python`, do python-build-standalone) com o numpy e essas bibliotecas (o que o pip não achar para
o alvo fica de fora, e a tela avisa que o método não está disponível), o adaptador e uma cópia de `data/`. A tela do
aerosim procura `app/` ao lado dela antes do Python do sistema (`aerosim/gui/python_bridge.zig`). Com isso o pacote
fica grande (as bibliotecas pesam mais que o resto); `--sem-python` monta sem ele. Um programa novo entra na lista
`programs` do `tools/pacote.zig`, num item de `screen.zig` e em `places.Program`.
