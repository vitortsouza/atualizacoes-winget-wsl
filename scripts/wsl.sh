#!/usr/bin/env bash
#
# Rotinas executadas dentro do WSL pelo atualizacoes.ps1.
# Saida vai para stdout (exibida e registrada no Windows) e para $WSL_LOG.
#
# Uso:
#   wsl.sh <comando> [--sem-pip] [--sem-pacotes] [--sem-autoremove]
#
# Comandos:
#   apt-tudo         autentica o sudo uma vez e executa update, full-upgrade
#                    e autoremove na mesma sessao
#   info-apt         simula o full-upgrade com os indices atuais
#   apt-update       apt-get update
#   apt-upgrade      apt-get full-upgrade
#   apt-autoremove   apt-get autoremove
#   info-python      versoes de python3, pip, venv e pacotes desatualizados
#   python-prepare   garante python3-pip/python3-venv e atualiza o pip do venv
#   python-pacotes   atualiza os pacotes do usuario (propaga falhas)
#   info-npm         versao do npm e pacotes globais desatualizados
#   npm-tudo         atualiza os pacotes npm globais (ignora se o npm falta)
#   reboot-status    informa se ha reinicializacao pendente
#   sudo-auth        valida o sudo e mantem as credenciais para a execucao
#
# Codigos de saida:
#   0 sucesso, 1 falha generica, 2 uso invalido, 3 falha ao listar pacotes,
#   4 python3 ausente, 5 falha ao instalar python3-pip/python3-venv,
#   6 pip indisponivel, 7 sudo ausente, 8 comando desconhecido,
#   9 autenticacao sudo indisponivel, 10 falha no ambiente virtual
#   auxiliar do pip, 11 npm ausente na distribuicao (etapa ignorada).

set -Eeuo pipefail
IFS=$'\n\t'

WSL_LOG="${WSL_LOG:-/tmp/atualizacao-wsl.log}"
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
export PYTHONIOENCODING=utf-8

SEM_PIP=0
SEM_PACOTES=0
SEM_AUTOREMOVE=0
COMANDO=""

# Opcoes do APT: entradas de lista (sufixo "::"), preservando as duas flags.
APT_CONF=(-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

unir_args() {
  local IFS=' '
  printf '%s' "$*"
}

log() {
  printf '[%s] %s\n' "$(date -Is)" "$(unir_args "$@")" | tee -a "$WSL_LOG"
}

run() {
  printf '\n>>> %s\n' "$(unir_args "$@")" | tee -a "$WSL_LOG"
  "$@" 2>&1 | tee -a "$WSL_LOG"
}

SUDO=()
preparar_sudo() {
  if [[ ${EUID} -eq 0 ]]; then
    SUDO=()
    return 0
  fi
  if ! command -v sudo >/dev/null 2>&1; then
    log "ERRO: sudo nao encontrado e o usuario nao e root."
    exit 7
  fi
  if sudo -n true 2>/dev/null; then
    SUDO=(sudo -n)
    return 0
  fi

  if [[ -t 0 ]]; then
    cmd_sudo_auth
    SUDO=(sudo -n)
    return 0
  fi

  log "ERRO: o sudo exige senha e as credenciais nao foram validadas."
  log "Execute o script em um terminal interativo: a senha e pedida uma vez."
  exit 9
}

apt() {
  preparar_sudo
  run "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get "$@"
}

# Um apt interrompido (queda de energia, Ctrl+C, fechamento do WSL) deixa o
# dpkg em estado inconsistente e o proximo apt-get falha com "dpkg was
# interrupted". Configura os pacotes pendentes e corrige dependencias antes.
reparar_dpkg() {
  if ! command -v dpkg >/dev/null 2>&1; then
    return 0
  fi

  local auditoria
  auditoria="$(dpkg --audit 2>&1 || true)"
  if [[ -z ${auditoria//[[:space:]]/} ]]; then
    return 0
  fi

  preparar_sudo
  log "APT: dpkg interrompido ou com pacotes pendentes; reparando..."
  if ! run "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive dpkg --configure -a; then
    log "ERRO: falha ao configurar os pacotes pendentes do dpkg."
    return 1
  fi
  if ! run "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get -y -f install; then
    log "ERRO: falha ao corrigir as dependencias quebradas."
    return 1
  fi
  log "APT: dpkg reparado."
}

cmd_info_apt() {
  run apt-get -s "${APT_CONF[@]}" full-upgrade || true
}

cmd_apt_update() {
  apt update
}

cmd_apt_upgrade() {
  apt -y "${APT_CONF[@]}" full-upgrade
}

cmd_apt_autoremove() {
  apt -y autoremove
}

# Executa tudo na mesma sessao (e no mesmo terminal) para que o sudo peca a
# senha apenas uma vez e os comandos seguintes usem as credenciais em cache.
cmd_apt_tudo() {
  preparar_sudo

  # Mascara: 1 = update, 2 = upgrade, 4 = autoremove, 8 = reparo do dpkg.
  local falhas=0

  if ! reparar_dpkg; then
    falhas=$((falhas | 8))
  fi

  log "APT: atualizando os indices..."
  if apt update; then
    log "apt-get update concluido."
  else
    log "ERRO: apt-get update falhou."
    falhas=$((falhas | 1))
  fi

  log "APT: executando full-upgrade..."
  if apt -y "${APT_CONF[@]}" full-upgrade; then
    log "apt-get full-upgrade concluido."
  else
    log "ERRO: apt-get full-upgrade falhou."
    falhas=$((falhas | 2))
  fi

  if [[ ${SEM_AUTOREMOVE} -eq 1 ]]; then
    log "apt-get autoremove ignorado (--sem-autoremove)."
  else
    log "APT: executando autoremove..."
    if apt -y autoremove; then
      log "apt-get autoremove concluido."
    else
      log "ERRO: apt-get autoremove falhou."
      falhas=$((falhas | 4))
    fi
  fi

  return "$falhas"
}

cmd_info_python() {
  if command -v python3 >/dev/null 2>&1; then
    log "python3: $(python3 --version 2>&1)"
  else
    log "python3: ausente"
    return 0
  fi

  if python3 -m pip --version >/dev/null 2>&1; then
    log "pip: $(python3 -m pip --version 2>&1)"
  else
    log "pip: indisponivel"
  fi

  if python3 -m venv --help >/dev/null 2>&1; then
    log "python3-venv: disponivel"
  else
    log "python3-venv: ausente"
  fi

  run python3 -m pip list --user --outdated --disable-pip-version-check || true
}

cmd_python_prepare() {
  if ! command -v python3 >/dev/null 2>&1; then
    log "ERRO: python3 nao encontrado."
    exit 4
  fi

  if ! python3 -m pip --version >/dev/null 2>&1 ||
    ! python3 -m venv --help >/dev/null 2>&1; then
    reparar_dpkg || log "AVISO: dpkg continua inconsistente; seguindo com a instalacao."
    log "Instalando python3-pip e python3-venv..."
    apt update
    apt install -y python3-pip python3-venv
  fi

  if ! python3 -m pip --version >/dev/null 2>&1; then
    log "ERRO: pip continua indisponivel apos a instalacao."
    exit 6
  fi

  if [[ ${SEM_PIP} -eq 1 ]]; then
    log "Atualizacao do pip ignorada (--sem-pip)."
    return 0
  fi

  local venv="$HOME/.venvs/atualizador-pip"
  log "Atualizando pip no ambiente virtual auxiliar: $venv"

  # `set -e` nao interrompe um pipeline coberto por `if`, entao as falhas do
  # venv recebem um codigo proprio em vez de derrubar o script sem contexto.
  if ! python3 -m venv "$venv" 2>&1 | tee -a "$WSL_LOG"; then
    log "ERRO: falha ao criar/atualizar o ambiente virtual $venv."
    log "Verifique python3-venv e o espaco livre em \$HOME."
    exit 10
  fi

  if ! "$venv/bin/python" -m pip install --upgrade pip \
    --disable-pip-version-check 2>&1 | tee -a "$WSL_LOG"; then
    log "ERRO: falha ao atualizar o pip em $venv."
    exit 10
  fi
}

cmd_python_pacotes() {
  if [[ ${SEM_PACOTES} -eq 1 ]]; then
    log "Atualizacao dos pacotes do usuario ignorada (--sem-pacotes)."
    return 0
  fi

  if ! command -v python3 >/dev/null 2>&1; then
    log "ERRO: python3 nao encontrado."
    exit 4
  fi

  local bruto lista
  bruto="$(mktemp)"
  lista="$(mktemp)"
  # shellcheck disable=SC2064
  trap "rm -f '$bruto' '$lista'" EXIT

  if ! python3 -m pip list --user --outdated --format=json \
    --disable-pip-version-check 2>>"$WSL_LOG" >"$bruto"; then
    log "ERRO: nao foi possivel listar os pacotes desatualizados."
    exit 3
  fi

  if ! python3 -c 'import json,sys; print("\n".join(p["name"] for p in json.load(sys.stdin)))' \
    <"$bruto" >"$lista" 2>>"$WSL_LOG"; then
    log "ERRO: nao foi possivel interpretar a lista de pacotes."
    exit 3
  fi

  if [[ ! -s $lista ]]; then
    log "Nenhum pacote Python desatualizado no WSL."
    return 0
  fi

  local falhas=0 pacote
  while IFS= read -r pacote; do
    [[ -n $pacote ]] || continue
    log "Atualizando pacote Python (WSL): $pacote"
    if ! python3 -m pip install --user --upgrade "$pacote" \
      --disable-pip-version-check </dev/null 2>&1 | tee -a "$WSL_LOG"; then
      log "AVISO: falha ao atualizar $pacote."
      falhas=1
    fi
  done <"$lista"

  return "$falhas"
}

# O node instalado pelo nvm (e por outros gerenciadores por usuario) nao fica
# no PATH de uma sessao `bash --noprofile --norc`, que e como o script executa.
# Sem isto, um npm instalado pareceria ausente. O binario do nvm entra na
# frente dos demais prefixos por ser a instalacao de verdade do node.
preparar_path_node() {
  local dir versao

  for dir in "$HOME/.local/bin" "$HOME/.npm-global/bin" "$HOME/.volta/bin"; do
    [[ -d $dir ]] && PATH="$dir:$PATH"
  done

  dir="${NVM_DIR:-$HOME/.nvm}/versions/node"
  if [[ -d $dir ]]; then
    versao="$(find "$dir" -maxdepth 1 -mindepth 1 -type d -printf '%f\n' 2>/dev/null | sort -V | tail -1)"
    if [[ -n $versao && -d $dir/$versao/bin ]]; then
      PATH="$dir/$versao/bin:$PATH"
    fi
  fi

  export PATH
}

cmd_info_npm() {
  preparar_path_node

  if ! command -v npm >/dev/null 2>&1; then
    log "npm: ausente"
    return 0
  fi

  log "npm: $(npm --version 2>&1)"
  log "prefixo global: $(npm prefix -g 2>&1)"
  run npm outdated -g --depth=0 || true
}

# O npm global costuma ficar em /usr/lib/node_modules, que exige root. Sem
# permissao de escrita, a etapa so avisa e segue: atualizar com sudo no meio
# da execucao pediria a senha de novo e alteraria arquivos do gerenciador da
# distribuicao.
cmd_npm_tudo() {
  preparar_path_node

  if ! command -v npm >/dev/null 2>&1; then
    log "npm: ausente no WSL; etapa ignorada."
    exit 11
  fi

  local prefixo
  prefixo="$(npm prefix -g 2>/dev/null || true)"
  if [[ -n $prefixo && ! -w $prefixo ]]; then
    log "AVISO: $prefixo nao e gravavel pelo usuario; pacotes globais do npm nao serao atualizados."
    log "Para atualizar sem sudo: npm config set prefix \$HOME/.local"
    return 0
  fi

  local bruto nomes
  bruto="$(mktemp)"
  nomes="$(mktemp)"
  # shellcheck disable=SC2064
  trap "rm -f '$bruto' '$nomes'" EXIT

  # `npm outdated` sai com 1 quando existe pacote desatualizado: nao e erro.
  npm outdated -g --json 2>>"$WSL_LOG" >"$bruto" || true

  if ! node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{let j={};try{j=JSON.parse(d||"{}")}catch(e){process.exit(3)}console.log(Object.keys(j).join("\n"))})' \
    <"$bruto" >"$nomes" 2>>"$WSL_LOG"; then
    log "ERRO: nao foi possivel interpretar a lista de pacotes npm."
    exit 3
  fi

  if [[ ! -s $nomes ]]; then
    log "Nenhum pacote npm global desatualizado no WSL."
    return 0
  fi

  local falhas=0 pacote
  while IFS= read -r pacote; do
    [[ -n $pacote ]] || continue
    log "Atualizando pacote npm (WSL): $pacote"
    if ! npm install -g "$pacote@latest" </dev/null 2>&1 | tee -a "$WSL_LOG"; then
      log "AVISO: falha ao atualizar $pacote."
      falhas=1
    fi
  done <"$nomes"

  return "$falhas"
}

cmd_sudo_auth() {
  if [[ ${EUID} -eq 0 ]]; then
    log "sudo: executando como root."
    return 0
  fi

  if ! command -v sudo >/dev/null 2>&1; then
    log "ERRO: sudo nao encontrado e o usuario nao e root."
    exit 7
  fi

  if sudo -n true 2>/dev/null; then
    log "sudo: credenciais ja validadas."
    return 0
  fi

  if [[ ! -t 0 ]]; then
    log "ERRO: o sudo exige senha, mas a entrada padrao nao e um terminal."
    log "Execute o script em um terminal interativo ou configure NOPASSWD no sudoers."
    exit 9
  fi

  log "sudo: digite a senha do Linux (a digitacao nao aparece) e pressione Enter."
  if ! SUDO_PROMPT=$'Senha do Linux:\n' sudo -v; then
    log "ERRO: autenticacao do sudo falhou."
    exit 9
  fi

  if sudo -n true 2>/dev/null; then
    log "sudo: autenticado."
    return 0
  fi

  log "ERRO: o sudo continua exigindo senha apos a autenticacao."
  exit 9
}

cmd_reboot_status() {
  if [[ -f /var/run/reboot-required ]]; then
    log "reboot-required"
    if [[ -f /var/run/reboot-required.pkgs ]]; then
      tee -a "$WSL_LOG" < /var/run/reboot-required.pkgs || true
    fi
  else
    log "ok"
  fi
}

uso() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --sem-pip) SEM_PIP=1 ;;
  --sem-pacotes) SEM_PACOTES=1 ;;
  --sem-autoremove) SEM_AUTOREMOVE=1 ;;
  -h | --ajuda | --help)
    uso
    exit 0
    ;;
  -*)
    printf 'Opcao desconhecida: %s\n' "$1" >&2
    exit 2
    ;;
  *)
    if [[ -n $COMANDO ]]; then
      printf 'Comando duplicado: %s\n' "$1" >&2
      exit 2
    fi
    COMANDO="$1"
    ;;
  esac
  shift
done

case "$COMANDO" in
apt-tudo) cmd_apt_tudo ;;
info-apt) cmd_info_apt ;;
apt-update) cmd_apt_update ;;
apt-upgrade) cmd_apt_upgrade ;;
apt-autoremove) cmd_apt_autoremove ;;
info-python) cmd_info_python ;;
python-prepare) cmd_python_prepare ;;
python-pacotes) cmd_python_pacotes ;;
info-npm) cmd_info_npm ;;
npm-tudo) cmd_npm_tudo ;;
reboot-status) cmd_reboot_status ;;
sudo-auth) cmd_sudo_auth ;;
"")
  uso >&2
  exit 2
  ;;
*)
  printf 'Comando desconhecido: %s\n' "$COMANDO" >&2
  exit 8
  ;;
esac
