#Requires -Version 5.1
<#
.SYNOPSIS
    Atualiza Winget, WSL, pacotes Linux (APT) e Python no Windows e no WSL.

.DESCRIPTION
    Executa as etapas em sequencia, com confirmacao, modo de listagem,
    logs por execucao, limite de tempo por comando e codigos de saida
    apropriados para uso manual ou em automacao.

    A logica executada dentro do WSL fica em scripts/wsl.sh.

.PARAMETER Listar
    Mostra o que seria atualizado, sem instalar nada.

.PARAMETER SemPausa
    Nao aguarda uma tecla ao final.

.PARAMETER SemConfirmacao
    Nao pede confirmacao antes de iniciar.

.PARAMETER SemPacotes
    Nao atualiza pacotes Python do usuario (o pip ainda e atualizado).

.PARAMETER SemPip
    Nao atualiza o proprio pip.

.PARAMETER SemAutoremove
    Nao executa apt-get autoremove.

.PARAMETER Distro
    Distribuicao WSL alvo. Padrao: a distribuicao default.

.PARAMETER Somente
    Lista separada por virgulas com as etapas desejadas:
    winget, wsl, linux, python.

.PARAMETER LogDir
    Diretorio base dos logs. Padrao: %TEMP%\atualizacoes.

.PARAMETER Timeout
    Limite em segundos por comando externo (0 desativa). Padrao: 3600.

.PARAMETER WingetSilencioso
    Adiciona --silent ao Winget (pode quebrar instaladores que exigem UI).

.PARAMETER Ajuda
    Mostra a ajuda.

.PARAMETER Versao
    Mostra a versao do script.
#>

$ErrorActionPreference = 'Stop'

$script:Versao = '2.3.0'
$script:Falhas = 0
$script:Writers = @{}
$script:RunDir = ''
$script:LogGeral = ''
$script:LogWinget = ''
$script:LogPython = ''
$script:LogNpm = ''
$script:LogWsl = ''
$script:Distro = ''
$script:WslDisponivel = $false
$script:PyExe = ''
$script:PyPrefixo = @()
$script:Opt = @{}
$script:Trava = Join-Path $env:TEMP 'atualizacoes.lock'
$script:WslEncerrado = $false
$script:WslRebootPendente = $null
$script:InicioExecucao = $null
$script:WslMotivo = ''
$script:Pendencias = @()
$script:EtapasResultado = @()
$script:Cancelado = $false
# Sequencias ANSI (cores e controle) que o pseudo-terminal do sudo repassa.
$script:RegexAnsi = [regex]::new(([string][char]27) + '\[[0-9;?]*[ -/]*[@-~]')
$script:ConsoleModo = $null

function Show-Ajuda {
    @'
Uso: atualizacoes.bat [opcoes]

Opcoes:
  --listar, --dry-run, -n  mostra o que seria atualizado, sem instalar
  --sem-pausa           nao pausa ao final (uso em automacao)
  --sem-confirmacao, -y  nao pede confirmacao antes de comecar
  --sem-pacotes         nao atualiza pacotes Python do usuario
  --sem-pip             nao atualiza o proprio pip
  --sem-autoremove      nao executa apt-get autoremove
  --distro NOME         distribuicao WSL alvo (padrao: a default)
  --somente LISTA       etapas: winget,wsl,linux,python,npm (padrao: todas);
                        python-windows/python-wsl e npm-windows/npm-wsl
                        limitam o lado de cada etapa
  --log-dir DIR         diretorio base dos logs (padrao: %TEMP%\atualizacoes)
  --manter-logs N       mantem apenas as N pastas de logs mais recentes (0 = ilimitado)
  --relatorio ARQUIVO   grava resumo da execucao em JSON
  --timeout SEGUNDOS    limite por comando externo; 0 desativa (padrao: 3600)
  --winget-silencioso   adiciona --silent ao Winget
  --winget-source NOME  restringe o Winget a uma fonte especifica (ex: winget)
  --versao, -V          mostra a versao
  --ajuda, -h, /?       mostra esta ajuda
  --ignorar-trava       remove a trava de execucao de uma execucao anterior
  --agendar HH:MM       mostra o comando schtasks para executar diariamente
                        (nao cria a tarefa; nada e alterado no sistema)
  --agendar-criar HH:MM cria a tarefa diaria "Atualizacoes" com schtasks;
                        logs e relatorio ficam em %LOCALAPPDATA%\atualizacoes

As opcoes com valor aceitam --opcao=valor alem de --opcao valor.

Codigos de saida:
  0 = execucao sem falhas
  1 = uma ou mais etapas falharam ou a execucao foi cancelada
  2 = opcao de linha de comando invalida
  3 = outra execucao em andamento (trava ativa)
'@ | Write-Host
}

function Get-LogWriter {
    param([Parameter(Mandatory)][string]$Caminho)

    if (-not $script:Writers.ContainsKey($Caminho)) {
        $writer = [System.IO.StreamWriter]::new(
            $Caminho,
            $true,
            [System.Text.UTF8Encoding]::new($false))
        $writer.AutoFlush = $true
        $script:Writers[$Caminho] = $writer
    }

    return $script:Writers[$Caminho]
}

function Initialize-ConsoleSaida {
    # O wsl.exe desliga o processamento de saida do console enquanto le a senha
    # do sudo e nem sempre religa. Sem ENABLE_PROCESSED_OUTPUT o console ignora
    # o CR e cada linha passa a comecar na coluna anterior (efeito escada).
    if ($null -ne $script:ConsoleModo) { return }
    if ([Console]::IsOutputRedirected) { return }

    try {
        if (-not ('Atualizacoes.Console' -as [type])) {
            Add-Type -Namespace Atualizacoes -Name Console -MemberDefinition (
                '[DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr GetStdHandle(int nStdHandle);' +
                '[DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetConsoleMode(IntPtr h, out uint modo);' +
                '[DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleMode(IntPtr h, uint modo);')
        }
        $handle = [Atualizacoes.Console]::GetStdHandle(-11)
        $modo = [uint32]0
        if ([Atualizacoes.Console]::GetConsoleMode($handle, [ref]$modo)) {
            $script:ConsoleModo = $modo
        }
    }
    catch {
        # Sem console ou sem P/Invoke: as escritas seguem como antes.
    }
}

function Restore-ConsoleSaida {
    # Enquanto le a senha do sudo, o wsl.exe liga DISABLE_NEWLINE_AUTO_RETURN
    # (0x0008) no console e nem sempre desliga. Com a flag, o LF nao volta para
    # a coluna 0 e cada linha comeca onde a anterior terminou (efeito escada).
    # 0x0001 e 0x0002 = ENABLE_PROCESSED_OUTPUT e ENABLE_WRAP_AT_EOL_OUTPUT.
    if ($null -eq $script:ConsoleModo) { return }

    $alvo = (($script:ConsoleModo -bor 3) -band 0xFFFFFFF7)
    try {
        $handle = [Atualizacoes.Console]::GetStdHandle(-11)
        $atual = [uint32]0
        if (-not [Atualizacoes.Console]::GetConsoleMode($handle, [ref]$atual)) { return }
        if ($atual -ne $alvo) {
            [void][Atualizacoes.Console]::SetConsoleMode($handle, $alvo)
        }
    }
    catch {
        # Sem console: nada a repor.
    }
}

function Write-Console {
    param(
        [Parameter(Mandatory)][string]$Texto,
        [string]$Cor = ''
    )

    Restore-ConsoleSaida
    if ($Cor) { Write-Host $Texto -ForegroundColor $Cor }
    else { Write-Host $Texto }
}

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Mensagem,
        [ValidateSet('INFO', 'OK', 'AVISO', 'ERRO', 'ETAPA')][string]$Nivel = 'INFO',
        [string]$Arquivo = $script:LogGeral
    )

    $linha = '[{0}] {1,-5} {2}' -f (Get-Date -Format 's'), $Nivel, $Mensagem
    if ($Arquivo) {
        (Get-LogWriter -Caminho $Arquivo).WriteLine($linha)
    }

    $cor = switch ($Nivel) {
        'OK' { 'Green' }
        'AVISO' { 'Yellow' }
        'ERRO' { 'Red' }
        'ETAPA' { 'Cyan' }
        default { 'Gray' }
    }
    Write-Console -Texto $Mensagem -Cor $cor
}

function Write-Etapa {
    param([int]$Numero, [int]$Total, [string]$Titulo)
    Write-Log -Mensagem ('[{0}/{1}] {2}' -f $Numero, $Total, $Titulo) -Nivel ETAPA
}

function Get-AcaoAgendada {
    # O /tr e executado pelo cmd.exe a cada disparo da tarefa, entao cada aspa
    # interna precisa chegar como \" na linha de comando do schtasks.
    $aspa = '\"'
    $bat = Join-Path $PSScriptRoot 'atualizacoes.bat'
    $base = Join-Path $env:LOCALAPPDATA 'atualizacoes'
    $logs = Join-Path $base 'logs'
    $relatorio = Join-Path $base 'ultimo-relatorio.json'

    return ('{0}{1}{0} --sem-confirmacao --sem-pausa --log-dir {0}{2}{0}' +
        ' --manter-logs 30 --relatorio {0}{3}{0}') -f $aspa, $bat, $logs, $relatorio
}

function Show-Agendamento {
    param([Parameter(Mandatory)][string]$Horario)

    $nome = 'Atualizacoes'
    $acao = Get-AcaoAgendada
    $criar = 'schtasks /create /tn "{0}" /tr "{1}" /sc daily /st {2} /f' -f $nome, $acao, $Horario
    $base = Join-Path $env:LOCALAPPDATA 'atualizacoes'

    Write-Host ''
    Write-Host 'Agendamento diario (nada foi criado por este comando):' -ForegroundColor Cyan
    Write-Host ''
    Write-Host $criar
    Write-Host ''
    Write-Host 'Observacoes:'
    Write-Host ' - execute o comando acima em um Prompt de Comando como administrador;'
    Write-Host ' - acrescente /rl highest se o Winget ou o wsl --update pedirem elevacao;'
    Write-Host ' - a tarefa roda com --sem-confirmacao e --sem-pausa;'
    Write-Host (' - logs em {0}' -f (Join-Path $base 'logs'))
    Write-Host (' - relatorio em {0}' -f (Join-Path $base 'ultimo-relatorio.json'))
    Write-Host ' - os caminhos vao entre aspas, entao nomes com espaco funcionam;'
    Write-Host ' - para criar a tarefa direto do script, use --agendar-criar HH:MM;'
    Write-Host (' - remova depois com: schtasks /delete /tn "{0}" /f' -f $nome)
    Write-Host ''
}

function New-Agendamento {
    param([Parameter(Mandatory)][string]$Horario)

    $nome = 'Atualizacoes'
    $base = Join-Path $env:LOCALAPPDATA 'atualizacoes'
    $logs = Join-Path $base 'logs'
    $relatorio = Join-Path $base 'ultimo-relatorio.json'

    try {
        New-Item -ItemType Directory -Path $logs -Force | Out-Null
    }
    catch {
        Write-Host ('Nao foi possivel criar {0}: {1}' -f $logs, $_.Exception.Message)
        return 1
    }

    $acao = Get-AcaoAgendada
    Write-Host ('Criando a tarefa "{0}" para todos os dias as {1}...' -f $nome, $Horario)
    $resultado = Invoke-Native -Arquivo 'schtasks.exe' -Argumentos @(
        '/create', '/tn', $nome, '/tr', $acao,
        '/sc', 'daily', '/st', $Horario, '/f') -LimiteSeg 120

    if ($resultado.Codigo -ne 0) {
        Write-Host ''
        Write-Host ('Falha ao criar a tarefa (codigo {0}).' -f $resultado.Codigo) -ForegroundColor Red
        if ($resultado.SaidaErro) { Write-Host $resultado.SaidaErro.Trim() }
        Write-Host 'Abra o Prompt de Comando como administrador e tente de novo,'
        Write-Host 'ou use --agendar HH:MM para apenas ver o comando.'
        return 1
    }

    Write-Host ''
    Write-Host ('Tarefa "{0}" criada para todos os dias as {1}.' -f $nome, $Horario) -ForegroundColor Green
    Write-Host ('Logs: {0}' -f $logs)
    Write-Host ('Relatorio: {0}' -f $relatorio)
    Write-Host ('Remova com: schtasks /delete /tn "{0}" /f' -f $nome)
    return 0
}

function Get-LimiteSeg {
    param([int]$Desejado = 0)

    # --timeout 0 desativa tambem os limites internos de cada comando;
    # caso contrario vale o menor entre o limite do comando e o global.
    if (-not $script:Opt.ContainsKey('Timeout')) { return $Desejado }
    $limiteGlobal = [int]$script:Opt.Timeout
    if ($limiteGlobal -eq 0) { return 0 }
    if ($Desejado -le 0) { return $limiteGlobal }
    if ($Desejado -lt $limiteGlobal) { return $Desejado }
    return $limiteGlobal
}

function Read-LinhaDisponivel {
    param(
        [Parameter(Mandatory)][System.IO.StreamReader]$Leitor,
        [System.Threading.Tasks.Task]$Tarefa,
        [Parameter(Mandatory)][System.Text.StringBuilder]$Buffer,
        [string]$LogArquivo,
        [bool]$Silencioso,
        [int]$EsperaMs
    )

    if ($null -eq $Tarefa) { return $null }

    try {
        if (-not $Tarefa.Wait($EsperaMs)) { return $Tarefa }
        $linha = $Tarefa.Result
    }
    catch {
        return $null
    }

    if ($null -eq $linha) { return $null }

    # Alguns comandos do wsl.exe respondem em UTF-16LE.
    $linha = (($linha -replace "`0", '').TrimStart([char]0xFEFF))
    # O pseudo-terminal do sudo devolve varias atualizacoes da mesma linha
    # (progresso do APT) separadas por \r, alem de sequencias ANSI. Entregar
    # os \r ao console deixa o texto seguinte na coluna anterior e embaralha
    # o espacamento: so o ultimo trecho com texto e exibido, que e o estado
    # final da linha no terminal.
    $linha = $script:RegexAnsi.Replace($linha, '')
    if ($linha.IndexOf([char]13) -ge 0) {
        $trechos = $linha.Split([char]13)
        $linha = ''
        for ($i = $trechos.Count - 1; $i -ge 0; $i--) {
            if (-not [string]::IsNullOrWhiteSpace($trechos[$i])) {
                $linha = $trechos[$i].Trim()
                break
            }
        }
    }
    else {
        $linha = $linha.TrimEnd()
    }
    if ([string]::IsNullOrWhiteSpace($linha)) {
        return $Leitor.ReadLineAsync()
    }

    [void]$Buffer.AppendLine($linha)
    if (-not $Silencioso) { Write-Console -Texto $linha }
    if ($LogArquivo) { (Get-LogWriter -Caminho $LogArquivo).WriteLine($linha) }

    return $Leitor.ReadLineAsync()
}

function Invoke-Native {
    param(
        [Parameter(Mandatory)][string]$Arquivo,
        [string[]]$Argumentos = @(),
        [string]$LogArquivo = $script:LogGeral,
        [int]$LimiteSeg = -1,
        [switch]$Silencioso,
        [ValidateSet('utf8', 'unicode')][string]$Codificacao = 'utf8'
    )

    $resultado = [pscustomobject]@{
        Codigo     = 127
        SaidaTexto = ''
        SaidaErro  = ''
        Expirou    = $false
    }

    if ($LimiteSeg -lt 0) { $LimiteSeg = [int]$script:Opt.Timeout }

    $info = [System.Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Arquivo
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $encoder = if ($Codificacao -eq 'unicode') {
        [System.Text.Encoding]::Unicode
    }
    else {
        [System.Text.UTF8Encoding]::new($false)
    }
    $info.StandardOutputEncoding = $encoder
    $info.StandardErrorEncoding = $encoder
    # citação apenas quando necessario: alguns executaveis (wsl.exe) interpretam
    # a linha de comando bruta e nao removem aspas simples de argumentos curtos.
    $info.Arguments = ($Argumentos | ForEach-Object {
            $arg = [string]$_
            if ($arg -eq '') { '""' }
            elseif ($arg -notmatch '[\s"]') { $arg }
            else {
                $escapado = $arg -replace '(\\*)"', '$1$1\"'
                if ($escapado -match '\\$') { $escapado += '\' }
                '"' + $escapado + '"'
            }
        }) -join ' '

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $info

    try {
        [void]$proc.Start()
    }
    catch {
        Write-Log -Mensagem ('Nao foi possivel executar {0}: {1}' -f $Arquivo, $_.Exception.Message) -Nivel ERRO -Arquivo $LogArquivo
        return $resultado
    }

    $saida = [System.Text.StringBuilder]::new()
    $erros = [System.Text.StringBuilder]::new()
    $tarefaOut = $proc.StandardOutput.ReadLineAsync()
    $tarefaErr = $proc.StandardError.ReadLineAsync()
    $limite = if ($LimiteSeg -gt 0) { (Get-Date).AddSeconds($LimiteSeg) } else { [datetime]::MaxValue }

    try {
        while ($true) {
            $tarefaOut = Read-LinhaDisponivel -Leitor $proc.StandardOutput -Tarefa $tarefaOut `
                -Buffer $saida -LogArquivo $LogArquivo -Silencioso $Silencioso.IsPresent -EsperaMs 150
            $tarefaErr = Read-LinhaDisponivel -Leitor $proc.StandardError -Tarefa $tarefaErr `
                -Buffer $erros -LogArquivo $LogArquivo -Silencioso $Silencioso.IsPresent -EsperaMs 150

            if ($proc.HasExited -and $null -eq $tarefaOut -and $null -eq $tarefaErr) { break }

            if ((Get-Date) -ge $limite) {
                $resultado.Expirou = $true
                try { $proc.Kill($true) }
                catch {
                    try { $proc.Kill() } catch { }
                }
                Write-Log -Mensagem ('Tempo limite de {0}s excedido: {1}' -f $LimiteSeg, $Arquivo) -Nivel AVISO -Arquivo $LogArquivo
                break
            }

            if ($null -eq $tarefaOut -and $null -eq $tarefaErr) {
                Start-Sleep -Milliseconds 100
            }
        }

        $proc.WaitForExit()

        if ($resultado.Expirou) {
            $resultado.Codigo = 124
        }
        else {
            $resultado.Codigo = $proc.ExitCode
        }

        $resultado.SaidaTexto = $saida.ToString()
        $resultado.SaidaErro = $erros.ToString()
    }
    finally {
        $proc.Dispose()
    }

    return $resultado
}

function Resolve-Wsl {
    if ($script:WslDisponivel) { return $true }

    # $script:WslMotivo separa componente ausente (a etapa e ignorada) de erro
    # de configuracao (--distro inexistente), que conta como falha.
    $script:WslMotivo = ''

    if (-not (Get-Command 'wsl.exe' -ErrorAction SilentlyContinue)) {
        $script:WslMotivo = 'ausente'
        Write-Log -Mensagem 'WSL nao encontrado.' -Nivel AVISO
        return $false
    }

    $lista = Invoke-Native -Arquivo 'wsl.exe' -Argumentos @('-l', '-q') -Silencioso -LimiteSeg (Get-LimiteSeg 120) -Codificacao unicode
    $nomes = @()
    if ($lista.Codigo -eq 0) {
        $nomes = @(($lista.SaidaTexto -replace "`0", '') -split "`r?`n" |
            ForEach-Object { $_.Trim().TrimStart([char]0xFEFF) } |
            Where-Object { $_ -and $_ -notmatch '^NAME' })
    }

    if ($nomes.Count -eq 0) {
        $script:WslMotivo = 'sem-distro'
        Write-Log -Mensagem 'Nenhuma distribuicao WSL instalada.' -Nivel AVISO
        return $false
    }

    $padrao = ''
    $detalhada = Invoke-Native -Arquivo 'wsl.exe' -Argumentos @('-l', '-v') -Silencioso -LimiteSeg (Get-LimiteSeg 120) -Codificacao unicode
    if ($detalhada.Codigo -eq 0) {
        foreach ($linha in (($detalhada.SaidaTexto -replace "`0", '') -split "`r?`n")) {
            $texto = $linha.Trim().TrimStart([char]0xFEFF)
            if ($texto -match '^\*\s+(\S+)') {
                $padrao = $Matches[1]
                break
            }
        }
    }
    if (-not $padrao) { $padrao = $nomes[0] }

    if ($script:Opt.Distro) {
        $achada = $nomes | Where-Object { $_ -ieq $script:Opt.Distro } | Select-Object -First 1
        if (-not $achada) {
            $script:WslMotivo = 'distro-invalida'
            Write-Log -Mensagem ('Distribuicao "{0}" nao encontrada. Disponiveis: {1}' -f $script:Opt.Distro, ($nomes -join ', ')) -Nivel ERRO
            return $false
        }
        $script:Distro = $achada
    }
    else {
        $script:Distro = $padrao
    }

    # O log interno do wsl.sh e por execucao; nao deve crescer indefinidamente.
    [void](Invoke-Native -Arquivo 'wsl.exe' -Argumentos @(
            '-d', $script:Distro, '--', 'bash', '--noprofile', '--norc', '-c',
            ': > /tmp/atualizacao-wsl.log'
        ) -Silencioso -LimiteSeg (Get-LimiteSeg 60))

    $script:WslDisponivel = $true
    Write-Log -Mensagem ('WSL: usando a distribuicao "{0}".' -f $script:Distro)
    return $true
}

function Add-FalhaComponenteWsl {
    # WSL ausente ou sem distribuicao instalada e componente ausente: a etapa
    # e ignorada com aviso. Uma distribuicao pedida em --distro que nao existe
    # e erro de configuracao e conta como falha.
    if ($script:WslMotivo -eq 'distro-invalida') { $script:Falhas++ }
}

function Invoke-WslScript {
    param(
        [Parameter(Mandatory)][string]$Comando,
        [string[]]$Argumentos = @(),
        [int]$LimiteSeg = -1,
        [switch]$Silencioso,
        [switch]$ComPty
    )

    if (-not (Resolve-Wsl)) { return $null }

    $scriptWin = Join-Path $PSScriptRoot 'scripts/wsl.sh'
    if (-not (Test-Path -LiteralPath $scriptWin)) {
        Write-Log -Mensagem ('Arquivo auxiliar nao encontrado: {0}' -f $scriptWin) -Nivel ERRO
        return $null
    }

    if ($scriptWin -notmatch '^[A-Za-z]:\\') {
        Write-Log -Mensagem ('O projeto precisa estar em uma unidade local do Windows (C:, D:...): {0}' -f $scriptWin) -Nivel ERRO
        return $null
    }

    # Converte C:\pasta\wsl.sh em /mnt/c/pasta/wsl.sh (sem depender de wslpath).
    $linuxPath = '/mnt/' + $scriptWin.Substring(0, 1).ToLowerInvariant() + ($scriptWin.Substring(2) -replace '\\', '/')

    $seguro = $linuxPath.Replace("'", "'\''")
    $sufixo = ''
    if ($Argumentos.Count -gt 0) {
        $sufixo = ' ' + (($Argumentos | ForEach-Object { $_.Replace("'", "'\''") }) -join ' ')
    }

    $execucao = "bash --noprofile --norc /tmp/atualizacoes-wsl.sh $Comando$sufixo"
    if ($ComPty) {
        # 'script' cria um pseudo-terminal: necessario para o sudo pedir a senha
        # mesmo com a saida do wsl.exe redirecionada.
        $execucao = 'script -qec ' + "'" + $execucao.Replace("'", "'\''") + "' /dev/null"
    }

    $comandoBash = "tr -d '\r' < '$seguro' > /tmp/atualizacoes-wsl.sh && exec $execucao"
    $argsWsl = @('-d', $script:Distro, '--', 'bash', '--noprofile', '--norc', '-c', $comandoBash)

    $resultado = Invoke-Native -Arquivo 'wsl.exe' -Argumentos $argsWsl -LogArquivo $script:LogWsl -LimiteSeg $LimiteSeg -Silencioso:$Silencioso

    if ($null -ne $resultado -and $resultado.Expirou) {
        Write-Log -Mensagem ('Encerrando a distribuicao {0} para interromper o comando...' -f $script:Distro) -Nivel AVISO
        [void](Invoke-Native -Arquivo 'wsl.exe' -Argumentos @('--terminate', $script:Distro) `
                -LogArquivo $script:LogWsl -LimiteSeg (Get-LimiteSeg 120) -Codificacao unicode)
    }

    # Qualquer comando no WSL religa a distribuicao.
    if ($null -ne $resultado) { $script:WslEncerrado = $false }

    return $resultado
}

function Test-PodePerguntar {
    try {
        # Sem entrada e saida ligadas ao console, o prompt do sudo nao
        # apareceria para o usuario.
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return $false }
        return [Environment]::UserInteractive
    }
    catch {
        return $false
    }
}

function Find-PythonWindows {
    $candidatos = @(
        [pscustomobject]@{ Exe = 'py.exe'; Prefixo = @('-3') },
        [pscustomobject]@{ Exe = 'python.exe'; Prefixo = @() },
        [pscustomobject]@{ Exe = 'python3.exe'; Prefixo = @() }
    )

    foreach ($candidato in $candidatos) {
        if (-not (Get-Command $candidato.Exe -ErrorAction SilentlyContinue)) { continue }
        $teste = Invoke-Native -Arquivo $candidato.Exe `
            -Argumentos ($candidato.Prefixo + @('-c', 'import sys')) `
            -Silencioso -LimiteSeg (Get-LimiteSeg 60)
        if ($teste.Codigo -eq 0) { return $candidato }
    }

    return $null
}

function Invoke-Python {
    param(
        [string[]]$Argumentos = @(),
        [string]$LogArquivo = $script:LogPython,
        [switch]$Silencioso,
        # Padrao: herda --timeout (o limite global tambem vale para o pip).
        [int]$LimiteSeg = -1
    )

    return Invoke-Native -Arquivo $script:PyExe `
        -Argumentos ($script:PyPrefixo + $Argumentos) `
        -LogArquivo $LogArquivo -Silencioso:$Silencioso -LimiteSeg $LimiteSeg
}

function Invoke-EtapaWinget {
    param([int]$Numero, [int]$Total)

    if ($script:Opt.Listar) {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Consultando atualizacoes do Winget...'
    }
    else {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Atualizando aplicativos com Winget...'
    }

    if (-not (Get-Command 'winget.exe' -ErrorAction SilentlyContinue)) {
        Write-Log -Mensagem 'Winget nao encontrado; etapa ignorada. Instale o App Installer.' -Nivel AVISO
        return
    }

    [void](Invoke-Native -Arquivo 'winget.exe' -Argumentos @('--version') -LogArquivo $script:LogWinget -LimiteSeg (Get-LimiteSeg 120))

    $desconhecido = @()
    $ajuda = Invoke-Native -Arquivo 'winget.exe' -Argumentos @('upgrade', '--help') -Silencioso -LimiteSeg (Get-LimiteSeg 120)
    if ($ajuda.SaidaTexto -match '--include-unknown') { $desconhecido = @('--include-unknown') }

    if ($script:Opt.Listar) {
        Write-Log -Mensagem 'Modo lista: mostrando atualizacoes disponiveis...'
        $argsLista = @('upgrade') + $desconhecido
        if ($script:Opt.WingetSource) { $argsLista += @('--source', $script:Opt.WingetSource) }
        $r = Invoke-Native -Arquivo 'winget.exe' -Argumentos $argsLista -LogArquivo $script:LogWinget
        if ($r.Codigo -ne 0) {
            Write-Log -Mensagem ('AVISO: listagem do Winget retornou codigo {0}.' -f $r.Codigo) -Nivel AVISO
            $script:Falhas++
        }
        else {
            Write-Log -Mensagem 'Listagem do Winget concluida.' -Nivel OK
        }
        return
    }

    $argumentos = @('upgrade', '--all') + $desconhecido + @(
        '--accept-source-agreements',
        '--accept-package-agreements',
        '--disable-interactivity'
    )
    if ($script:Opt.WingetSilencioso) { $argumentos += '--silent' }
    if ($script:Opt.WingetSource) { $argumentos += @('--source', $script:Opt.WingetSource) }

    $r = Invoke-Native -Arquivo 'winget.exe' -Argumentos $argumentos -LogArquivo $script:LogWinget

    # 0x8A150014 e 0x8A15002B significam "nada aplicavel", nao falha real.
    $benignos = @(0, -1978335212, -1978335189)
    if ($benignos -contains $r.Codigo) {
        Write-Log -Mensagem ('Winget concluido (codigo {0}).' -f $r.Codigo) -Nivel OK
    }
    else {
        Write-Log -Mensagem ('AVISO: Winget retornou codigo {0}. Consulte {1}' -f $r.Codigo, $script:LogWinget) -Nivel AVISO
        $script:Falhas++
    }
}

function Get-WslVersao {
    # Serve para saber se o --update realmente trocou a versao do WSL.
    $r = Invoke-Native -Arquivo 'wsl.exe' -Argumentos @('--version') -Silencioso `
        -LimiteSeg (Get-LimiteSeg 120) -Codificacao unicode
    if ($null -eq $r -or $r.Codigo -ne 0) { return '' }
    return (($r.SaidaTexto -replace "`0", '').Trim())
}

function Invoke-EtapaWsl {
    param([int]$Numero, [int]$Total)

    if ($script:Opt.Listar) {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Consultando o WSL...'
    }
    else {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Atualizando o WSL...'
    }

    if (-not (Resolve-Wsl)) {
        Add-FalhaComponenteWsl
        return
    }

    if ($script:Opt.Listar) {
        [void](Invoke-Native -Arquivo 'wsl.exe' -Argumentos @('--version') -LogArquivo $script:LogWsl -LimiteSeg (Get-LimiteSeg 120) -Codificacao unicode)
        Write-Log -Mensagem 'Modo lista: wsl --shutdown nao sera executado.'
        return
    }

    $versaoAntes = Get-WslVersao
    $atualizacao = Invoke-Native -Arquivo 'wsl.exe' -Argumentos @('--update') -LogArquivo $script:LogWsl -LimiteSeg $script:Opt.Timeout -Codificacao unicode
    $versaoDepois = Get-WslVersao

    # O --shutdown so faz falta quando o --update troca a versao: e isso que
    # coloca a nova versao em uso. Sem troca (ou com o update falhando), o
    # encerramento so interromperia as distribuicoes que o usuario esteja usando.
    $trocouVersao = $atualizacao.Codigo -eq 0 -and $versaoAntes -and $versaoDepois -and $versaoAntes -ne $versaoDepois
    if ($atualizacao.Codigo -ne 0) {
        Write-Log -Mensagem ('AVISO: wsl --update retornou codigo {0}. Consulte {1}' -f $atualizacao.Codigo, $script:LogWsl) -Nivel AVISO
        $script:Falhas++
    }
    elseif ($trocouVersao) {
        Write-Log -Mensagem 'WSL atualizado.' -Nivel OK
    }
    else {
        Write-Log -Mensagem 'WSL ja estava na versao mais recente.' -Nivel OK
    }

    # O status de reinicializacao e coletado antes do --shutdown; depois dele a
    # distribuicao nao deve ser religada apenas para essa consulta.
    Update-WslRebootPendente

    if (-not $trocouVersao) {
        Write-Log -Mensagem 'WSL sem troca de versao; --shutdown nao e necessario.'
        return
    }

    $parada = Invoke-Native -Arquivo 'wsl.exe' -Argumentos @('--shutdown') -LogArquivo $script:LogWsl -LimiteSeg (Get-LimiteSeg 300)
    if ($parada.Codigo -ne 0) {
        Write-Log -Mensagem 'AVISO: falha ao encerrar as instancias do WSL.' -Nivel AVISO
        $script:Falhas++
    }
    else {
        $script:WslEncerrado = $true
        Write-Log -Mensagem 'WSL atualizado para a nova versao: instancias encerradas.' -Nivel OK
    }
}

function Invoke-EtapaLinux {
    param([int]$Numero, [int]$Total)

    if ($script:Opt.Listar) {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Simulando a atualizacao dos pacotes Linux...'
    }
    else {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Atualizando pacotes Linux...'
    }

    if (-not (Resolve-Wsl)) {
        Add-FalhaComponenteWsl
        return
    }

    if ($script:Opt.Listar) {
        $r = Invoke-WslScript -Comando 'info-apt' -LimiteSeg $script:Opt.Timeout
        if ($null -eq $r -or $r.Codigo -ne 0) {
            Write-Log -Mensagem 'AVISO: nao foi possivel simular os pacotes Linux.' -Nivel AVISO
            $script:Falhas++
        }
        else {
            Write-Log -Mensagem 'Simulacao dos pacotes Linux concluida.' -Nivel OK
        }
        return
    }

    $argumentos = @()
    if (-not $script:Opt.Autoremove) { $argumentos += '--sem-autoremove' }

    # O APT roda em uma unica sessao (e com pseudo-terminal em execucao
    # interativa), para que o sudo peca a senha apenas uma vez.
    $comPty = Test-PodePerguntar
    if (-not $comPty) {
        Write-Log -Mensagem 'Sem terminal interativo: o sudo nao podera pedir a senha.' -Nivel AVISO
    }

    $r = Invoke-WslScript -Comando 'apt-tudo' -Argumentos $argumentos `
        -LimiteSeg $script:Opt.Timeout -ComPty:$comPty

    if ($null -eq $r) {
        $script:Falhas++
        return
    }

    if ($r.Expirou -or $r.Codigo -eq 124) {
        Write-Log -Mensagem ('AVISO: a etapa APT excedeu {0}s e foi interrompida.' -f $script:Opt.Timeout) -Nivel AVISO
        $script:Falhas++
        return
    }

    if ($r.Codigo -eq 9) {
        Write-Log -Mensagem 'AVISO: o sudo nao esta disponivel; nenhum pacote foi alterado.' -Nivel AVISO
        Write-Log -Mensagem 'Execute o script manualmente ou configure NOPASSWD no sudoers.' -Nivel AVISO
        $script:Falhas++
        return
    }

    $partes = @(
        [pscustomobject]@{ Bit = 1; Nome = 'apt-get update' },
        [pscustomobject]@{ Bit = 2; Nome = 'apt-get full-upgrade' },
        [pscustomobject]@{ Bit = 4; Nome = 'apt-get autoremove' },
        [pscustomobject]@{ Bit = 8; Nome = 'reparo do dpkg' }
    )
    $falhou = $false
    foreach ($parte in $partes) {
        if (($r.Codigo -band $parte.Bit) -ne 0) {
            Write-Log -Mensagem ('AVISO: {0} falhou. Consulte {1}' -f $parte.Nome, $script:LogWsl) -Nivel AVISO
            $script:Falhas++
            $falhou = $true
        }
    }

    if (-not $falhou -and $r.Codigo -eq 0) {
        Write-Log -Mensagem 'Etapa APT concluida.' -Nivel OK
    }
    elseif (-not $falhou) {
        Write-Log -Mensagem ('AVISO: a etapa APT retornou o codigo {0}. Consulte {1}' -f $r.Codigo, $script:LogWsl) -Nivel AVISO
        $script:Falhas++
    }

    # A distribuicao esta em execucao: aproveita para atualizar o cache de
    # reinicializacao pendente sem um novo start.
    Update-WslRebootPendente
}

function Invoke-PythonWindows {
    $py = Find-PythonWindows
    if ($null -eq $py) {
        Write-Log -Mensagem 'Python 3 nao encontrado no Windows; etapa ignorada. Verifique py -3 ou o PATH.' -Nivel AVISO
        return
    }

    $script:PyExe = $py.Exe
    $script:PyPrefixo = $py.Prefixo
    [void](Invoke-Python -Argumentos @('--version') -LimiteSeg (Get-LimiteSeg 120))

    $pip = Invoke-Python -Argumentos @('-m', 'pip', '--version') -Silencioso

    # O modo lista nao altera o sistema: nada de ensurepip ou pip install.
    if ($script:Opt.Listar) {
        if ($pip.Codigo -ne 0) {
            Write-Log -Mensagem 'pip indisponivel no Windows (nenhuma alteracao feita).' -Nivel AVISO
            return
        }
        Write-Host 'Pip e pacotes desatualizados no Windows:'
        [void](Invoke-Python -Argumentos @('-m', 'pip', 'list', '--user', '--outdated', '--disable-pip-version-check'))
        return
    }

    if ($pip.Codigo -ne 0) {
        Write-Log -Mensagem 'pip indisponivel; tentando ensurepip...' -Nivel AVISO
        [void](Invoke-Python -Argumentos @('-m', 'ensurepip', '--upgrade'))
        $pip = Invoke-Python -Argumentos @('-m', 'pip', '--version') -Silencioso
    }
    if ($pip.Codigo -ne 0) {
        Write-Log -Mensagem 'Nao foi possivel disponibilizar o pip no Windows.' -Nivel AVISO
        $script:Falhas++
        return
    }

    if ($script:Opt.AtualizarPip) {
        $r = Invoke-Python -Argumentos @('-m', 'pip', 'install', '--user', '--upgrade', 'pip', '--disable-pip-version-check')
        if ($r.Codigo -ne 0) {
            Write-Log -Mensagem 'pip --user falhou; tentando instalacao padrao...' -Nivel AVISO
            $r = Invoke-Python -Argumentos @('-m', 'pip', 'install', '--upgrade', 'pip', '--disable-pip-version-check')
        }
        if ($r.Codigo -ne 0) {
            Write-Log -Mensagem ('AVISO: falha ao atualizar o pip no Windows. Consulte {0}' -f $script:LogPython) -Nivel AVISO
            $script:Falhas++
        }
        else {
            Write-Log -Mensagem 'pip do Windows atualizado.' -Nivel OK
        }
    }
    else {
        Write-Log -Mensagem 'Atualizacao do pip ignorada (--sem-pip).'
    }

    if (-not $script:Opt.PacotesPython) {
        Write-Log -Mensagem 'Pacotes Python do usuario ignorados (--sem-pacotes).'
        return
    }

    $lista = Invoke-Python -Argumentos @(
        '-m', 'pip', 'list', '--user', '--outdated', '--format=json', '--disable-pip-version-check'
    ) -Silencioso
    if ($lista.Codigo -ne 0) {
        Write-Log -Mensagem ('AVISO: nao foi possivel listar os pacotes Python. Consulte {0}' -f $script:LogPython) -Nivel AVISO
        $script:Falhas++
        return
    }

    $texto = $lista.SaidaTexto.Trim()
    $pacotes = @()
    if ($texto) {
        try {
            $pacotes = @($texto | ConvertFrom-Json)
        }
        catch {
            Write-Log -Mensagem 'AVISO: resposta invalida ao listar os pacotes Python.' -Nivel AVISO
            $script:Falhas++
            return
        }
    }

    if ($pacotes.Count -eq 0) {
        Write-Log -Mensagem 'Nenhum pacote Python desatualizado no Windows.' -Nivel OK
        return
    }

    foreach ($pacote in $pacotes) {
        $nome = [string]$pacote.name
        if ([string]::IsNullOrWhiteSpace($nome)) { continue }
        Write-Log -Mensagem ('Atualizando pacote Windows: {0}' -f $nome)
        $atualizado = Invoke-Python -Argumentos @(
            '-m', 'pip', 'install', '--user', '--upgrade', $nome, '--disable-pip-version-check'
        )
        if ($atualizado.Codigo -ne 0) {
            Write-Log -Mensagem ('AVISO: falha ao atualizar {0}.' -f $nome) -Nivel AVISO
            $script:Falhas++
        }
    }
}

function Invoke-PythonWsl {
    if (-not (Resolve-Wsl)) {
        Write-Log -Mensagem 'Etapa Python no WSL ignorada: WSL indisponivel.'
        return
    }

    if ($script:Opt.Listar) {
        $r = Invoke-WslScript -Comando 'info-python' -LimiteSeg $script:Opt.Timeout
        if ($null -eq $r -or $r.Codigo -ne 0) {
            Write-Log -Mensagem 'AVISO: nao foi possivel consultar o Python no WSL.' -Nivel AVISO
            $script:Falhas++
        }
        else {
            Write-Log -Mensagem 'Consulta do Python no WSL concluida.' -Nivel OK
        }
        return
    }

    $argumentos = @()
    if (-not $script:Opt.AtualizarPip) { $argumentos += '--sem-pip' }

    # Em terminal interativo, usa pseudo-terminal para permitir que o sudo
    # peca a senha caso precise instalar python3-pip/python3-venv.
    $comPty = Test-PodePerguntar
    $r = Invoke-WslScript -Comando 'python-prepare' -Argumentos $argumentos `
        -LimiteSeg $script:Opt.Timeout -ComPty:$comPty
    if ($null -eq $r) {
        $script:Falhas++
        return
    }
    if ($r.Codigo -ne 0) {
        Write-Log -Mensagem ('AVISO: falha ao preparar o pip no WSL (codigo {0}). Consulte {1}' -f $r.Codigo, $script:LogWsl) -Nivel AVISO
        $script:Falhas++
        return
    }
    Write-Log -Mensagem 'Python e pip do WSL verificados.' -Nivel OK

    if (-not $script:Opt.PacotesPython) {
        Write-Log -Mensagem 'Pacotes Python do usuario ignorados (--sem-pacotes).'
        return
    }

    $r = Invoke-WslScript -Comando 'python-pacotes' -LimiteSeg $script:Opt.Timeout
    if ($null -eq $r -or $r.Codigo -ne 0) {
        $codigo = if ($null -eq $r) { 'desconhecido' } else { $r.Codigo }
        Write-Log -Mensagem ('AVISO: falha em pacotes Python do WSL (codigo {0}). Consulte {1}' -f $codigo, $script:LogWsl) -Nivel AVISO
        $script:Falhas++
    }
    else {
        Write-Log -Mensagem 'Pacotes Python do WSL verificados.' -Nivel OK
    }
}

function Invoke-EtapaPython {
    param([int]$Numero, [int]$Total)

    if ($script:Opt.Listar) {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Consultando Python no Windows e no WSL...'
    }
    else {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Atualizando pip e pacotes Python...'
    }

    if ($script:Opt.PythonWindows) { Invoke-PythonWindows }
    if ($script:Opt.PythonWsl) { Invoke-PythonWsl }
}

function Find-NpmWindows {
    foreach ($exe in @('npm.cmd', 'npm.exe', 'npm')) {
        if (Get-Command $exe -ErrorAction SilentlyContinue) { return $exe }
    }
    return ''
}

function Invoke-Npm {
    # npm no Windows e um .cmd: so roda pela linha de comando do cmd.exe.
    param(
        [string[]]$Argumentos = @(),
        [switch]$Silencioso,
        [int]$LimiteSeg = -1
    )

    return Invoke-Native -Arquivo 'cmd.exe' -Argumentos (@('/c', 'npm') + $Argumentos) `
        -LogArquivo $script:LogNpm -Silencioso:$Silencioso -LimiteSeg $LimiteSeg
}

function Get-NpmDesatualizados {
    # Devolve uma tabela (e nao a lista direto) para nao confundir "sem
    # pacotes" com "saida invalida": uma lista vazia vira $null ao sair da
    # funcao.
    param([Parameter(Mandatory)]$Resultado)

    $lista = @{ Ok = $true; Nomes = @() }
    $texto = ([string]$Resultado.SaidaTexto).Trim()
    if (-not $texto) { return $lista }

    try {
        $obj = $texto | ConvertFrom-Json
    }
    catch {
        return @{ Ok = $false; Nomes = @() }
    }
    if ($null -eq $obj) { return $lista }

    $lista.Nomes = @($obj.PSObject.Properties | ForEach-Object { $_.Name } | Where-Object { $_ })
    return $lista
}

function Invoke-NpmWindows {
    if (-not (Find-NpmWindows)) {
        Write-Log -Mensagem 'npm nao encontrado no Windows; etapa ignorada. Verifique o PATH.' -Nivel AVISO
        return
    }

    [void](Invoke-Npm -Argumentos @('--version') -LimiteSeg (Get-LimiteSeg 120))

    if ($script:Opt.Listar) {
        [void](Invoke-Npm -Argumentos @('outdated', '-g', '--depth=0') -LimiteSeg $script:Opt.Timeout)
        return
    }

    # npm outdated termina com 1 quando ha pacotes desatualizados.
    $r = Invoke-Npm -Argumentos @('outdated', '-g', '--json') -Silencioso -LimiteSeg $script:Opt.Timeout
    if ($null -eq $r -or ($r.Codigo -ne 0 -and $r.Codigo -ne 1)) {
        Write-Log -Mensagem ('AVISO: nao foi possivel listar os pacotes npm do Windows. Consulte {0}' -f $script:LogNpm) -Nivel AVISO
        $script:Falhas++
        return
    }

    $lista = Get-NpmDesatualizados -Resultado $r
    if (-not $lista.Ok) {
        Write-Log -Mensagem 'AVISO: resposta invalida ao listar os pacotes npm do Windows.' -Nivel AVISO
        $script:Falhas++
        return
    }

    $pacotes = @($lista.Nomes)
    if ($pacotes.Count -eq 0) {
        Write-Log -Mensagem 'Nenhum pacote npm global desatualizado no Windows.' -Nivel OK
        return
    }

    foreach ($pacote in $pacotes) {
        Write-Log -Mensagem ('Atualizando pacote npm do Windows: {0}' -f $pacote)
        $atualizado = Invoke-Npm -Argumentos @('install', '-g', ('{0}@latest' -f $pacote)) -LimiteSeg $script:Opt.Timeout
        if ($null -eq $atualizado -or $atualizado.Codigo -ne 0) {
            Write-Log -Mensagem ('AVISO: falha ao atualizar {0}. Consulte {1}' -f $pacote, $script:LogNpm) -Nivel AVISO
            $script:Falhas++
        }
    }
}

function Invoke-NpmWsl {
    if (-not (Resolve-Wsl)) {
        Write-Log -Mensagem 'Etapa npm no WSL ignorada: WSL indisponivel.' -Nivel AVISO
        return
    }

    if ($script:Opt.Listar) {
        $r = Invoke-WslScript -Comando 'info-npm' -LimiteSeg $script:Opt.Timeout
        if ($null -eq $r -or $r.Codigo -ne 0) {
            Write-Log -Mensagem 'AVISO: nao foi possivel consultar o npm no WSL.' -Nivel AVISO
            $script:Falhas++
        }
        return
    }

    $r = Invoke-WslScript -Comando 'npm-tudo' -LimiteSeg $script:Opt.Timeout
    if ($null -eq $r) {
        $script:Falhas++
        return
    }

    # 11 = npm ausente na distribuicao: componente ausente, nao falha.
    if ($r.Codigo -eq 11) {
        Write-Log -Mensagem 'npm nao encontrado no WSL; etapa ignorada.' -Nivel AVISO
        return
    }
    if ($r.Codigo -ne 0) {
        Write-Log -Mensagem ('AVISO: falha nos pacotes npm do WSL (codigo {0}). Consulte {1}' -f $r.Codigo, $script:LogWsl) -Nivel AVISO
        $script:Falhas++
        return
    }

    Write-Log -Mensagem 'Pacotes npm do WSL verificados.' -Nivel OK
}

function Invoke-EtapaNpm {
    param([int]$Numero, [int]$Total)

    if ($script:Opt.Listar) {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Consultando os pacotes npm do Windows e do WSL...'
    }
    else {
        Write-Etapa -Numero $Numero -Total $Total -Titulo 'Atualizando pacotes npm globais...'
    }

    if ($script:Opt.NpmWindows) { Invoke-NpmWindows }
    if ($script:Opt.NpmWsl) { Invoke-NpmWsl }
}

function Update-WslRebootPendente {
    if (-not $script:WslDisponivel) { return }

    $r = Invoke-WslScript -Comando 'reboot-status' -LimiteSeg (Get-LimiteSeg 120) -Silencioso
    if ($null -ne $r -and $r.Codigo -eq 0) {
        $script:WslRebootPendente = [bool]($r.SaidaTexto -match 'reboot-required')
    }
}

function Get-RebootPendente {
    $pendencias = @()

    $chaves = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    )
    foreach ($chave in $chaves) {
        if (Test-Path -LiteralPath $chave) {
            $pendencias += 'Windows (CBS/Windows Update)'
            break
        }
    }

    $sessao = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' `
        -Name 'PendingFileRenameOperations' -ErrorAction SilentlyContinue
    if ($null -ne $sessao) { $pendencias += 'Windows (arquivos pendentes)' }

    if ($script:WslDisponivel) {
        # Com a distribuicao encerrada, usa o status coletado antes do
        # --shutdown em vez de religar o WSL so para esta verificacao.
        if ($null -eq $script:WslRebootPendente -and -not $script:WslEncerrado) {
            Update-WslRebootPendente
        }
        if ($script:WslRebootPendente -eq $true) {
            $pendencias += 'WSL/Linux'
        }
    }

    return $pendencias
}

function Save-Relatorio {
    param(
        [int]$Codigo,
        [string]$Erro = ''
    )

    if (-not $script:Opt.ContainsKey('Relatorio') -or -not $script:Opt.Relatorio) { return }

    try {
        $inicio = if ($null -ne $script:InicioExecucao) { $script:InicioExecucao.ToString('s') } else { '' }
        $duracao = if ($null -ne $script:InicioExecucao) {
            [math]::Round(((Get-Date) - $script:InicioExecucao).TotalSeconds, 1)
        }
        else { 0 }

        $relatorio = [ordered]@{
            versao              = $script:Versao
            inicio              = $inicio
            fim                 = (Get-Date).ToString('s')
            duracao_seg         = $duracao
            codigo              = $Codigo
            falhas              = $script:Falhas
            cancelado           = $script:Cancelado
            listar              = [bool]$script:Opt.Listar
            erro                = $Erro
            etapas              = @($script:Opt.Somente)
            etapas_selecionadas = @($script:Opt.SomenteDeclarado)
            etapas_resultado    = @($script:EtapasResultado)
            reboot_pendente     = @($script:Pendencias)
            log_dir             = $script:RunDir
        }

        $destino = [System.IO.Path]::GetFullPath($script:Opt.Relatorio)
        $dirRel = Split-Path -Parent $destino
        if ($dirRel -and -not (Test-Path -LiteralPath $dirRel)) {
            New-Item -ItemType Directory -Path $dirRel -Force | Out-Null
        }

        # Sem BOM: consumidores como jq e json.load recusam o prefixo UTF-8 BOM.
        $json = $relatorio | ConvertTo-Json -Depth 4
        [System.IO.File]::WriteAllText($destino, $json, [System.Text.UTF8Encoding]::new($false))
        Write-Log -Mensagem ('Relatorio JSON gravado em: {0}' -f $destino)
    }
    catch {
        Write-Log -Mensagem ('AVISO: nao foi possivel gravar o relatorio JSON: {0}' -f $_.Exception.Message) -Nivel AVISO
    }
}

# ==========================================
# Argumentos
# ==========================================

$opt = @{
    Listar           = $false
    Pausa            = $true
    Confirmar        = $true
    PacotesPython    = $true
    AtualizarPip     = $true
    PythonWindows    = $true
    PythonWsl        = $true
    NpmWindows       = $true
    NpmWsl           = $true
    Autoremove       = $true
    WingetSilencioso = $false
    WingetSource     = ''
    IgnorarTrava     = $false
    Distro           = ''
    Somente          = @()
    LogDir           = ''
    ManterLogs       = 0
    Relatorio        = ''
    SomenteDeclarado = @()
    Timeout          = 3600
}
$etapasValidas = @('winget', 'wsl', 'linux', 'python', 'npm')
$etapasAceitas = $etapasValidas + @('python-windows', 'python-wsl', 'npm-windows', 'npm-wsl')
$selecionadas = New-Object System.Collections.Generic.List[string]
# Nomes exatamente como digitados em --somente (python-windows/python-wsl
# chegam ao relatorio sem serem reduzidos a "python").
$declaradas = New-Object System.Collections.Generic.List[string]

$i = 0
$especificouPython = $false
$especificouNpm = $false
while ($i -lt $args.Count) {
    $atual = [string]$args[$i]
    $valorInline = $null
    $consumiuValor = $false

    # Aceita tanto --opcao valor quanto --opcao=valor.
    if ($atual -match '^(--[^=]+)=(.*)$') {
        $atual = $Matches[1]
        $valorInline = $Matches[2]
    }

    switch ($atual.ToLowerInvariant()) {
        '--ajuda' { Show-Ajuda; exit 0 }
        '-h' { Show-Ajuda; exit 0 }
        '/?' { Show-Ajuda; exit 0 }
        '--help' { Show-Ajuda; exit 0 }
        '--versao' { Write-Host ('atualizacoes {0}' -f $script:Versao); exit 0 }
        '-v' { Write-Host ('atualizacoes {0}' -f $script:Versao); exit 0 }
        '--listar' { $opt.Listar = $true }
        '--dry-run' { $opt.Listar = $true }
        '-n' { $opt.Listar = $true }
        '--sem-pausa' { $opt.Pausa = $false }
        '--sem-confirmacao' { $opt.Confirmar = $false }
        '-y' { $opt.Confirmar = $false }
        '--sem-pacotes' { $opt.PacotesPython = $false }
        '--sem-pip' { $opt.AtualizarPip = $false }
        '--sem-autoremove' { $opt.Autoremove = $false }
        '--winget-silencioso' { $opt.WingetSilencioso = $true }
        '--winget-source' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --winget-source.'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            $opt.WingetSource = $valor
        }
        '--manter-logs' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --manter-logs.'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            $qtd = 0
            if (-not [int]::TryParse($valor, [ref]$qtd) -or $qtd -lt 0) {
                Write-Host ('Valor invalido para --manter-logs: {0}' -f $valor)
                exit 2
            }
            $opt.ManterLogs = $qtd
        }
        '--relatorio' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --relatorio.'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            $opt.Relatorio = $valor
        }
        '--ignorar-trava' { $opt.IgnorarTrava = $true }
        '--agendar' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --agendar (HH:MM).'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            if ($valor -notmatch '^([01]?\d|2[0-3]):[0-5]\d$') {
                Write-Host ('Horario invalido para --agendar: {0}. Use HH:MM (24h).' -f $valor)
                exit 2
            }
            Show-Agendamento -Horario $valor
            exit 0
        }
        '--agendar-criar' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --agendar-criar (HH:MM).'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            if ($valor -notmatch '^([01]?\d|2[0-3]):[0-5]\d$') {
                Write-Host ('Horario invalido para --agendar-criar: {0}. Use HH:MM (24h).' -f $valor)
                exit 2
            }
            exit (New-Agendamento -Horario $valor)
        }
        '--distro' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --distro.'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            $opt.Distro = $valor
        }
        '--log-dir' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --log-dir.'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            $opt.LogDir = $valor
        }
        '--timeout' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --timeout.'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            $segundos = 0
            if (-not [int]::TryParse($valor, [ref]$segundos) -or $segundos -lt 0) {
                Write-Host ('Valor invalido para --timeout: {0}' -f $valor)
                exit 2
            }
            $opt.Timeout = $segundos
        }
        '--somente' {
            $valor = $valorInline
            if ($null -eq $valor) {
                if ($i + 1 -ge $args.Count) {
                    Write-Host 'Falta o valor de --somente.'
                    exit 2
                }
                $i++
                $valor = [string]$args[$i]
            }
            $consumiuValor = $true
            foreach ($item in ($valor -split ',')) {
                $nome = $item.Trim().ToLowerInvariant()
                if (-not $etapasAceitas.Contains($nome)) {
                    Write-Host ('Etapa invalida: {0}. Use: {1}' -f $nome, ($etapasAceitas -join ', '))
                    exit 2
                }
                if (-not $declaradas.Contains($nome)) { $declaradas.Add($nome) }
                if ($nome -eq 'python-windows' -or $nome -eq 'python-wsl') {
                    # O primeiro alias desliga os dois lados; o alias pedido religa o seu.
                    if (-not $especificouPython) {
                        $opt.PythonWindows = $false
                        $opt.PythonWsl = $false
                        $especificouPython = $true
                    }
                    if ($nome -eq 'python-windows') { $opt.PythonWindows = $true }
                    else { $opt.PythonWsl = $true }
                }
                elseif ($nome -eq 'npm-windows' -or $nome -eq 'npm-wsl') {
                    if (-not $especificouNpm) {
                        $opt.NpmWindows = $false
                        $opt.NpmWsl = $false
                        $especificouNpm = $true
                    }
                    if ($nome -eq 'npm-windows') { $opt.NpmWindows = $true }
                    else { $opt.NpmWsl = $true }
                }
                $canonico = switch -Wildcard ($nome) {
                    'python-*' { 'python' }
                    'npm-*' { 'npm' }
                    default { $nome }
                }
                if (-not $selecionadas.Contains($canonico)) { $selecionadas.Add($canonico) }
            }
        }
        default {
            Write-Host ('Opcao desconhecida: {0}' -f $atual)
            Write-Host 'Use --ajuda para ver as opcoes disponiveis.'
            exit 2
        }
    }

    if ($null -ne $valorInline -and -not $consumiuValor) {
        Write-Host ('Opcao nao aceita valor: {0}' -f $atual)
        exit 2
    }

    $i++
}

if ($selecionadas.Count -gt 0) {
    $opt.Somente = @($selecionadas)
}
else {
    $opt.Somente = $etapasValidas
}
$opt.SomenteDeclarado = @($declaradas)
$script:Opt = $opt

# ==========================================
# Trava de execucao
# ==========================================

if ($opt.IgnorarTrava) {
    Remove-Item -LiteralPath $script:Trava -Recurse -Force -ErrorAction SilentlyContinue
}

# Considera a trava ativa somente se o processo registrado em dono.txt ainda
# existe; uma trava orfa (por exemplo, apos um desligamento) e removida.
function Test-TravaEmUso {
    param([Parameter(Mandatory)][string]$Caminho)

    $arquivo = Join-Path $Caminho 'dono.txt'
    if (-not (Test-Path -LiteralPath $arquivo)) { return $null }

    $conteudo = ''
    try {
        $conteudo = [string](Get-Content -LiteralPath $arquivo -Raw -ErrorAction Stop)
    }
    catch {
        return $null
    }

    if ($conteudo -notmatch 'PID\s+(\d+)') { return $null }
    $dono = [int]$Matches[1]
    if ($dono -le 0) { return $null }

    return [bool](Get-Process -Id $dono -ErrorAction SilentlyContinue)
}

$travaOk = $false
for ($tentativa = 1; $tentativa -le 2 -and -not $travaOk; $tentativa++) {
    try {
        New-Item -ItemType Directory -Path $script:Trava -ErrorAction Stop | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Trava 'dono.txt') `
            -Value ('PID {0} em {1}' -f $PID, (Get-Date -Format 's')) -Encoding ascii
        $travaOk = $true
    }
    catch {
        $donoVivo = Test-TravaEmUso -Caminho $script:Trava
        if ($tentativa -lt 2 -and $donoVivo -ne $true) {
            Remove-Item -LiteralPath $script:Trava -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

if (-not $travaOk) {
    Write-Host ('Outra execucao esta em andamento (trava: {0}).' -f $script:Trava) -ForegroundColor Yellow
    Write-Host 'Se nao houver execucao ativa, use --ignorar-trava.'
    exit 3
}

# ==========================================
# Logs, encoding e console
# ==========================================

$codigo = 0

try {
    $baseLog = if ($opt.LogDir) {
        [System.IO.Path]::GetFullPath($opt.LogDir)
    }
    else {
        Join-Path $env:TEMP 'atualizacoes'
    }
    New-Item -ItemType Directory -Path $baseLog -Force | Out-Null

    $runId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), (Get-Random -Minimum 1000 -Maximum 9999)
    $script:RunDir = Join-Path $baseLog $runId
    New-Item -ItemType Directory -Path $script:RunDir -Force | Out-Null

    if ($opt.ManterLogs -gt 0) {
        # Apenas pastas no padrao criado por este script (AAAAMMDD-HHMMSS-rand);
        # qualquer outro diretorio em --log-dir e preservado.
        $pastasAntigas = @(Get-ChildItem -LiteralPath $baseLog -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^\d{8}-\d{6}-\d{4}$' } |
            Sort-Object Name -Descending |
            Select-Object -Skip $opt.ManterLogs)
        foreach ($pasta in $pastasAntigas) {
            Remove-Item -LiteralPath $pasta.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    $script:InicioExecucao = Get-Date

    $script:LogGeral = Join-Path $script:RunDir 'atualizacao.log'
    $script:LogWinget = Join-Path $script:RunDir 'winget.log'
    $script:LogPython = Join-Path $script:RunDir 'python.log'
    $script:LogNpm = Join-Path $script:RunDir 'npm.log'
    $script:LogWsl = Join-Path $script:RunDir 'wsl.log'

    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        $OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    }
    catch {
        # Console sem suporte a UTF-8; segue com o padrao.
    }
    $env:PYTHONIOENCODING = 'utf-8'
    $env:PYTHONUTF8 = '1'

    Initialize-ConsoleSaida

    Write-Host ''
    Write-Host '==========================================' -ForegroundColor Cyan
    Write-Host (' ATUALIZACOES {0}' -f $script:Versao) -ForegroundColor Cyan
    Write-Host '==========================================' -ForegroundColor Cyan
    Write-Host ''

    Write-Log -Mensagem ('Inicio em {0}' -f (Get-Date -Format 's'))
    Write-Log -Mensagem ('Logs desta execucao: {0}' -f $script:RunDir)
    if ($opt.Listar) { Write-Log -Mensagem 'Modo lista: nenhuma alteracao sera feita.' }

    $script:Cancelado = $false
    if (-not $opt.Listar -and $opt.Confirmar) {
        Write-Host 'Este script pode:'
        Write-Host ' - atualizar aplicativos Windows pelo Winget;'
        Write-Host ' - atualizar o WSL e os pacotes da distribuicao Linux;'
        Write-Host ' - atualizar node/npm e os pacotes globais do npm, no Windows e no WSL;'
        Write-Host ' - atualizar pip e pacotes Python do usuario no Windows e no WSL.'
        Write-Host ''
        Write-Host 'O WSL so e encerrado se a atualizacao do proprio WSL trocar de versao,'
        Write-Host 'e os pacotes Python e npm do usuario poderao ser atualizados em massa.'
        Write-Host 'Revise as alteracoes antes de continuar.'
        Write-Host ''
        $resposta = Read-Host 'Deseja continuar? [S/N]'
        # Read-Host retorna $null quando a entrada esta fechada; nesse caso
        # a resposta deve cancelar a execucao, nunca confirmar.
        if ([string]$resposta -notmatch '^[sS]') { $script:Cancelado = $true }
    }

    if ($script:Cancelado) {
        Write-Log -Mensagem 'Operacao cancelada pelo usuario.' -Nivel AVISO
    }
    else {
        $ordem = @()
        foreach ($id in $etapasValidas) {
            if ($opt.Somente -contains $id) { $ordem += $id }
        }
        $total = $ordem.Count

        for ($n = 0; $n -lt $total; $n++) {
            $id = $ordem[$n]
            $falhasAntes = $script:Falhas
            $inicioEtapa = Get-Date
            switch ($id) {
                'winget' { Invoke-EtapaWinget -Numero ($n + 1) -Total $total }
                'wsl' { Invoke-EtapaWsl -Numero ($n + 1) -Total $total }
                'linux' { Invoke-EtapaLinux -Numero ($n + 1) -Total $total }
                'python' { Invoke-EtapaPython -Numero ($n + 1) -Total $total }
                'npm' { Invoke-EtapaNpm -Numero ($n + 1) -Total $total }
            }
            $falhasEtapa = $script:Falhas - $falhasAntes
            $registro = [ordered]@{
                etapa       = $id
                duracao_seg = [math]::Round(((Get-Date) - $inicioEtapa).TotalSeconds, 1)
                falhas      = $falhasEtapa
                status      = if ($falhasEtapa -eq 0) { 'ok' } else { 'falha' }
            }
            # --somente python-windows/python-wsl aparece como "python"; os
            # campos abaixo mantem o lado que realmente rodou.
            if ($id -eq 'python') {
                $registro['python_windows'] = [bool]$opt.PythonWindows
                $registro['python_wsl'] = [bool]$opt.PythonWsl
            }
            if ($id -eq 'npm') {
                $registro['npm_windows'] = [bool]$opt.NpmWindows
                $registro['npm_wsl'] = [bool]$opt.NpmWsl
            }
            $script:EtapasResultado += $registro
        }

        try {
            $script:Pendencias = Get-RebootPendente
            if ($script:Pendencias.Count -gt 0) {
                Write-Log -Mensagem ('Reinicializacao pendente: {0}.' -f ($script:Pendencias -join '; ')) -Nivel AVISO
            }
            else {
                Write-Log -Mensagem 'Nenhuma reinicializacao pendente detectada.' -Nivel OK
            }
        }
        catch {
            Write-Log -Mensagem ('Nao foi possivel verificar reinicializacao pendente: {0}' -f $_.Exception.Message) -Nivel AVISO
        }
    }

    Write-Host ''
    Write-Host '==========================================' -ForegroundColor Cyan
    Write-Host '      PROCESSO FINALIZADO' -ForegroundColor Cyan
    Write-Host '==========================================' -ForegroundColor Cyan
    Write-Host ''

    if ($opt.Listar) {
        Write-Host 'Modo lista: nenhuma instalacao/atualizacao foi solicitada.'
    }

    if ($script:Cancelado) {
        $codigo = 1
    }
    elseif ($script:Falhas -eq 0) {
        Write-Log -Mensagem 'Nenhuma falha registrada.' -Nivel OK
        $codigo = 0
    }
    else {
        Write-Log -Mensagem ('Falhas registradas: {0}' -f $script:Falhas) -Nivel AVISO
        $codigo = 1
    }

    Write-Host ''
    Write-Host ('Log geral:  {0}' -f $script:LogGeral)
    Write-Host ('Log Winget: {0}' -f $script:LogWinget)
    Write-Host ('Log Python: {0}' -f $script:LogPython)
    Write-Host ('Log WSL:    {0}' -f $script:LogWsl)

    Save-Relatorio -Codigo $codigo

    Write-Log -Mensagem ('Fim da execucao (codigo {0})' -f $codigo)
}
catch {
    $mensagem = 'Erro inesperado: {0}' -f $_.Exception.Message
    if ($script:LogGeral) {
        Write-Log -Mensagem $mensagem -Nivel ERRO
        Write-Log -Mensagem ('Linha {0}: {1}' -f $_.InvocationInfo.ScriptLineNumber, $_.InvocationInfo.Line.Trim()) -Nivel ERRO
    }
    else {
        Write-Host $mensagem -ForegroundColor Red
    }
    $codigo = 1
    # O relatorio tambem e gravado quando a execucao termina em erro
    # inesperado: e o caso em que a automacao mais precisa dele.
    Save-Relatorio -Codigo $codigo -Erro $mensagem
}
finally {
    Restore-ConsoleSaida
    foreach ($writer in $script:Writers.Values) {
        try { $writer.Dispose() } catch { }
    }
    Remove-Item -LiteralPath $script:Trava -Recurse -Force -ErrorAction SilentlyContinue
}

if ($opt.Pausa) {
    Write-Host ''
    [void](Read-Host 'Pressione Enter para sair')
}

exit $codigo
