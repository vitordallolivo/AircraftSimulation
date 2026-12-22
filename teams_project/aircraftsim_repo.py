#!/usr/bin/env python3
"""aircraftsim-repo: o projeto da equipe como um repositório git, já configurado.

Ferramenta de linha de comando opcional do braço "Projetos" (os programas não dependem dela). Só a biblioteca
padrão do Python; precisa do `git` no PATH (e do `ssh-keygen`, que vem com o git no Windows, para as chaves).

    python teams_project/aircraftsim_repo.py iniciar <pasta> --nome "Albatroz 2027"
    python teams_project/aircraftsim_repo.py importar <aviao.aero> <pasta>
    python teams_project/aircraftsim_repo.py exportar <pasta> [--variante X] <saida.aero>
    python teams_project/aircraftsim_repo.py chave
    python teams_project/aircraftsim_repo.py membro adicionar|remover <pasta> <nome> [<chave.pub>]
    python teams_project/aircraftsim_repo.py servir --pasta <repos> [--porta 9418] [--senha X] [--senha-dono Y]
                                                [--site <pasta do site>]   (a página para quem vem pelo navegador)
    python teams_project/aircraftsim_repo.py procurar
    python teams_project/aircraftsim_repo.py entrar <servidor> --usuario <nome> --senha <X>
    python teams_project/aircraftsim_repo.py clonar <servidor>/<projeto> <pasta>
    python teams_project/aircraftsim_repo.py estado <pasta>

O formato da pasta (a marca `aircraftsim.zon`, `.aircraftsim/assinantes`, um arquivo por etapa) é o mesmo que o
núcleo vai ler na fase 2; o anúncio UDP usa a porta das Salas (`core/src/room/lan.zig`, `announce_port`).
"""

import argparse
import hashlib
import hmac
import http.server
import json
import os
import re
import secrets
import shutil
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import uuid
import zipfile

MARCA = "aircraftsim.zon"
FORMATO = "aircraftsim-projeto"
VERSAO_FORMATO = 1
ASSINANTES = ".aircraftsim/assinantes"
PROGRAMAS = ("aerosim", "aeroopt")
PASTAS = ("aerosim", "aeroopt", "aerodrive", "gestao")
PORTA_PADRAO = 9418
PORTA_ANUNCIO = 47801  # a mesma das Salas (core/src/room/lan.zig: announce_port)
ANUNCIO_MS = 1000
ESQUECER_MS = 4000
DESAFIO_VALIDADE_S = 600
MAX_PUSH = 512 * 1024 * 1024  # tamanho máximo de um envio
MAX_ARQUIVO = 64 * 1024 * 1024  # tamanho máximo de uma parte do .aero
SEM_COMMIT = "0" * 40
SSH_KEYGEN = (shutil.which("ssh-keygen") or "").replace("\\", "/")


class Falha(Exception):
    """erro que vira uma mensagem curta para quem usa (sem rastro do Python)"""


# ---------------------------------------------------------------------------------------------------------------
# git e pastas


def git(*argumentos, pasta=None, entrada=None, ambiente=None, conferir=True, binario=False):
    """roda o git e devolve a saída (texto, ou bytes com `binario`)"""
    comando = ["git"]
    if SSH_KEYGEN:
        # na linha de comando: alguns git leem o da configuração global mesmo com o do repositório
        comando += ["-c", f"gpg.ssh.program={SSH_KEYGEN}"]
    if pasta is not None:
        comando += ["-C", str(pasta)]
    comando += list(argumentos)
    env = dict(os.environ)
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["LC_ALL"] = "C"
    if ambiente:
        env.update(ambiente)
    try:
        resultado = subprocess.run(comando, input=entrada, capture_output=True, env=env)
    except FileNotFoundError:
        raise Falha("o git não foi encontrado (instale o git e deixe no PATH)")
    if conferir and resultado.returncode != 0:
        erro = resultado.stderr.decode("utf-8", "replace").strip()
        raise Falha(f"git {argumentos[0]}: {erro}")
    return resultado.stdout if binario else resultado.stdout.decode("utf-8", "replace")


def pasta_config():
    """onde ficam a chave e os servidores conhecidos (só do usuário)"""
    if os.name == "nt":
        base = os.environ.get("APPDATA") or os.path.expanduser("~")
    else:
        base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    pasta = os.path.join(base, "aircraftsim")
    os.makedirs(pasta, exist_ok=True)
    return pasta


def caminho_chave():
    return os.path.join(pasta_config(), "chave")


def caminho_posix(caminho):
    """caminho com `/` (o git no Windows aceita e o shell dele não come as barras)"""
    return os.path.abspath(caminho).replace("\\", "/")


def gravar_privado(caminho, texto):
    """grava um arquivo que só o usuário lê"""
    descritor = os.open(caminho, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descritor, "w", encoding="utf-8") as arquivo:
        arquivo.write(texto)


# ---------------------------------------------------------------------------------------------------------------
# ZON: só o que a marca e o projeto precisam (o resto o núcleo lê)


def zon_texto(valor):
    """um texto ZON entre aspas, como o núcleo escreve (core/src/data/zon_json.zig: writeString)"""
    saida = ['"']
    for letra in valor:
        codigo = ord(letra)
        if letra == "\\":
            saida.append("\\\\")
        elif letra == '"':
            saida.append('\\"')
        elif letra == "\n":
            saida.append("\\n")
        elif letra == "\r":
            saida.append("\\r")
        elif letra == "\t":
            saida.append("\\t")
        elif codigo < 32 or codigo == 127:
            saida.append(f"\\x{codigo:02x}")
        else:
            saida.append(letra)
    saida.append('"')
    return "".join(saida)


def zon_campos_texto(texto):
    """os campos de primeiro nível `.nome = "texto"` ou `.nome = número` de um ZON simples (a marca, o manifesto)"""
    campos = {}
    for linha in texto.splitlines():
        achado = re.match(r'^ {4}\.([A-Za-z_][A-Za-z0-9_]*) = (.*),$', linha)
        if not achado:
            continue
        nome, valor = achado.groups()
        if valor.startswith('"') and valor.endswith('"'):
            valor = json.loads(valor.replace("\\x", "\\u00"))
        campos[nome] = valor
    return campos


def marca_texto(id_projeto, nome, dono):
    programas = ", ".join(zon_texto(programa) for programa in PROGRAMAS)
    return (
        ".{\n"
        f"    .formato = {zon_texto(FORMATO)},\n"
        f"    .versao = {VERSAO_FORMATO},\n"
        f"    .id = {zon_texto(id_projeto)},\n"
        f"    .nome = {zon_texto(nome)},\n"
        f"    .dono = {zon_texto(dono)},\n"
        f"    .programas = .{{ {programas} }},\n"
        "}\n"
    )


def ler_marca(texto):
    """confere a marca; devolve os campos ou levanta `Falha`"""
    campos = zon_campos_texto(texto)
    if campos.get("formato") != FORMATO:
        raise Falha(f"não é um projeto do AircraftSimulation (falta {MARCA} válido na raiz)")
    try:
        versao = int(campos.get("versao", "0"))
    except ValueError:
        versao = 0
    if versao > VERSAO_FORMATO:
        raise Falha(f"o projeto é de um formato mais novo ({versao}); atualize o programa")
    return campos


def dividir_projeto(texto):
    """`projeto.zon` → [(etapa, texto da etapa)], na ordem; None se não está no jeito que o núcleo escreve"""
    linhas = texto.split("\n")
    if linhas and linhas[-1] == "":
        linhas.pop()
    if len(linhas) < 2 or linhas[0] != ".{" or linhas[-1] != "}":
        return None
    etapas = []
    atual = None
    for linha in linhas[1:-1]:
        achado = re.match(r"^ {4}\.([A-Za-z_][A-Za-z0-9_]*) = (.*)$", linha)
        if achado:
            if atual is not None:
                etapas.append(atual)
            atual = [achado.group(1), [achado.group(2)]]
        elif atual is not None and (linha.startswith("        ") or linha.startswith("    }")):
            atual[1].append(linha[4:])
        else:
            return None
    if atual is not None:
        etapas.append(atual)
    resultado = []
    for nome, partes in etapas:
        corpo = "\n".join(partes)
        if not corpo.endswith(","):
            return None
        resultado.append((nome, corpo[:-1] + "\n"))
    return resultado


def juntar_projeto(etapas):
    """o inverso de `dividir_projeto`"""
    linhas = [".{"]
    for nome, corpo in etapas:
        partes = corpo.rstrip("\n").split("\n")
        linhas.append(f"    .{nome} = {partes[0]}" + ("," if len(partes) == 1 else ""))
        for indice, linha in enumerate(partes[1:]):
            final = "," if indice == len(partes) - 2 else ""
            linhas.append("    " + linha + final)
    linhas.append("}")
    return "\n".join(linhas)


def nome_variante(texto, numero):
    """`variante/NN-nome` a partir do `.name` do avião da variante"""
    achado = re.search(r'^ {4}\.name = "((?:[^"\\]|\\.)*)",$', texto, re.M)
    base = achado.group(1) if achado else ""
    base = re.sub(r"[^A-Za-z0-9._-]+", "-", base.encode("ascii", "ignore").decode()).strip("-.").lower()
    return f"variante/{numero:02d}" + (f"-{base[:40]}" if base else "")


# ---------------------------------------------------------------------------------------------------------------
# chave e assinantes


def chave_publica():
    """a chave pública deste PC (texto `ssh-ed25519 AAAA...`); cria a chave se não existe"""
    privada = caminho_chave()
    if not os.path.exists(privada):
        ssh_keygen = SSH_KEYGEN
        if not ssh_keygen:
            raise Falha("o ssh-keygen não foi encontrado (vem com o git no Windows e com o OpenSSH no Linux)")
        comentario = f"aircraftsim@{socket.gethostname()}"
        subprocess.run([ssh_keygen, "-q", "-t", "ed25519", "-N", "", "-C", comentario, "-f", privada], check=True,
                       capture_output=True)
    with open(privada + ".pub", encoding="utf-8") as arquivo:
        partes = arquivo.read().split()
    return f"{partes[0]} {partes[1]}"


def principal_valido(nome):
    if not re.fullmatch(r"[A-Za-z0-9._@-]+", nome):
        raise Falha(f"nome de membro inválido: {nome!r} (letras, números, . _ - @, sem espaço)")
    return nome


def ler_assinantes(texto):
    """[(principal, chave)] do arquivo no formato allowed_signers do git"""
    membros = []
    for linha in texto.splitlines():
        linha = linha.strip()
        if not linha or linha.startswith("#"):
            continue
        partes = linha.split()
        chave = [parte for parte in partes[1:] if not parte.startswith("namespaces=")]
        if len(chave) >= 2:
            membros.append((partes[0], f"{chave[0]} {chave[1]}"))
    return membros


def assinantes_texto(membros):
    linhas = ["# quem pode assinar entregas neste projeto (formato allowed_signers do git); só o dono muda"]
    linhas += [f'{nome} namespaces="git" {chave}' for nome, chave in membros]
    return "\n".join(linhas) + "\n"


def configurar_repo(pasta):
    """a configuração do projeto, só neste repositório (nunca a global)"""
    publica = chave_publica()
    regras = {
        "gpg.format": "ssh",
        "gpg.ssh.program": SSH_KEYGEN or "ssh-keygen",
        "user.signingkey": caminho_posix(caminho_chave() + ".pub"),
        "commit.gpgsign": "true",
        "tag.gpgsign": "true",
        "gpg.ssh.allowedSignersFile": ASSINANTES,
        "core.symlinks": "false",
        "core.autocrlf": "false",
        "submodule.recurse": "false",
        "protocol.file.allow": "user",
        "credential.helper": f'!"{caminho_posix(sys.executable)}" "{caminho_posix(__file__)}" credencial',
    }
    for chave, valor in regras.items():
        git("config", "--local", chave, valor, pasta=pasta)
    if not git("config", "user.name", pasta=pasta, conferir=False).strip():
        git("config", "--local", "user.name", os.environ.get("USER") or os.environ.get("USERNAME") or "membro",
            pasta=pasta)
    # o e-mail de um commit fica aberto para quem lê o repositório: vai sempre um que não é de ninguém
    nome = git("config", "user.name", pasta=pasta, conferir=False).split("@")[0].lower()
    apelido = re.sub(r"[^a-z0-9]+", "-", nome).strip("-") or "membro"
    git("config", "--local", "user.email", f"{apelido}@aircraftsim.local", pasta=pasta)
    return publica


# ---------------------------------------------------------------------------------------------------------------
# commits sem mexer na pasta de trabalho (índice temporário): importar escreve em várias branches de uma vez


def commit_arquivos(pasta, ramo, mudancas, mensagem, pai=None):
    """grava `mudancas` ({caminho: bytes ou None para apagar}) como um commit novo em `ramo` (a partir de `pai`, ou
    da ponta do ramo); devolve o commit. Assina se o repo assina (commit.gpgsign)."""
    referencia = f"refs/heads/{ramo}"
    antigo = git("rev-parse", "--verify", "-q", referencia, pasta=pasta, conferir=False).strip()
    base = pai or antigo or None
    with tempfile.TemporaryDirectory() as temporaria:
        indice = {"GIT_INDEX_FILE": os.path.join(temporaria, "indice")}
        if base:
            git("read-tree", base, pasta=pasta, ambiente=indice)
        else:
            git("read-tree", "--empty", pasta=pasta, ambiente=indice)
        for caminho, dados in sorted(mudancas.items()):
            if dados is None:
                git("update-index", "--force-remove", caminho, pasta=pasta, ambiente=indice)
                continue
            blob = git("hash-object", "-w", "--stdin", pasta=pasta, entrada=dados).strip()
            git("update-index", "--add", "--cacheinfo", f"100644,{blob},{caminho}", pasta=pasta, ambiente=indice)
        arvore = git("write-tree", pasta=pasta, ambiente=indice).strip()
    if base and git("rev-parse", f"{base}^{{tree}}", pasta=pasta).strip() == arvore:
        if not antigo or antigo != base:
            git("update-ref", referencia, base, pasta=pasta)
        return base
    argumentos = ["commit-tree", arvore, "-m", mensagem]
    if git("config", "--bool", "commit.gpgsign", pasta=pasta, conferir=False).strip() == "true":
        argumentos.append("-S")  # o commit-tree não lê o commit.gpgsign sozinho
    if base:
        argumentos += ["-p", base]
    novo = git(*argumentos, pasta=pasta).strip()
    git("update-ref", referencia, novo, antigo or SEM_COMMIT, pasta=pasta)
    return novo


def ramo_atual(pasta):
    return git("symbolic-ref", "--short", "-q", "HEAD", pasta=pasta, conferir=False).strip()


def pasta_limpa(pasta):
    return git("status", "--porcelain", pasta=pasta).strip() == ""


def atualizar_pasta(pasta, ramo):
    """depois de mudar `ramo` por baixo: se é o ramo aberto, a pasta de trabalho acompanha"""
    if ramo_atual(pasta) == ramo:
        git("reset", "--hard", "-q", pasta=pasta)


def ler_blob(pasta, ref, caminho):
    return git("show", f"{ref}:{caminho}", pasta=pasta, binario=True)


def projeto_da_pasta(pasta):
    """confere que `pasta` é um projeto; devolve a marca"""
    if not os.path.isdir(os.path.join(pasta, ".git")):
        raise Falha(f"{pasta} não é um repositório git")
    caminho = os.path.join(pasta, MARCA)
    if not os.path.exists(caminho):
        raise Falha(f"{pasta} não é um projeto do AircraftSimulation (falta {MARCA})")
    with open(caminho, encoding="utf-8") as arquivo:
        return ler_marca(arquivo.read())


# ---------------------------------------------------------------------------------------------------------------
# comandos: iniciar, chave, membro, importar, exportar, estado


def iniciar(pasta, nome, dono=None):
    if os.path.exists(os.path.join(pasta, ".git")):
        raise Falha(f"{pasta} já é um repositório git")
    os.makedirs(pasta, exist_ok=True)
    dono = principal_valido(dono or os.environ.get("USER") or os.environ.get("USERNAME") or "dono")
    git("init", "-q", "-b", "main", pasta=pasta)
    publica = configurar_repo(pasta)
    arquivos = {
        MARCA: marca_texto(str(uuid.uuid4()), nome, dono).encode(),
        ".gitattributes": b"*.zon text eol=lf\n*.csv text eol=lf\n*.dat text eol=lf\n",
        ASSINANTES: assinantes_texto([(dono, publica)]).encode(),
    }
    for programa in PASTAS:
        arquivos[f"{programa}/.gitkeep"] = b""
    commit_arquivos(pasta, "main", arquivos, f"Projeto {nome} criado")
    git("reset", "--hard", "-q", pasta=pasta)
    print(f"projeto \"{nome}\" criado em {pasta} (dono: {dono})")
    return pasta


def comando_chave(_argumentos):
    publica = chave_publica()
    print(f"chave deste PC: {caminho_chave()}")
    print(publica)


def membro(acao, pasta, nome, arquivo_chave=None):
    marca = projeto_da_pasta(pasta)
    nome = principal_valido(nome)
    with open(os.path.join(pasta, ASSINANTES), encoding="utf-8") as arquivo:
        membros = ler_assinantes(arquivo.read())
    chave_dono = dict(membros).get(marca.get("dono"))
    if chave_dono != chave_publica():
        raise Falha(f"só o dono ({marca.get('dono')}) muda os membros")
    if acao == "adicionar":
        if not arquivo_chave:
            raise Falha("falta a chave pública do membro (arquivo .pub)")
        with open(arquivo_chave, encoding="utf-8") as arquivo:
            partes = arquivo.read().split()
        if len(partes) < 2 or not partes[0].startswith("ssh-"):
            raise Falha(f"{arquivo_chave} não é uma chave pública ssh")
        membros = [m for m in membros if m[0] != nome] + [(nome, f"{partes[0]} {partes[1]}")]
        mensagem = f"Membro {nome} adicionado"
    else:
        if nome == marca.get("dono"):
            raise Falha("o dono não sai da lista")
        if nome not in dict(membros):
            raise Falha(f"{nome} não é membro")
        membros = [m for m in membros if m[0] != nome]
        mensagem = f"Membro {nome} removido"
    if not pasta_limpa(pasta):
        raise Falha("há mudanças não entregues na pasta; entregue ou descarte antes")
    ramo = ramo_atual(pasta) or "main"
    commit_arquivos(pasta, ramo, {ASSINANTES: assinantes_texto(membros).encode()}, mensagem)
    atualizar_pasta(pasta, ramo)
    print(mensagem)


def ler_aero(caminho):
    """as partes do `.aero` (zip): [(nome, bytes)], recusando nomes perigosos e partes grandes demais"""
    try:
        arquivo = zipfile.ZipFile(caminho)
    except zipfile.BadZipFile:
        raise Falha(f"{caminho} não é um .aero (não abriu como zip)")
    partes = []
    with arquivo:
        for info in arquivo.infolist():
            nome = info.filename
            if info.is_dir():
                continue
            if nome.startswith("/") or "\\" in nome or ".." in nome.split("/") or ":" in nome:
                raise Falha(f"parte com caminho perigoso no .aero: {nome}")
            if info.file_size > MAX_ARQUIVO:
                raise Falha(f"parte grande demais no .aero: {nome}")
            partes.append((nome, arquivo.read(info)))
    nomes = [nome for nome, _ in partes]
    if "manifesto.zon" not in nomes or "aviao.zon" not in nomes:
        raise Falha(f"{caminho} não tem manifesto.zon e aviao.zon")
    return partes


def importar(arquivo_aero, pasta):
    partes = ler_aero(arquivo_aero)
    manifesto = zon_campos_texto(dict(partes)["manifesto.zon"].decode("utf-8"))
    if not os.path.exists(os.path.join(pasta, ".git")):
        iniciar(pasta, manifesto.get("nome") or os.path.splitext(os.path.basename(arquivo_aero))[0])
    projeto_da_pasta(pasta)
    if not pasta_limpa(pasta):
        raise Falha("há mudanças não entregues na pasta; entregue ou descarte antes de importar")
    principal = {}
    variantes = []
    for nome, dados in partes:
        if nome.startswith("variantes/"):
            variantes.append((nome, dados))
        elif nome == "projeto.zon":
            etapas = dividir_projeto(dados.decode("utf-8"))
            if etapas is None:
                principal["aerosim/projeto.zon"] = dados
            else:
                for etapa, corpo in etapas:
                    principal[f"aerosim/projeto/{etapa}.zon"] = corpo.encode("utf-8")
                ordem = "".join(f"{etapa}\n" for etapa, _ in etapas)
                principal["aerosim/projeto/ordem.txt"] = ordem.encode()
        else:
            principal[f"aerosim/{nome}"] = dados
    origem = os.path.basename(arquivo_aero)
    base = commit_arquivos(pasta, "main", principal, f"Importado de {origem}")
    atualizar_pasta(pasta, "main")
    print(f"{origem} → main ({len(principal)} arquivos)")
    for numero, (nome, dados) in enumerate(sorted(variantes), start=1):
        ramo = nome_variante(dados.decode("utf-8", "replace"), numero)
        commit_arquivos(pasta, ramo, {"aerosim/aviao.zon": dados}, f"Variante {numero:02d} importada de {origem}",
                        pai=base)
        print(f"{nome} → {ramo}")


def iso_do_commit(pasta, ref):
    data = git("log", "-1", "--format=%cd", "--date=format-local:%Y-%m-%dT%H:%M:%SZ", ref, pasta=pasta,
               ambiente={"TZ": "UTC"}).strip()
    return data


def exportar(pasta, saida, variante=None):
    marca = projeto_da_pasta(pasta)
    ref = "main"
    if variante:
        candidatos = [r for r in variantes_do_repo(pasta) if r == variante or r == f"variante/{variante}"
                      or r.split("/", 1)[-1].split("-", 1)[0] == variante]
        if not candidatos:
            raise Falha(f"variante {variante} não existe")
        ref = candidatos[0]
    arquivos = git("ls-tree", "-r", "-z", "--name-only", ref, "--", "aerosim/", pasta=pasta).split("\0")
    arquivos = [a for a in arquivos if a]
    if "aerosim/aviao.zon" not in arquivos:
        raise Falha(f"{ref} não tem avião (aerosim/aviao.zon)")
    partes = {}
    etapas = {}
    for caminho in arquivos:
        relativo = caminho[len("aerosim/"):]
        if relativo == ".gitkeep" or relativo.startswith("entregas/"):
            continue
        if relativo.startswith("projeto/"):
            nome = relativo[len("projeto/"):]
            if nome.endswith(".zon") and "/" not in nome:
                etapas[nome[:-4]] = ler_blob(pasta, ref, caminho).decode("utf-8")
            continue
        partes[relativo] = ler_blob(pasta, ref, caminho)
    if etapas:
        ordem = []
        if "aerosim/projeto/ordem.txt" in arquivos:
            ordem = [e for e in ler_blob(pasta, ref, "aerosim/projeto/ordem.txt").decode().split() if e in etapas]
        ordem += sorted(e for e in etapas if e not in ordem)
        partes["projeto.zon"] = juntar_projeto([(e, etapas[e]) for e in ordem]).encode("utf-8")
    manifesto = zon_campos_texto(partes.pop("manifesto.zon", b"").decode("utf-8"))
    criado = manifesto.get("criado_em") or iso_do_commit(pasta, git("rev-list", "--max-parents=0", ref,
                                                                       pasta=pasta).split()[0])
    nome = marca.get("nome", "")
    if ref != "main":
        nome = f"{nome} ({ref.split('/', 1)[-1]})"
    manifesto_texto = (
        ".{\n"
        '    .formato = "aero",\n'
        "    .versao = 1,\n"
        f"    .programa = {zon_texto(manifesto.get('programa') or 'aircraftsim-repo')},\n"
        f"    .criado_em = {zon_texto(criado)},\n"
        f"    .modificado_em = {zon_texto(iso_do_commit(pasta, ref))},\n"
        f"    .nome = {zon_texto(nome)},\n"
        "}"
    )
    for parte in [p for p in partes if p.startswith("variantes/")]:
        del partes[parte]
    if ref == "main":
        for numero, outro in enumerate(variantes_do_repo(pasta), start=1):
            partes[f"variantes/{numero:02d}.zon"] = ler_blob(pasta, outro, "aerosim/aviao.zon")
    ordem_zip = ["aviao.zon"] + sorted(p for p in partes if p != "aviao.zon" and not p.startswith("variantes/"))
    ordem_zip += sorted(p for p in partes if p.startswith("variantes/"))
    with zipfile.ZipFile(saida, "w", zipfile.ZIP_STORED) as arquivo:
        arquivo.writestr("manifesto.zon", manifesto_texto)
        for parte in ordem_zip:
            arquivo.writestr(parte, partes[parte])
    print(f"{ref} → {saida} ({len(ordem_zip) + 1} partes)")


def variantes_do_repo(pasta):
    saida = git("for-each-ref", "--format=%(refname:short)", "refs/heads/variante/", pasta=pasta)
    return sorted(linha for linha in saida.splitlines() if linha)


def estado(pasta):
    marca = projeto_da_pasta(pasta)
    print(f"{marca.get('nome')}  (dono: {marca.get('dono')}, id {marca.get('id', '')[:8]})")
    atual = ramo_atual(pasta)
    formato = "%(refname:short)\t%(objectname:short)\t%(authorname)\t%(committerdate:short)\t%(contents:subject)"
    print("\nvariantes:")
    for linha in git("for-each-ref", f"--format={formato}", "refs/heads/", pasta=pasta).splitlines():
        ramo, commit, autor, data, assunto = linha.split("\t", 4)
        assinatura = git("log", "-1", "--format=%G?", ramo, pasta=pasta, conferir=False).strip()
        selo = {"G": "assinada", "U": "assinada", "N": "sem assinatura"}.get(assinatura, "chave desconhecida")
        marcador = "*" if ramo == atual else " "
        print(f" {marcador} {ramo:<32} {commit}  {data}  {autor:<12} {selo:<18} {assunto}")
    mudancas = git("status", "--porcelain", pasta=pasta).splitlines()
    print(f"\nmudanças não entregues: {len(mudancas) if mudancas else 'nenhuma'}")
    for linha in mudancas[:10]:
        print(f"   {linha}")
    entregas = sorted(os.listdir(os.path.join(pasta, "aerosim", "entregas"))) if os.path.isdir(
        os.path.join(pasta, "aerosim", "entregas")) else []
    entregas = [e[:-4] for e in entregas if e.endswith(".zon")]
    print(f"entregas: {', '.join(entregas) if entregas else 'nenhuma ainda'}")
    upstream = git("for-each-ref", "--format=%(upstream:short)", f"refs/heads/{atual}", pasta=pasta).strip() if atual else ""
    if upstream:
        atras, frente = git("rev-list", "--left-right", "--count", f"{upstream}...HEAD", pasta=pasta).split()
        print(f"servidor ({upstream}): {frente} para enviar, {atras} para receber")


# ---------------------------------------------------------------------------------------------------------------
# credenciais: a senha da equipe nunca anda aberta (desafio + HMAC)


def caminho_servidores():
    return os.path.join(pasta_config(), "servidores.json")


def ler_servidores():
    try:
        with open(caminho_servidores(), encoding="utf-8") as arquivo:
            return json.load(arquivo)
    except (FileNotFoundError, ValueError):
        return {}


def endereco_de(texto):
    """`host:porta` de uma URL ou de `host[:porta]`"""
    if "://" not in texto:
        texto = "http://" + texto
    partes = urllib.parse.urlsplit(texto)
    return f"{partes.hostname}:{partes.port or PORTA_PADRAO}"


def resposta_desafio(senha, desafio, usuario):
    return hmac.new(senha.encode(), f"{desafio}:{usuario}".encode(), hashlib.sha256).hexdigest()


def entrar(servidor, usuario, senha):
    servidores = ler_servidores()
    servidores[endereco_de(servidor)] = {"usuario": principal_valido(usuario), "senha": senha}
    gravar_privado(caminho_servidores(), json.dumps(servidores, indent=1))
    print(f"senha guardada para {endereco_de(servidor)} (só neste PC, em {caminho_servidores()})")


def credencial(acao):
    """o `credential.helper` do git: lê o pedido no stdin e responde usuário e senha de uso único"""
    pedido = {}
    for linha in sys.stdin.read().splitlines():
        if "=" in linha:
            chave, valor = linha.split("=", 1)
            pedido[chave] = valor
    if acao != "get" or pedido.get("protocol") not in ("http", "https") or "host" not in pedido:
        return
    endereco = endereco_de(pedido["host"])
    conhecido = ler_servidores().get(endereco)
    if not conhecido:
        return
    try:
        with urllib.request.urlopen(f"http://{endereco}/desafio", timeout=10) as resposta:
            desafio = resposta.read().decode().strip()
    except OSError:
        return
    if not re.fullmatch(r"[0-9a-f]{32}", desafio):
        return
    usuario = conhecido["usuario"]
    sys.stdout.write(f"username={usuario}\npassword={desafio}:{resposta_desafio(conhecido['senha'], desafio, usuario)}\n")


# ---------------------------------------------------------------------------------------------------------------
# o servidor na rede local: smart HTTP do git (git http-backend), anúncio UDP e as nossas regras no pre-receive

GANCHO = r'''#!/bin/sh
# escrito pelo aircraftsim-repo servir (nunca vem do repositório)
exec "{python}" "{script}" gancho
'''


def gancho_pre_receive():
    """as regras do projeto para cada envio (roda dentro do repositório bare, chamado pelo git)"""
    papel = os.environ.get("AIRCRAFTSIM_PAPEL", "")
    usuario = os.environ.get("REMOTE_USER", "?")
    tem_main = git("rev-parse", "--verify", "-q", "refs/heads/main", conferir=False).strip()
    if tem_main:
        marca = ler_marca(git("show", f"main:{MARCA}"))
        assinantes = git("show", f"main:{ASSINANTES}")
    else:
        marca, assinantes = None, None
    erros = []
    atualizacoes = [linha.split() for linha in sys.stdin.read().splitlines() if linha.strip()]
    with tempfile.TemporaryDirectory() as temporaria:
        permitidos = os.path.join(temporaria, "assinantes")
        for antigo, novo, ref in atualizacoes:
            if marca is None:
                # repositório vazio: o primeiro envio cria o projeto; o dono é quem tem a senha de dono
                if papel != "dono":
                    erros.append("só o dono cria o projeto no servidor")
                    break
                marca_nova = ler_marca(git("show", f"{novo}:{MARCA}"))
                assinantes_novos = git("show", f"{novo}:{ASSINANTES}")
                with open(permitidos, "w", encoding="utf-8") as arquivo:
                    arquivo.write(assinantes_novos)
                dono = marca_nova.get("dono")
            else:
                with open(permitidos, "w", encoding="utf-8") as arquivo:
                    arquivo.write(assinantes)
                dono = marca.get("dono")
            if not ref.startswith("refs/heads/"):
                if ref.startswith("refs/tags/") and novo != SEM_COMMIT:
                    pass
                else:
                    erros.append(f"{ref}: só ramos e marcos (tags) entram")
                    continue
            if novo == SEM_COMMIT:
                if papel != "dono":
                    erros.append(f"{ref}: só o dono remove uma variante")
                continue
            if antigo != SEM_COMMIT:
                avanco = subprocess.run(["git", "merge-base", "--is-ancestor", antigo, novo]).returncode == 0
                if not avanco and papel != "dono":
                    erros.append(f"{ref}: passar por cima (sem ser avanço) é só do dono")
                    continue
            excluir = ["--not", "--all"] if antigo == SEM_COMMIT else [f"^{antigo}", "--not", "--all"]
            commits = git("rev-list", novo, *excluir).split()
            for commit in commits:
                curto = commit[:8]
                info = git("-c", f"gpg.ssh.allowedSignersFile={permitidos}", "log", "-1", "--format=%G?%x09%GS",
                           commit, conferir=False).strip()
                selo, _, quem = info.partition("\t")
                if selo != "G":
                    erros.append(f"{curto}: commit sem assinatura de um membro aprovado")
                    continue
                mexidos = git("diff-tree", "--no-commit-id", "--name-only", "-r", "--root", commit).split()
                if (MARCA in mexidos or ASSINANTES in mexidos) and quem != dono and marca is not None:
                    erros.append(f"{curto}: só o dono ({dono}) muda {MARCA} ou os membros")
    for erro in erros:
        print(f"aircraftsim: {erro}", file=sys.stderr)
    if erros:
        print(f"aircraftsim: envio de {usuario} recusado", file=sys.stderr)
    return 1 if erros else 0


def preparar_repos(pasta):
    """confere e prepara cada `*.git` da pasta: http.receivepack e o nosso pre-receive"""
    projetos = []
    for nome in sorted(os.listdir(pasta)):
        caminho = os.path.join(pasta, nome)
        if not nome.endswith(".git") or not os.path.isdir(caminho) or os.path.islink(caminho):
            continue
        if git("rev-parse", "--is-bare-repository", pasta=caminho, conferir=False).strip() != "true":
            continue
        git("config", "http.receivepack", "true", pasta=caminho)
        git("config", "receive.denyNonFastForwards", "false", pasta=caminho)
        git("config", "receive.fsckObjects", "true", pasta=caminho)
        git("config", "uploadpack.allowFilter", "true", pasta=caminho)
        ganchos = os.path.join(caminho, "hooks")
        os.makedirs(ganchos, exist_ok=True)
        if os.name == "nt":
            git("config", "core.hooksPath", caminho_posix(ganchos), pasta=caminho)
        gancho = os.path.join(ganchos, "pre-receive")
        with open(gancho, "w", encoding="utf-8", newline="\n") as arquivo:
            arquivo.write(GANCHO.format(python=caminho_posix(sys.executable), script=caminho_posix(__file__)))
        os.chmod(gancho, 0o755)
        nome_projeto = nome[:-4]
        if git("rev-parse", "--verify", "-q", "refs/heads/main", pasta=caminho, conferir=False).strip():
            try:
                nome_projeto = ler_marca(git("show", f"main:{MARCA}", pasta=caminho)).get("nome", nome_projeto)
            except Falha:
                continue
        projetos.append({"caminho": nome, "nome": nome_projeto})
    return projetos


def git_http_backend():
    caminho = git("--exec-path").strip()
    for nome in ("git-http-backend", "git-http-backend.exe"):
        candidato = os.path.join(caminho, nome)
        if os.path.exists(candidato):
            return candidato
    raise Falha("o git deste PC não tem o git-http-backend")


# ---------------------------------------------------------------------------------------------------------------
# a página do anfitrião: quem entra pelo navegador na rede local usa a mesma tela do site, e a página fala com este
# servidor como fala com o GitHub. Por isso a API abaixo responde, em `/api`, só a parte da API do GitHub que a página
# usa (usuário, lista, árvore, blobs, ramos, commits, criar blob/árvore/commit, mover e apagar ramo, juntar), com as
# mesmas regras do pre-receive: avanço para todos, passar por cima, remover e mexer na marca ou nos membros só o
# dono. Os commits feitos pela página não têm assinatura (o navegador só tem a WebCrypto em https); o autor é o nome
# de quem entrou, e o committer é a página do anfitrião.

TIPOS_SITE = {".html": "text/html; charset=utf-8", ".js": "text/javascript", ".wasm": "application/wasm",
              ".data": "application/octet-stream", ".css": "text/css", ".json": "application/json",
              ".png": "image/png", ".svg": "image/svg+xml", ".ico": "image/x-icon", ".mjs": "text/javascript",
              ".tar": "application/x-tar", ".zip": "application/zip"}
SHA_VALIDO = re.compile(r"^[0-9a-f]{40}$")


class RecusaApi(Exception):
    """um pedido da página que não pode ser feito: o código HTTP e o motivo"""

    def __init__(self, codigo, motivo):
        super().__init__(motivo)
        self.codigo = codigo


def arquivo_do_site(pasta_site, caminho):
    """o arquivo de `pasta_site` pedido em `caminho` ("/" é a tela inicial), ou None se ele sai da pasta"""
    relativo = caminho.strip("/") or "index.html"
    partes = relativo.split("/")
    if any(parte in ("", ".", "..") for parte in partes) or "\\" in relativo or ":" in relativo:
        return None
    completo = os.path.join(pasta_site, *partes)
    if os.path.islink(completo) or not os.path.isfile(completo):
        return None
    return completo


def ramo_valido(nome):
    return bool(nome) and git("check-ref-format", "--branch", nome, conferir=False).strip() == nome


def api_rede(pasta, nome_servidor, metodo, caminho, consulta, corpo, usuario, papel, travas):
    """responde um pedido da página em `/api/...` (sem o `/api`); devolve (código, objeto JSON ou None)"""
    partes = [urllib.parse.unquote(parte) for parte in caminho.strip("/").split("/")]
    pedido = urllib.parse.parse_qs(consulta)
    dono = papel == "dono"
    if partes == ["user"]:
        return 200, {"login": usuario}
    if partes == ["user", "repos"]:
        if pedido.get("page", ["1"])[0] != "1":
            return 200, []
        lista = []
        for projeto in preparar_repos(pasta):
            repo = os.path.join(pasta, projeto["caminho"])
            data = git("log", "-1", "--format=%cI", "--all", pasta=repo, conferir=False).strip()
            lista.append({"full_name": f"rede/{projeto['caminho'][:-4]}", "name": projeto["nome"],
                          "owner": {"login": nome_servidor}, "private": True, "pushed_at": data})
        return 200, lista
    if len(partes) < 3 or partes[0] != "repos":
        raise RecusaApi(404, "não existe")
    nome_repo = partes[2]
    repo = os.path.join(pasta, nome_repo + ".git")
    if not re.fullmatch(r"[A-Za-z0-9._-]+", nome_repo) or nome_repo.startswith(".") or not os.path.isdir(repo):
        raise RecusaApi(404, "projeto não existe")
    resto = partes[3:]

    def g(*argumentos, **opcoes):
        return git(*argumentos, pasta=repo, **opcoes)

    def ref_de(ramo):
        sha = g("rev-parse", "--verify", "-q", f"refs/heads/{ramo}^{{commit}}", conferir=False).strip()
        if not sha:
            raise RecusaApi(404, f"variante {ramo} não existe")
        return sha

    def objeto(sha, tipo):
        if not SHA_VALIDO.match(sha or "") or g("cat-file", "-t", sha, conferir=False).strip() != tipo:
            raise RecusaApi(404, f"{tipo} {sha} não existe")
        return sha

    def mexe_na_marca(antigo, novo):
        if antigo is None:
            return False
        mexidos = g("diff", "--name-only", antigo, novo).split()
        return MARCA in mexidos or ASSINANTES in mexidos

    def mover(ramo, novo, antigo):
        """avança `ramo` de `antigo` para `novo` com as regras do pre-receive"""
        if antigo is not None and not dono:
            if subprocess.run(["git", "-C", repo, "merge-base", "--is-ancestor", antigo, novo]).returncode != 0:
                raise RecusaApi(403, "passar por cima (sem ser avanço) é só do dono")
        if mexe_na_marca(antigo, novo) and not dono:
            raise RecusaApi(403, f"só o dono muda {MARCA} ou os membros")
        g("update-ref", f"refs/heads/{ramo}", novo, antigo or SEM_COMMIT)

    with travas.setdefault(repo, threading.Lock()):
        if metodo == "GET" and not resto:
            return 200, {"full_name": f"rede/{nome_repo}", "default_branch": "main", "permissions": {"admin": dono}}
        if metodo == "GET" and resto == ["contents", MARCA]:
            if not g("rev-parse", "--verify", "-q", f"main:{MARCA}", conferir=False).strip():
                raise RecusaApi(404, "sem marca")
            return 200, {"name": MARCA}
        if metodo == "GET" and resto[:2] == ["git", "trees"] and len(resto) == 3:
            arvore = ref_de(resto[2]) if not SHA_VALIDO.match(resto[2]) else objeto(resto[2], "commit")
            itens = []
            for linha in g("ls-tree", "-r", "--full-tree", arvore).splitlines():
                info, _, caminho_item = linha.partition("\t")
                modo, tipo, sha = info.split()
                itens.append({"path": caminho_item, "mode": modo, "type": tipo, "sha": sha})
            return 200, {"tree": itens}
        if metodo == "GET" and resto[:2] == ["git", "blobs"] and len(resto) == 3:
            conteudo = g("cat-file", "blob", objeto(resto[2], "blob"), binario=True)
            return 200, {"sha": resto[2], "content": __import__("base64").b64encode(conteudo).decode(),
                         "encoding": "base64"}
        if metodo == "GET" and resto == ["branches"]:
            nomes = g("for-each-ref", "--format=%(refname:short)", "refs/heads").split()
            return 200, [{"name": nome} for nome in nomes]
        if metodo == "GET" and resto == ["commits"]:
            inicio = ref_de(pedido.get("sha", ["main"])[0])
            quantos = max(1, min(100, int(pedido.get("per_page", ["30"])[0] or 30)))
            with tempfile.TemporaryDirectory() as temporaria:
                permitidos = os.path.join(temporaria, "assinantes")
                with open(permitidos, "w", encoding="utf-8") as arquivo:
                    arquivo.write(g("show", f"main:{ASSINANTES}", conferir=False))
                saida = g("-c", f"gpg.ssh.allowedSignersFile={permitidos}", "log", f"-{quantos}",
                          "--format=%H%x1f%P%x1f%an%x1f%aI%x1f%G?%x1f%B%x1e", inicio)
            lista = []
            for registro in saida.split("\x1e"):
                campos = registro.strip("\n").split("\x1f")
                if len(campos) < 6:
                    continue
                sha, pais, autor, data, selo, mensagem = campos
                lista.append({"sha": sha, "parents": [{"sha": pai} for pai in pais.split()],
                              "commit": {"author": {"name": autor, "date": data}, "message": mensagem.strip(),
                                         "verification": {"verified": selo == "G"}}})
            return 200, lista
        if metodo == "GET" and resto[:3] == ["git", "ref", "heads"] and len(resto) >= 4:
            return 200, {"object": {"sha": ref_de("/".join(resto[3:]))}}
        if metodo == "GET" and resto[:2] == ["git", "commits"] and len(resto) == 3:
            commit = objeto(resto[2], "commit")
            return 200, {"sha": commit, "tree": {"sha": g("rev-parse", f"{commit}^{{tree}}").strip()}}
        if metodo == "POST" and resto == ["git", "blobs"]:
            conteudo = __import__("base64").b64decode(corpo.get("content", ""))
            if len(conteudo) > MAX_ARQUIVO:
                raise RecusaApi(413, "arquivo grande demais")
            return 201, {"sha": g("hash-object", "-w", "--stdin", entrada=conteudo).strip()}
        if metodo == "POST" and resto == ["git", "trees"]:
            with tempfile.TemporaryDirectory() as temporaria:
                indice = {"GIT_INDEX_FILE": os.path.join(temporaria, "indice")}
                base = corpo.get("base_tree")
                if base:
                    g("read-tree", objeto(base, "tree"), ambiente=indice)
                for item in corpo.get("tree", []):
                    caminho_item = str(item.get("path", ""))
                    if not caminho_item or any(p in ("", ".", "..", ".git") for p in caminho_item.split("/")):
                        raise RecusaApi(422, f"caminho inválido: {caminho_item}")
                    if item.get("sha") is None:
                        g("update-index", "--force-remove", "--", caminho_item, ambiente=indice)
                    else:
                        g("update-index", "--add", "--cacheinfo",
                          f"100644,{objeto(item['sha'], 'blob')},{caminho_item}", ambiente=indice)
                return 201, {"sha": g("write-tree", ambiente=indice).strip()}
        if metodo == "POST" and resto == ["git", "commits"]:
            arvore = objeto(corpo.get("tree"), "tree")
            pais = []
            for pai in corpo.get("parents", []):
                pais += ["-p", objeto(pai, "commit")]
            ambiente = {"GIT_AUTHOR_NAME": usuario, "GIT_AUTHOR_EMAIL": f"{usuario}@rede-local",
                        "GIT_COMMITTER_NAME": f"página de {nome_servidor}", "GIT_COMMITTER_EMAIL": "pagina@rede-local"}
            mensagem = str(corpo.get("message", "")).encode()
            return 201, {"sha": g("commit-tree", arvore, *pais, entrada=mensagem, ambiente=ambiente).strip()}
        if metodo == "PATCH" and resto[:3] == ["git", "refs", "heads"] and len(resto) >= 4:
            ramo = "/".join(resto[3:])
            mover(ramo, objeto(corpo.get("sha"), "commit"), ref_de(ramo))
            return 200, {"ref": f"refs/heads/{ramo}"}
        if metodo == "POST" and resto == ["git", "refs"]:
            ref = str(corpo.get("ref", ""))
            ramo = ref[len("refs/heads/"):] if ref.startswith("refs/heads/") else ""
            if not ramo_valido(ramo):
                raise RecusaApi(422, "nome de variante inválido")
            if g("rev-parse", "--verify", "-q", ref, conferir=False).strip():
                raise RecusaApi(422, f"a variante {ramo} já existe")
            g("update-ref", ref, objeto(corpo.get("sha"), "commit"), SEM_COMMIT)
            return 201, {"ref": ref}
        if metodo == "DELETE" and resto[:3] == ["git", "refs", "heads"] and len(resto) >= 4:
            ramo = "/".join(resto[3:])
            if not dono:
                raise RecusaApi(403, "só o dono remove uma variante")
            if ramo == "main":
                raise RecusaApi(422, "a principal não se remove")
            g("update-ref", "-d", f"refs/heads/{ramo}", ref_de(ramo))
            return 204, None
        if metodo == "POST" and len(resto) == 3 and resto[0] == "branches" and resto[2] == "rename":
            ramo, novo = resto[1], str(corpo.get("new_name", ""))
            if ramo == "main" or not ramo_valido(novo):
                raise RecusaApi(422, "nome de variante inválido")
            if g("rev-parse", "--verify", "-q", f"refs/heads/{novo}", conferir=False).strip():
                raise RecusaApi(422, f"a variante {novo} já existe")
            sha = ref_de(ramo)
            g("update-ref", f"refs/heads/{novo}", sha, SEM_COMMIT)
            g("update-ref", "-d", f"refs/heads/{ramo}", sha)
            return 201, {"name": novo}
        if metodo == "POST" and resto == ["merges"]:
            base_ramo, de_ramo = str(corpo.get("base", "")), str(corpo.get("head", ""))
            base, de = ref_de(base_ramo), ref_de(de_ramo)
            if subprocess.run(["git", "-C", repo, "merge-base", "--is-ancestor", de, base]).returncode == 0:
                return 204, None  # nada a juntar
            if subprocess.run(["git", "-C", repo, "merge-base", "--is-ancestor", base, de]).returncode == 0:
                mover(base_ramo, de, base)
                return 201, {"sha": de}
            junta = subprocess.run(["git", "-C", repo, "merge-tree", "--write-tree", base, de], capture_output=True)
            if junta.returncode != 0:
                raise RecusaApi(409, "conflito")
            arvore = junta.stdout.decode().split()[0]
            ambiente = {"GIT_AUTHOR_NAME": usuario, "GIT_AUTHOR_EMAIL": f"{usuario}@rede-local",
                        "GIT_COMMITTER_NAME": f"página de {nome_servidor}", "GIT_COMMITTER_EMAIL": "pagina@rede-local"}
            mensagem = str(corpo.get("commit_message", f"Juntar {de_ramo}")).encode()
            commit = g("commit-tree", arvore, "-p", base, "-p", de, entrada=mensagem, ambiente=ambiente).strip()
            mover(base_ramo, commit, base)
            return 201, {"sha": commit}
    raise RecusaApi(404, "não existe")


class Servidor(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def criar_servidor(pasta, porta, senha, senha_dono, nome, endereco="0.0.0.0", pasta_site=None):
    """o servidor HTTP (ainda sem rodar); `servidor.server_address[1]` é a porta de verdade. Com `pasta_site` (a
    pasta do site, com o `index.html`), também serve a tela inicial do site e a API da página (`/api`)"""
    pasta = os.path.abspath(pasta)
    travas = {}
    os.makedirs(pasta, exist_ok=True)
    backend = git_http_backend()
    desafios = {}
    trava = threading.Lock()
    falhas = {}

    def papel_de(cabecalho):
        if not cabecalho or not cabecalho.startswith("Basic "):
            return None, None
        try:
            usuario, _, resposta = __import__("base64").b64decode(cabecalho[6:]).decode().partition(":")
        except ValueError:
            return None, None
        desafio, _, assinatura = resposta.partition(":")
        with trava:
            criado = desafios.get(desafio)
            for velho in [d for d, t in desafios.items() if time.monotonic() - t > DESAFIO_VALIDADE_S]:
                del desafios[velho]
        if criado is None or time.monotonic() - criado > DESAFIO_VALIDADE_S:
            return None, None
        if senha_dono and hmac.compare_digest(assinatura, resposta_desafio(senha_dono, desafio, usuario)):
            return usuario, "dono"
        if hmac.compare_digest(assinatura, resposta_desafio(senha, desafio, usuario)):
            return usuario, "membro"
        return None, None

    class Pedido(http.server.BaseHTTPRequestHandler):
        server_version = "aircraftsim-repo"

        def log_message(self, formato, *argumentos):
            sys.stderr.write(f"{self.client_address[0]} {formato % argumentos}\n")

        def responder(self, codigo, corpo, tipo="text/plain; charset=utf-8", cabecalhos=()):
            dados = corpo.encode() if isinstance(corpo, str) else corpo
            self.send_response(codigo)
            self.send_header("Content-Type", tipo)
            self.send_header("Content-Length", str(len(dados)))
            for chave, valor in cabecalhos:
                self.send_header(chave, valor)
            self.end_headers()
            self.wfile.write(dados)

        def do_GET(self):
            self.atender()

        def do_POST(self):
            self.atender()

        def do_PATCH(self):
            self.atender()

        def do_DELETE(self):
            self.atender()

        def papel_da_pagina(self):
            """quem entrou pela página: `Authorization: Bearer <nome>:<senha>` (nome com %XX)"""
            cabecalho = self.headers.get("Authorization", "")
            if not cabecalho.startswith("Bearer "):
                return None, None
            usuario, _, dada = cabecalho[7:].partition(":")
            usuario = urllib.parse.unquote(usuario).strip()[:40]
            if not re.fullmatch(r"[\w .@-]{1,40}", usuario):
                return None, None
            if senha_dono and hmac.compare_digest(dada.encode(), senha_dono.encode()):
                return usuario, "dono"
            if hmac.compare_digest(dada.encode(), senha.encode()):
                return usuario, "membro"
            return None, None

        def atender_api(self, caminho, consulta):
            ip = self.client_address[0]
            usuario, papel = self.papel_da_pagina()
            if usuario is None:
                falhas[ip] = falhas.get(ip, 0) + 1
                time.sleep(min(falhas[ip], 5))
                return self.responder(401, json.dumps({"message": "nome ou senha da equipe"}), "application/json")
            falhas.pop(ip, None)
            tamanho = int(self.headers.get("Content-Length") or 0)
            if tamanho > 2 * MAX_ARQUIVO:
                return self.responder(413, json.dumps({"message": "grande demais"}), "application/json")
            try:
                corpo = json.loads(self.rfile.read(tamanho) or b"{}") if tamanho else {}
                codigo, resposta = api_rede(pasta, nome, self.command, caminho, consulta, corpo, usuario, papel, travas)
            except RecusaApi as recusa:
                codigo, resposta = recusa.codigo, {"message": str(recusa)}
            except (Falha, ValueError, KeyError, TypeError) as erro:
                codigo, resposta = 422, {"message": str(erro)}
            if codigo == 204:
                return self.responder(204, b"")
            return self.responder(codigo, json.dumps(resposta), "application/json")

        def corpo(self, destino):
            """o corpo do pedido (com ou sem `chunked`) para um arquivo; devolve o tamanho"""
            total = 0
            if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
                while True:
                    tamanho = int(self.rfile.readline().split(b";")[0].strip() or b"0", 16)
                    if tamanho == 0:
                        self.rfile.readline()
                        break
                    total += tamanho
                    if total > MAX_PUSH:
                        raise Falha("envio grande demais")
                    destino.write(self.rfile.read(tamanho))
                    self.rfile.readline()
            else:
                restante = int(self.headers.get("Content-Length") or 0)
                if restante > MAX_PUSH:
                    raise Falha("envio grande demais")
                while restante > 0:
                    bloco = self.rfile.read(min(restante, 1 << 16))
                    if not bloco:
                        break
                    destino.write(bloco)
                    restante -= len(bloco)
                    total += len(bloco)
            return total

        def atender(self):
            caminho, _, consulta = self.path.partition("?")
            caminho = urllib.parse.unquote(caminho)
            if caminho == "/desafio":
                desafio = secrets.token_hex(16)
                with trava:
                    desafios[desafio] = time.monotonic()
                return self.responder(200, desafio)
            if caminho == "/projetos":
                return self.responder(200, json.dumps({"nome": nome, "projetos": preparar_repos(pasta)}),
                                      "application/json")
            if pasta_site and caminho.startswith("/api/"):
                # sem decodificar antes de cortar: o nome de uma variante tem "/" (vem como %2F)
                return self.atender_api(self.path.partition("?")[0][len("/api"):], consulta)
            partes = caminho.strip("/").split("/")
            if pasta_site and self.command == "GET" and not partes[0].endswith(".git"):
                arquivo = arquivo_do_site(pasta_site, caminho)
                if arquivo is None:
                    return self.responder(404, "não existe")
                with open(arquivo, "rb") as aberto:
                    dados = aberto.read()
                tipo = TIPOS_SITE.get(os.path.splitext(arquivo)[1].lower(), "application/octet-stream")
                return self.responder(200, dados, tipo, cabecalhos=[("Cache-Control", "no-cache")])
            if not partes or not partes[0].endswith(".git") or any(p in ("", ".", "..") for p in partes) or \
                    "\\" in caminho or not os.path.isdir(os.path.join(pasta, partes[0])):
                return self.responder(404, "não existe")
            ip = self.client_address[0]
            usuario, papel = papel_de(self.headers.get("Authorization"))
            if usuario is None:
                if self.headers.get("Authorization"):
                    falhas[ip] = falhas.get(ip, 0) + 1
                    time.sleep(min(falhas[ip], 5))
                return self.responder(401, "senha da equipe", cabecalhos=[
                    ("WWW-Authenticate", 'Basic realm="aircraftsim"')])
            falhas.pop(ip, None)
            with tempfile.TemporaryFile() as entrada:
                try:
                    tamanho = self.corpo(entrada)
                except Falha as erro:
                    return self.responder(413, str(erro))
                entrada.seek(0)
                ambiente = {
                    "GIT_PROJECT_ROOT": pasta,
                    "GIT_HTTP_EXPORT_ALL": "1",
                    "GIT_HTTP_MAX_REQUEST_BUFFER": str(MAX_PUSH),
                    "PATH_INFO": caminho,
                    "QUERY_STRING": consulta,
                    "REQUEST_METHOD": self.command,
                    "CONTENT_TYPE": self.headers.get("Content-Type", ""),
                    "CONTENT_LENGTH": str(tamanho),
                    "REMOTE_USER": usuario,
                    "REMOTE_ADDR": ip,
                    "AIRCRAFTSIM_PAPEL": papel,
                    "GATEWAY_INTERFACE": "CGI/1.1",
                    "SERVER_PROTOCOL": "HTTP/1.0",
                }
                if self.headers.get("Content-Encoding"):
                    ambiente["HTTP_CONTENT_ENCODING"] = self.headers["Content-Encoding"]
                if self.headers.get("Git-Protocol"):
                    ambiente["GIT_PROTOCOL"] = self.headers["Git-Protocol"]
                env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
                env.update(ambiente)
                processo = subprocess.Popen([backend], stdin=entrada, stdout=subprocess.PIPE, env=env)
                cabecalhos = []
                while True:
                    linha = processo.stdout.readline()
                    if not linha or linha in (b"\r\n", b"\n"):
                        break
                    chave, _, valor = linha.decode("latin-1").partition(":")
                    cabecalhos.append((chave.strip(), valor.strip()))
                codigo = 200
                for chave, valor in cabecalhos:
                    if chave.lower() == "status":
                        codigo = int(valor.split()[0])
                self.send_response(codigo)
                for chave, valor in cabecalhos:
                    if chave.lower() != "status":
                        self.send_header(chave, valor)
                self.send_header("Connection", "close")
                self.end_headers()
                shutil.copyfileobj(processo.stdout, self.wfile, 1 << 16)
                processo.wait()
                self.close_connection = True

    preparar_repos(pasta)
    return Servidor((endereco, porta), Pedido)


def anunciar(nome, porta, parar):
    """manda o anúncio na rede a cada segundo até `parar`"""
    mensagem = json.dumps({"aircraftsim": "repo", "nome": nome[:60], "porta": porta}).encode()
    canal = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    canal.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    while not parar.is_set():
        for destino in ("255.255.255.255", "127.0.0.1"):
            try:
                canal.sendto(mensagem, (destino, PORTA_ANUNCIO))
            except OSError:
                pass
        parar.wait(ANUNCIO_MS / 1000)
    canal.close()


def ip_local():
    canal = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        canal.connect(("10.255.255.255", 1))
        return canal.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        canal.close()


def servir(pasta, porta, senha, senha_dono, nome, estado_arquivo=None, pasta_site=None):
    os.makedirs(pasta, exist_ok=True)
    senha = senha or secrets.token_urlsafe(6)
    senha_dono = senha_dono or secrets.token_urlsafe(9)
    if pasta_site and not os.path.isfile(os.path.join(pasta_site, "index.html")):
        print(f"sem a tela inicial do site em {pasta_site}: a página do navegador fica desligada")
        pasta_site = None
    servidor = criar_servidor(pasta, porta, senha, senha_dono, nome, pasta_site=pasta_site and os.path.abspath(pasta_site))
    porta = servidor.server_address[1]
    parar = threading.Event()
    threading.Thread(target=anunciar, args=(nome, porta, parar), daemon=True).start()
    endereco = f"{ip_local()}:{porta}"
    print(f"servindo {os.path.abspath(pasta)} em http://{endereco}/<projeto>.git  ({nome})")
    print(f"senha da equipe: {senha}")
    print(f"senha do dono:   {senha_dono}  (não passe adiante)")
    print(f"nos outros PCs:  aircraftsim_repo.py entrar {endereco} --usuario <nome> --senha {senha}")
    if pasta_site:
        print(f"no navegador:    http://{endereco}/#projetos")
    projetos = preparar_repos(pasta)
    for projeto in projetos:
        print(f"  {projeto['nome']}: http://{endereco}/{projeto['caminho']}")
    if estado_arquivo:  # para a tela inicial mostrar o endereço e as senhas (arquivo só do usuário)
        gravar_privado(estado_arquivo, json.dumps({"endereco": endereco, "nome": nome, "senha": senha,
                                                   "senha_dono": senha_dono, "pasta": os.path.abspath(pasta),
                                                   "projetos": projetos}, indent=1))
    try:
        servidor.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        parar.set()
        servidor.server_close()


def publicar(pasta_projeto, pasta_repos):
    """põe o projeto na pasta do servidor (repositório bare com o nome do projeto)"""
    marca = projeto_da_pasta(pasta_projeto)
    nome = re.sub(r"[^A-Za-z0-9._-]+", "-", marca.get("nome", "projeto")).strip("-") or "projeto"
    destino = os.path.join(pasta_repos, f"{nome}.git")
    if os.path.exists(destino):
        raise Falha(f"{destino} já existe")
    os.makedirs(pasta_repos, exist_ok=True)
    git("clone", "-q", "--bare", "--no-recurse-submodules", os.path.abspath(pasta_projeto), destino)
    preparar_repos(pasta_repos)
    print(f"{marca.get('nome')} → {destino}")


def procurar(segundos, como_json=False):
    canal = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    canal.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if hasattr(socket, "SO_REUSEPORT"):
        try:
            canal.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
        except OSError:
            pass
    canal.bind(("", PORTA_ANUNCIO))
    canal.settimeout(0.2)
    achados = {}
    fim = time.monotonic() + segundos
    while time.monotonic() < fim:
        try:
            dados, origem = canal.recvfrom(512)
        except socket.timeout:
            continue
        try:
            anuncio = json.loads(dados)
        except ValueError:
            continue  # anúncio de uma Sala, não de servidor de projetos
        if not isinstance(anuncio, dict) or anuncio.get("aircraftsim") != "repo":
            continue
        achados[f"{origem[0]}:{anuncio.get('porta')}"] = anuncio.get("nome", "")
    canal.close()
    if como_json:  # para a tela inicial
        lista = []
        for endereco, nome in sorted(achados.items()):
            try:
                with urllib.request.urlopen(f"http://{endereco}/projetos", timeout=3) as resposta:
                    projetos = json.load(resposta).get("projetos", [])
            except (OSError, ValueError):
                projetos = []
            lista.append({"nome": nome, "endereco": endereco, "projetos": projetos})
        print(json.dumps(lista))
        return achados
    if not achados:
        print("nenhum servidor de projetos na rede")
    for endereco, nome in sorted(achados.items()):
        try:
            with urllib.request.urlopen(f"http://{endereco}/projetos", timeout=3) as resposta:
                projetos = json.load(resposta).get("projetos", [])
        except (OSError, ValueError):
            projetos = []
        print(f"{nome} · {endereco}")
        for projeto in projetos:
            print(f"   {projeto['nome']}: {endereco}/{projeto['caminho']}")
    return achados


def clonar(origem, pasta):
    url = origem if "://" in origem else f"http://{origem}"
    if not url.endswith(".git"):
        url += ".git"
    if os.path.exists(pasta) and os.listdir(pasta):
        raise Falha(f"{pasta} já existe e não está vazia")
    ajudante = f'!"{caminho_posix(sys.executable)}" "{caminho_posix(__file__)}" credencial'
    git("-c", f"credential.helper={ajudante}", "-c", "protocol.file.allow=user", "-c", "core.symlinks=false",
        "clone", "-q", "--no-recurse-submodules", "-c", "core.symlinks=false", url, pasta)
    try:
        projeto_da_pasta(pasta)
    except Falha:
        shutil.rmtree(pasta, ignore_errors=True)
        raise Falha(f"{url} não é um projeto do AircraftSimulation (sem {MARCA}); nada foi guardado")
    submodulos = [l for l in git("ls-tree", "-r", "HEAD", pasta=pasta).splitlines() if l.startswith("160000")]
    if submodulos:
        print("aviso: o projeto tem submódulos; eles não foram baixados")
    configurar_repo(pasta)
    for ramo in git("for-each-ref", "--format=%(refname:short)", "refs/remotes/origin/", pasta=pasta).split():
        local = ramo.split("/", 1)[1]
        if local != "HEAD" and not git("rev-parse", "--verify", "-q", f"refs/heads/{local}", pasta=pasta,
                                       conferir=False).strip():
            git("branch", "-q", "--track", local, ramo, pasta=pasta)
    print(f"{url} → {pasta}")
    print(f"sua chave pública (mande ao dono para ser aprovado): {chave_publica()}")


# ---------------------------------------------------------------------------------------------------------------


def principal(argv=None):
    parser = argparse.ArgumentParser(prog="aircraftsim-repo", description=__doc__.split("\n\n")[0])
    comandos = parser.add_subparsers(dest="comando", required=True)
    c = comandos.add_parser("iniciar", help="cria um projeto novo")
    c.add_argument("pasta")
    c.add_argument("--nome", required=True)
    c.add_argument("--dono", help="nome do dono na lista de membros (padrão: o usuário do PC)")
    c = comandos.add_parser("importar", help=".aero → projeto (variantes viram branches)")
    c.add_argument("aero")
    c.add_argument("pasta")
    c = comandos.add_parser("exportar", help="projeto → .aero")
    c.add_argument("pasta")
    c.add_argument("saida")
    c.add_argument("--variante")
    comandos.add_parser("chave", help="mostra (e cria, na primeira vez) a chave deste PC")
    c = comandos.add_parser("membro", help="adiciona ou remove um membro (só o dono)")
    c.add_argument("acao", choices=("adicionar", "remover"))
    c.add_argument("pasta")
    c.add_argument("nome")
    c.add_argument("chave_pub", nargs="?")
    c = comandos.add_parser("estado", help="variantes, assinaturas, mudanças e entregas")
    c.add_argument("pasta", nargs="?", default=".")
    c = comandos.add_parser("servir", help="hospeda os projetos na rede local")
    c.add_argument("--pasta", required=True, help="pasta dos repositórios (<projeto>.git)")
    c.add_argument("--porta", type=int, default=PORTA_PADRAO)
    c.add_argument("--senha", help="senha da equipe (padrão: sorteada)")
    c.add_argument("--senha-dono", help="senha do dono (padrão: sorteada)")
    c.add_argument("--nome", default=f"PC {socket.gethostname()}")
    c.add_argument("--estado", help="grava o endereço e as senhas neste arquivo (para a tela inicial)")
    c.add_argument("--site", help="pasta do site (com o index.html): serve a tela inicial e os Projetos no navegador")
    c = comandos.add_parser("publicar", help="põe um projeto na pasta do servidor")
    c.add_argument("pasta")
    c.add_argument("pasta_repos")
    c = comandos.add_parser("procurar", help="lista os servidores da rede")
    c.add_argument("--segundos", type=float, default=3)
    c.add_argument("--json", action="store_true", help="a lista em JSON (para a tela inicial)")
    c = comandos.add_parser("entrar", help="guarda a senha de um servidor neste PC")
    c.add_argument("servidor")
    c.add_argument("--usuario", required=True)
    c.add_argument("--senha", required=True)
    c = comandos.add_parser("clonar", help="baixa um projeto (sem submódulos, sem links)")
    c.add_argument("origem", help="<servidor>/<projeto>")
    c.add_argument("pasta")
    c = comandos.add_parser("credencial", help=argparse.SUPPRESS)
    c.add_argument("acao")
    comandos.add_parser("gancho", help=argparse.SUPPRESS)
    argumentos = parser.parse_args(argv)
    try:
        if argumentos.comando == "iniciar":
            iniciar(argumentos.pasta, argumentos.nome, argumentos.dono)
        elif argumentos.comando == "importar":
            importar(argumentos.aero, argumentos.pasta)
        elif argumentos.comando == "exportar":
            exportar(argumentos.pasta, argumentos.saida, argumentos.variante)
        elif argumentos.comando == "chave":
            comando_chave(argumentos)
        elif argumentos.comando == "membro":
            membro(argumentos.acao, argumentos.pasta, argumentos.nome, argumentos.chave_pub)
        elif argumentos.comando == "estado":
            estado(argumentos.pasta)
        elif argumentos.comando == "servir":
            servir(argumentos.pasta, argumentos.porta, argumentos.senha, argumentos.senha_dono, argumentos.nome,
                   argumentos.estado, argumentos.site)
        elif argumentos.comando == "publicar":
            publicar(argumentos.pasta, argumentos.pasta_repos)
        elif argumentos.comando == "procurar":
            procurar(argumentos.segundos, argumentos.json)
        elif argumentos.comando == "entrar":
            entrar(argumentos.servidor, argumentos.usuario, argumentos.senha)
        elif argumentos.comando == "clonar":
            clonar(argumentos.origem, argumentos.pasta)
        elif argumentos.comando == "credencial":
            credencial(argumentos.acao)
        elif argumentos.comando == "gancho":
            return gancho_pre_receive()
    except Falha as erro:
        print(f"erro: {erro}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(principal())
