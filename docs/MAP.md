# Mapa do código

Gerado por `zig build mapa` — **não editar à mão** (`zig build mapa -- --check` acusa quando está desatualizado).
Formato: `arquivo` — primeira linha da documentação; depois os nomes públicos com a linha (`nome:linha`).
Regras e decisões do projeto: `.claude/CLAUDE.md`. O que falta e a ordem: `docs/TRACKING.md`.

## Python · `aerosim`

- `aerosim/__init__.py` — aerosim em Python: só o adaptador dos métodos de fora do núcleo (lltdrek, AeroSandbox e AVL, que são bibliotecas
- `aerosim/bridge.py` — O adaptador dos métodos de fora do núcleo: lltdrek, AeroSandbox (VLM, AeroBuildup, LiftingLine) e AVL, que são
  `solver:40`, `model_of:52`, `polar:60`, `loads:82`, `plain:99`, `answer:114`, `call_in_browser:133`, `main:141`

## Python · `aerosim/aero`

- `aerosim/aero/__init__.py` — Os métodos de fora do núcleo, sobre o modelo universal: lltdrek (linha sustentadora não linear), AeroSandbox (VLM,
- `aerosim/aero/asb_solver.py` — AeroSandbox (Sharpe, MIT): três métodos sobre o mesmo modelo universal.
  `class AsbTranslator:31`, `class AsbVLMSolver:110`, `class AsbBuildupSolver:120`, `class AsbLiftingLineSolver:129`, `class AsbVLMLoads:175`
- `aerosim/aero/avl_solver.py` — AVL (Drela e Youngren, MIT; GPL): malha de vórtices em ferradura com superfícies de comando.
  `avl_exe:44`, `has_optvl:51`, `class AvlTranslator:68`, `class AvlSolver:136`
- `aerosim/aero/base.py` — Polar e derivadas comuns a todos os solvers: cada um só implementa `evaluate` (pontos de voo
  `class AeroSolverBase:23`
- `aerosim/aero/geometry.py` — Utilidades dos tradutores: eixos dos solvers externos, viscosidade/Reynolds, tabela de volumes
  `nu_air:34`, `reynolds:38`, `to_xz_up:42`
- `aerosim/aero/lltdrek_solver.py` — lltdrek (https://github.com/kuodrek/lltdrek, MIT): linha sustentadora não linear
  `class LltdrekTranslator:89`, `class LltdrekSolver:138`
- `aerosim/aero/sections.py` — Polar 2D dos perfis (camada abaixo dos métodos 3D): uma fonte por `ISectionPolar` e um cache só.
  `model_polar:58`, `neuralfoil_polar:69`, `read_polar_file:77`, `class ModelSection:115`, `class NeuralFoilSection:122`, `class FileSection:138`, `cache_dir:165`, `airfoil_key:169`, `clear_cache:221`, `section_polar:232`, `write_lltdrek_polar:254`

## Python · `aerosim/interfaces`

- `aerosim/interfaces/__init__.py` — Os contratos dos métodos de fora: a polar (`aero.py`) e o tradutor de cada método (`translator.py`).
- `aerosim/interfaces/aero.py` — Interface dos solvers aerodinâmicos (comparativo da aba Aerodinâmica).
  `class FlightPoint:26`, `class AeroCase:39`, `class AeroPolar:54`, `class IAeroSolver:72`, `class ISectionPolar:101`
- `aerosim/interfaces/translator.py` — Tradutores: modelo universal (`aerosim.model.universal.AircraftModel`) <-> formato de cada solver.
  `class IModelTranslator:21`

## Python · `aerosim/model`

- `aerosim/model/__init__.py` — O modelo do avião que os métodos de fora recebem: a configuração (`aircraft.py`) e o modelo universal
- `aerosim/model/aircraft.py` — Modelo de dados da aeronave (a "Aircraft Data").
  `class WingSection:25`, `class ControlSurface:42`, `mix_role:64`, `panel_mix:70`, `class WingDevice:80`, `class LiftingSurface:101`, `new_group_id:182`, `rect_sections:204`, `class Fuselage:212`, `class TailBoom:228`, `class PropulsionUnit:264`, `class GearLeg:284`, `class LandingGear:294`, `class SloshTank:330`, `class Payload:358`, `class Ballast:375`, `class PointMass:385`, `class MassModel:394`, `class Airfield:410`, `class Environment:447`, `class Takeoff:474`, `class Autopilot:490`, `class PerformanceData:540`, `class SimSettings:553`, `class Aircraft:568`
- `aerosim/model/airfoil.py` — Perfis: leitura de .dat (Selig ou Lednicer), gerador NACA 4 dígitos e teoria de
  `class Airfoil:14`, `naca4:51`, `read_dat:73`, `write_dat:93`, `camber_line:100`, `thin_airfoil:114`, `flap_effectiveness:126`, `helmbold:133`
- `aerosim/model/atmosphere.py` — Atmosfera padrão (ISA, troposfera) para a altitude-densidade (AD).
  `isa_density:15`, `density_altitude:21`
- `aerosim/model/catalog.py` — Itens de catálogo: motores, hélices e baterias (vários por arquivo).
  `class Motor:8`, `class Propeller:21`, `class Battery:34`, `class ThrustPoly:54`, `class Catalog:94`, `generic_propeller:133`, `builtin_catalog:150`
- `aerosim/model/devices.py` — Geometria dos dispositivos de asa (winglet, winglet para baixo, placa de ponta, cerca).
  `class Leg:22`, `attach_point:44`, `legs:52`, `device_area:77`
- `aerosim/model/features.py` — O que a aeronave tem — as abas de análise usam isto para decidir o que mostrar.
  `class Features:14`, `features:89`
- `aerosim/model/massprops.py` — Massa seca da aeronave: base (com inércia própria) + massas pontuais (Steiner).
  `point_items:12`, `dry_mass:63`
- `aerosim/model/mission.py` — Percurso como uma corrente de pernas (retas e curvas).
  `auto_radius:20`, `class Leg:26`, `class MissionEvent:41`, `class Mission:48`, `circuit:121`, `short_circuit:145`, `takeoff_runway:156`, `level_turn:161`
- `aerosim/model/modifiers.py` — Modificadores: metodologias da literatura que mudam a aerodinâmica do avião inteiro (efeito solo, esteira
  `class ParamInfo:28`, `class KindInfo:37`, `class Modifier:87`, `default_modifiers:105`, `active:110`, `ground_method:114`, `additive:120`, `problems:124`, `describe:137`, `is_default:148`, `not_exported:154`, `native:178`
- `aerosim/model/serialize.py` — dataclass <-> dicionário (genérico, guiado pelas anotações de tipo).
  `to_dict:10`, `from_dict:52`
- `aerosim/model/universal.py` — Modelo universal da aeronave — construído UMA vez a partir da configuração (`Aircraft`) e
  `class Control:31`, `class Station:41`, `class SurfaceModel:50`, `class AircraftModel:129`, `strip_coeffs:246`, `wing_downwash:289`, `build_model:362`

## Zig · núcleo (`core/src`)

**core/src/**

- `core/src/abi.zig` — Esquema das estruturas exportadas, gerado em comptime por reflexão.
- `core/src/aerosim.zig` — Documentação do núcleo do aerosim (`zig build docs`): todas as pastas de `core/src`, uma por seção.
  tipos `math:17`, `physics:25`, `modifiers:38`, `collision:48`, `control:53`, `sim:60`, `loads:74`, `structures:89`, `sizing:99`, `optim:113`, `geometry:129`, `util:134`
- `core/src/bench.zig` — Benchmarks exportados (o Python cronometra): funções matemáticas isoladas com tabelas
  tipos `Kind:9`
  fn `math:80`, `dynamics:98`
- `core/src/constants.zig` — As constantes físicas do projeto num lugar só, cada uma com a fonte.
  tipos `isa:12`
- `core/src/exemplo.zig` — O exemplo do README do núcleo: os limites de tamanho e os canais que cada corrida grava.
  fn `main:6`
- `core/src/interface.zig` — A interface conferida em comptime: o molde dos registros do projeto.
  tipos `Declaration:11`
  fn `require:18`, `has:33`
- `core/src/lib.zig` — O núcleo como módulo Zig (para programas em Zig, como o aerodrive): os mesmos tipos e funções
  tipos `structures:86`, `optim:98`
- `core/src/limits.zig` — Limites de compilação. Toda a memória do núcleo é estática e dimensionada aqui:
  tipos `Group:18`
  fn `groupIndex:30`
- `core/src/methods.zig` — Os métodos de cálculo do voo, juntos: quem dá as forças, qual linha sustentadora e quanto refino.
  tipos `Methods:12`
  fn `label:34`, `choices:53`, `byName:64`
- `core/src/numerics.zig` — O refino numérico dos solvers do núcleo num lugar só: quantas iterações, que tolerância, que passo.
  tipos `Numerics:11`, `Solver:176`, `Info:198`
  fn `solverTitle:179`, `count:282`
- `core/src/opt.zig` — Otimizações em avaliação (`-Dopt`): cada uma é um bit, desligado por padrão (ver core/OTIMIZACOES.md).
  tipos `Opt:5`
- `core/src/root.zig` — Interface C ABI do núcleo (o que o Python chama via ctypes).
  fn `abiCode:53`
  **ABI (92 exports)** `aerosim_abi_version`, `aerosim_schema`, `aerosim_probe_ground`, `aerosim_probe_slipstream`, `aerosim_aero_coeffs_thrust`, `aerosim_aero_coeffs_at`, `aerosim_tube_panel_hits`, `aerosim_tube_point_hits`, `aerosim_prop_state`, `aerosim_panel_states`, `aerosim_panel_states_llt`, `aerosim_wing_sweep`, `aerosim_wing_sweep_summary`, `aerosim_reynolds`, `aerosim_aero_coeffs_llt`, `aerosim_schema_hash`, `aerosim_acquire`, `aerosim_release`, `aerosim_params`, `aerosim_params_reset`, `aerosim_configure`, `aerosim_reset_ground`, `aerosim_reset_air`, `aerosim_run`, `aerosim_events`, `aerosim_time`, `aerosim_snapshot_size`, `aerosim_snapshot_save`, `aerosim_snapshot_load`, `aerosim_mass_props`, `aerosim_aero_coeffs`, `aerosim_aero_coeffs_ex`, `aerosim_linearize`, `aerosim_linearize_slosh`, `aerosim_autotune`, `aerosim_prop_point`, `aerosim_trim`, `aerosim_performance`, `aerosim_envelope`, `aerosim_envelope_curve`, `aerosim_simple_perf`, `aerosim_bench_math`, `aerosim_bench_dynamics`, `aerosim_fast_math`, `aerosim_expr_check`, `aerosim_expr_eval`, `aerosim_ground_runs`, `aerosim_ground_mtow`, `aerosim_motor_prop_thrust`, `aerosim_motor_prop_points`, `aerosim_section_check`, `aerosim_section_torsion`, `aerosim_buckling`, `aerosim_gear_frame`, `aerosim_gear_landing`, `aerosim_vn_diagram`, `aerosim_vn_envelope`, `aerosim_span_internal`, `aerosim_aeroelastic`, `aerosim_beam_modes`, `aerosim_flutter`, `aerosim_sizing_eval`, `aerosim_sizing_optimize`, `aerosim_sizing_name`, `aerosim_sizing_defaults`, `aerosim_geometry_check`, `aerosim_ga_init`, `aerosim_ga_next`, `aerosim_cma_init`, `aerosim_cma_ask`, `aerosim_cma_tell`, `aerosim_de_init`, `aerosim_de_trials`, `aerosim_de_trials_with`, `aerosim_de_select`, `aerosim_local_fit`, `aerosim_rbf_fit`, `aerosim_rbf_eval`, `aerosim_lhs`, `aerosim_repair_step`, `aerosim_eps_level`, `aerosim_eps_worse`, `aerosim_bandit_state_len`, `aerosim_bandit_init`, `aerosim_bandit_pick`, `aerosim_bandit_update`, `aerosim_normative`, `aerosim_lem_box`, `aerosim_box_sample`, `aerosim_sens_tolerance`, `aerosim_morris_design`, `aerosim_morris_effects`
- `core/src/tecnicas.zig` — Bancada das técnicas de otimização (tarefa G27): cada técnica roda a conta de hoje do núcleo e a candidata no
  fn `main:436`
- `core/src/tests.zig` — Todos os testes do núcleo, por grupo. `zig build test` roda tudo; `-Dgrupo=math` roda só um grupo e
- `core/src/types.zig` — Estruturas trocadas com o Python (C ABI, `extern struct`).
  tipos `ThrustModel:22`, `PolyVariable:31`, `AeroModel:47`, `LiftingLineMethod:58`, `Refinement:70`, `Surface:80`, `GroundSettings:131`, `GroundTable:147`, `PropUnit:164`, `GearKind:206`, `Gear:216`, `TankShape:225`, `Tank:238`, `Segment:254`, `EventKind:275`, `Event:284`, `Pad:288`, `Payload:297`, `Environment:308`, `Takeoff:320`, `Pilot:338`, `Autopilot:348`, `AeroTable:397`, `LltCache:430`, `Command:445`, `Params:447`, `PanelState:566`, `SweepSummary:586`, `Events:594`, `LogRow:636`, `AeroCoeffs:750`, `PropPoint:765`, `MassProps:777`, `TrimKind:785`, `TrimPoint:796`, `PerfRow:813`

**core/src/aircraft/**

- `core/src/aircraft/aero_file.zig` — O arquivo `.aero`: um avião inteiro num arquivo só, no lugar dos vários `.json`. Por dentro é um zip (como o
  tipos `Manifest:33`, `Part:43`, `Stamp:46`, `Loaded:51`, `Document:149`
  fn `looksLike:71`, `isoNow:76`, `createdOf:87`, `write:95`, `writeDocument:102`, `rewrite:122`, `manifestText:135`, `parseManifest:140`, `readDocument:152`, `canonicalJson:192`, `read:197`
- `core/src/aircraft/aircraft.zig` — Leitura do arquivo do avião salvo pela GUI (`data/aircraft/*.json`, "meus aviões").
  tipos `Section:13`, `Control:21`, `Device:65`, `Airfoil:82`, `Surface:93`, `BodyStation:131`, `BodySection:134`, `PlateFace:138`, `Plate:142`, `Fuselage:154`, `Compartment:260`, `Boom:284`, `Propeller:314`, `Motor:315`, `Battery:316`, `ThrustPoly:327`, `Propulsion:340`, `MotorDuty:369`, `GearLeg:370`, `Wheel:375`, `WheelKind:389`, `PlacedWheel:392`, `Gear:398`, `Tank:448`, `Payload:469`, `PointMass:485`, `Mass:486`, `Environment:497`, `Takeoff:516`, `NamedValue:518`, `AeroTableData:522`, `SimSettings:531`, `Autopilot:533`, `Leg:578`, `MissionEvent:591`, `Mission:592`, `Ballast:602`, `Airfield:603`, `Modifier:621`, `Performance:636`, `JointKind:648`, `Joint:651`, `Transport:654`, `BlockSide:679`, `Block:684`, `Volume:705`, `LinkKind:720`, `Link:723`, `MoldAnchor:734`, `MoldSettings:737`, `MoldCell:755`, `Aircraft:764`, `limits:825`, `Diag:861`, `Loaded:875`
  fn `mixedAirfoils:16`, `kindGains:55`, `parse:885`, `validate:956`, `semispan:1099`, `sortedSections:1106`, `sectionAt:1118`, `tailOnBoom:1131`, `mountPoint:1149`, `applyMounts:1183`
- `core/src/aircraft/airfoil.zig` — Perfil 2D (x/c, y/c): NACA de 4 dígitos pelo nome ou as coordenadas do arquivo do avião.
  tipos `Profile:13`
  fn `nacaDigits:23`, `naca4:39`, `forDrawing:79`, `invert:95`, `full:102`, `thinAirfoil:126`, `flapEffectiveness:176`, `helmbold:183`, `split:190`
- `core/src/aircraft/arrangements.zig` — Todos os tipos de fuselagem que um conjunto de blocos permite. Não há lista de tipos: o gerador passa por todas as
  tipos `Placement:28`, `Arrangement:53`, `Result:64`, `Options:72`
  fn `generate:260`, `writeSvg:493`
- `core/src/aircraft/catalog.zig` — Itens de catálogo em Zig (o par de `catalog.py`): motores, hélices e baterias que já vêm com o programa.
  tipos `Motor:9`, `Propeller:29`, `Battery:45`, `UserItems:226`, `Catalog:233`
  fn `find:217`, `parseMotor:319`, `writeMotor:347`, `parseBattery:353`, `writeBattery:379`, `parsePropeller:406`
- `core/src/aircraft/delivery.zig` — Entregas entre as áreas: o resultado que uma área passa adiante, com a impressão SHA-256 do que ela leu.
  tipos `Area:20`, `Requirement:43`, `Value:78`, `Used:81`, `Graph:84`, `Delivery:87`, `State:204`, `Store:242`
  fn `requirementOf:72`, `partName:122`, `curvePartName:127`, `toZon:132`, `parse:140`, `collect:147`, `find:163`, `fingerprint:170`, `isCurrent:214`, `stateOf:224`, `outdated:234`, `fingerprintAircraft:296`, `tableData:306`
- `core/src/aircraft/derived.zig` — O avião derivado uma vez: a corda média aerodinâmica (CMA) de cada superfície, as referências S, c e b, a massa
  tipos `MeanChord:18`, `Model:54`
  fn `chordAndStation:25`, `meanChord:44`, `revision:95`
- `core/src/aircraft/features.zig` — O que a aeronave tem — para as telas se montarem sozinhas: quais canais de comando existem
  tipos `Channel:12`, `Features:28`, `Focus:162`
  fn `detect:64`, `controlLimit:98`, `stallLimit:146`, `focus:164`
- `core/src/aircraft/field_merge.zig` — A junção campo a campo de dois ZON (o "Juntar" do braço Projetos): quando o git acusa conflito num arquivo do
  tipos `Conflict:17`, `Result:27`, `Winner:69`, `Change:216`
  fn `mergeText:30`, `merge3:35`, `follow:74`, `same:173`, `diffText:220`, `diffJson:228`, `choose:261`, `toZon:279`, `valueText:284`
- `core/src/aircraft/follow.zig` — O que anda junto com um motor. Uma massa pontual, um compartimento ou um corpo com `follow = "motor 1"` anda com
  tipos `Followers:20`, `MassPoints:116`
  fn `of:33`, `moved:65`, `movedBodyCopy:106`, `motorMassPoints:119`, `repeatedMass:125`
- `core/src/aircraft/free_body.zig` — A fuselagem livre: o avião descreve blocos (a carga, a elétrica num bloco só, o motor...), cada um numa posição ou
  tipos `Box:29`, `Placed:66`, `Problem:69`, `Built:76`
  fn `place:97`, `boxDragArea:165`, `build:200`, `describe:341`
- `core/src/aircraft/fuzz.zig` — Fuzzing dos módulos.
  tipos `Src:15`
  fn `check:56`, `checkScaled:65`
- `core/src/aircraft/google_calendar.zig` — A agenda do Google de quem está no PC: entrar com a própria conta do Google (que não precisa ser a do GitHub),
  tipos `Config:19`, `Pkce:38`, `Loopback:127`, `Tokens:184`, `Primary:290`, `Event:300`, `Created:339`, `Sharee:409`, `Busy:434`, `BusyAnswer:454`
  fn `authUrl:82`, `parseCallback:101`, `exchange:261`, `refresh:276`, `primary:292`, `eventJson:312`, `createEvent:351`, `updateEvent:362`, `deleteEvent:384`, `createCalendar:398`, `shareJson:412`, `share:426`, `minutesOf:437`, `busy:458`, `freeStarts:511`
- `core/src/aircraft/methods.zig` — Os métodos fixos do AeroDrive, num lugar só.
- `core/src/aircraft/mission.zig` — Percurso -> segmentos, eventos e mesas/plataformas do núcleo (`aerosim/model/mission.py` e
  fn `autoRadius:13`, `segments:20`, `events:76`, `pads:92`
- `core/src/aircraft/modifiers.zig` — Os modificadores do arquivo do avião -> os campos do núcleo (`Params.ground`, `Params.mods`), em Zig.
  fn `fill:39`, `groundSettings:66`
- `core/src/aircraft/mold.zig` — A fuselagem por molde: uma família desenhada numa grade, sem medidas. Cada casa diz qual bloco fica ali (a carga, a
  tipos `Anchor:23`, `Mold:35`, `ProblemKind:53`, `Problem:70`, `Built:73`
  fn `ofAircraft:43`, `build:92`, `apply:250`, `describe:346`
- `core/src/aircraft/params.zig` — Avião (arquivo da GUI) -> parâmetros do núcleo (`types.Params`), em Zig.
  tipos `Info:34`, `Coeffs:103`, `DryMass:341`
  fn `area:51`, `span:61`, `mac:66`, `macLeadingEdge:71`, `firstSurface:81`, `references:87`, `props2d:109`, `coeffs:165`, `wingDownwash:187`, `dryMass:368`, `fill:451`, `setup:612`, `setupWith:618`, `calibrate:631`, `staticCharacteristics:656`, `fillAeroTable:872`
- `core/src/aircraft/project_folder.zig` — A pasta do projeto da equipe: o projeto como um repositório git (braço Projetos), no mesmo formato que a linha de
  tipos `Marker:46`, `File:56`, `Stage:59`
  fn `readMarker:62`, `markerText:75`, `splitProject:96`, `joinProject:137`, `safePath:152`, `partsToFiles:161`, `filesToParts:183`, `openMarker:229`, `readFiles:239`, `writeFiles:274`, `toAero:285`, `fromAero:310`, `startingAero:337`, `currentBranch:347`, `hasAircraft:359`, `defaultBase:371`, `newId:383`, `rootOfWorking:395`, `projectRoot:406`, `openWorking:414`, `saveWorking:439`, `replaceAircraft:447`
- `core/src/aircraft/roles.zig` — Os papéis do projeto da equipe: quem é capitão, as áreas e subáreas (membros, revisores, arquivos) e quem pode
  tipos `Mode:20`, `Area:28`, `Roles:39`, `Place:168`, `Object:346`, `RequestState:425`, `Comment:441`, `Request:445`
  fn `completed:66`, `defaults:79`, `parse:90`, `toZon:95`, `has:108`, `isCaptain:114`, `areaNamed:119`, `depth:125`, `isMember:146`, `hasReviewer:151`, `placeOf:172`, `missing:205`, `touched:225`, `problem:240`, `renamed:252`, `without:264`, `withPerson:278`, `withoutPerson:291`, `toggled:298`, `slug:306`, `branchFolder:322`, `areaOfVariant:330`, `parseObject:357`, `withSignature:384`, `signerOf:396`, `approversIn:408`, `parseRequest:457`
- `core/src/aircraft/root.zig` — A capacidade "aircraft": o avião como o usuário descreve e tudo o que sai dele sem desenhar nada.
- `core/src/aircraft/skeleton.zig` — Esqueleto da aeronave: as peças que se desenham, cada uma com o seu *driver* (como se move).
  tipos `Color:27`, `Mesh:71`, `Driver:76`, `Piece:84`, `Skeleton:98`, `Station:174`, `Leg:497`
  fn `rgba:30`, `painted:52`, `parseColor:59`, `controlMix:120`, `build:159`, `stations:177`, `controlAt:207`, `frame:216`, `thrustAxis:491`, `gearLegs:500`, `wheelMount:510`, `attachPoint:517`, `motorCenter:571`, `motorBack:578`
- `core/src/aircraft/ssh_signature.zig` — A assinatura das entregas sem depender do `ssh-keygen`: a chave Ed25519 do PC (no formato do OpenSSH, a mesma
  tipos `Key:29`, `Parsed:137`, `Outcome:213`
  fn `publicBlob:89`, `fingerprint:97`, `sign:120`, `parse:140`, `verify:160`, `principalsOf:182`, `run:216`
- `core/src/aircraft/team_account.zig` — A conta da equipe no GitHub e a chave do PC: entrar pelo "device flow" (o programa mostra um código, a pessoa
  tipos `Paths:29`, `Service:78`, `Reply:222`, `DeviceCode:265`, `Poll:283`, `User:299`, `Repo:310`, `OrgTeam:384`, `Entry:491`, `AccountKey:635`, `Invitation:665`
  fn `paths:39`, `ensureKey:61`, `saveToken:99`, `loadToken:104`, `forgetToken:109`, `saveSecret:115`, `loadSecret:128`, `forgetSecret:149`, `call:225`, `startDevice:268`, `pollDevice:286`, `user:302`, `projects:316`, `githubName:356`, `organizations:377`, `organizationMembers:387`, `organizationTeams:392`, `teamMembers:411`, `addTeam:417`, `searchAccounts:431`, `entryCode:494`, `parseEntry:502`, `addCollaborator:526`, `addDeployKey:539`, `removeCollaborator:554`, `removeDeployKey:565`, `sshCommand:594`, `sshAddress:604`, `createRepo:609`, `addSigningKey:623`, `writers:638`, `invited:646`, `invitations:668`, `acceptInvitation:701`, `inviteLink:713`, `accountKeys:718`, `isCollaborator:773`, `credentialReply:781`
- `core/src/aircraft/team_crypto.zig` — Os dados da equipe cifrados no git (no jeito do git-crypt e do age): a equipe tem uma chave de 32 bytes, os
  fn `newTeamKey:42`, `publicOfLine:50`, `seal:77`, `open:97`, `encrypt:118`, `decrypt:142`, `staysOpen:178`, `storeLocal:192`, `loadLocal:200`, `keepOldKey:216`, `revealWithHistory:230`, `encryptFixed:249`, `isEncrypted:256`, `reveal:261`, `runFilter:287`, `openAny:318`
- `core/src/aircraft/templates.zig` — Os modelos padrão do avião, como o texto .json do arquivo. A Montagem volta a um deles no "Restaurar"; um modelo
  tipos `Template:5`
- `core/src/aircraft/vec3.zig` — Vetores 3D (f64) e rotações usados pelo modelo, pelo esqueleto e pelas câmeras.
  fn `add:8`, `sub:11`, `scale:14`, `mul:17`, `dot:20`, `cross:23`, `norm:26`, `finite:29`, `unit:34`, `apply:43`, `matmul:47`, `axisAngle:56`, `bodyToNed:71`
- `core/src/aircraft/versioning.zig` — O versionamento do projeto da equipe (braço Projetos): entregar, variantes, atualizar, enviar, juntar e o
  tipos `Signature:41`, `Variant:73`, `Commit:92`, `Status:105`, `MergeResult:116`, `FileMerge:120`, `Side:123`, `Versioning:126`, `None:249`, `GitProcess:331`
  fn `importAero:1890`, `slugOf:1904`, `createProject:1923`, `commitChanges:1942`, `importAsVariant:1959`, `branchFromHere:1976`, `findGit:2002`, `keyOf:2009`, `ownerKeyMatches:2021`
- `core/src/aircraft/web_github.zig` — O versionamento dos Projetos no navegador: sem git, o projeto vem do GitHub pela página (`gui/web/github.js`,
  tipos `WebRepo:223`
  fn `request:32`, `forget:79`, `copyEntryCode:85`, `askEntry:94`, `unlock:101`, `openProgram:160`, `save:166`, `account:187`, `takeMessage:192`, `openPage:200`, `readFile:205`, `blobSha:468`

**core/src/analysis/**

- `core/src/analysis/aero_sheet.zig` — A planilha de aerodinâmica que o programa gera depois de simular, no formato das planilhas de aerodinâmica das
  fn `included:38`, `workbook:46`
- `core/src/analysis/alerts.zig` — Os avisos que aparecem na tela na hora de rodar: condições em que um método sai do que ele foi feito para
  fn `shortWing:23`, `forRun:43`
- `core/src/analysis/analysis.zig` — Pós-processamento dos registros em Zig (o par de `analysis.py`): as etapas do voo, a tabela por etapa e as
  tipos `StageRow:45`, `TurnVerdict:121`, `Turn:145`, `TurnCriteria:185`
  fn `stages:10`, `stageNames:23`, `gradient:32`, `stageTable:67`, `median:168`, `percentile:173`, `evaluateTurn:198`, `minRadius:276`
- `core/src/analysis/combined.zig` — Duas análises numa subaba só: os campos das duas num formulário, uma rodada depois da outra e um resultado com
  tipos `Info:11`
  fn `Combined:21`
- `core/src/analysis/contract.zig` — O contrato das análises em Zig (o par de `simulation.py`): a página da tela (`aerosim/gui/page.zig`) pede os
  tipos `Simulation:35`, `SprintConstraint:62`, `SprintConditions:66`, `SprintVariable:81`, `Sprint:85`, `Workspace:120`, `Values:234`, `GridEdit:321`, `External:373`, `Run:383`, `Param:429`, `Plot:447`, `Curve:458`, `Guide:483`, `TrackLine:494`, `Figures:508`, `Check:668`, `Column:680`, `Cell:689`, `Button:692`, `Grid:695`, `Mesh:706`, `Focus:713`, `View:716`, `Extras:723`, `StageAction:844`, `Table:847`, `StagePage:851`, `LoadsField:1027`, `LoadsVectors:1029`, `LoadsMesh:1033`, `LoadsView:1037`, `Ruler:1162`, `TakeoffMap:1175`
  fn `check:162`, `register:189`, `writeTrack:564`, `withGuides:627`, `useNumerics:778`, `applyNumerics:783`, `writeSpecs:796`, `writeStagePage:906`, `beginResult:1009`, `writeLoads:1064`, `writePlot:1122`, `endResult:1156`, `endResultWith:1201`, `endResultMap:1241`
- `core/src/analysis/exemplo.zig` — O exemplo do README de `manager/`: o envelope de voo do avião de exemplo, pedido pelo nome da análise.
  fn `main:8`
- `core/src/analysis/flightplots.zig` — Gráficos de um voo simulado em Zig (o par de `flightplots.py`), no estilo do simulador original em C: uma cor por
  tipos `Refs:28`, `Flight:41`, `BatteryRow:755`
  fn `stageColor:23`, `value:60`, `column:66`, `byStage:110`, `stageSpans:126`, `eventStars:155`, `trajectory:193`, `terrainProfile:233`, `timeSeries:264`, `cgSeries:400`, `takeoffWindow:442`, `takeoffAngles:545`, `takeoffTime:566`, `landingWindow:599`, `groundClearance:630`, `lapesWindow:652`, `aircraftGlyphs:708`, `batteryByStage:767`
- `core/src/analysis/form_meta.zig` — Rótulo, unidade, dica e opções dos campos do avião por nome de campo: o par de `form_meta.py`, para os
  fn `label:365`, `unit:370`, `help:375`, `choices:380`
- `core/src/analysis/load_store.zig` — O que as abas de Cargas e de Estruturas dividem enquanto a tela vive: a lista de casos de carga (o buffer fixo de
  tipos `Event:34`, `WheelReactions:42`, `SpanLoad:67`, `Listener:93`, `Store:100`, `MaterialKind:298`, `Material:311`, `Materials:336`, `Shape:384`, `Support:399`, `Component:415`, `Components:473`
  fn `save:262`, `restore:272`, `cellNumber:518`, `fromLabel:523`, `labels:529`
- `core/src/analysis/manager.zig` — O manager das análises em Zig (o par de `manager.py`): a lista das análises, na ordem das subabas, e a busca pelo
  tipos `TabKind:70`, `Tab:75`, `Area:78`
  fn `find:129`
- `core/src/analysis/performance_sheet.zig` — A planilha de desempenho que o programa gera depois de simular, no formato das planilhas de desempenho das
  fn `workbook:41`
- `core/src/analysis/runner.zig` — Corrida orientada em Zig (o par de `runner.py`): o avião voa no núcleo (`core/src/sim/runner.zig`) até uma
  tipos `Stop:10`, `Flight:26`
  fn `fly:35`, `statusName:51`
- `core/src/analysis/stability_sheet.zig` — A planilha de estabilidade e controle que o programa gera depois de simular, no formato da planilha de saídas de
  fn `workbook:55`
- `core/src/analysis/takeoff_opt.zig` — Decolagem para a competição em Zig (o par de `takeoff_opt.py`): os dois critérios da pista e o de não estolar, e a
  tipos `Settings:37`, `Search:75`, `Status:103`, `Result:136`, `Takeoffs:212`, `Outcome:429`
  fn `pitchControl:162`, `judge:184`, `optimize:436`, `feasible:442`, `repeat:474`, `improve:537`
- `core/src/analysis/contrato/exemplo.zig` — O exemplo do README de `interfaces/`: quem implementa o contrato das análises hoje, e em que aba cada uma entra.
  fn `main:6`
- `core/src/analysis/simulations/aerodynamics.zig` — A aerodinâmica do avião inteiro em Zig (o par de `aerodynamics.py`, a parte "avião completo" do Analisar): as
  tipos `Solver:23`, `Derivative:57`, `Case:60`, `Polar:71`, `Reference:89`, `SurfacePolar:191`, `StabilitySheet:228`, `Metrics:281`, `Output:410`
  fn `reference:92`, `solve:149`, `surfacePolar:202`, `stabilitySheet:238`, `metrics:296`, `cruise:352`, `ready:361`, `appendFields:366`, `analyze:418`
- `core/src/analysis/simulations/aeroelasticity.zig` — Cargas → Aeroelasticidade: divergência em torção, eficiência e reversão do aileron (`core/src/loads/aeroelastic.zig`)
  tipos `Aeroelasticity:18`
- `core/src/analysis/simulations/center_tables.zig` — O CG por extenso: onde ele está e até onde pode ir (a régua e a tabela das posições) e tudo o que muda quando ele
  tipos `Store:17`, `Place:38`, `Line:41`
  fn `positions:44`, `effects:67`, `tableOf:78`, `lines:99`, `number:147`
- `core/src/analysis/simulations/dynamic_loads.zig` — Cargas → Voo dinâmico: as manobras da norma (profundor, aileron, leme) e as rajadas voadas no 6GDL do núcleo
  tipos `DynamicLoads:24`, `Tables:55`
- `core/src/analysis/simulations/envelope.zig` — Voo nivelado e envelopes em Zig (o par de `envelope.py`): por altitude, V_min e V_max onde a potência disponível
  tipos `Envelope:18`
- `core/src/analysis/simulations/ground_loads.zig` — Cargas → Solo: as reações de cada roda nos casos de pouso e de rolagem (`core/src/loads/ground.zig`) e o fator de
  tipos `GroundLoads:16`
- `core/src/analysis/simulations/load_cases.zig` — Cargas → Casos de carga: a lista única de casos que as outras subabas mandam (V-n, Voo dinâmico, Solo) e que o
  tipos `LoadCases:12`
- `core/src/analysis/simulations/load_common.zig` — O que as subabas de Cargas e de Estruturas tiram do avião aberto, uma vez por rodada: a instância do núcleo montada,
  tipos `Plane:13`, `LiftCurve:62`
  fn `freshInstance:29`, `build:45`, `liftCurve:66`, `text:73`
- `core/src/analysis/simulations/loads.zig` — Cargas em Zig (o par de `loads.py`): a carga aerodinâmica ao longo de cada superfície num ponto de voo (V, fator
  tipos `Loads:27`
- `core/src/analysis/simulations/mdo.zig` — Mini-MDO em Zig (o par de `design/mdo.py`): o dimensionamento inicial como otimização. A geometria da asa
  tipos `Mdo:25`
- `core/src/analysis/simulations/mission.zig` — Missão em Zig (o par de `mission.py`): o voo simulado (6GDL) por etapa, a corrida no chão, cada perna do percurso
  tipos `Mission:29`, `Tables:373`, `Loading:603`, `SavedMtow:630`
  fn `savedMtows:641`
- `core/src/analysis/simulations/performance.zig` — Desempenho do avião montado em Zig (o par de `performance.py`): os cálculos da planilha de desempenho, sem
  tipos `Performance:19`, `PolarSweep:56`, `Altitude:108`, `Envelope:115`, `Polar:126`, `RunState:129`
  fn `corePolar:174`, `sheetState:325`
- `core/src/analysis/simulations/sizing.zig` — Diagrama de restrições em Zig (o par de `sizing.py`): a tração por peso T/W (e a potência por massa P/m, para a
  tipos `Sizing:22`, `RunState:53`
  fn `sheetState:146`
- `core/src/analysis/simulations/stability.zig` — As análises da Estabilidade em Zig (o par de `stability.py`). Por enquanto, a Estabilidade dinâmica: o avião em voo nivelado recebe uma raja
  tipos `DynamicStability:28`, `Tables:155`, `Stability:807`, `ControlRef:860`, `Configuration:864`, `TailVolumes:1080`
  fn `detectConfiguration:902`, `configurationSummary:968`, `general:1004`, `tailVolumes:1084`, `centerRange:1969`, `centerRuler:1981`
- `core/src/analysis/simulations/structures.zig` — Estruturas: as quatro subabas (Materiais, Componentes, Verificação e Trem de pouso). Os materiais e os componentes
  tipos `Materials:35`, `Components:221`, `Verification:390`, `LandingGear:601`
- `core/src/analysis/simulations/thrust.zig` — Tração em Zig (o par de `thrust.py`): a tração, a potência elétrica, a corrente e a eficiência da hélice de cada
  tipos `Thrust:12`
- `core/src/analysis/simulations/vn_loads.zig` — Cargas → V-n: o diagrama de manobra e de rajada do avião aberto pelo núcleo (`core/src/loads/vn.zig`), com o fator
  tipos `VnLoads:16`
- `core/src/analysis/simulations/wings.zig` — Analisar em Zig (o par de `wings.py`): a aerodinâmica só das superfícies escolhidas do avião aberto (uma asa, um
  tipos `Wings:28`, `LoadMethod:56`, `SurfaceSheet:547`, `ExternalReply:902`, `ExternalSurface:941`, `ExternalPoint:956`
  fn `refined:332`, `fits:387`, `fitted:394`, `configure:411`, `surfaceSheet:563`, `askExternal:906`, `aircraftJson:917`, `numbers:922`, `numberOf:931`, `externalLoads:967`

**core/src/collision/**

- `core/src/collision/collision.zig` — Colisão geométrica: o que fica dentro do tubo de uma hélice (cilindro do raio dela ou o tubo que contrai da
  tipos `Tube:14`, `Strip:43`
  fn `stripFraction:60`

**core/src/control/**

- `core/src/control/autopilot.zig` — Piloto automático.
  tipos `Cmd:18`, `Input:33`
  fn `qTurn:56`, `commands:63`
- `core/src/control/autotune.zig` — Ajuste automático dos ganhos do piloto automático, igual para qualquer avião.
  tipos `Targets:21`, `Result:32`
  fn `fromLinear:56`, `tune:147`
- `core/src/control/exemplo.zig` — O exemplo do README de `control/`: os ganhos ajustados para 14 m/s e a missão do avião dos testes com eles.
  fn `main:9`
- `core/src/control/guidance.zig` — Percurso (corrente de segmentos) e guiamento lateral.
  tipos `Guide:15`
  fn `guide:38`, `rejoinSegment:102`

**core/src/design/**

- `core/src/design/balance.zig` — O CG do avião com a carga que a Montagem definiu, e acertar o CG de projeto: o par de `balance.py`. A sprint põe a
  tipos `Weights:13`, `Mover:40`, `Rebalance:46`
  fn `fullCg:17`, `rebalance:61`
- `core/src/design/dims.zig` — As dimensões do avião medidas a partir do CG de projeto, o par de `dims.py`: altura do CG, x_TDP, x_TDN, braço
  tipos `Row:33`, `Planform:51`
  fn `designCg:42`, `planform:58`, `dimensions:120`
- `core/src/design/exemplo.zig` — O exemplo do README de `design/`: o projeto de exemplo da sprint, da asa ao avião montado, pelas etapas da tela.
  fn `main:6`
- `core/src/design/project_aircraft.zig` — O avião do projeto: um avião só, do Dimensionamento à Montagem e às análises. O arquivo do avião é o dono dele:
  tipos `Part:89`, `Change:111`
  fn `build:33`, `path:83`, `followStage:123`, `contribute:140`, `savedAircraft:172`, `sync:183`
- `core/src/design/registry.zig` — O registro do projeto em Zig (o par de `registry.py` e dos campos de `spec.py`): as grandezas que se medem e se
  tipos `Quantity:17`, `Constraint:88`, `Input:168`, `Field:247`
  fn `quantity:56`, `quantityKey:62`, `format:68`, `constraintList:125`, `constraintValue:137`, `readConstraint:148`, `active:155`, `input:188`, `inputPlace:194`, `variableList:200`, `constraintInput:221`, `boundsFromConstraints:227`, `fieldText:304`, `fieldNumber:310`, `rho:316`, `requirementsSummary:321`
- `core/src/design/sheets.zig` — Planilha…: trazer dados de uma planilha `.xlsx` qualquer (as das equipes) sem mapa de células. Cada área tem o
  tipos `Kind:22`, `Role:76`, `Importer:160`, `Block:177`, `Polynomial:404`, `NamedValue:576`, `Saved:579`, `PolynomialOptions:792`, `Kept:964`
  fn `folder:169`, `columnName:191`, `readBlock:216`, `detectBlock:270`, `suggest:315`, `polyTerm:354`, `detectPolynomial:369`, `findLabeled:386`, `readPolynomial:423`, `polynomialRows:454`, `rowNames:461`, `markedPolynomial:480`, `polynomialCurve:487`, `writePolynomialCsv:498`, `polynomialOf:509`, `putPolynomial:531`, `markedSource:567`, `writeCsv:592`, `readCsv:621`, `kindsFor:687`, `setArea:701`, `open:710`, `workbook:730`, `openedPath:735`, `sheetIndex:740`, `selectSheet:745`, `markedRange:753`, `setRange:758`, `markedKind:765`, `setKind:770`, `polynomialCells:780`, `setPolynomialCells:785`, `polynomialOptions:795`, `setPolynomialOptions:800`, `roleColumn:808`, `setColumn:813`, `comboName:818`, `setName:823`, `motorDefaults:829`, `setMotorDefaults:834`, `markedBlock:840`, `displayText:847`, `keep:884`, `keptList:967`, `deleteKept:978`
- `core/src/design/stage_airfoils.zig` — A etapa Perfis em Zig (`AirfoilStage` de `stages.py`): a lista de perfis candidatos do projeto (NACA, .dat ou só
  fn `entries:209`, `library:251`, `names:295`, `entryName:308`, `lookup:315`, `sectionOf:323`, `stageAirfoil:337`, `sourceOf:359`, `airfoilOf:366`, `reynolds:400`, `apply:452`, `page:554`
- `core/src/design/stage_library.zig` — A biblioteca do programa: os motores e as hélices que o usuário acrescenta, além dos que vêm com ele, e que
  tipos `Kind:16`, `Library:69`
  fn `folder:33`, `fileName:38`, `datFiles:47`, `reload:82`, `storeBattery:152`, `addFile:161`, `storeMotor:177`, `applyMotors:244`, `motorPage:306`, `applyPropellers:370`, `propellerPage:403`
- `core/src/design/stage_power.zig` — A etapa "Motores e montagem" em Zig (`PowerStage` de `stages.py`, contas de `aerosim/design/power.py`): onde
  tipos `Assembled:237`
  fn `surfaceArea:230`, `chosenSet:291`, `assemble:299`, `firstConstraint:586`, `apply:858`, `page:1024`
- `core/src/design/stage_requirements.zig` — A etapa "Condições e restrições" em Zig (`RequirementsStage` de `stages.py`): as condições e as regras de projeto
  fn `apply:35`, `page:125`
- `core/src/design/stage_study.zig` — A etapa "Estudo e ponto de projeto" em Zig (`aerosim/design/study.py`): as áreas se retroalimentam e o estudo
  fn `designPoint:122`, `feasibility:165`, `apply:362`, `page:378`
- `core/src/design/stage_tail.zig` — A etapa "Empenagem e comandos" em Zig (`TailStage` de `stages.py`): as superfícies que acompanham a asa guardada
  tipos `Built:388`
  fn `cgList:123`, `projectCgList:149`, `layoutOf:194`, `placedWings:219`, `build:403`, `apply:601`, `page:774`
- `core/src/design/stage_wing.zig` — A etapa Projetar em Zig (`WingStage` de `stages.py`): a asa a partir do perfil escolhido, pela linha
  tipos `Shape:119`
  fn `analyze:186`, `surfaceOf:207`, `keptWing:236`, `wingOrDraft:246`, `joinTips:285`, `configSurfaces:317`, `apply:393`, `page:643`
- `core/src/design/stages.zig` — As etapas da sprint em Zig (o par de `aerosim/manager/stages.py`): cada etapa mexe no projeto (`store.Project`) e
  tipos `Context:37`, `Request:260`, `Stage:274`, `Session:307`
  fn `writeIntoDocument:139`, `projectPart:161`, `projectDocument:171`, `projectFileStem:185`, `documentProject:221`, `openDocument:232`, `closeProject:240`, `adoptDocument:248`, `find:297`, `projectsRoot:343`, `continueLastProject:386`, `lastProjectPath:419`, `startIn:425`, `openProject:467`, `isProject:475`, `projectName:573`, `connect:578`, `projectAircraft:591`, `use:671`, `handle:705`, `fieldParam:784`, `applyFields:794`, `nextName:825`, `put:843`, `clone:853`, `within:871`
- `core/src/design/store.zig` — O projeto da sprint em Zig, o par de `store.py` e `project.py`: abre a pasta do projeto (o `sprint.json` e um
  tipos `Project:28`
  fn `number:92`, `text:103`, `flag:109`, `child:115`, `setNumber:121`, `setText:126`, `nameOf:142`, `open:152`, `empty:188`

**core/src/document/**

- `core/src/document/cellmap.zig` — Planilhas "por endereço de célula" (como a Dados_Desempenho.xlsx das equipes; o par de `cellmap.py`): em vez de
  tipos `Result:34`
  fn `baseTemplate:41`, `baseName:48`, `isMap:61`, `read:69`
- `core/src/document/exemplo.zig` — O exemplo do README de `data/`: o mesmo caminho da tela para abrir um avião em .cfg ou .xlsx.
  fn `main:7`
- `core/src/document/sources.zig` — Os formatos antigos do avião e do catálogo (o par de `sources.py` e `flat.py`): o `.cfg` (INI legível, uma seção
  tipos `Format:35`
  fn `aircraftJson:57`, `isProgramWorkbook:71`, `catalogItems:298`

**core/src/geometry/**

- `core/src/geometry/exemplo.zig` — O exemplo do README de `geometry/`: um avião de cinco peças conferido parado e girado 12° na decolagem.
  fn `main:11`
- `core/src/geometry/geometry.zig` — Geometria do avião montado: se as peças cabem juntas antes de qualquer conta de aerodinâmica.
  tipos `PartKind:29`, `Part:39`, `Scene:47`, `Report:60`
  fn `boxesTouch:98`, `pointInBox:116`, `pointNearBox:121`, `discHitsBox:130`, `discsTouch:204`, `lowest:236`, `check:265`, `checkMany:361`

**core/src/loads/**

- `core/src/loads/aeroelastic.zig` — Aeroelasticidade estática de uma semiasa em faixas: divergência em torção e reversão do aileron.
  tipos `Station:25`, `Aeroelastic:37`
  fn `flapDerivatives:49`, `divergencePressure:74`, `rollEffectiveness:94`, `analyze:128`
- `core/src/loads/cases.zig` — Casos de carga: a lista única que a aba Cargas monta e que Estruturas lê. Cada caso diz o ponto de voo (ou de
  tipos `Source:26`, `Alleviation:48`, `Case:63`, `List:105`, `NormInputs:212`, `ManeuverKind:228`, `Maneuver:251`, `Peaks:313`, `Sample:331`, `Measure:413`
  fn `alleviationFactor:167`, `gustIncrementWith:175`, `fromVn:181`, `normManeuvers:281`, `scaledRollAmplitude:306`, `peaks:346`, `fromPeaks:378`, `critical:416`
- `core/src/loads/exemplo.zig` — O exemplo do README de `loads/`: o mesmo avião a 14 m/s e α = 4° pelas faixas e pela linha sustentadora.
  fn `main:8`
- `core/src/loads/flutter.zig` — Flutter de uma semiasa: viga de elementos finitos (flexão e torção acopladas pela massa), reduzida aos primeiros
  tipos `Element:43`, `ModePoint:56`, `FlutterResult:62`, `Modes:75`
  fn `modes:167`, `theodorsen:216`, `pk:284`, `flutter:326`
- `core/src/loads/ground.zig` — Cargas no solo: as reações de cada roda nos casos de pouso e de rolagem, para Cargas mandar à lista de casos e para
  tipos `Wheel:28`, `Kind:35`, `Contact:57`, `Case:65`, `WheelLoad:78`, `Result:85`
  fn `dropHeight:95`, `sinkSpeed:101`, `solve:122`, `toCase:182`
- `core/src/loads/internal.zig` — Esforços internos ao longo da envergadura de uma semiasa (ou de um tubo de cauda), da ponta para a raiz: cortante,
  fn `shareByArea:28`, `efforts:36`, `deflection:57`, `twist:71`, `ribLoads:86`
- `core/src/loads/llt.zig` — Linha sustentadora numérica (vórtices em ferradura) para a distribuição de carga ao longo da envergadura.
  tipos `Curve:80`, `Node:266`, `Warm:471`, `Applied:479`
  fn `sectionSlope:68`, `sectionLift:84`, `stallAngle:117`, `segment:129`, `horseshoe:146`, `surfaceNodes:177`, `prepare:348`, `apply:465`, `applyFrom:483`, `compute:637`, `coeffs:669`
- `core/src/loads/maneuver.zig` — Manobras no voo 6GDL para os casos de carga: o avião sai equilibrado em voo reto, a entrada da manobra
  tipos `Trim:22`
  fn `begin:25`, `fraction:44`, `advance:75`, `fly:92`, `samples:100`, `toCases:120`
- `core/src/loads/stall.zig` — Estol por estação: o VLM (`vlm.zig`) acoplado à polar 2D de cada estação no seu Reynolds, pela correção de α
  tipos `Family:35`, `Settings:41`, `Sections:49`, `Station:56`, `Work:69`, `Point:80`, `Sweep:88`
  fn `stationCount:100`, `point:331`, `next:343`, `sweep:367`
- `core/src/loads/sweep.zig` — Varredura das asas em α (subaba Asas da Aerodinâmica): só as superfícies escolhidas, sem trimar, sem fuselagem e
  tipos `Method:28`, `Output:34`, `Summary:92`
  fn `sweep:53`, `summarize:101`, `airViscosity:144`, `reynolds:153`
- `core/src/loads/trefftz.zig` — Dispositivos de ponta de asa pelo arrasto induzido mínimo no plano de Trefftz (o par de
  tipos `Segment:24`, `Kind:27`, `Workspace:47`, `Loading:56`, `Study:211`, `StudyPoint:223`
  fn `trace:91`, `optimal:127`, `efficiency:196`, `raymerOswald:206`, `studyPoint:232`
- `core/src/loads/vlm.zig` — Método dos vórtices em malha (VLM) do avião: cada faixa sustentadora do núcleo (`Params.surf`) vira uma malha de
  tipos `Grid:41`, `Panel:44`, `Buffers:65`, `Loads:75`, `Coefficients:82`, `Derivatives:94`, `Hinge:301`
  fn `panelCount:114`, `lattice:162`, `factor:235`, `solve:273`, `substitute:285`, `behindHinge:308`, `solveHinged:320`, `hingeMoments:335`, `loads:368`, `stationLift:393`, `stationWidth:404`, `velocityAt:410`, `coefficients:417`, `derivatives:438`, `groundCoefficients:478`, `groundCoefficientsWith:483`
- `core/src/loads/vn.zig` — Diagrama V-n: o envelope de manobra e o de rajada, e os casos de carga que saem dele.
  tipos `VnNorm:21`, `VnAircraft:32`, `LoadCase:42`, `CaseKind:51`, `VnResult:56`
  fn `gustAlleviation:77`, `gustIncrement:83`, `maneuverLimits:89`, `envelope:96`, `diagram:112`

**core/src/math/**

- `core/src/math/fmath.zig` — Funções matemáticas: tabelas (LUT) + aproximações polinomiais, e a referência da std.
  tipos `SinCos:39`, `lut:83`, `ref:180`, `minimax:238`
  fn `optOn:22`, `mulAdd:31`, `SinLut:42`, `sincos:283`, `sin:287`, `cos:291`, `tan:295`, `atan:300`, `atan2:304`, `asin:308`, `acos:313`, `exp:318`, `log:322`, `pow:327`, `tanh:332`, `sqrt:336`, `hypot:340`, `sat:346`, `lim:350`, `sgn:354`, `wrap:358`
- `core/src/math/fmath_test.zig` — Testes só das LUTs e aproximações (independentes de -Dfast_math: comparam `lut` com `ref`).
- `core/src/math/interpolation.zig` — Interpolação polinomial num trecho [0, 1]: as funções de forma que dizem quanto cada valor nos extremos pesa num
  fn `linear:13`, `linearSlope:18`, `hermite:23`, `hermiteCurvature:30`
- `core/src/math/linalg.zig` — Álgebra linear densa de tamanho fixo: fatoração LU com pivoteamento parcial e de Cholesky, e as
  fn `luFactor:16`, `luSolve:41`, `cholesky:60`, `cholSolve:78`, `symEigen:95`, `generalEigen:142`, `solve:366`
- `core/src/math/poly.zig` — Polinômio em duas variáveis de grau N gerado em comptime, na ordem dos ajustes do MATLAB
  fn `Poly2:11`
- `core/src/math/quadrature.zig` — Integral numérica por Gauss-Legendre: ∫ f ≈ Σ w_i f(x_i), com n pontos x_i e pesos w_i escolhidos para a soma
  fn `Rule:12`, `gaussLegendre:31`, `gaussLegendreUnit:39`
- `core/src/math/rotation.zig` — Atitude em quatérnio: dos ângulos de Euler (rolagem φ, arfagem θ, guinada ψ, na ordem ψ-θ-φ do corpo para a
  tipos `Quaternion:11`, `Euler:14`
  fn `fromEuler:17`, `toEuler:36`, `slerp:46`, `blendEuler:73`
- `core/src/math/vec.zig` — Vetores 3D em registradores SIMD (@Vector) e matrizes 3x3 por linhas.
  fn `v3:11`, `arr:15`, `splat:19`, `dot:23`, `norm:27`, `cross:31`, `mul:40`, `mulT:44`, `rotation:49`, `solve3:67`

**core/src/modifiers/**

- `core/src/modifiers/exemplo.zig` — O exemplo do README de `modifiers/`: o fator do efeito solo em três alturas e a esteira da hélice ligada.
  fn `main:16`
- `core/src/modifiers/flapmoment.zig` — Momento próprio do comando (flape, profundor, elevon) no quarto de corda da faixa.
  fn `thetaOf:18`, `cmDelta:31`
- `core/src/modifiers/ground.zig` — Efeito solo: métodos para o fator do arrasto induzido perto do chão.
  tipos `Effect:120`
  fn `factor:25`, `mccormick:33`, `buildTable:65`, `lookup:129`
- `core/src/modifiers/interference.zig` — Interferência entre as asas da configuração no modelo de faixas, para quantas asas houver.
  fn `active:30`, `induced:40`
- `core/src/modifiers/mod.zig` — Modificadores: metodologias da literatura que mudam a aerodinâmica do avião inteiro sem mexer no resto
  tipos `Env:23`
  fn `envFrom:38`, `slipstreamGrid:58`, `stripOf:67`, `induced:74`, `inducedAlone:79`, `flapCm:99`
- `core/src/modifiers/slipstream.zig` — Esteira da hélice por disco atuador (modificador `esteira.disco`).
  tipos `TubeShape:32`, `Point:82`
  fn `shape:49`, `diskInduced:54`, `axialAt:62`, `radiusAt:67`, `swirlRate:75`, `at:90`
- `core/src/modifiers/types.zig` — Tipos dos modificadores trocados com o Python (C ABI, `extern struct`; o esquema sai de `abi.zig`).
  tipos `Ground:29`, `ModifierKind:42`, `Flags:57`, `SlipstreamSettings:68`, `InterferenceSettings:76`, `FlapMomentSettings:82`, `Modifier:91`
  fn `panelSet:19`

**core/src/optim/**

- `core/src/optim/cmaes.zig` — CMA-ES: a estratégia evolutiva com adaptação da matriz de covariância, para as variáveis contínuas do aeroopt
  tipos `CmaState:24`
  fn `init:48`, `ask:117`, `tell:133`
- `core/src/optim/de.zig` — Evolução diferencial (DE/rand/1/bin), para as variáveis contínuas do aeroopt (envergadura, área, diedro...).
  tipos `Strategy:46`, `Bound:54`, `Options:62`
  fn `initPop:36`, `trials:70`, `trialsWith:84`, `select:126`
- `core/src/optim/exemplo.zig` — O exemplo do README de `optim/`: o CMA-ES achando o ótimo de um problema de teste em três variáveis.
  fn `main:6`
- `core/src/optim/expr.zig` — Executa o programa de pilha da pontuação (`types.Program`): as entradas de um candidato entram nas
  tipos `Error:11`
  fn `check:22`, `run:114`, `runMany:150`
- `core/src/optim/ga.zig` — Gerações de aviões: o algoritmo genético que escolhe as configurações do aeroopt no lugar de varrer todas as
  tipos `GaCfg:44`, `Selection:70`, `Crossover:72`, `Mutation:74`, `DiversityCurve:76`, `Options:96`
  fn `diversity:148`, `initWith:162`, `init:179`, `next:196`, `nextWith:227`
- `core/src/optim/guided.zig` — Busca guiada pela falha: as peças que deixam o otimizador usar o MOTIVO de um avião não voar, e não só o quanto
  fn `repairStep:50`, `epsLevel:76`, `epsWorse:83`, `stagedViolation:96`, `banditInit:114`, `banditPick:131`, `banditUpdate:150`, `normative:193`, `lemBox:212`, `boxSample:253`
- `core/src/optim/localfit.zig` — Modelo local por mínimos quadrados ponderados: a partir de pontos já avaliados em volta de um ponto x₀, a
  tipos `Fit:24`
  fn `fit:54`
- `core/src/optim/maximize.zig` — Otimizar qualquer coisa: o mesmo laço de busca para quem tem uma conta que dá uma nota a um ponto de [0, 1]^n e
  tipos `Method:24`, `Settings:32`, `Found:41`
  fn `maximize:53`
- `core/src/optim/rbf.zig` — Substituto por funções de base radial (RBF): a superfície que passa exatamente por todos os pontos já avaliados e
  fn `size:23`, `fit:73`, `eval:100`
- `core/src/optim/sampling.zig` — Amostragem do espaço de busca: de onde nascem os primeiros indivíduos das buscas contínuas do aeroopt.
  fn `minDist2:38`, `lhs:55`
- `core/src/optim/scalar.zig` — As buscas de uma variável só, para quem chama a avaliação por conta própria (uma simulação, uma montagem do
  tipos `Bisection:15`, `SignBisection:41`, `GoldenSection:66`
  fn `secant:96`
- `core/src/optim/sensmethods.zig` — Os métodos da sensibilidade do melhor avião do aeroopt (`aeroopt/sensitivity.py`), além do modelo local
  fn `tolerance:29`, `morrisDelta:44`, `morrisDesign:53`, `morrisEffects:78`
- `core/src/optim/topology.zig` — A árvore de topologias: uma busca só para várias configurações do avião (as da tabela de asas do projeto, de
  tipos `Layout:17`, `Archive:55`
- `core/src/optim/types.zig` — Tipos do aeroopt no núcleo: o programa de pilha que calcula a nota de um candidato. O Python traduz o
  tipos `Op:12`, `Tier:65`, `Program:72`

**core/src/organizer/**

- `core/src/organizer/arrange.zig` — O avião na caixa de transporte: tira as peças (`pieces`), junta as que têm união fixa em grupos rígidos, dá a cada
  tipos `Group:22`, `Arrangement:35`, `Finding:67`, `Report:136`
  fn `findings:85`, `proofFinding:113`, `attempt:164`, `arrange:216`
- `core/src/organizer/packing.zig` — A arrumação de peças numa caixa (empacotamento 3D). Cada peça é uma lista de caixas retas no referencial dela; ela
  tipos `Box:16`, `Item:33`, `Rules:45`, `Placement:48`, `Report:51`, `Rotation:56`, `Outcome:153`, `Turned:169`, `Stance:333`
  fn `rotatePoint:77`, `rotatedBounds:94`, `placePoint:113`, `check:134`, `decode:337`, `turnAll:347`, `fitsAlone:358`, `decodeTurned:365`, `volumeOrder:499`, `pack:516`
- `core/src/organizer/pieces.zig` — As peças do avião desmontado, tiradas das malhas da Montagem (`skeleton`): cada superfície e cada corpo, inteiros
  tipos `Triangle:19`, `Piece:23`, `Frame:26`
  fn `collect:82`, `frameOf:234`, `boxesOf:440`, `groupsOf:663`
- `core/src/organizer/root.zig` — A capacidade "organizer": pega as peças do avião e as arruma. Fica fora do avião (`aircraft`), que só guarda o que

**core/src/physics/**

- `core/src/physics/aero.zig` — Aerodinâmica por componentes.
  tipos `Out:19`, `GroupCoeffs:333`
  fn `sigmaStall:30`, `init:95`, `compute:128`, `computeEnv:133`, `computeTrace:138`, `fuselage:277`, `coeffs:292`, `coeffsEx:297`, `coeffsEnv:302`, `coeffsAt:307`, `groupCoeffs:343`, `surfaceCoeffs:372`
- `core/src/physics/aeromodel.zig` — O modelo aerodinâmico do voo, escolhido por `Params.aero_model` (`types.AeroModel`): quem a dinâmica, a trimagem e
  fn `compute:18`
- `core/src/physics/aerotable.zig` — Modelo aerodinâmico por tabela (Params.aero_model = 2): os coeficientes do avião inteiro vêm de `Params.aero_tab`,
  fn `coeffs:34`, `compute:50`
- `core/src/physics/atmosphere.zig` — A atmosfera padrão (densidade, altitude-densidade e temperatura na troposfera) e o vento 3D numa direção
  fn `density:15`, `densityAltitude:21`, `temperature:27`, `wind:33`
- `core/src/physics/exemplo.zig` — O exemplo do README de `physics/`: os coeficientes, o motor com o acelerador cheio e a massa do avião dos testes.
  fn `main:8`
- `core/src/physics/gear.zig` — Trem de pouso: N pontos de contato (triciclo, convencional, patins...).
  tipos `Out:16`
  fn `compute:23`, `touching:65`
- `core/src/physics/mass.zig` — Massa, CG e inércia variáveis; sloshing de N tanques; extração da carga (LAPES).
  tipos `Mass:49`, `Load:105`
  fn `initTanks:17`, `compute:58`, `slosh:109`, `payload:138`
- `core/src/physics/propulsion.zig` — K unidades propulsoras: hélice por tabela C_T(J), C_P(J) + motor BLDC + bateria.
  tipos `Unit:22`, `Out:34`
  fn `init:48`, `polyRaw:106`, `tiltNow:123`, `axis:130`, `unit:138`, `powerLimitedCurrent:170`, `compute:187`, `equilibriumRps:225`, `point:255`
- `core/src/physics/section.zig` — Polar 2D de um perfil e os números que saem dela, a etapa Perfis do dimensionamento.
  tipos `Airfoil:22`, `Polar:31`, `Metrics:231`, `DragBranch:350`
  fn `stallAngle:46`, `modelPolar:60`, `interpolate:75`, `atReynolds:96`, `parsePolar:212`, `metrics:253`, `reynolds:345`, `dragBranch:371`, `fitted:402`
- `core/src/physics/terrain.zig` — Terreno: chão plano (h = 0) com mesas/plataformas retangulares elevadas.
  fn `height:9`

**core/src/platform/**

- `core/src/platform/places.zig` — Onde estão os programas e os dados, vistos da tela inicial. No pacote instalado (o .exe do Windows, o
  tipos `Program:9`
  fn `dataRoot:15`, `candidates:28`, `find:37`, `findLauncher:43`, `docsCandidates:53`, `findDocs:60`, `opener:82`
- `core/src/platform/root.zig` — A capacidade "platform": o que depende do sistema e não do avião. Por enquanto, as pastas do usuário

**core/src/room/**

- `core/src/room/border.zig` — A borda entre a sala e um programa: é por aqui que o aerosim, o aeroopt ou qualquer outro diz à sala o que
  tipos `Visitor:28`, `Border:34`
  fn `SimpleTable:71`
- `core/src/room/browser.zig` — A sala vista da página no navegador: o canal é o WebSocket que a própria página abre de volta para o mestre que a
  tipos `Status:22`, `PageSession:25`
- `core/src/room/changes.zig` — As mudanças da sala: "no elemento E, o campo C passa de antes para depois". É o formato único que todos os
  tipos `Value:58`, `Action:107`, `Change:119`, `PendingLine:186`, `Pending:198`, `HistoryLine:257`, `History:264`, `Description:289`
  fn `Text:26`, `writeBatch:169`, `readBatch:176`, `formatValue:295`, `formatLine:310`
- `core/src/room/exemplo.zig` — O exemplo do README de `room/`: um mestre abre a sala, a Ana acha a sala na rede, entra, muda a envergadura e
  fn `main:20`
- `core/src/room/files.zig` — Mandar um arquivo inteiro pela sala (o `.aero` do avião, com o projeto, os perfis e as hélices dentro). O arquivo
  tipos `Chunk:39`, `Incoming:79`, `File:121`
  fn `digestOf:32`
- `core/src/room/lan.zig` — O canal da rede local (app instalado): o mestre anuncia a sala por UDP e espera conexões TCP; quem entra acha a
  tipos `Inbox:34`, `Lan:121`, `FoundRoom:459`, `Finder:482`
- `core/src/room/memory.zig` — O canal na memória: várias salas no mesmo programa, ligadas sem rede. O nó 0 é o mestre e os outros são
  fn `Network:12`
- `core/src/room/mod.zig` — A sala: compartilhar elementos (variantes, regras, pontuação...) entre programas na rede local. Ver o README.md
- `core/src/room/packet.zig` — O pacote da sala: um cabeçalho fixo de 16 bytes e o conteúdo. Tudo o que anda entre os participantes passa por
  tipos `Kind:22`, `Header:71`, `Frame:97`, `Writer:127`, `Reader:160`
  fn `readHeader:81`, `decode:103`, `seal:113`
- `core/src/room/room.zig` — A sala: quem está nela, quem pode entrar e a ordem das mudanças. Não sabe nada de rede: recebe pacotes de um
  tipos `Transport:30`, `PasswordGuard:66`, `Role:107`, `Service:111`, `RefuseReason:139`, `Event:155`, `Refusal:179`, `Applied:194`, `Member:205`, `Identity:217`, `Room:240`
  fn `servicesByte:124`, `servicesFromByte:129`, `sharesService:134`, `passwordHash:766`, `proofHash:775`
- `core/src/room/session.zig` — A borda pronta para os programas: uma sessão de sala na rede local, com tudo junto (achar salas, abrir, entrar,
  tipos `Status:22`, `Session:39`
  fn `openSite:26`
- `core/src/room/web.zig` — A página e o WebSocket da sala. O mestre (sempre o app instalado) serve, na mesma porta TCP da sala, a página do
  tipos `Request:29`, `Opcode:134`, `FrameHeader:145`
  fn `looksHttp:18`, `requestEnd:23`, `parseRequest:48`, `acceptKey:72`, `handshake:82`, `fileHeader:90`, `contentType:104`, `sitePath:122`, `frameHeaderSize:154`, `readFrameHeader:165`, `unmask:190`, `writeFrameHeader:195`
- `core/src/room/work.zig` — A fila de trabalho da sala: dividir contas entre os computadores. O mestre manda a cada participante o contexto (o
  tipos `Message:31`, `Work:46`

**core/src/sim/**

- `core/src/sim/dynamics.zig` — Equação mestre f(t, x) (`derivatives`) e integração RK4.
  tipos `Out:26`
  fn `derivatives:89`, `rk4:250`
- `core/src/sim/envelope.zig` — Envelope de voo por altitude (sem integrar no tempo).
  tipos `EnvelopeMethod:33`, `Atmosphere:42`, `EnvCfg:51`, `EnvRow:89`
  fn `density:102`, `compute:315`, `curve:348`
- `core/src/sim/exemplo.zig` — O exemplo do README de `sim/`: vinte segundos de decolagem, o equilíbrio a 14 m/s e os modos de voo ali.
  fn `main:9`
- `core/src/sim/gust.zig` — Resposta no tempo a uma rajada, em voo nivelado reto: o avião sai equilibrado em `airspeed` e `height`, a rajada
  tipos `Case:24`, `Mode:190`, `Poles:195`
  fn `begin:44`, `advance:114`, `settled:140`, `respond:173`, `gustSpeed:182`, `poles:218`
- `core/src/sim/linear.zig` — Modelo linear em torno do voo nivelado equilibrado (estabilidade dinâmica).
  tipos `LinModel:29`, `LinSloshModel:258`
  fn `rigid:63`, `linearize:189`, `linearizeAt:195`, `linearizeSlosh:318`, `linearizeSloshAt:323`, `residual:364`
- `core/src/sim/modes.zig` — Os modos dinâmicos do avião equilibrado e as qualidades de voo: o que a aba Estabilidade mostra depois da
  tipos `Mode:23`, `Pole:26`, `Class:167`, `Phase:169`, `Check:171`, `Criteria:185`, `Row:242`, `Input:347`
  fn `classify:67`, `liquidPoles:152`, `rollRequirement:174`, `mil8785c:208`, `noCriteria:236`, `evaluate:251`, `passes:338`, `respond:368`
- `core/src/sim/runner.zig` — Executor de uma corrida: eventos discretos, paradas, registro e checkpoints.
  tipos `Status:27`, `Instance:38`
  fn `stateText:68`, `configure:98`, `handover:166`, `resetGround:188`, `resetAir:242`, `startAir:247`, `run:405`
- `core/src/sim/simple_perf.zig` — Desempenho por cálculo simples (sem simulação no tempo), como na "planilha suprema":
  tipos `SimpleCfg:24`, `SimpleRow:53`, `SimpleSummary:77`
  fn `density:109`, `compute:133`
- `core/src/sim/state.zig` — Layout do vetor de estados (definido em comptime a partir dos limites)
  tipos `Entry:7`, `Flags:87`, `Run:103`, `Ctx:119`
  fn `index:57`, `rps:66`, `sx:70`, `sy:74`, `sxd:78`, `syd:82`
- `core/src/sim/static.zig` — Estabilidade estática do avião montado: o que a aba Estabilidade calcula antes da dinâmica. É a mesma conta de
  tipos `Inputs:34`, `Probe:37`, `CenterEffects:235`, `CenterCase:261`, `Sweep:325`, `Variable:402`, `Limits:482`, `WingStrip:545`, `Aileron:548`, `RollSizing:561`, `ElevatorSizing:637`, `RudderSizing:683`
  fn `centerEffects:264`, `cgSweep:338`, `limitCrossing:365`, `gearForRotation:379`, `derivative:406`, `rollDamping:439`, `yawDamping:445`, `alphaForLift:453`, `scissorLimits:486`, `minTail:511`, `timeToBank:526`, `aileronSizing:573`, `interpolate:617`, `elevatorSizing:646`, `rudderSizing:696`
- `core/src/sim/tests.zig` — Testes de integração do núcleo: aeronave monomotora convencional (a do código
  fn `aircraft:18`
- `core/src/sim/trim.zig` — Equilíbrio (trimagem) e desempenho por velocidade, sem integração no tempo.
  tipos `Ctx:26`, `Shortage:157`, `Equilibrium:167`
  fn `solve:140`, `equilibrium:171`, `slowestEquilibrium:192`, `performance:199`

**core/src/sizing/**

- `core/src/sizing/chain.zig` — A cadeia do mini-MDO para um tipo de aeronave e um provedor de tração, gerada em comptime:
  tipos `CoreThrust:25`, `LinearThrust:48`
  fn `checkThrust:19`, `decode:59`, `motorsFor:81`, `Chain:97`
- `core/src/sizing/constraints.zig` — O diagrama de restrições do dimensionamento inicial (o par de `aerosim/sizing/constraints.py`): a razão
  tipos `ParabolicPolar:28`, `Requirements:47`, `Kind:67`, `Limit:101`, `DesignPoint:188`
  fn `estimatePolar:39`, `conditionSpeed:120`, `requiredThrustWeight:132`, `limitLoading:165`, `envelope:173`, `designPoint:206`
- `core/src/sizing/exemplo.zig` — O exemplo do README de `sizing/`: a envergadura e a área livres, uma pista de 50 m e dez iterações do enxame.
  fn `main:10`
- `core/src/sizing/ground.zig` — Corrida de decolagem rápida da sprint (etapa Motores, `aerosim/design/power.py: performance`): a mesma
  tipos `GroundRun:25`
  fn `interp:57`, `rotSpeed:84`, `rotationMoment:95`, `run:102`, `mtow:130`
- `core/src/sizing/kinds.zig` — Tipos de aeronave do dimensionamento: cada um é um tipo Zig com a mesma interface, conferida em
  tipos `Hover:20`, `Conventional:49`, `FlyingWing:76`, `Tailsitter:102`, `Vtol:128`
  fn `pairSigma:25`, `wingsInducedFactor:37`, `check:158`
- `core/src/sizing/motorprop.zig` — Tração em regime de um conjunto motor + hélice + bateria com acelerador cheio, para a curva T(V) da sprint
  tipos `MotorProp:38`, `Limit:63`, `Point:73`
  fn `point:97`, `pointWith:102`, `thrust:142`, `curve:147`, `curvePoints:152`
- `core/src/sizing/optimize.zig` — Otimizadores do mini-MDO atrás de uma interface só.
  tipos `Eval:16`, `Problem:21`, `Recorder:50`, `Result:79`, `Pso:100`, `RandomSearch:156`
  fn `check:188`, `run:198`
- `core/src/sizing/sizing.zig` — Dimensionamento inicial (mini-MDO) no núcleo: avalia um vetor de projeto e otimiza.
  fn `eval:20`, `fitness:29`, `optimize:49`, `name:59`
- `core/src/sizing/stages.zig` — Estágios da cadeia de dimensionamento, cada um uma função pura com entradas e saídas pequenas:
  tipos `Curve:21`, `Geo:45`, `Polar:71`, `Env:86`, `Mass:206`
  fn `geometry:48`, `blendAirfoils:59`, `polar:74`, `stallSpeed:98`, `envelope:103`, `sustainedN:136`, `ceiling:146`, `landingRun:170`, `takeoffRun:176`, `canHover:201`, `emptyMass:209`, `linearCurve:223`
- `core/src/sizing/tail.zig` — A empenagem da etapa "Empenagem e comandos" (`aerosim/design/tail.py`): áreas por volume de cauda, estática
  tipos `Layout:22`, `Wing:48`, `OtherWing:67`, `PitchStrip:75`, `TailAirfoil:85`, `Input:93`, `Result:134`, `Statics:360`
  fn `helmbold:35`, `flapEffectiveness:41`, `analyze:203`
- `core/src/sizing/types.zig` — Tipos do dimensionamento inicial (mini-MDO): a configuração que vem do Python, o vetor de
  tipos `Variable:15`, `VarKind:49`, `VarSpec:57`, `Quantity:65`, `Comparison:136`, `Constraint:146`, `AirfoilData:164`, `LayoutData:175`, `PropSet:185`, `AircraftKind:193`, `Objective:206`, `SizingCfg:214`, `SizingOut:257`, `SearchMethod:274`, `OptOpts:283`, `Individual:295`
  fn `variable:44`, `quantity:116`, `massDependent:123`, `constrained:131`, `violation:154`
- `core/src/sizing/wing_line.zig` — A etapa Asa do dimensionamento: do perfil escolhido à asa trapezoidal, pela linha sustentadora de Prandtl
  tipos `Trapezoid:44`, `Partition:59`, `SectionAirfoil:69`, `Conditions:75`, `Station:90`, `Planform:96`, `Result:281`
  fn `reynolds:85`, `planformOf:187`, `planformOfPartitions:208`, `totals:237`, `partitionsFromTrapezoid:250`, `analyze:436`, `analyzePlanform:444`, `modelSection:546`

**core/src/structures/**

- `core/src/structures/beam.zig` — Viga de elementos finitos para longarinas e tubos (asa, cauda, tubos de ligação): flexão de Euler–Bernoulli e torção
  tipos `Restraint:25`, `Node:41`, `Element:51`, `NodeResult:57`, `ElementResult:67`
  fn `bendingMatrix:80`, `torsionMatrix:92`, `solve:148`
- `core/src/structures/buckling.zig` — Flambagem do chapeado e da alma, e quantas nervuras um vão precisa para o chapeado não flambar.
  tipos `Orthotropic:24`
  fn `flatPlate:45`, `curvedPanel:57`, `arcRadius:80`, `webShear:85`, `ribsNeeded:96`
- `core/src/structures/exemplo.zig` — O exemplo do README de `structures/`: uma longarina com alma de balsa e dois tubos de carbono sob 60 N·m.
  fn `main:6`
- `core/src/structures/failure.zig` — Critérios de falha num ponto em estado plano de tensão (σ1, σ2 ao longo da fibra e na transversal, τ12), com a
  tipos `Stress:19`, `Strength:26`, `Criterion:36`
  fn `vonMises:54`, `principal:61`, `strengthRatio:69`, `margin:117`
- `core/src/structures/gear.zig` — Trem de pouso: a treliça de tubos como pórtico 3D de elementos finitos (6 graus por nó), as margens de cada tubo e o
  tipos `Node:30`, `Member:39`, `MemberResult:50`, `Drop:227`, `DropResult:241`
  fn `solveFrame:127`, `landing:259`
- `core/src/structures/laminate.zig` — Laminado de compósito pela teoria clássica de laminados (CLT): cada lâmina ortotrópica dá a matriz reduzida Q nos
  tipos `Ply:19`, `Layer:30`, `Stiffness:40`, `LayerStress:49`
  fn `reduced:58`, `rotated:68`, `stiffness:94`, `strains:115`, `layerStresses:146`
- `core/src/structures/section.zig` — Seção composta de uma viga (longarina, tubo de cauda): a seção é uma soma de partes (alma, mesas, tubos, chapeado),
  tipos `Material:23`, `SectionPart:35`, `SectionProperties:63`, `PartStress:71`, `Wall:150`
  fn `properties:88`, `bendingStress:112`, `normalMargin:117`, `stresses:124`, `webShear:134`, `shearMargin:139`, `closedCellTorsion:158`, `openTorsion:171`, `tubeTorsion:181`

**core/src/util/**

- `core/src/util/blocks.zig` — Diagrama de blocos ligados, sem tela: o modelo que o editor de blocos da interface mostra e mexe. Serve para
  tipos `ParamDef:13`, `Kind:26`, `Library:70`, `Node:86`, `Link:97`, `Problem:102`, `Graph:108`, `Layout:655`
  fn `freeNames:603`, `arrange:681`
- `core/src/util/formula_reading.zig` — Como uma fórmula escrita é lida, sem calcular nada: as partes do texto (números, nomes, funções, operadores,
  tipos `TokenKind:14`, `Token:17`, `Node:94`, `Fault:107`, `Reading:125`
  fn `tokenize:20`, `read:224`
- `core/src/util/fuzz.zig` — Fuzzing dos módulos.
  tipos `Src:15`
  fn `check:60`, `checkScaled:69`
- `core/src/util/parallel.zig` — Trabalho em paralelo nos alvos que têm threads, e o mesmo código em série onde não há (o navegador de hoje).
  fn `spawn:17`, `workers:23`, `forEach:31`
- `core/src/util/paths.zig` — Qualquer número dentro de um struct, pelo caminho: `stall_speed`, `plane.fuselage.length`,
  tipos `Entry:13`
  fn `Catalog:16`
- `core/src/util/plot.zig` — Gráficos de linha em SVG, sem nenhuma dependência: os testes do núcleo desenham o que calcularam, para o dono
  tipos `Series:11`, `Style:18`, `Figure:21`
  fn `writeSvg:63`, `save:156`, `fromTest:167`
- `core/src/util/qr.zig` — QR code (ISO/IEC 18004:2015) para um texto curto, como o endereço da sala: modo byte, correção M e versões 1 a 10
  tipos `Qr:43`
  fn `encode:63`, `formatBits:242`
- `core/src/util/xflr5.zig` — A polar de avião exportada pelo XFLR5 (análise de avião por LLT, VLM1, VLM2 ou painéis; Polars → Export), lida
  tipos `Method:14`, `Polar:30`
  fn `parse:67`
- `core/src/util/xlsx.zig` — Leitor de planilhas `.xlsx` sem dependência de fora: o arquivo é um `.zip` (APPNOTE da PKWARE) com uma folha de
  tipos `Value:24`, `Cell:40`, `Alignment:47`, `Borders:50`, `Style:58`, `Styled:73`, `Range:80`, `ColumnWidth:93`, `RowHeight:100`, `Sheet:106`, `Workbook:190`
  fn `parseAddress:237`, `parseRange:488`, `pixels:502`, `applyTint:575`
- `core/src/util/xlsx_writer.zig` — Gravador de planilhas `.xlsx` sem dependência de fora, o par do `xlsx.zig`: monta as partes do Office Open XML
  tipos `Style:18`, `ChartSeries:63`, `Chart:72`, `Sheet:84`
  fn `address:127`, `sheetName:143`, `write:158`
- `core/src/util/zip.zig` — O zip (APPNOTE da PKWARE) sem dependência de fora: ler o índice e as partes (guardadas ou com deflate) e gravar um
  tipos `Archive:15`, `Writer:86`
- `core/src/util/zon_json.zig` — A ponte entre os dados em JSON (a árvore `std.json.Value`, como a Montagem e as etapas guardam o avião) e o texto
  fn `write:15`, `toZon:21`, `jsonToZon:28`, `read:120`, `zonToJson:130`


## Zig · AeroDrive (`aerodrive/src`)

**aerodrive/src/**

- `aerodrive/src/main.zig` — AeroDrive: abre o menu inicial com o avião (o último escolhido, ou o do argumento).
- `aerodrive/src/tests.zig` — Todos os testes do aerodrive que não precisam de janela (`zig build test`).

**aerodrive/src/app/**

- `aerodrive/src/app/app.zig` — O jogo inteiro: o que as telas dividem (fontes, widgets, configurações, o avião carregado, som,
  tipos `Id:57`, `Next:59`, `Plane:68`, `Screens:87`, `App:103`
- `aerodrive/src/app/library.zig` — Biblioteca de aviões: os `.aero` (e os `.json` antigos) das pastas de exemplos e de "meus aviões" (os salvos pela
  tipos `Group:20`, `Entry:34`, `Library:42`
  fn `readAircraft:57`, `scan:68`, `fingerprint:107`, `safeFileName:166`, `entryName:187`
- `aerodrive/src/app/paths.zig` — Onde ficam as coisas no disco, a partir das variáveis de ambiente:
  tipos `Paths:13`
  fn `resolve:33`
- `aerodrive/src/app/plane_settings.zig` — Configurações de cada avião, lembradas por arquivo: a sessão (chão/mesa, pouso, quem pilota,
  tipos `PlaneSettings:14`
- `aerodrive/src/app/settings.zig` — Configurações do jogador, guardadas entre uma vez e outra: avião escolhido, sessão (cenário,
  tipos `CameraKind:12`, `CameraSettings:14`, `ControlMode:33`, `Settings:49`
  fn `sanitizeProfile:191`
- `aerodrive/src/app/storage.zig` — Interface de armazenamento por caminho: ler, gravar, listar e apagar. Configurações, biblioteca
  tipos `Kind:28`, `Entry:30`, `Listing:36`, `Storage:52`, `DiskStorage:85`, `BrowserStorage:140`
  fn `parseListing:174`
- `aerodrive/src/app/store.zig` — Interface de armazenamento chave → bytes (e o valor em ZON por cima, no arquivo `.aerocfg`). Quem guarda
  tipos `Store:15`, `FileStore:74`, `MemStore:106`
  fn `decode:56`, `encode:64`, `keyFor:152`

**aerodrive/src/audio/**

- `aerodrive/src/audio/engine_sound.zig` — Som do motor e do vento: acelerador → altura (pitch) e volume da hélice; velocidade do ar →
  tipos `Tuning:8`, `Engine:16`, `Out:31`, `WindTuning:42`
  fn `map:33`, `wind:50`
- `aerodrive/src/audio/player.zig` — Toca os sons (raylib). Os .mp3 vão dentro do programa (`assets/`):
  tipos `Player:56`

**aerodrive/src/camera/**

- `aerodrive/src/camera/camera.zig` — Câmeras: cada uma é um objeto com a mesma interface (`update` + `view`); a tela só pede a vista.
  tipos `View:11`, `Input:19`, `Orbit:26`, `Chase:63`, `Ground:91`, `Camera:115`

**aerodrive/src/gfx/**

- `aerodrive/src/gfx/pose.zig` — Onde cada peça está num instante: driver da peça + estado do voo -> transformação rígida.
  tipos `DriveState:18`, `Rigid:28`
  fn `about:48`, `piece:54`, `body:72`
- `aerodrive/src/gfx/render.zig` — Desenho com raylib (pelo raylib-zig) — a única parte que conhece a biblioteca gráfica, junto
  tipos `Scene:90`
  fn `toScreen:27`, `matrix:33`, `camera3d:44`, `color:48`, `hangarGrid:170`, `drawField:183`, `drawTrail:203`

**aerodrive/src/input/**

- `aerodrive/src/input/channels.zig` — Canais de comando: o que está apertado no controle (eixos −1..1, gatilhos 0..1, botões) ->
  tipos `Source:15`, `Pad:46`, `Action:66`, `Bindings:90`, `KeyRole:136`, `Keys:186`, `Scheme:238`, `Curve:264`, `Raw:287`, `Commands:303`, `Profile:309`, `Inputs:342`, `State:345`
  fn `samePad:131`
- `aerodrive/src/input/gamepad.zig` — Leitura do controle e do teclado (raylib) → o que está apertado (`channels.Raw`) + botões de
  tipos `Actions:62`, `Reader:71`
  fn `keyDown:31`, `keyPressed:37`, `actionKey:43`, `padPressed:49`, `pressedKey:55`, `devToggle:155`, `toRaylib:167`, `pressedButton:189`
- `aerodrive/src/input/keyboard_layout.zig` — O desenho do teclado (ABNT, sem o numérico): as fileiras, a largura de cada tecla e o que vai escrito nela.
  tipos `Key:7`
  fn `name:26`, `raylibKey:35`
- `aerodrive/src/input/mapping.zig` — O que cada peça do controle faz, peça por peça (a tela Teclado e controle troca por aqui): um analógico tem dois
  tipos `Part:9`, `Slot:59`, `Command:89`, `Function:115`
  fn `options:140`, `current:170`, `conflict:184`, `assign:197`, `optionIndex:221`, `describe:227`, `partConflict:248`
- `aerodrive/src/input/touch.zig` — Controles por toque (celular, tablet): dois manches virtuais e dois botões, desenhados sobre o
  tipos `Point:16`, `Stick:18`, `Button:23`, `ButtonArea:25`, `Layout:30`, `State:58`, `Controls:74`
  fn `layout:38`

**aerodrive/src/record/**

- `aerodrive/src/record/datalog.zig` — Dados de um voo gravado: as linhas do núcleo (todas as grandezas escalares do `LogRow`, mais
  tipos `DataLog:19`, `Table:68`
- `aerodrive/src/record/pages.zig` — As páginas de gráficos de um voo gravado — as mesmas grandezas da aba Missão da GUI: planos
  tipos `Series:10`, `Page:12`, `Range:69`, `Ticks:89`
  fn `available:53`, `list:60`, `range:72`, `ticks:92`
- `aerodrive/src/record/recorder.zig` — Gravação de um voo, ligada e desligada no meio do voo: cada gravação é uma pasta
  tipos `Info:17`, `Recorder:22`, `Entry:156`, `Catalog:163`
  fn `stampOf:90`, `list:173`, `deleteVideo:205`, `deleteRecording:213`, `label:220`
- `aerodrive/src/record/video.zig` — Vídeo do voo em .mp4: os quadros da tela (RGBA) vão por um cano para o `ffmpeg` (H.264).
  tipos `Video:6`
  fn `accepts:56`
- `aerodrive/src/record/video_player.zig` — Assistir um .mp4 gravado dentro do jogo: o `ffprobe` diz o tamanho, a taxa e a duração; o
  tipos `Info:12`, `Decoder:62`
  fn `parseProbe:15`, `outSize:31`, `probe:38`

**aerodrive/src/screens/**

- `aerodrive/src/screens/aircraft_menu.zig` — Aeronave: escolher o arquivo (exemplos e "meus aviões" da GUI) — o modelo 3D troca na hora —,
  tipos `AircraftMenu:26`
  fn `compass:175`
- `aerodrive/src/screens/camera_menu.zig` — Câmera: distância e altura da perseguição (em envergaduras), campo de visão e a câmera
  tipos `CameraMenu:21`
- `aerodrive/src/screens/control_menu.zig` — Controle avançado (dentro de Teclado e controle), em duas abas:
  tipos `ControlMenu:32`
- `aerodrive/src/screens/flight.zig` — Voo: o drive_manager avança a física em tempo real; no manual, o controle (com as curvas do
  tipos `Flight:56`
- `aerodrive/src/screens/fly_menu.zig` — Voar: onde começa (chão ou mesa), onde pousa (chão ou plataforma), quem pilota no começo
  tipos `FlyMenu:27`
- `aerodrive/src/screens/keys_menu.zig` — Teclado e controle: o desenho do controle com o que cada botão e cada analógico faz, e o teclado com as teclas do
  tipos `KeysMenu:38`
- `aerodrive/src/screens/main_menu.zig` — Menu inicial: a aeronave em exposição, viva (o controle mexe nas superfícies e o gatilho gira a
  tipos `MainMenu:38`
- `aerodrive/src/screens/options_menu.zig` — Opções (do menu inicial): Teclado e controle (e, dentro dele, o Avançado), Câmera, Som, Voos gravados e a tela (janela ou tela cheia,
  tipos `OptionsMenu:13`
- `aerodrive/src/screens/pause_menu.zig` — Pausa (Start / Esc no voo): o voo congelado por trás e o menu no painel escuro do HUD, na ordem do que se faz
  tipos `PauseMenu:15`
- `aerodrive/src/screens/recording_view.zig` — Dados de um voo gravado: a lista de gráficos disponíveis à esquerda (as grandezas da aba Missão)
  tipos `RecordingView:17`
- `aerodrive/src/screens/recordings_menu.zig` — Voos gravados: as gravações (mais novas primeiro); escolhida uma: assistir o vídeo aqui dentro
  tipos `RecordingsMenu:16`
- `aerodrive/src/screens/sound_menu.zig` — Som: volume geral e o teste — o acelerador de teste (ou o gatilho / W e S) muda a altura e o
  tipos `SoundMenu:13`
- `aerodrive/src/screens/video_view.zig` — Assistir o vídeo de um voo gravado dentro do jogo. A / Espaço: pausa e continua · ← →: volta e
  tipos `VideoView:14`

**aerodrive/src/sim/**

- `aerodrive/src/sim/drive_manager.zig` — drive_manager: dono da simulação durante o voo. A cada quadro avança o núcleo até o tempo do
  tipos `Commands:32`, `Pilot:36`, `Phase:42`, `Frame:45`, `DriveManager:67`
  fn `blend:278`
- `aerodrive/src/sim/realtime.zig` — A física do voo numa thread própria (no PC). A thread acorda a cada tique (`Numerics.drive_tick_rate`, 120 por
  tipos `Snapshot:67`, `Input:75`, `Realtime:81`
  fn `TripleBuffer:27`
- `aerodrive/src/sim/session.zig` — Sessão de voo: o que o jogador escolhe nos menus antes de voar (cenário, modo, vento, sloshing,
  tipos `Scenario:7`, `Landing:19`, `Mode:31`, `Session:43`
  fn `gearExtent:98`

**aerodrive/src/sys/**

- `aerodrive/src/sys/browser.zig` — A ponte com a página no navegador (só no alvo web). As funções `extern` estão em JS, em
  tipos `Size:65`, `TriggerSide:100`, `ImportedFile:128`
  fn `fileSize:32`, `fileRead:38`, `fileWrite:43`, `folderList:48`, `pathRemove:60`, `viewportSize:69`, `screenPixels:77`, `openFilePicker:86`, `download:91`, `touchSeen:96`, `gamepadTrigger:103`, `videoStart:111`, `videoStop:116`, `leave:121`, `takeImport:148`, `queueImport:155`
- `aerodrive/src/sys/keep_awake.zig` — Não deixa a tela escurecer nem apagar com o jogo aberto. Jogar só com o controle não conta como
  tipos `KeepAwake:20`
- `aerodrive/src/sys/platform.zig` — Em que plataforma o programa foi compilado (decidido em comptime pelo alvo).
- `aerodrive/src/sys/stats.zig` — Números do painel de desenvolvedor (F3): memória (RAM residente) e uso de CPU do processo.
  tipos `Sample:34`, `Sampler:39`
  fn `parseStatm:10`, `parseStatTicks:19`

**aerodrive/src/ui/**

- `aerodrive/src/ui/attitude.zig` — O horizonte artificial do HUD (o instrumento do ícone do AeroDrive): o horizonte gira com a rolagem e sobe ou desce
  tipos `Style:8`
  fn `draw:93`
- `aerodrive/src/ui/dev_overlay.zig` — Painel de desenvolvedor (F3, como no Minecraft): quadros por segundo, tempo do quadro, memória
  fn `draw:10`
- `aerodrive/src/ui/display.zig` — As medidas da tela em que o jogo desenha. No PC são os pixels da janela. No navegador o canvas
  fn `scale:13`, `width:18`, `height:23`, `setScale:33`, `restoreScale:40`, `beginScissor:46`, `touchPosition:57`
- `aerodrive/src/ui/glyphs.zig` — Símbolos dos botões nas dicas da tela: com controle ligado, o botão do Xbox (símbolo branco
  tipos `Btn:14`, `Hint:22`
  fn `fromPad:17`, `padShown:31`, `button:36`, `key:95`, `hints:107`, `hintsWidth:123`
- `aerodrive/src/ui/input_drawing.zig` — Desenho do controle e do teclado com o que cada botão e cada tecla faz no voo (a tela Teclado e controle).
  tipos `KeySlot:266`
  fn `conflictText:45`, `gamepad:73`, `keyboardHeight:229`, `keyboard:235`, `legend:270`
- `aerodrive/src/ui/minimap_view.zig` — Desenha o minimapa (plano XY, norte para cima): pista, percurso planejado, rastro, carga solta,
  tipos `Input:11`
  fn `draw:21`
- `aerodrive/src/ui/plot.zig` — O gráfico dos voos gravados: cada página (`record/pages.zig`) vira curvas do gráfico da capacidade gui
  tipos `Curves:13`
  fn `draw:63`
- `aerodrive/src/ui/preview.zig` — Janela 3D dentro de um menu (a aeronave girando, o zoom numa superfície, a vista da câmera de
  tipos `Preview:13`
- `aerodrive/src/ui/showcase.zig` — A aeronave em exposição num retângulo do menu: gira devagar sozinha, arrastar gira, a roda
  tipos `Showcase:14`
- `aerodrive/src/ui/theme.zig` — Aparência das telas do jogo: as cores comuns e a fonte vêm da capacidade gui (`gui/theme.zig`); aqui ficam só as
  tipos `Fonts:66`, `BarColors:91`
  fn `bg:10`, `panel:13`, `hover:16`, `selected:19`, `text:22`, `muted:25`, `danger:28`, `ok:31`, `title:35`, `title_hi:38`, `panel_alt:41`, `muted_light:44`, `isDark:49`, `setDark:54`, `card:111`, `commandBar:117`, `commandBarColored:122`
- `aerodrive/src/ui/touch_view.zig` — Desenha os controles por toque (`input/touch.zig`) sobre o voo: os dois manches com a bolinha
  fn `draw:15`
- `aerodrive/src/ui/widgets.zig` — Widgets dos menus (modo imediato): cada quadro a tela chama `begin`, os widgets na ordem em que
  tipos `Nav:33`, `Ui:48`, `Row:308`, `ScrollList:311`, `Column:368`
  fn `touchMode:20`, `header:391`, `footer:402`

**aerodrive/src/world/**

- `aerodrive/src/world/field.zig` — O campo de voo como formas simples (sem modelos 3D): chão com grade, pista com marcas a cada
  tipos `colors:13`, `Box:27`, `Line:28`, `Field:33`
  fn `build:66`, `windArrows:119`
- `aerodrive/src/world/minimap.zig` — Minimapa (vista de cima, plano XY): escolhe a escala para caber o percurso, o rastro e o avião
  tipos `Map:7`, `Bounds:31`


## Zig · interface do aerosim (`aerosim/gui`)

**aerosim/gui/**

- `aerosim/gui/assembly.zig` — O avião da Montagem: lê o `.json` pela capacidade "aircraft" do núcleo (`core/src/aircraft`, a mesma que o simulador
  tipos `Assembly:26`, `Balance:105`, `BoxView:319`, `BoxRun:340`, `BoxLabel:407`
  fn `balance:115`, `loadAircraft:127`, `loadAircraftText:135`, `readAircraftText:144`, `load:166`, `fromBytes:174`, `fillAirfoilFiles:192`, `parseDat:227`, `findExample:259`, `buildBox:414`
- `aerosim/gui/box_plan.zig` — A caixa de transporte em duas vistas planas, na mesma escala da tela: de lado, com as peças transparentes, e o corte
  fn `draw:32`
- `aerosim/gui/main.zig` — A interface do aerosim em Zig (raylib e raygui), com as contas no núcleo.
- `aerosim/gui/page.zig` — Uma subaba da janela, desenhada a partir do que o Python descreve (`python_bridge.zig`): a tela não conhece
  tipos `Kind:42`, `shared:47`, `Page:404`
- `aerosim/gui/python_bridge.zig` — A ponte com os métodos de fora do núcleo (lltdrek, AeroSandbox, AVL), que são bibliotecas em Python: a tela abre
  tipos `Waiter:30`, `Bridge:46`
- `aerosim/gui/room_panel.zig` — A janela "Sala…" do aerosim e os popups da sala. A janela abre ou acha uma sala na rede local, mostra quem está
  tipos `Tag:43`, `Review:57`, `Action:64`, `Panel:84`
  fn `pageRoomName:34`, `reviewPopup:257`, `historyPopup:286`, `joinPopup:310`, `versionPopup:321`, `filePopup:339`, `refusedPopup:349`
- `aerosim/gui/room_share.zig` — O avião do aerosim como elemento da sala: o texto `.json` do avião é visto como uma lista de folhas (cada número,
  tipos `Stats:16`
  fn `leaf:22`, `forEachLeaf:79`, `diff:118`, `read:190`, `write:210`
- `aerosim/gui/screen.zig` — A tela do aerosim: o cabeçalho, as abas das áreas e as subabas de cada uma, na mesma arrumação da antiga GUI PyQt.
  tipos `Screen:54`
- `aerosim/gui/tests.zig` — Os testes sem janela da interface do aerosim: escalas dos gráficos, exportar, o toque (mouse e dedo) e a leitura

**aerosim/gui/tabs/**

- `aerosim/gui/tabs/config_tab.zig` — O painel da Montagem, o par de `info_html` (`config_tab.py`): tudo o que dá para saber da configuração sem
  tipos `Row:23`, `Section:25`, `Panel:28`, `Part:368`, `Component:371`, `FieldKind:487`, `Spec:490`, `EditableList:913`, `Layout:916`, `NewPart:1321`
  fn `panel:60`, `components:392`, `specs:605`, `placeFreeBody:867`, `placeMounted:895`, `layout:933`, `addItem:1095`, `removeItem:1123`, `apply:1168`, `add:1378`, `remove:1484`, `importPart:1543`, `componentOf:1561`, `moveBy:1572`, `setWind:1601`, `rename:1608`, `serialize:1614`


## Zig · interface do aeroopt (`aeroopt`)

**aeroopt/**

- `aeroopt/build.zig` — Interface do aeroopt em Zig (raylib e raygui). As peças comuns das telas vêm da interface do aerosim
  fn `build:12`
- `aeroopt/main.zig` — A interface do aeroopt em Zig (raylib e raygui), com as peças da interface do aerosim.
- `aeroopt/tests.zig` — Os testes sem janela da interface do aeroopt: a rodada, o problema (`.opt.json`), o catálogo das

**aeroopt/evaluate/**

- `aeroopt/evaluate/aircraft_values.zig` — Qualquer número do avião montado, pelo caminho (`stall_speed`, `plane.surfaces.wing.span`...). A busca é a do
- `aeroopt/evaluate/catalog.zig` — O catálogo das grandezas do avião, separado por componente (Asa, EH, EV, Fuselagem, Motor, Hélice, Bateria, Trem,
  tipos `Component:13`, `Entry:51`, `Listed:223`
  fn `find:195`, `componentOf:201`, `textOf:226`, `list:234`, `keysAndTexts:272`
- `aeroopt/evaluate/evaluate.zig` — Um candidato do aeroopt avaliado em Zig (o `SurfaceSizing.point` do Python, sem a geometria e a estabilidade
  tipos `Assignment:21`, `Point:24`, `Designed:99`, `Checks:165`, `Limit:175`, `SimpleTakeoff:306`, `Flight:443`
  fn `assign:41`, `applyCategory:60`, `assemble:111`, `point:205`, `pointWith:210`, `flight:451`
- `aeroopt/evaluate/geometry_check.zig` — A geometria de um avião montado antes da nota: se as peças cabem juntas. O avião vira uma cena de caixas, discos
  tipos `Settings:17`, `Outcome:25`
  fn `sceneOf:57`, `check:115`

**aeroopt/flow/**

- `aeroopt/flow/flow_blocks.zig` — O fluxo da otimização em blocos: o mesmo editor da pontuação, com uma biblioteca que mostra o que a rodada faz,
  tipos `Fault:607`
  fn `fromProblem:441`, `check:784`, `toProblem:910`, `planeTags:1056`, `writeSummary:1100`

**aeroopt/gui/**

- `aeroopt/gui/room_window.zig` — A janela "Sala…" do aeroopt, como a do aerosim: o seu nome e a senha; sem sala, criar uma (com nome) ou entrar
  tipos `Action:16`, `Window:30`
- `aeroopt/gui/room_work.zig` — Calcular em rede: a sala de cálculo do aeroopt. Quem otimiza abre a sala; os outros computadores da mesma rede
  tipos `Host:51`, `HelperStatus:277`, `Helper:281`, `PageHelper:484`, `Rooms:592`
  fn `identity:33`
- `aeroopt/gui/screen.zig` — A tela do aeroopt: à esquerda o problema (`problem_panel.zig`: o projeto, abrir e gravar o `.opt.json`, um botão
  tipos `Screen:55`
- `aeroopt/gui/editors/flow_editor.zig` — "Fluxo da otimização…": abre o editor de blocos da interface comum com a biblioteca do fluxo (`flow_blocks.zig`)
  tipos `FlowEditor:14`
- `aeroopt/gui/editors/score_editor.zig` — "Criar ou editar em blocos" da Pontuação: abre o editor de blocos da interface comum com a biblioteca da nota
  tipos `ScoreEditor:22`
- `aeroopt/gui/optimize/charts.zig` — Os gráficos da aba Otimizar que não dependem da tela: os eixos do mapa (as variáveis livres e as grandezas do
  tipos `Result:15`, `Axis:38`, `Columns:83`
  fn `axisValue:44`, `axisCount:60`, `axisAt:64`, `axisLabel:70`, `padded:99`, `drawPaths:106`, `bars:180`
- `aeroopt/gui/optimize/library_tab.zig` — A aba Biblioteca das Variáveis: o que as listas da busca podem escolher (perfis, motores, hélices, baterias) e a
  tipos `Request:27`, `LibraryTab:29`
- `aeroopt/gui/optimize/problem_panel.zig` — A esquerda do aeroopt: abrir e gravar o problema (`.opt.json`, com o avião de partida dentro), um botão por parte do
  tipos `Request:47`, `Panel:52`
- `aeroopt/gui/optimize/quantity_picker.zig` — A janela que escolhe uma grandeza do catálogo único (`evaluate/catalog.zig`): a lista por componente, com o nome
  tipos `QuantityPicker:17`
- `aeroopt/gui/sensitivity/sensitivity_tab.zig` — A aba Sensibilidade: roda a sensibilidade (`sensitivity.zig`) do avião selecionado fora do laço da tela e mostra
  tipos `Tab:20`
- `aeroopt/gui/viewer/best_plots.zig` — Os gráficos de um avião da rodada (o melhor, ou o selecionado): o candidato é montado de novo e passa pelas
  tipos `BestPlots:53`
- `aeroopt/gui/viewer/plane_view.zig` — O avião selecionado em 3D: o candidato é montado de novo (`evaluate.assemble`) fora do laço da tela, as peças saem
  tipos `Built:20`, `PlaneView:34`

**aeroopt/problem/**

- `aeroopt/problem/inputs.zig` — O catálogo das entradas do aeroopt: tudo o que se escolhe nas etapas do projeto (a chave do `.opt.json`, o
  tipos `Group:8`, `Source:37`, `Input:40`
  fn `find:163`, `label:169`, `groupOf:174`
- `aeroopt/problem/problem.zig` — O problema do aeroopt como arquivo (`.opt.json`, formato "aeroopt/1"): o que pode variar no avião e entre que
  tipos `VariableKind:16`, `Comparison:41`, `Variable:66`, `Constraint:77`, `Problem:86`
  fn `parse:128`, `load:163`, `write:169`, `writeToml:176`
- `aeroopt/problem/project_link.zig` — O problema e o projeto da sprint: o valor que o avião tem em cada entrada (a coluna "valor do avião"), o que
  fn `field:26`, `valueText:34`, `valueNumber:46`, `available:57`, `configurationNames:72`, `fromProject:138`, `foldBounds:178`
- `aeroopt/problem/summary.zig` — O que a esquerda do aeroopt mostra do problema sem desenhar nada: os nomes dos métodos de cada etapa, as
  tipos `Part:13`, `Method:38`
  fn `migrateCategories:97`, `isolate:124`, `choiceList:132`, `methodIndex:140`, `methodLabel:145`, `section_of:150`, `section_of_object:156`, `text:161`, `number:166`, `boolean:175`, `writeSummary:198`, `writeCondition:247`, `writeConstraints:262`
- `aeroopt/problem/toml.zig` — A árvore do JSON (`std.json.Value`) como TOML e de volta: o problema do aeroopt pode ser gravado em `.toml` (o
  fn `write:20`, `parse:143`
- `aeroopt/problem/variables_io.zig` — As variáveis e as restrições do problema numa planilha (`.xlsx`) ou num JSON, para editar fora e trazer de volta,
  tipos `Format:31`, `Imported:58`, `Equipment:61`
  fn `exportBytes:66`, `importBytes:202`, `equipmentOf:419`, `setEquipment:434`, `equipmentTotal:447`, `applyEquipment:456`, `yearOf:517`, `applyMasses:536`

**aeroopt/run/**

- `aeroopt/run/context.zig` — O contexto de uma rodada para quem ajuda numa sala: tudo o que outro computador precisa para avaliar os mesmos
  tipos `List:17`, `Context:20`
  fn `write:30`, `read:66`, `prepareHelper:86`
- `aeroopt/run/outputs.zig` — O que sai de uma rodada, gravado sozinho na pasta dela (`<pasta das rodadas>/<problema>_<data>/`; a pasta das
  tipos `RunFolder:64`, `TrialsLog:104`
  fn `writeCsv:19`, `defaultRoot:52`, `saveRunCsv:208`, `writeSensitivityCsv:218`, `saveSensitivityCsv:241`, `saveProject:271`
- `aeroopt/run/page_workers.zig` — Os trabalhadores da página: no navegador não há threads e uma conta longa prende a tela, então os aviões são
  tipos `Workers:20`
  fn `encodeSensitivity:92`
- `aeroopt/run/run.zig` — A rodada do aeroopt: a busca do núcleo (`core.optim.ga`, o algoritmo genético) escolhe os valores das variáveis
  tipos `Phase:41`, `GeneticSettings:63`, `Loop:73`, `Outcome:87`, `Condition:100`, `Part:164`, `Stage:181`, `Gene:198`, `Method:209`, `Run:225`, `TrialStage:346`, `Trial:363`, `TrialSink:386`, `Batch:923`, `Execution:928`, `Paced:1166`, `Remote:1341`, `Graded:1573`, `Reasons:1920`
  fn `prepare:399`, `additionsOf:768`, `usePhase:892`, `execute:913`, `phaseMeasures:1227`, `encodeJob:1443`, `evaluateJob:1453`, `phaseOfJob:1465`, `quantitiesOf:1583`, `grade:1604`, `gradeWith:1609`, `evaluateFresh:1677`, `sameValues:1888`, `assignments:1897`, `assignmentsOf:1902`, `reasonName:1935`, `reasons:1966`
- `aeroopt/run/sensitivity.zig` — A sensibilidade de um avião da rodada: o quanto a nota muda quando uma variável contínua livre sai do lugar.
  tipos `Method:42`, `Settings:58`, `Row:98`, `Result:135`
  fn `compute:281`

**aeroopt/scoring/**

- `aeroopt/scoring/score_blocks.zig` — A pontuação em blocos: a biblioteca de blocos da nota (grandezas e qualquer número do avião, números, contas,
  tipos `Opened:365`
  fn `refresh:134`, `toToml:306`, `toTomlWithDrawing:337`, `openToml:372`, `blockValues:460`, `fromToml:741`, `fromTomlSeparated:746`
- `aeroopt/scoring/scoring.zig` — A pontuação do aeroopt: um arquivo `.toml` por regulamento (`aeroopt/pontuacao`), traduzido para o programa de
  tipos `Quantity:28`, `Input:48`, `Validity:54`, `Comparison:62`, `Module:88`, `Scoring:97`, `Extra:170`, `Rule:173`, `Additions:176`, `Provided:196`
  fn `objective:153`, `load:165`, `loadWith:182`, `sourceText:203`, `parseToml:219`, `compile:570`, `namesIn:575`, `compileWith:605`, `modulesText:747`


## Zig · tela inicial do pacote (`launcher`)

**launcher/**

- `launcher/build.zig` — A tela inicial do programa instalado (o menu do site, no PC), em Zig com raylib. Usa as peças comuns das telas
  fn `build:14`
- `launcher/main.zig` — A tela inicial do AircraftSimulation instalado (o mesmo menu do site): escolhe e abre o aerosim, o aeroopt ou
  fn `main:20`
- `launcher/screen.zig` — A tela inicial do programa instalado, no desenho de planta (blueprint: fundo azul com grade, traço branco e o
  tipos `Screen:83`
- `launcher/tests.zig` — Os testes sem janela da tela inicial: onde estão os programas e os dados, e as versões (baixar, conferir, trocar).
- `launcher/updater.zig` — As versões do programa instalado: atualizar, passar para o beta e voltar para uma versão anterior.
  tipos `Channel:43`, `Release:54`, `Progress:160`, `Verdict:270`, `Store:308`
  fn `validTag:74`, `isBetaTag:84`, `parseReleases:91`, `secureUrl:117`, `shows:122`, `newest:127`, `parseChecksum:133`, `fileChecksum:142`, `download:166`, `downloadAlloc:200`, `extractZip:209`, `writeManifest:240`, `verifyManifest:289`, `fetchReleases:475`
- `launcher/versions_screen.zig` — A tela "Versões" da tela inicial: escolher o canal (oficial ou beta), baixar uma versão nova e voltar para uma
  tipos `View:31`
- `launcher/web_main.zig` — A tela inicial do site (`index.html`): a mesma do programa instalado (`screen.zig`), com os programas abrindo nas
  tipos `os:13`
  fn `main:53`
  **ABI (1 exports)** `projetos_pronto`


## Zig · projetos da equipe (`teams_project`)

**teams_project/**

- `teams_project/comparison.zig` — O mesmo avião em até quatro variantes, uma por cima da outra: as três vistas, os gráficos das entregas, os números
  tipos `Tab:25`, `Side:28`, `Column:31`, `Row:37`, `Options:40`, `Comparison:88`
  fn `drawRow:471`, `sideColor:483`, `readCsv:667`, `overlay:701`
- `teams_project/plan_form.zig` — A janela de preencher o Time: tarefa, reunião, prazo, convite, história e sprint, nova ou aberta para editar (com
  tipos `Kind:18`, `Result:22`, `Form:43`
- `teams_project/plan_tabs.zig` — As abas do Time (Histórias, Cronograma, Equipe, Reuniões) e a Otimização do painel do projeto. Só desenham o que
  tipos `Request:17`, `State:63`
  fn `markedDays:92`, `areaColor:114`, `areaIndex:120`, `today:138`, `drawSchedule:147`, `drawStories:314`, `nextStoryId:439`, `drawOptimization:458`, `hasKey:505`, `drawTeam:535`, `drawMeetings:623`, `calendarUrl:683`, `parts:713`, `drawLock:748`, `lockedButton:754`
- `teams_project/plane_view.zig` — A Visão do projeto da equipe: o avião em 3D (as peças do esqueleto, as mesmas da Montagem do aerosim) e a lista
  tipos `Kind:16`, `Component:19`, `Fact:22`, `PlaneView:24`
  fn `components:123`, `kindOf:133`, `kindLabel:167`, `areasOf:196`, `facts:208`, `surfaceGeometry:280`
- `teams_project/projects_screen.zig` — A aba "Projetos" da tela inicial: os projetos da equipe (pastas com a marca `aircraftsim.zon`, cada uma um
  tipos `ProgramRequest:285`, `View:332`
- `teams_project/roles_tabs.zig` — Os papéis (o cartão da aba Equipe), os pedidos de junção (a aba Pedidos) e as janelas deles: as pessoas de uma área e
  tipos `Request:21`, `State:41`, `VariantForm:358`
  fn `treeOrder:103`, `drawRoles:119`, `drawPeople:204`, `drawRequests:267`
- `teams_project/team_overview.zig` — O que o braço "Projetos" mostra de um projeto da equipe, tirado da pasta e do histórico: a situação de cada área,
  tipos `AreaState:23`, `AreaSummary:42`, `MassRow:51`, `Overview:54`, `EvolutionPoint:195`, `Lane:258`, `Node:261`, `Graph:264`
  fn `aircraftOf:75`, `deliveriesAt:84`, `areaStates:104`, `massSheet:125`, `massByArea:154`, `load:168`, `lineOf:211`, `commitOf:229`, `evolution:236`, `emptyMass:251`, `lanes:278`
- `teams_project/team_plan.zig` — O que a equipe planeja e quem ela é: o cronograma (`gestao/cronograma.zon`: tarefas por área e pessoa, reuniões
  tipos `Task:19`, `Meeting:29`, `Deadline:43`, `Schedule:49`, `Member:56`, `Team:65`, `GithubTeam:75`, `StoryState:84`, `Story:87`, `Sprint:104`, `Stories:111`, `Contact:165`, `Contacts:172`, `TaskState:262`, `Run:274`
  fn `readStories:117`, `parse:132`, `toZon:139`, `readSchedule:155`, `readTeam:160`, `contactsPath:178`, `readContacts:186`, `writeContacts:191`, `emailOf:196`, `withEmail:203`, `dayOf:232`, `dateOf:248`, `taskState:265`, `parseRun:313`, `readRuns:376`, `convergence:407`


## Zig · capacidade gui (`gui`)

**gui/**

- `gui/aircraft_mesh.zig` — As peças de um avião prontas para a vista 3D (`view3d`): o esqueleto do AeroDrive (`aircraft_model.skeleton`)
  tipos `Triangle:13`, `Mesh:22`
  fn `buildMesh:146`
- `gui/app.zig` — O que os dois programas têm igual em volta da tela: a linha de comando, a janela e o laço de desenho, com o
  tipos `Args:17`, `Click:33`
  fn `parseArgs:40`, `run:117`, `runBrowser:232`, `openFromPage:287`
- `gui/blocks_editor.zig` — O editor de blocos, quase em tela cheia: a paleta de blocos à esquerda (em gavetas), a área de desenho no meio
  tipos `Action:23`, `Preview:26`, `Editor:42`
  fn `matches:1193`
- `gui/blueprint.zig` — O desenho de planta (blueprint) da tela inicial e dos Projetos da equipe: o fundo azul com a grade fina e a grossa,
  tipos `Field:82`, `Logos:119`
  fn `ground:13`, `rgba:33`, `background:40`, `sheet:59`, `rule:66`, `divider:71`, `dashed:76`, `titleBlock:86`, `button:105`, `teamSymbol:150`, `palette:177`
- `gui/browser_io.zig` — O `std.Io` dos programas no navegador (aerosim, aeroopt, AeroDrive). No Zig 0.16 o `std.Io.Threaded` não compila
- `gui/checks.zig` — O diagnóstico de uma etapa, como o `ChecksPanel` da GUI em Python: uma linha por verificação (estado, o que se
  tipos `Check:10`, `ChecksPanel:44`
  fn `statusText:25`
- `gui/date_picker.zig` — Escolher datas do jeito brasileiro: os campos dia, mês e ano separados (dd/mm/aaaa), a hora e o minuto, e o
  tipos `Date:13`, `Calendar:88`, `DateFields:191`, `TimeFields:229`
  fn `daysOf:21`, `civil:33`, `daysInMonth:46`, `weekday:55`, `brazilian:60`, `validDays:66`
- `gui/dialogs.zig` — As janelas por cima da tela: o seletor de arquivo (navega pelas pastas e mostra só as extensões pedidas; para
  tipos `FilePicker:18`, `TextPrompt:259`
  fn `home:303`, `button:324`
- `gui/export.zig` — Gravar o que a tela mostra em arquivo: os dados de um gráfico em CSV, a imagem dele em PNG (pelo raylib) e a
  tipos `Column:8`
  fn `writeCsv:15`, `writeText:33`, `saveCsv:47`, `writePdf:56`, `savePdf:107`, `fileName:115`
- `gui/form.zig` — O formulário lateral: campos agrupados (cada grupo com o título em azul, abre e fecha no clique), número, marcador,
  tipos `Kind:15`, `Field:26`, `Group:54`, `Form:83`
- `gui/jobs.zig` — As contas longas fora do laço da tela: uma `Job` roda uma função numa thread própria, e a tela continua
  tipos `Job:15`
  fn `Mailbox:75`
- `gui/menus.zig` — As peças de escolha que as abas repetem: a lista de itens com um selecionado (a lista de candidatos de Perfis,
  tipos `ItemList:12`, `CheckItem:56`, `CheckMenu:65`
  fn `buttonGrid:41`, `checkedText:122`
- `gui/native_dialog.zig` — A janela de abrir e de salvar arquivo (e de escolher uma pasta) do próprio sistema (a do GNOME, do KDE, do Windows ou do macOS), no lugar
  tipos `State:11`, `Dialog:13`
- `gui/numbers.zig` — Números na tela sem janela (testáveis): o texto curto de um campo e as marcas "redondas" dos eixos.
  tipos `Range:45`
  fn `fieldText:7`, `numberText:12`, `niceStep:28`, `decimalsFor:38`, `significant:95`
- `gui/panes.zig` — Painéis que a pessoa aumenta e diminui: um retângulo vira dois, com uma divisa de arrastar no meio, e o tamanho
  tipos `Fixed:20`, `Pane:23`, `ScrollBar:103`
- `gui/phone.zig` — O jeito celular das telas: quando a janela é estreita (um celular em pé), a tela troca as abas de cima pela
  tipos `Symbol:76`, `Mark:89`, `Chips:265`, `Level:326`, `Sheet:342`
  fn `isPhone:25`, `header:30`, `shortLabel:53`, `light:92`, `drawSymbol:103`, `bottomBar:169`, `moreMenu:215`
- `gui/plot.zig` — Gráfico de linhas dentro de um cartão: eixos com marcas redondas, grade fraca, as curvas na paleta do tema
  tipos `Series:24`, `Marker:57`, `Cloud:79`, `Chart:89`, `Axes:193`, `Frame:203`, `Cell:320`, `ExportKind:405`, `DataExport:413`, `Exporter:426`
  fn `readChart:99`, `drawChart:145`, `lines:224`, `table:328`, `tableHeight:371`, `requestExport:408`, `pickGroup:481`, `clearPick:487`, `overlayActive:635`, `overlay:640`, `drawMarker:996`, `cloud:1050`, `ramp:1069`, `colorBar:1085`, `drawFrame:1105`, `dashedLine:1172`
- `gui/pointer.zig` — O ponteiro das telas, igual no PC e no celular: o mouse ou o dedo viram as mesmas coisas (desceu, segura,
  tipos `Point:16`, `Input:24`, `Frame:32`, `Pointer:45`
- `gui/popup.zig` — A regra dos popups: toda janela por cima da tela que avisa, mostra o que vai mudar ou faz uma pergunta usa esta peça,
  tipos `Severity:34`, `LineKind:37`, `Popup:56`, `Answer:134`
  fn `show:145`, `current:154`, `count:159`, `active:164`, `choose:169`, `dismiss:178`, `clear:189`, `draw:195`
- `gui/room_lobby.zig` — O que as janelas "Sala…" dos programas têm em comum (fix.md §9): quem você é (o nome e a senha), abrir uma sala com
  tipos `Field:18`, `Choice:21`, `Lobby:34`
  fn `sourcesFromHex:135`
- `gui/ruler.zig` — Uma régua: a faixa permitida, por onde o valor anda e um ponto no valor de agora. Embaixo, a escala do eixo, a mesma escala em metros e a
  tipos `Mark:9`, `Ruler:13`
  fn `draw:31`
- `gui/runway_editor.zig` — O desenho da pista da Decolagem, para arrastar: x_warning (a linha vermelha), z_warning (a verde) e, na mesa, a
  tipos `Runway:11`, `State:24`
  fn `draw:52`
- `gui/scroll.zig` — A área rolável: tudo o que não cabe na altura (a barra lateral, a coluna dos gráficos) rola pela roda do mouse ou
  tipos `ScrollArea:13`
- `gui/sheet_window.zig` — A janela "Planilha…" de cada área: a planilha `.xlsx` aparece como no Excel, a partir do A1, com a largura das
  tipos `Place:31`, `SheetWindow:37`, `Choice:1006`
  fn `previewWindow:1041`
- `gui/stage.zig` — As peças que toda etapa do dimensionamento repete, como o `StagePage` da GUI em Python: a barra de requisitos
  tipos `KeptAction:44`, `KeptBox:47`, `TabbedDialog:75`, `ListPicker:113`
  fn `reqBarHeight:18`, `reqBar:25`, `title:37`
- `gui/start_window.zig` — A janela de início dos programas: com um projeto para continuar, "Continuar <projeto> (data)", "Abrir…",
  tipos `Choice:14`, `Window:16`
- `gui/system.zig` — O que muda entre o programa do PC e o do navegador, num lugar só: a `Io` dos arquivos (a do sistema ou a
  fn `io:17`, `offerDownload:24`, `keepWork:35`, `goHome:44`, `goPage:49`, `pageMark:55`, `pageMarkStarts:61`, `askText:68`, `pickFromDevice:100`, `loadSetting:108`, `saveSetting:125`
- `gui/table.zig` — A tabela que se edita no lugar, como o `QTableWidget` da GUI em Python: uma linha por item, colunas de número,
  tipos `Kind:12`, `Column:17`, `Cell:25`, `Edit:38`, `EditTable:60`
  fn `height:55`
- `gui/takeoff_map.zig` — O mapa da Decolagem: duas réguas de arrastar (x_CG e z_CG) e, na hora, o MTOW e a decolagem daquele CG por cima das
  tipos `Curves:12`, `Values:20`, `Point:31`, `Map:34`, `State:62`
  fn `cardHeight:76`, `draw:119`
- `gui/tex.zig` — Um pedaço de TeX nos textos dos gráficos: o que fica entre `$...$` vira matemática, com índice (`C_L`,
  fn `draw:54`, `drawRotated:65`, `width:75`, `plain:84`
- `gui/theme.zig` — O visual da interface, o mesmo do AeroDrive: cantos arredondados, uma cor de destaque e pouco texto. São dois
  tipos `Palette:25`, `Mode:52`, `Fonts:269`, `Program:319`, `Logo:322`
  fn `hex:9`, `parseHex:14`, `withAlpha:20`, `setMode:115`, `readable:124`, `plotColor:132`, `exact:216`, `spacing:302`, `text:307`, `textWidth:313`
- `gui/toast.zig` — Os avisos por cima da janela: uma caixa laranja no canto de cima à direita, que some sozinha depois de uns
  fn `show:26`, `count:44`, `takeClick:49`, `draw:60`
- `gui/ui.zig` — As peças comuns das telas do aerosim e do aeroopt em Zig: cores e fontes, formas, widgets, formulário, gráfico
- `gui/undo.zig` — O histórico do Ctrl+Z: cada mudança guarda antes uma cópia do estado em texto (o `.json` do avião, os valores
  tipos `History:13`
  fn `pressed:50`
- `gui/view3d.zig` — Vista 3D dentro de um cartão, com as mesmas ideias da vista do aerosim em Python (`aerosim/gui/widgets/view3d.py`
  tipos `Kind:17`, `View:100`
  fn `kindColor:20`, `colorByName:35`, `fieldColor:57`, `fraction:75`, `liftColor:80`, `toWorld:85`, `toBody:247`, `shaded:271`, `triangle:279`, `gradientTriangle:289`, `litTriangle:301`, `quad:307`, `segment:324`, `arrow:329`, `floor:341`, `bodyAxes:353`
- `gui/widgets.zig` — Os pedaços comuns das telas, no desenho do AeroDrive: o contexto de desenho (fontes, logo, mouse), o cabeçalho
  tipos `Ui:65`, `Splitter:367`, `HeightGrip:400`, `Status:797`
  fn `restoreDisplayScale:250`, `paragraph:264`, `paragraphHeight:269`, `fitted:342`, `caretToEnd:355`, `replaceOnType:447`, `helpMark:472`, `checkBox:481`, `disclosure:497`, `glow:542`, `rounded:552`, `roundedLines:557`, `header:563`, `programName:586`, `clock:603`, `shimmer:609`, `shimmerName:618`, `switchMark:667`, `modeButton:678`, `modeSwitch:686`, `tabBar:709`, `primaryButton:751`, `progressBar:762`, `card:773`, `labeledCard:781`, `statusColor:787`, `tableRow:800`, `clipboardText:808`, `format:813`, `qrSide:832`, `qrCode:839`


## Ferramentas (`tools/`)

- `tools/check.zig` — Os checks de regressão: confere que nada quebrou antes de mesclar na `main`.
- `tools/codemap.zig` — Mapa do código: gera docs/MAP.md a partir do próprio código (nunca editar o MAP.md à mão).
- `tools/grafo.zig` — Grafo do código: lê o Zig do repositório e devolve quem é quem e quem chama quem, sem lista feita à mão.
- `tools/livro.zig` — Site da documentação: todos os .md do repositório num livro só, o mapa do código e o tracking, lado a lado.
- `tools/pacote.zig` — Monta o AircraftSimulation para distribuir: o programa instalável (a tela inicial, o aerosim, o aeroopt e o
- `tools/retrato.zig` — O retrato numérico dos aviões de exemplo, para a regressão bit a bit (`zig build check`): cada avião de
- `tools/tracking.zig` — Tracking em HTML: as tabelas do Quadro do docs/TRACKING.md viram uma página só (sem nada para baixar).
- `teams_project/aircraftsim_repo.py` — aircraftsim-repo: o projeto da equipe como um repositório git, já configurado.

## README por pasta

- `README.md`
- `aerodrive/README.md`
- `aerodrive/src/README.md`
- `aeroopt/README.md`
- `aerosim/aero/README.md`
- `aerosim/gui/README.md`
- `aerosim/interfaces/README.md`
- `aerosim/model/README.md`
- `core/README.md`
- `core/src/analysis/README.md`
- `core/src/collision/README.md`
- `core/src/control/README.md`
- `core/src/design/README.md`
- `core/src/document/README.md`
- `core/src/geometry/README.md`
- `core/src/loads/README.md`
- `core/src/math/README.md`
- `core/src/modifiers/README.md`
- `core/src/optim/README.md`
- `core/src/organizer/README.md`
- `core/src/physics/README.md`
- `core/src/room/README.md`
- `core/src/sim/README.md`
- `core/src/sizing/README.md`
- `core/src/structures/README.md`
- `data/README.md`
- `launcher/README.md`
- `teams_project/README.md`
- `tools/README.md`
