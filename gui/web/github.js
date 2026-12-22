'use strict';
// O projeto da equipe no navegador, sem git: esta página lê e grava direto no GitHub pela API (a Git Data API aceita
// chamadas do navegador), com um token "fine-grained" que fica só neste navegador (localStorage) e vale em todas as
// páginas do site: os Projetos (teams_project/web/projetos.html), o aerosim e o aeroopt (gui/web/shell.html).
//
// Num site servido por um anfitrião da rede local (aircraftsim_repo.py servir --site), a página fala com ele do mesmo
// jeito: o anfitrião responde em /api a mesma parte da API do GitHub, e no lugar do token vão o nome e a senha da equipe.
//
// O programa pede com Module.github({op, ...}) (core/src/aircraft/web_github.zig); a resposta vai para /web e o
// projeto para /projetos/<repositório>, na memória do programa.
const github = (() => {
  let tokenKey = 'aircraftsim_github_token';
  let api = 'https://api.github.com';
  let server = '';  // o nome do anfitrião da rede local, quando a página veio dele
  const where = () => (server ? 'na rede' : 'no GitHub');
  let token = '';
  let login = '';
  // a raiz de cada projeto aberto na memória → o repositório dele no GitHub e a variante aberta
  const opened = {};

  function call(path, options = {}) {
    const headers = { Accept: 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28' };
    if (token) headers.Authorization = 'Bearer ' + token;
    if (server) delete headers['X-GitHub-Api-Version'];
    if (options.body) headers['Content-Type'] = 'application/json';
    return fetch(api + path, { method: options.method || 'GET', headers, body: options.body ? JSON.stringify(options.body) : undefined });
  }
  async function json(path, options) {
    const reply = await call(path, options);
    if (!reply.ok) throw new Error(path.split('?')[0] + ': ' + reply.status);
    return reply.status === 204 ? null : reply.json();
  }

  // ---- a memória do programa
  function mkdirs(path) {
    let current = '';
    for (const piece of path.split('/').filter(Boolean)) {
      current += '/' + piece;
      try { FS.mkdir(current); } catch (error) { }
    }
  }
  function removeTree(path) {
    let entries = [];
    try { entries = FS.readdir(path); } catch (error) { return; }
    for (const name of entries) {
      if (name === '.' || name === '..') continue;
      const full = path + '/' + name;
      if (FS.isDir(FS.stat(full).mode)) { removeTree(full); FS.rmdir(full); } else FS.unlink(full);
    }
  }
  function writeWeb(name, text) {
    mkdirs('/web');
    FS.writeFile('/web/' + name, text);
  }
  function clean(text) { return String(text || '').replace(/[\t\r\n]+/g, ' '); }
  function done(root, message) {
    writeWeb('mensagem.txt', message || '');
    if (!Module._projetos_pronto) return; // o aerosim e o aeroopt leem a mensagem num quadro seguinte
    const pointer = stringToNewUTF8(root || '');
    Module._projetos_pronto(pointer);
    Module._free(pointer);
  }
  function toBase64(bytes) {
    let text = '';
    for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(text);
  }
  function fromBase64(text) {
    const raw = atob(text.replace(/\n/g, ''));
    const bytes = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    return bytes;
  }
  async function inBatches(items, size, work) {
    for (let i = 0; i < items.length; i += size) await Promise.all(items.slice(i, i + size).map(work));
  }

  // ---- a página veio de um anfitrião da rede local? (ele responde /projetos com o nome dele)
  async function findServer() {
    if (location.protocol !== 'http:') return;
    try {
      const reply = await fetch('projetos', { cache: 'no-store' });
      if (!reply.ok) return;
      const info = await reply.json();
      if (!info || typeof info.nome !== 'string') return;
      server = info.nome;
      api = location.origin + '/api';
      tokenKey = 'aircraftsim_rede_' + location.host;
      writeWeb('rede.txt', clean(server));
    } catch (error) { }
  }

  // ---- a chave deste navegador (quem a cria e a usa é o programa; aqui ela só fica guardada)
  const browserKey = 'aircraftsim_chave_navegador';
  function readKey() {
    const kept = localStorage.getItem(browserKey);
    if (kept) writeWeb('chave.txt', kept);
  }

  // a chave pública deste navegador entra na conta da pessoa (é o GitHub que garante de quem ela é); depois, enquanto
  // o projeto não abre, a página olha se a principal mudou lá (o capitão deu a chave da equipe) e o relê
  let waiting = 0;
  async function askEntry(root, key, title) {
    clearInterval(waiting);
    const { fullName, defaultBranch } = opened[root];
    const seen = await headOf(fullName, defaultBranch);
    const reply = await call('/user/ssh_signing_keys', { method: 'POST', body: { title, key } });
    if (!reply.ok && reply.status !== 422) { // 422: já estava lá
      done('', 'saia do GitHub e entre de novo para pedir permissão');
      return;
    }
    waiting = setInterval(async () => {
      try {
        if (await headOf(fullName, defaultBranch) === seen) return;
        clearInterval(waiting);
        await open(root, fullName, opened[root].branch);
        done(root, '');
      } catch (error) { console.warn(error); }
    }, 15000);
  }

  // ---- a conta e a lista
  async function enter(newToken, quiet) {
    token = newToken;
    const user = await json('/user');
    login = user.login;
    localStorage.setItem(tokenKey, token);
    writeWeb('conta.txt', login);
    await listProjects(quiet ? '' : 'entrou como ' + login);
  }
  async function listProjects(message) {
    const repos = [];
    for (let page = 1; page <= 3; page++) {
      const list = await json('/user/repos?per_page=100&sort=pushed&page=' + page);
      repos.push(...list);
      if (list.length < 100) break;
    }
    // só os que são projetos: com a marca aircraftsim.zon na raiz
    const projects = [];
    await inBatches(repos, 8, async (repo) => {
      const reply = await call('/repos/' + repo.full_name + '/contents/aircraftsim.zon');
      if (reply.ok) projects.push(repo);
    });
    projects.sort((a, b) => (b.pushed_at || '').localeCompare(a.pushed_at || ''));
    writeWeb('repos.txt', projects.map((repo) => [repo.full_name, repo.name, repo.owner.login, repo.private ? '1' : '0', repo.pushed_at || ''].map(clean).join('\t')).join('\n'));
    // os convites de projetos que a conta ainda não respondeu (na rede local não há)
    const waitingInvites = server ? [] : await json('/user/repository_invitations?per_page=100').catch(() => []);
    writeWeb('convites.txt', waitingInvites.filter((invite) => invite.repository && invite.repository.description === 'Projeto do AircraftSimulation')
      .map((invite) => [invite.id, invite.repository.full_name, invite.inviter ? invite.inviter.login : ''].map(clean).join('\t')).join('\n'));
    done('', message || (projects.length + ' projeto(s) ' + where()));
  }

  // ---- o projeto: a árvore da variante, as variantes e o histórico
  async function open(root, fullName, branch) {
    const repo = await json('/repos/' + fullName);
    branch = branch || (opened[root] && opened[root].branch) || repo.default_branch;
    // o commit aberto: quem salva depois confere se a variante ainda está nele
    const head = (await json('/repos/' + fullName + '/git/ref/heads/' + encodeURIComponent(branch))).object.sha;
    const tree = await json('/repos/' + fullName + '/git/trees/' + head + '?recursive=1');
    removeTree(root);
    mkdirs(root);
    const blobs = tree.tree.filter((item) => item.type === 'blob');
    await inBatches(blobs, 8, async (item) => {
      const blob = await json('/repos/' + fullName + '/git/blobs/' + item.sha);
      const path = root + '/' + item.path;
      mkdirs(path.slice(0, path.lastIndexOf('/')));
      FS.writeFile(path, fromBase64(blob.content));
    });
    writeWeb('arvore.txt', blobs.map((item) => item.path + '\t' + item.sha).join('\n'));
    // as chaves da equipe lacradas que valem são as da principal (uma variante antiga tem as de antes)
    const folder = '.aircraftsim/chaves/';
    const main = branch === repo.default_branch ? tree : await json('/repos/' + fullName + '/git/trees/' + encodeURIComponent(repo.default_branch) + '?recursive=1');
    const locks = main.tree.filter((item) => item.type === 'blob' && item.path.startsWith(folder));
    removeTree('/web/chaves');
    mkdirs('/web/chaves');
    await inBatches(locks, 8, async (item) => {
      const blob = await json('/repos/' + fullName + '/git/blobs/' + item.sha);
      FS.writeFile('/web/chaves/' + item.path.slice(folder.length).replace(/\//g, '_'), fromBase64(blob.content));
    });
    const branches = await json('/repos/' + fullName + '/branches?per_page=100');
    const commits = {};
    const heads = [];
    await inBatches(branches, 6, async (item) => {
      const list = await json('/repos/' + fullName + '/commits?per_page=40&sha=' + encodeURIComponent(item.name));
      for (const commit of list) commits[commit.sha] = commit;
      const head = list[0];
      if (head) heads.push([item.name === repo.default_branch ? 'main' : item.name, head.sha, head.commit.author.name, head.commit.author.date, head.commit.message.split('\n')[0]]);
    });
    const refs = {};
    for (const [name, sha] of heads) (refs[sha] = refs[sha] || []).push(name);
    writeWeb('variantes.txt', heads.map((row) => row.map(clean).join('\t')).join('\n'));
    const history = Object.values(commits).sort((a, b) => b.commit.author.date.localeCompare(a.commit.author.date));
    writeWeb('historico.txt', history.map((commit) => [
      commit.sha, commit.parents.map((parent) => parent.sha).join(' '), commit.commit.author.name, commit.commit.author.date,
      commit.commit.verification && commit.commit.verification.verified ? '1' : '0', (refs[commit.sha] || []).join(' '),
      commit.commit.message.split('\n')[0],
    ].map(clean).join('\t')).join('\n'));
    const admin = repo.permissions && repo.permissions.admin;
    writeWeb('estado.txt', [branch === repo.default_branch ? 'main' : branch, repo.default_branch, login, admin ? '1' : '0'].map(clean).join('\t'));
    opened[root] = { fullName, branch, defaultBranch: repo.default_branch, head, sealed: locks.length > 0 };
    writeHead(root);
  }
  // a variante aberta, onde o programa a procura (como num repositório do PC)
  function writeHead(root) {
    const { branch, defaultBranch } = opened[root];
    mkdirs(root + '/.git');
    FS.writeFile(root + '/.git/HEAD', 'ref: refs/heads/' + (branch === defaultBranch ? 'main' : branch) + '\n');
  }
  // a variante `main` do programa é a padrão do repositório
  function realBranch(root, name) {
    return name === 'main' && opened[root] ? opened[root].defaultBranch : name;
  }

  // os arquivos mudados viram blobs, uma árvore nova sobre a do commit `base` e um commit em cima dele; a variante
  // aberta avança até ele. Devolve o commit
  async function commitOn(root, base, message, paths, folder) {
    const { fullName, sealed } = opened[root];
    if (sealed && !folder) throw new Error('projeto cifrado: este navegador não tem a chave da equipe'); // nada sai aberto
    const parent = await json('/repos/' + fullName + '/git/commits/' + base);
    const entries = [];
    await inBatches(paths, 6, async (path) => {
      let bytes = null;
      try { bytes = FS.readFile((folder || root) + '/' + path); } catch (error) { }
      if (!bytes && folder && exists(root + '/' + path)) throw new Error(path + ' não foi cifrado');
      if (!bytes) return entries.push({ path, mode: '100644', type: 'blob', sha: null });
      const blob = await json('/repos/' + fullName + '/git/blobs', { method: 'POST', body: { content: toBase64(bytes), encoding: 'base64' } });
      entries.push({ path, mode: '100644', type: 'blob', sha: blob.sha });
    });
    const tree = await json('/repos/' + fullName + '/git/trees', { method: 'POST', body: { base_tree: parent.tree.sha, tree: entries } });
    // sem isto o GitHub põe o e-mail da conta no commit, aberto para quem lê o repositório
    const seconds = Math.floor(Date.now() / 1000);
    const author = { name: login, email: login + '@aircraftsim.local', date: new Date(seconds * 1000).toISOString().replace('.000Z', 'Z') };
    const body = { message, tree: tree.sha, parents: [base], author, committer: author };
    // assinado com a chave deste navegador, que a equipe aceitou (o texto é o do commit, como o git o assina)
    if (sealed && !server) {
      const person = author.name + ' <' + author.email + '> ' + seconds + ' +0000';
      const signature = sign('tree ' + tree.sha + '\nparent ' + base + '\nauthor ' + person + '\ncommitter ' + person + '\n\n' + message);
      if (signature) body.signature = signature;
    }
    return (await json('/repos/' + fullName + '/git/commits', { method: 'POST', body })).sha;
  }
  function exists(path) {
    try { FS.stat(path); return true; } catch (error) { return false; }
  }
  // a assinatura do programa (core/src/aircraft/web_github.zig) para o texto de um commit; vazio sem a chave
  function sign(text) {
    if (!Module._aircraftsim_sign) return '';
    const bytes = new TextEncoder().encode(text);
    const pointer = Module._malloc(bytes.length);
    Module.HEAPU8.set(bytes, pointer);
    const answer = Module._aircraftsim_sign(pointer, bytes.length);
    Module._free(pointer);
    if (!answer) return '';
    return new TextDecoder().decode(Module.HEAPU8.slice(answer, Module.HEAPU8.indexOf(0, answer)));
  }
  async function headOf(fullName, branch) {
    return (await json('/repos/' + fullName + '/git/ref/heads/' + encodeURIComponent(branch))).object.sha;
  }
  async function deliver(root, message, paths, folder) {
    const { fullName, branch } = opened[root];
    const commit = await commitOn(root, await headOf(fullName, branch), message, paths, folder);
    await json('/repos/' + fullName + '/git/refs/heads/' + encodeURIComponent(branch), { method: 'PATCH', body: { sha: commit } });
  }

  // "Salvar" no aerosim: o commit sai de onde o projeto foi aberto. Se a variante andou enquanto isso (outra pessoa
  // salvou), ou se ela é a principal de um projeto com papéis (que só muda por pedido), o commit vai para uma variante
  // nova: nada do que os outros fizeram se perde
  async function save(root, message, paths, folder) {
    const project = opened[root];
    const { fullName } = project;
    const now = await headOf(fullName, project.branch);
    const commit = await commitOn(root, project.head, message, paths, folder);
    const roles = exists(root + '/.aircraftsim/papeis.zon');
    const reason = now !== project.head ? 'outra pessoa mudou a variante' : roles && project.branch === project.defaultBranch ? 'a principal pede aprovação' : '';
    if (!reason) {
      await json('/repos/' + fullName + '/git/refs/heads/' + encodeURIComponent(project.branch), { method: 'PATCH', body: { sha: commit, force: false } });
    } else {
      const start = 'variante/' + (login.toLowerCase().replace(/[^a-z0-9-]+/g, '-') || 'site');
      const taken = new Set((await json('/repos/' + fullName + '/branches?per_page=100')).map((item) => item.name));
      let name = start;
      for (let number = 2; taken.has(name); number++) name = start + '-' + number;
      await json('/repos/' + fullName + '/git/refs', { method: 'POST', body: { ref: 'refs/heads/' + name, sha: commit } });
      project.branch = name;
    }
    project.head = commit;
    // o que está no GitHub agora é o que está na memória
    const tree = await json('/repos/' + fullName + '/git/trees/' + commit + '?recursive=1');
    writeWeb('arvore.txt', tree.tree.filter((item) => item.type === 'blob').map((item) => item.path + '\t' + item.sha).join('\n'));
    history.replaceState(null, '', address(root));
    writeHead(root);
    return reason ? reason + ': salvo em ' + project.branch : 'salvo ' + where() + ' em ' + (project.branch === project.defaultBranch ? 'principal' : project.branch);
  }

  // ---- o projeto aberto em outra página do site: <programa>.html#projeto=<dono>/<repositório>&variante=<nome>
  const address = (root) => '#projeto=' + encodeURIComponent(opened[root].fullName) + '&variante=' + encodeURIComponent(opened[root].branch);
  // (aerosim e aeroopt, antes do programa começar) traz o projeto do endereço para a memória; devolve a pasta dele, ou
  // vazio se o endereço não tem projeto
  async function openFromAddress() {
    const fields = new URLSearchParams(location.hash.slice(1));
    const fullName = fields.get('projeto');
    if (!fullName || !/^[\w.-]+\/[\w.-]+$/.test(fullName)) return '';
    await findServer();
    token = localStorage.getItem(tokenKey) || '';
    if (!token) throw new Error('entre no GitHub nos Projetos da equipe');
    login = (await json('/user')).login;
    writeWeb('conta.txt', login);
    readKey();
    const root = '/projetos/' + fullName.split('/')[1];
    await open(root, fullName, fields.get('variante') || '');
    return root;
  }

  async function handle(request) {
    const root = request.raiz || '';
    try {
      switch (request.op) {
        case 'iniciar': {
          readKey();
          await findServer();
          // o link do convite: o programa abre este projeto assim que a conta puder
          const link = new URLSearchParams(location.hash.slice(1)).get('convite');
          if (link && /^[\w.-]+\/[\w.-]+$/.test(link)) writeWeb('convite.txt', link);
          const kept = localStorage.getItem(tokenKey);
          if (kept) await enter(kept, true); else done('', '');
          return;
        }
        case 'pagina': window.open(request.url, '_blank', 'noopener'); return;
        case 'entrar': await enter(request.token, false); return;
        case 'entrar_rede': await enter(encodeURIComponent(request.nome) + ':' + request.senha, false); return;
        case 'projetos': await listProjects(); return;
        case 'aceitar_convite': {
          const reply = await call('/user/repository_invitations/' + request.id, { method: 'PATCH' });
          if (!reply.ok) throw new Error('o convite não vale mais: peça outro ao capitão');
          writeWeb('convite.txt', request.repositorio);
          await listProjects();
          return;
        }
        case 'criar': {
          // o repositório privado (com um primeiro commit do GitHub) e tudo o que o programa preparou na pasta
          const repo = await json('/user/repos', { method: 'POST', body: { name: request.nome, private: true, auto_init: true, description: 'Projeto do AircraftSimulation' } });
          opened[root] = { fullName: repo.full_name, branch: repo.default_branch, defaultBranch: repo.default_branch };
          const paths = [];
          const walk = (folder, prefix) => {
            for (const name of FS.readdir(folder)) {
              if (name === '.' || name === '..') continue;
              const full = folder + '/' + name;
              if (FS.isDir(FS.stat(full).mode)) walk(full, prefix + name + '/'); else paths.push(prefix + name);
            }
          };
          walk(root, '');
          await deliver(root, 'Projeto criado', paths);
          await open(root, repo.full_name, repo.default_branch);
          await listProjects('criado ' + repo.full_name + ' (privado)');
          done(root, 'criado ' + repo.full_name + ' (privado)');
          return;
        }
        case 'escolher_aero': {
          // o seletor de arquivo do navegador: o .aero vai para a memória da página e o programa o pega
          const input = document.createElement('input');
          input.type = 'file';
          input.accept = '.aero';
          input.onchange = async () => {
            const file = input.files && input.files[0];
            if (!file) return;
            mkdirs('/web');
            FS.writeFile('/web/importado.aero', new Uint8Array(await file.arrayBuffer()));
            writeWeb('importado.txt', file.name);
            done('', 'importando ' + file.name + '…');
          };
          input.click();
          return;
        }
        case 'sair':
          clearInterval(waiting);
          localStorage.removeItem(tokenKey);
          token = ''; login = '';
          writeWeb('conta.txt', ''); writeWeb('repos.txt', ''); writeWeb('convites.txt', '');
          done('', server ? 'saiu' : 'saiu do GitHub');
          return;
        case 'pedir_entrada': await askEntry(root, request.chave, request.titulo); return;
        case 'abrir': {
          clearInterval(waiting);
          const fullName = request.repositorio || opened[root].fullName;
          await open(root, fullName, realBranch(root, request.variante));
          done(root, fullName + ' · ' + opened[root].branch);
          return;
        }
        case 'entregar':
          await deliver(root, request.mensagem, request.caminhos, request.pasta);
          await open(root, opened[root].fullName, opened[root].branch);
          done(root, 'entregue ' + where() + ': ' + request.mensagem);
          return;
        case 'salvar':
          done(root, await save(root, request.mensagem, request.caminhos, request.pasta));
          return;
        case 'guardar_chave': localStorage.setItem(browserKey, request.chave); return;
        case 'copiar':
          try {
            await navigator.clipboard.writeText(request.texto);
            done('', 'código de entrada copiado: mande ao capitão da equipe');
          } catch (error) { prompt('Copie o código de entrada e mande ao capitão da equipe:', request.texto); }
          return;
        case 'programa': location.href = request.programa + '.html' + address(root); return;
        case 'nova_variante': {
          const { fullName, branch } = opened[root];
          const head = await json('/repos/' + fullName + '/git/ref/heads/' + encodeURIComponent(branch));
          await json('/repos/' + fullName + '/git/refs', { method: 'POST', body: { ref: 'refs/heads/' + request.variante, sha: head.object.sha } });
          await open(root, fullName, request.variante);
          done(root, 'variante ' + request.variante);
          return;
        }
        case 'juntar': {
          const { fullName, sealed } = opened[root];
          // o GitHub juntaria os cifrados linha a linha, e nada abriria depois
          if (sealed) { done(root, 'projeto cifrado: junte no programa instalado'); return; }
          const reply = await call('/repos/' + fullName + '/merges', { method: 'POST', body: { base: realBranch(root, request.base), head: realBranch(root, request.de), commit_message: 'Juntar ' + request.de } });
          await open(root, fullName, opened[root].branch);
          done(root, reply.status === 409 ? 'conflito: junte no PC (campo a campo)' : reply.ok ? 'juntou ' + request.de : reply.status === 403 ? 'só o dono pode' : 'não juntou: ' + reply.status);
          return;
        }
        case 'remover': {
          const { fullName } = opened[root];
          await json('/repos/' + fullName + '/git/refs/heads/' + encodeURIComponent(request.variante), { method: 'DELETE' });
          await open(root, fullName, opened[root].branch === request.variante ? opened[root].defaultBranch : opened[root].branch);
          done(root, 'removida ' + request.variante);
          return;
        }
        case 'renomear': {
          const { fullName } = opened[root];
          await json('/repos/' + fullName + '/branches/' + encodeURIComponent(request.variante) + '/rename', { method: 'POST', body: { new_name: request.nova } });
          await open(root, fullName, opened[root].branch === request.variante ? request.nova : opened[root].branch);
          done(root, 'agora ' + request.nova);
          return;
        }
        default: done(root, 'pedido desconhecido: ' + request.op);
      }
    } catch (error) {
      console.warn(error);
      const refused = / 40[13]$/.test(error.message);
      done(opened[root] ? root : '', refused ? (server ? 'nome ou senha errados, ou só o dono pode' : 'o GitHub recusou: ' + error.message) : 'erro ' + where() + ': ' + error.message);
    }
  }

  return { handle: (request) => { handle(request); }, openFromAddress };
})();
