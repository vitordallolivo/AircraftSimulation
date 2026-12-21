# Changelog

Versões da `main`. A regra de versão está em `docs/TRACKING.md` → Versões.

## v0.3.4 (na `0.3_dev`, em andamento)

- O projeto da equipe inteiro vai cifrado para o git: o avião, as variantes, as entregas e as rodadas, não só o Time. No PC de cada membro a pasta continua aberta, e quem baixa o projeto sem a chave da equipe só vê texto embaralhado. A marca do projeto e a lista de chaves ficam abertas, para o programa reconhecer o projeto. O histórico de antes da cifra continua aberto.
- A lista dos Projetos ganhou uma barra lateral com as ações separadas em Projeto, Rede e Conta, e a tabela ocupa o resto da tela. Antes não havia como excluir um projeto pela lista; agora "Excluir" (ou a tecla Delete) pergunta se apaga do PC ou só tira da lista, avisa se há mudanças não enviadas, e a cópia do servidor fica como está.
- As sprints agora se editam e se excluem: clicar na sprint já escolhida (ou clique direito nela) abre nome e datas com "Excluir"; as histórias dela mudam de nome junto ou voltam ao backlog.
- Convidar ficou de um clique: quem entra copia o "código de entrada" nas Configurações e manda ao dono; o dono cola no "Convidar…", e o programa aprova a chave da pessoa, entrega a chave da equipe e, com o projeto no GitHub, convida a pessoa como colaboradora (ou, sem conta no GitHub, cadastra a chave dela como chave de acesso do repositório). Antes, o convite só criava a ficha e a pessoa ficava "sem chave".
- No navegador, "Novo projeto" e "Importar .aero" criam o projeto num repositório privado do GitHub.
- Antes, as histórias, o cronograma e as reuniões do Time iam abertos para o git, e qualquer um com acesso ao repositório lia tudo. Agora vão cifrados com uma chave da equipe, guardada no repositório trancada para cada membro pela chave dele; só quem está no grupo abre. No PC de cada um o Time continua aberto e fora do git.
- A Equipe ganhou a agenda da equipe no Google: um botão cria uma agenda só do projeto e a compartilha com os e-mails dos membros (e com o grupo de e-mail); quem entra depois recebe também. As reuniões novas vão para essa agenda. Antes, mudar ou excluir uma reunião no programa deixava a do Google como estava; agora ela muda ou sai junto, e os convidados são avisados.
- A tela inicial ganhou o desenho de planta: fundo azul quadriculado, as logos dos programas em cima, os projetos deste PC logo abaixo e o carimbo com versão, canal e conta.
- Os Projetos da equipe ganharam as abas Cronograma (tarefas por área, reuniões e prazos), Otimização (as rodadas do aeroopt, com o melhor avião virando variante) e Equipe (membros, chaves aprovadas e reuniões abertas no Google Agenda).
- Dá para criar um projeto da equipe só no PC, sem GitHub, e entrar no GitHub abre o navegador.
- O aerosim abre com uma tela de início: continuar o último projeto, abrir, ir aos Projetos da equipe ou começar um novo. Sem nada para continuar, ele pergunta direto onde gravar.
- No navegador, o aerosim guarda o trabalho na própria página, e na próxima visita oferece continuar de onde parou.
- Os Projetos da equipe também abrem no site: com a conta do GitHub, a equipe lê, entrega, cria e junta variantes sem instalar nada.
- A tela inicial do site agora é a mesma do programa instalado, e, para cada programa, mostra em palavras simples o que muda no navegador.
- Quem hospeda na rede local também serve a tela inicial: outro PC ou o celular entram pelo navegador com o nome e a senha da equipe, sem instalar nada.
- A lista de versões do instalado volta a carregar (antes dava "SyntaxError").
- Antes, as janelas de nome e de token fechavam no mesmo clique que as abria; agora ficam abertas até o OK ou o Enter. O endereço e a senha de quem hospeda se copiam com um clique.
- Entrar no GitHub ficou como no git: o programa mostra um código, o navegador abre e basta aceitar, sem criar token à mão.
- Enviar um projeto para o GitHub abre uma janela que pergunta onde criar (a sua conta ou uma organização), o nome e se é privado; nada vai para lá sem confirmar. Um projeto apagado no GitHub aparece marcado na lista e pergunta se sai da lista, fica só no PC ou abre.
- No Cronograma e na Equipe, tarefa, reunião, prazo e convite ganharam uma janela com um campo para cada coisa, as datas em dia, mês e ano e um calendário ao lado (a tarefa marca nele o início e o fim). A aba Equipe mostra cada pessoa num cartão e as reuniões num calendário.
- Cada pessoa entra com a própria conta do Google, que pode não ser a do GitHub: a reunião vai para a agenda com o Meet e os convites, e a janela sugere os horários livres de quem vai (com "reunião geral" para a equipe inteira). Os e-mails da equipe e a conta ficam só no PC de cada um, nunca no repositório.
- Um projeto da equipe abre direto no aerosim e no aeroopt ("Abrir no aerosim" e "Abrir no aeroopt" no painel do projeto, ou a pasta do projeto pela linha de comando). O aerosim salva de volta na pasta do projeto, e as mudanças aparecem nos Projetos para enviar; o aeroopt grava as rodadas dentro do projeto, sem perguntar a pasta.
- Ao salvar um .aero, o aerosim pergunta se ele vira um projeto da equipe ou continua como arquivo, com a caixa "não perguntar de novo para este arquivo". Virar projeto cria a pasta com o primeiro commit (mesmo num PC sem nome configurado no git) e o aerosim passa a trabalhar nela.
- A Visão do projeto mostra o avião em 3D e a lista das peças. Clicar numa peça, no 3D ou na lista, deixa só ela em destaque e mostra os números dela e as entregas das áreas que trabalham com ela.
- Antes, um projeto criado no próprio programa (Novo projeto, Importar .aero ou "Virar projeto" do aerosim) não tinha a chave de ninguém, e os botões só do dono, como Convidar, ficavam travados até para quem criou. Agora, ao abrir, quem está na marca como dono recebe a chave deste PC nos assinantes, com um commit.
- A aba Equipe ganhou "Sair do Google": a autorização da agenda e o e-mail da conta saem deste PC.
- A tela Versões ganhou o desenho de planta e mostra o nome da versão em uso em palavras ("0.3.4 em desenvolvimento").
- Os quatro aviões de exemplo vêm com todas as análises rodadas e entregues (Aerodinâmica, Estabilidade, Desempenho, Cargas e Estruturas) e com duas variantes cada, então a Visão do projeto já tem o que mostrar ao importar um deles.
- Avisos de atualização: quando sai uma versão nova no canal escolhido, a tela inicial abre um aviso com "Atualizar" (baixa e põe em uso) e a caixa "não avisar desta versão". De cinco em cinco minutos, os projetos com servidor são conferidos, e um projeto com mudanças novas lá ganha um aviso dizendo quantas e de quem, com o botão para trazê-las.
- O aerosim abre sempre sem nada aberto e pergunta: "Continuar" o último projeto, "Abrir…", "Projetos da equipe" ou "Novo projeto" (no navegador também). Antes ele reabria sozinho o último avião, e as etapas do Dimensionamento gravavam por cima dele sem a pessoa perceber. "Novo" no topo agora fecha tudo (avião, variantes, projeto e resultados) e começa um projeto vazio, perguntando onde gravar.
- Os Projetos da equipe ganharam uma barra lateral em duas partes. "A · Projeto" (Visão, Áreas, Massas, Variantes, Evolução, Otimização) continua no programa; "B · Time" (Histórias, Cronograma, Equipe, Reuniões) abre no navegador, numa página servida pelo próprio programa só para este PC. Histórias é um quadro no jeito do Jira, com sprints, pontos, colunas de arrastar e a entrega da área que fecha cada história. Cada mudança na página vira um commit no projeto, como no programa.
- Antes, num PC sem nome configurado no git, entregar num projeto clonado falhava; agora o commit sai com o nome do dono do projeto.
- A tela inicial ganhou "Configurações": entrar e sair do GitHub e do Google deste PC e escolher o arquivo do aplicativo do Google (o JSON baixado do Google Cloud), que fica só neste PC.
- Antes, "Abrir no aerosim" num projeto recém-criado dava "não abriu o projeto: NoAircraft", porque o projeto não tinha avião. Agora o projeto nasce com um avião que leva o nome dele, tanto no "Novo projeto" dos Projetos quanto no aerosim, e um projeto antigo sem avião ganha um ao abrir.
- O aerosim tem um projeto só: o "Novo" do topo e o "Novo projeto" da tela de início pedem o nome e criam um projeto da equipe (pasta, histórico e avião). Antes, as etapas (Perfis, Projetar, Empenagem, Motores e montagem, Estudo rápido) tinham "Novo projeto…" e "Abrir projeto…" próprios, que criavam outro projeto à parte; agora elas só mostram o nome do projeto aberto, e o que se guarda nelas vai para o projeto.
- Salvar num projeto da equipe pergunta o que mudou e guarda a mudança no histórico do projeto. O topo mostra o projeto e a variante aberta.
- "Importar .aero…", no topo do aerosim com um projeto aberto, traz um .aero para dentro do projeto numa variante nova, com o nome do arquivo, e abre essa variante.
- A parte Time dos Projetos (Histórias, Cronograma, Equipe e Reuniões) agora fica dentro do programa, na mesma barra lateral, e não abre mais no navegador. Histórias é um quadro de quatro colunas: arrastar um cartão muda a coluna e as sprints viram botões para filtrar.
- Clicar numa história, numa tarefa, numa reunião ou num prazo abre a janela de editar, onde dá para mudar o título, a data, a hora, as áreas e a pessoa, ou excluir (com confirmação).
- No modo escuro, o texto dos avisos não aparecia no fundo claro; agora aparece.

## v0.3.3 (na `0.3_dev`, fechada em 2026-12-20)

- Cada análise ganhou "Entregar…": o resultado vai junto do avião, com quem entregou e quando, e quem abre em outro PC vê se a entrega está em dia ou desatualizada. O Desempenho e a Missão usam a polar entregue sem rodar a Aerodinâmica de novo.
- A tela inicial ganhou "Projetos da equipe": cada avião vira um repositório git, com a situação de cada área, as massas, o grafo das variantes, a evolução e o Juntar. Os projetos ficam só no PC, no GitHub ou num servidor da rede local que qualquer PC hospeda.
- As salas do aerosim e do aeroopt aceitam quem está no navegador (endereço e QR code), a do aerosim compartilha o avião inteiro, e a senha não pode mais ser repetida por quem escuta a rede.
- Cargas virou seis subabas e surgiu a área Estruturas. As duas pedem só o que é delas, pegam o resto do avião e vão salvas dentro do .aero.
- Cada comando de superfície tem o curso para cima e para baixo, e a trimagem, o piloto automático e o manche do AeroDrive respeitam esse curso.
- No AeroDrive, a física roda em passos fixos de 1/120 s, numa thread própria, e não depende mais do fps. O voo ganhou um horizonte artificial, os menus ficaram no padrão novo, com modo escuro, e a tela "Teclado e controle" troca tudo ali mesmo.
- O aeroopt pergunta em que pasta gravar as rodadas, grava todos os aviões tentados e exporta para o Excel com prévia.
- No navegador, a imagem não fica mais borrada no celular, o "Salvar" do aerosim pergunta onde gravar e o site voltou a montar. No Windows, os programas não abrem mais a janela preta do terminal.
- Correções: o Dimensionamento não apaga mais o que foi mudado na Montagem, a Missão refaz as contas quando o avião muda, e o refino gravado no avião sempre entra nas telas.
- Por dentro: a atmosfera, a gravidade e a corda média passaram a ter uma conta só, as partes comuns foram para o núcleo e para a pasta das telas, e lançar uma versão é só dar merge na `main`.

## v0.3.2 (na `0.3_dev`, fechada em 2026-12-07)

- O aerosim ganhou a janela "Sala…": dois computadores na mesma rede compartilham as variantes do avião ao vivo. Antes de transmitir, um aviso mostra cada campo com o valor de antes e o de depois; quem entra precisa ser aceito, e versões diferentes do programa são recusadas com um aviso.
- "Exportar…" na Aerodinâmica e na Estabilidade gera as planilhas no formato das planilhas da equipe, com prévia.
- Na prévia, dá para escolher quais superfícies vão para a planilha.
- As análises rodam o avião como está na Montagem, mesmo sem salvar, e com a variante escolhida.
- Abrir outro avião ou projeto fecha o que estava aberto, e a linha de cima mostra o avião e o projeto em uso.
- Botão "Novo"; o nome do avião aberto brilha no topo, ao lado do projeto.
- A primeira mudança num avião montado vira uma variante, e uma janela pede o nome dela.
- O `.aero` guarda também o projeto: abrir um avião traz o projeto dele (ou nenhum), e o programa reabre o último `.aero`.
- Num avião sem projeto, as etapas avisam que não mexem nele e oferecem começar ou abrir um projeto.
- As variantes ficam salvas dentro do `.aero`, e a Montagem tem a lista delas para ver cada uma e voltar ao avião montado.
- O instalador do Windows não pede mais administrador: instala na pasta do usuário, com os mesmos atalhos e o desinstalador.
- A tela inicial ganhou "Versões": dá para escolher o canal (oficial ou beta), baixar uma versão nova e voltar para uma anterior sem reinstalar. Ela avisa quando sai versão nova no canal escolhido.
- Toda versão baixada é conferida pelo SHA-256 antes de entrar em uso, e cada programa é conferido de novo antes de abrir: um arquivo corrompido ou alterado não abre, e a versão em uso não muda.
- A tela inicial mostra a versão em uso e de qual código ela foi compilada.
- Começo das salas: os programas na mesma rede passam a poder se achar e compartilhar mudanças entre si, com a lista do que muda (antes → depois), a ordem dada por quem abriu a sala e a recusa de quem está em outra versão. Ainda não aparece nas telas.
- O aeroopt monta a pontuação em blocos ligados, como num diagrama: as grandezas e qualquer valor do avião, as contas, as condições e um bloco de fórmula que aceita a conta escrita (cada nome vira uma entrada). Uma conta inteira pode virar um bloco de fórmula só, e os regulamentos da SAE Brasil 2026 vêm desenhados assim. A pontuação é um arquivo só (.toml): a conta e, no fim dele, o desenho dos blocos; se a conta for mudada à mão, os blocos são refeitos a partir dela.
- O aeroopt abre sem problema nem projeto: dá para montar a otimização logo que o regulamento sai, antes de existir o avião.
- O aeroopt mostra o fluxo da otimização em blocos ("Fluxo…"): as variáveis livres, a busca, as etapas, a nota e o que vem depois. Tirar um bloco desliga a etapa ou prende a variável, e "Padrão" volta ao fluxo de sempre.
- A busca do aeroopt pode ser o algoritmo genético, o CMA-ES ou a evolução diferencial.
- No editor de blocos, clicar numa fórmula abre uma janela que pinta cada parte do texto, sublinha onde está o erro e mostra como a conta é lida (com os parênteses de cada passo e o passo a passo) e o que está ligado em cada entrada. Os textos longos não saem mais das caixas: os títulos dos blocos terminam em "…" e os campos quebram a linha.
- O aeroopt é um arquivo só (problema e projeto juntos, em JSON ou TOML), vem com exemplos prontos da Micro e da Regular 2026, e cada avião aparece nos gráficos assim que termina.
- A configuração da asa (monoplano, biplano, tandem, asa voadora), a geometria, a posição do CG, o acionamento e a deflexão da decolagem, a altura do motor, a inclinação do tubo de cauda, a incidência da empenagem e a pista-alvo viram variáveis do otimizador; cada avião confere a geometria (hélice, carga, chão).
- A decolagem do aeroopt é a simplificada, como no MDO da equipe: o MTOW é a maior massa que passa o obstáculo no fim da pista, a rotação conta a inércia da aceleração e o lastro não reprova mais o avião.
- O fluxo da otimização ficou explícito: Buscas em sequência, cada uma com as próprias etapas, blocos "Se …" que trocam de Busca no meio da rodada, "Voltar para uma Busca" e "Otimizar uma parte" no lugar das buscas que antes ficavam escondidas dentro das etapas.
- O algoritmo genético ganhou as opções do AeroGA (diversidade, elite única, tabu, amostragem inicial) como padrão, ilhas com imigrantes, e as opções valem por Busca.
- A "Sala…" do aeroopt divide as avaliações entre os computadores da rede, e as ilhas do genético podem ficar uma em cada computador.
- Um catálogo único de grandezas, por componente e com nomes em português, serve à pontuação, às restrições e às grandezas criadas pelo usuário; um avião que não fecha nunca passa à frente de um que fecha.
- As pontuações da Micro e da Regular 2026 seguem o regulamento em blocos se/senão: a carga da Micro se divide em água (até 3 garrafas) e LAPES, e o N da Regular para em 3; as condições de voo válido aparecem ligadas na nota.
- O editor de blocos ganhou cores por grupo (no modo claro e no escuro), "Organizar" em colunas com poucas ligações cruzadas, "Reduzir" para juntar blocos repetidos, uma paleta enxuta e blocos de lógica (e, ou, não, entre, está na lista, escolha por caso e repetir).
- Na página do site, o aerosim e o aeroopt saem de "em teste" e ficam ao lado do AeroDrive, e "Carregar avião" aceita o `.aero`.

## v0.3.1 (na `0.3_dev`, fechada em 2026-11-20)

- O avião passa a ser um arquivo `.aero`, com as datas dentro; os botões viram "Abrir…" e "Salvar".
- Um avião só, do projeto à Montagem e às análises.
- "Planilha…" em cada área traz dados de planilhas `.xlsx` da equipe, vistas como no Excel.
- Os dados dos gráficos e o Desempenho exportam para `.xlsx`, com prévia.
- Modo escuro opcional.
- Jeito celular da tela: barra de áreas embaixo, um gráfico por vez e entradas numa folha que sobe.
- No AeroDrive, as preferências ficam em `.aerocfg` e cada voo gravado é só `dados.csv` e `video.mp4`.

## v0.3.0 (PR da `0.2_dev` de 2026-11-19)

A série 0.2 fecha aqui: o aerosim roda inteiro sem Python, com a tela nova.

- Toda a tela, as análises, as etapas de projeto, o instalável, o site e os checks funcionam sem Python. O Python fica
  só para os métodos de fora (lltdrek, AeroSandbox, AVL), opcionais.
- Montagem completa: editar peças, acrescentar e remover, vistas lateral, superior e frontal, arrastar no 3D, variantes,
  Restaurar, Acertar o CG e Ctrl+Z.
- Aerodinâmica: uma lista de métodos para rodar (com o VLM do núcleo), polares de perfil por Reynolds, estol por
  estação e efeito solo pelo VLM.
- Missão: o modo Decolagem acha o MTOW em cada xCG da faixa de CG, mais rápido e com a missão voada no fim.
- Todos os ajustes numéricos (iterações, tolerâncias, malhas) ficam na tela, no "Refino dos Solvers".
- Biblioteca de perfis, motores e hélices compartilhada entre os projetos.
- Gráficos com títulos curtos, matemática em fonte LaTeX, leitura de valor ao clicar e altura ajustável.
- Novas contas no núcleo, ainda sem tela: V-n, esforços na asa, flambagem, divergência, flutter e trem de pouso.
- Contas longas rodam numa thread à parte, sem travar a janela; o Parar corta na hora.
- O aerosim abre no navegador, e a documentação vira um livro no site, com o tracking.

### v0.2.4 (`main`, fechada em 2026-10-30)

- Começa a tela nova em Zig (raylib), igual à antiga em PyQt.
- O aerosim, o aeroopt e o AeroDrive abrem no navegador; o AeroDrive também no celular, com manches na tela.
- Instaladores AppImage e .exe com tela inicial para os três programas.
- Análise de conjunto de asas como no túnel (uma asa, biplano, tandem, canard).
- Cargas ganham a linha sustentadora não linear, que mostra onde o estol começa.

### v0.2.3 (`main`, PR #31)

- O aeroopt ganha a janela, várias buscas (genético, evolução diferencial, CMA-ES, com substituto) e a pontuação da
  Regular 2026.
- O aeroopt confere se o avião voa: estabilidade estática e dinâmica, comandos, decolagem sem estolar e folga ao chão.
- Asas ligadas (tandem, biplano), asa voadora com elevon e caudas em H e em V.
- A decolagem ganha proteção de α no limite de estol de cada avião.
- O voo pode usar outro modelo aerodinâmico (faixas, linha sustentadora ou tabela).
- O código do núcleo fica legível, com nomes claros e erros com nome, sem mudar o resultado.

## v0.2.2 — PR #27

- Entra o mapa do código.

## v0.2.1 — PR #26

- A Missão mostra o passeio do CG e a margem estática ao longo do voo.

## v0.2.0 — fundação fechada (PRs #24–#25)

- Entram os checks de regressão.

## v0.1.x — pilha de branches mesclada (PRs #21–#23)

- Projeto do zero (sprint) por asa, em pasta, e Montagem sem exigir decolagem.
- AVL, importação do XFLR5 e polares com cache.
- Efeito solo e esteira da hélice, ligáveis por avião.
- Carga ao longo da envergadura, com vista 3D.

## v0.1.0 — ponto de partida (`main` em `033bdc1`)

- Simulação 6GDL e GUI com Aerodinâmica, Desempenho, Estabilidade e Montagem.
- AeroDrive.
- Projeto do zero (sprint).
