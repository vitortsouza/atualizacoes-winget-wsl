# Changelog

Todas as mudanças relevantes deste projeto são registradas aqui.

## [2.3.0] - 2026-12-03

### Adicionado

- Etapa `npm`: atualiza os pacotes globais (`npm install -g <pacote>@latest`)
  no Windows e no WSL, com log próprio (`npm.log`) e os campos `npm_windows`
  e `npm_wsl` no relatório. `--somente` aceita `npm`, `npm-windows` e
  `npm-wsl`. Quando o `npm` não existe no Windows ou na distribuição, aquele
  lado é ignorado com aviso (`wsl.sh` sai com 11), sem contar como falha.

### Corrigido

- O `npm` instalado pelo `nvm` no WSL era dado como ausente: o script executa
  o `bash` com `--noprofile --norc`, e o `PATH` do nvm só é montado pelos
  arquivos de perfil. O `wsl.sh` passou a incluir `~/.nvm/versions/node/<versão>/bin`
  (a versão mais recente), `~/.volta/bin`, `~/.local/bin` e
  `~/.npm-global/bin` antes de procurar o `npm`.

### Alterado

- `wsl --shutdown` só é executado quando `wsl --update` troca a versão do WSL,
  que é o caso em que a nova versão precisa das instâncias reiniciadas. Sem
  atualização, as distribuições em uso continuam rodando.
- O texto de confirmação passou a citar node/npm e a informar que o WSL só é
  encerrado quando a própria atualização do WSL troca de versão.

## [2.2.1] - 2026-12-03

### Corrigido

- A etapa de pacotes Linux deixava o texto desalinhado depois que o `sudo`
  pedia a senha: as linhas passavam a começar cada vez mais à direita (efeito
  escada). O `wsl.exe` liga `DISABLE_NEWLINE_AUTO_RETURN` no console para ler a
  senha e nem sempre desliga; sem esse processamento o `LF` não volta à coluna
  0. O script guarda o modo de saída do console no início e o repõe antes de
  cada linha escrita, então o espaçamento se mantém o mesmo da execução sem
  senha.
- Sequências ANSI e os trechos de progresso separados por `\r` vindos do
  pseudo-terminal são descartados antes de imprimir e de gravar no log, em vez
  de chegar ao console; cada linha fica com o estado final exibido no terminal.

## [2.2.0] - 2026-12-03

### Adicionado

- `--agendar-criar HH:MM` cria a tarefa diária `Atualizacoes` pelo `schtasks`,
  sem precisar copiar o comando, e devolve `1` quando a criação falha.
- O comando de `--agendar` (e o da tarefa criada) passou a incluir `--log-dir`,
  `--manter-logs 30` e `--relatorio`, com os arquivos em
  `%LOCALAPPDATA%\atualizacoes`.
- O relatório JSON ganhou `etapas_selecionadas`, `erro` e, na etapa Python,
  `python_windows`/`python_wsl`.

### Corrigido

- Máquina sem WSL, ou com WSL sem distribuição, não conta mais como falha; o
  motivo fica registrado em `WslMotivo` (`ausente`, `sem-distro`). Um `--distro`
  inexistente continua falhando.
- O relatório JSON é gravado em UTF-8 sem BOM e também quando a execução termina
  em erro inesperado (código `1`), em vez de ser perdido.
- O `/tr` do `schtasks` escapava as aspas de forma inconsistente; agora cada
  caminho, inclusive com espaço, vai entre `\"` e a tarefa executa corretamente.
- `scripts/wsl.sh` agora repara um `dpkg` interrompido (`dpkg --configure -a` e
  `apt-get -f install`) antes do APT, em vez de falhar em toda execução seguinte.
  A falha no reparo aparece como "reparo do dpkg" no log; o demo de fumaça cobre
  `--agendar-criar` inválido, relatório JSON sem BOM e trava órfã.

### Alterado

- README e `--ajuda` documentam `--agendar-criar`, o comando agendado e os
  campos novos do relatório.

## [2.1.0] - 2026-12-02

### Adicionado

- `--relatorio ARQUIVO` agora inclui `etapas_resultado` (etapa, duração,
  falhas e status) e `duracao_seg` da execução inteira.
- Etapas `python-windows` e `python-wsl` em `--somente`, para limitar a
  atualização do Python a um dos lados.
- Opções com valor aceitam a forma `--opcao=valor` além de `--opcao valor`.
- `--help` como apelido de `--ajuda` (já exibido na ajuda).
- `--agendar HH:MM`: mostra o comando `schtasks` pronto para executar o
  script diariamente (não cria a tarefa nem altera o sistema).
- CI do PowerShell 5.1 passou a validar a sintaxe de `atualizacoes.ps1` e de
  `tests/smoke.ps1`.

### Corrigido

- `--timeout` não se aplicava às chamadas do `pip`, que usavam 600 s fixos; o
  valor global agora vale também para elas.
- `--timeout 0` não desativava os limites internos de 60/120/300 s.
- `--listar` executava `python -m ensurepip --upgrade` antes de verificar o
  modo de listagem e alterava o sistema.
- `--manter-logs` removia qualquer diretório do `--log-dir`; agora só remove
  pastas no padrão `AAAAMMDD-HHMMSS-rand`.
- A verificação de reinicialização pendente chamava `wsl.sh reboot-status`
  depois do `wsl --shutdown` e religava a distribuição; o estado agora é
  coletado antes do encerramento.
- A trava de execução ignorava o PID em `dono.txt` e ficava órfã após um
  desligamento; uma trava sem processo vivo é removida automaticamente.
- Componente ausente (Winget ou Python no Windows) contava como falha,
  contradizendo o README; agora a etapa é ignorada com aviso, como já ocorria
  com o Python no WSL.
- `$pendencias` só existia no caminho não cancelado e podia faltar no
  relatório JSON.
- `atualizacoes.bat` mudava o console para UTF-8 e não restaurava o codepage
  original ao sair.
- `scripts/wsl.sh` não tratava falha ao criar o ambiente virtual auxiliar do
  `pip` (`set -e` abortava sem contexto); agora retorna o código 10.

### Alterado

- `--ajuda` documenta `--opcao=valor`, `python-windows`/`python-wsl` e o novo
  relatório.
- README inclui `--manter-logs`, `--relatorio`, `--winget-source`,
  `--dry-run` e uma seção sobre o relatório JSON.

## [2.0.1] - 2026-11-11

### Corrigido

- O APT falhava com `sudo: 3 incorrect password attempts` porque a saída do
  `wsl.exe` era redirecionada e o `sudo` perdia o terminal. Agora a etapa APT
  roda em uma única sessão com pseudo-terminal (`script`): o `sudo` pede a
  senha uma vez e o cache vale para `update`, `full-upgrade` e `autoremove`.
- A senha não é armazenada pelo PowerShell: ela é digitada no pseudo-terminal
  e o cache normal do `sudo` é usado dentro da mesma sessão.
- Sem terminal interativo (entrada ou saída redirecionadas), a etapa Linux
  falha uma única vez com mensagem clara, em vez de repetir três falhas de
  sudo.
- O log interno `/tmp/atualizacao-wsl.log` é zerado no início de cada
  execução.

## [2.0.0] - 2026-11-11

Reescrita da implementação em PowerShell (5.1+), mantendo `atualizacoes.bat` como
ponto de entrada.

### Adicionado

- `atualizacoes.ps1` (PowerShell 5.1+) com toda a lógica de orquestração.
- `scripts/wsl.sh` com as rotinas Linux, executado com
  `bash --noprofile --norc`.
- Novas opções: `--distro`, `--somente`, `--log-dir`, `--timeout`,
  `--sem-pip`, `--sem-autoremove`, `--winget-silencioso`, `--ignorar-trava`,
  `--versao`.
- Trava de execução (`%TEMP%\atualizacoes.lock`) contra instâncias
  simultâneas, com `--ignorar-trava` para recuperação.
- Pasta de logs exclusiva por execução, eliminando colisões e crescimento
  infinito.
- Limite de tempo configurável por comando externo, com encerramento da
  árvore de processos.
- Detecção de reinicialização pendente no Windows (CBS/Windows Update e
  arquivos pendentes) e no WSL (`/var/run/reboot-required`).
- Validação da distribuição WSL (existência e distribuição default) antes de
  qualquer operação.
- Testes de fumaça (`tests/smoke.ps1`) e CI no GitHub Actions, incluindo
  execução no PowerShell 5.1.
- Compatibilidade com o PowerShell 5.1 incluído no Windows: o `.bat` prefere
  `pwsh` e usa `powershell.exe` como alternativa.
- `CHANGELOG.md`, `.gitignore` e regras de fim de linha para `.ps1`, `.sh`,
  `.yml` e `.bat`.

### Corrigido

- `apt-get update`/`install` no WSL podiam falhar sem que o erro fosse
  detectado, porque o status do pipeline era o do `tee`. Agora o script
  Linux usa `set -o pipefail`.
- `pip install --upgrade pip` no Windows podia falhar por permissão; agora
  tenta `--user` primeiro.
- Códigos do Winget `0x8A150014` e `0x8A15002B` ("nada aplicável") não são
  mais contabilizados como falha.
- `--silent` deixou de ser o padrão do Winget (pode quebrar instaladores com
  interface); use `--winget-silencioso` para reativar.
- Saídas UTF-16 do `wsl.exe` (`-l`, `--version`, `--update`) são decodificadas
  corretamente.
- Argumentos com espaços passaram a ser citados apenas quando necessário,
  evitando a interpretação incorreta de linha de comando pelo `wsl.exe`.
- `apt-get` agora executa `update`, `full-upgrade` e `autoremove` como etapas
  independentes, com diagnóstico e contagem de falhas separados.
- `Dpkg::Options` passou a ser fornecido como entradas de lista, preservando
  `--force-confdef` e `--force-confold`.

### Alterado

- Os logs agora ficam em `%TEMP%\atualizacoes\<AAAAMMDD-HHMMSS-rand>\` em vez
  de arquivos fixos em `%TEMP%`.
- O script não carrega mais o perfil de login do WSL (`-l`).
- O JSON de pacotes do Windows é interpretado com `ConvertFrom-Json`, sem a
  chamada intermediária ao Python.
- O resumo final informa a pasta de logs, o estado da reinicialização e o
  código de saída usados.
- Código de saída `3` documentado para execução concorrente.

### Removido

- Dependência de `findstr` e de arquivos temporários fixos para a lista de
  pacotes.
- Cópia redundante do log interno do WSL ao final da execução (o conteúdo já
  é transmitido e gravado em `wsl.log`).

## [1.0.0] - 2025-10-24

- Versão inicial em lote (`.bat`) com atualização de Winget, pip no Windows,
  WSL, pacotes APT e Python no WSL.
