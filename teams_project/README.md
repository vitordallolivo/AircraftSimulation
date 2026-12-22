# Projetos da equipe

O braço Projetos é a gestão do projeto da equipe, comum a todos os programas (aerosim, aeroopt e os que vierem). Cada
avião da equipe é um repositório git: a principal é o avião aprovado, cada variante é um ramo, e cada área entrega o
seu resultado assinado pela chave do PC. A aba "Projetos da equipe" da tela inicial lê essas entregas e mostra a visão
geral, o estado de cada área, as massas, o grafo das variantes e a evolução, sem rodar nenhuma análise. Os projetos
vêm de uma pasta do PC, da conta do GitHub ou de um servidor na rede local, que qualquer PC da equipe hospeda. Num
projeto com papéis, o capitão cria as áreas e subáreas, e uma variante só entra na principal por um pedido aprovado
por quem revisa cada área mexida.

```mermaid
flowchart LR
    repo[(repositório do projeto)] --> visao[visão da equipe]
    visao --> tela[aba Projetos da tela inicial]
    tela -->|variantes, pedidos, juntar| versionamento[versionamento e assinatura do núcleo]
    tela -->|hospedar, procurar, entrar| rede[servidor na rede local]
    rede --> repo
    versionamento --> repo
```

O que serve para outros módulos fica no núcleo (`core/src/aircraft`): o versionamento pelo git, a junção campo a
campo, a pasta do projeto e o `.aero`, as entregas, a assinatura SSHSIG e a conta do GitHub. Aqui fica só o que é do
braço: a tela (`projects_screen.zig`), a visão da equipe (`team_overview.zig`) e a linha de comando do repositório e
do servidor na rede local (`aircraftsim_repo.py`, só com a biblioteca padrão do Python e o git).

```sh
python teams_project/aircraftsim_repo.py iniciar albatroz --nome "Albatroz 2027"
python teams_project/aircraftsim_repo.py estado albatroz
```
