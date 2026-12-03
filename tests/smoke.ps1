#Requires -Version 5.1
<#
.SYNOPSIS
    Testes de fumaca para argumentos e codigos de saida do atualizacoes.ps1.
#>

$ErrorActionPreference = 'Stop'

$raiz = Split-Path -Parent $PSScriptRoot
$script = Join-Path $raiz 'atualizacoes.ps1'

if (-not (Test-Path -LiteralPath $script)) {
    Write-Error "Script nao encontrado: $script"
    exit 1
}

$psExe = (Get-Process -Id $PID).Path
$falhas = 0

function Invoke-Smoke {
    param(
        [string]$Nome,
        [string[]]$Argumentos,
        [int]$CodigoEsperado,
        [string]$PadraoSaida = '',
        # Entrada fechada: o prompt de confirmacao cancela a execucao sem
        # tocar no sistema, o que permite testar o relatorio e a trava.
        [switch]$EntradaVazia
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $psExe
    $psi.Arguments = (@('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"") + $Argumentos) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    if ($EntradaVazia) { $psi.RedirectStandardInput = $true }

    $proc = [System.Diagnostics.Process]::Start($psi)
    if ($EntradaVazia) { $proc.StandardInput.Close() }
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()

    $ok = $true
    if ($proc.ExitCode -ne $CodigoEsperado) {
        Write-Host "[FALHA] $Nome : codigo $($proc.ExitCode), esperado $CodigoEsperado" -ForegroundColor Red
        $ok = $false
    }
    elseif ($PadraoSaida -and ($stdout + $stderr) -notmatch $PadraoSaida) {
        Write-Host "[FALHA] $Nome : saida nao corresponde a '$PadraoSaida'" -ForegroundColor Red
        $ok = $false
    }

    if ($ok) {
        Write-Host "[OK] $Nome" -ForegroundColor Green
    }
    else {
        $script:falhas++
    }
}

function Test-Relatorio {
    param([Parameter(Mandatory)][string]$Caminho)

    if (-not (Test-Path -LiteralPath $Caminho)) {
        Write-Host '[FALHA] Relatorio: arquivo nao foi gravado' -ForegroundColor Red
        $script:falhas++
        return
    }

    $bytes = [System.IO.File]::ReadAllBytes($Caminho)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        Write-Host '[FALHA] Relatorio: arquivo com BOM' -ForegroundColor Red
        $script:falhas++
        return
    }

    try {
        $obj = Get-Content -LiteralPath $Caminho -Raw | ConvertFrom-Json
    }
    catch {
        Write-Host '[FALHA] Relatorio: JSON invalido' -ForegroundColor Red
        $script:falhas++
        return
    }

    $faltando = @()
    foreach ($campo in @('versao', 'codigo', 'falhas', 'cancelado', 'erro', 'etapas',
            'etapas_selecionadas', 'etapas_resultado', 'log_dir')) {
        if (-not ($obj.PSObject.Properties.Name -contains $campo)) { $faltando += $campo }
    }

    if ($faltando.Count -gt 0) {
        Write-Host ('[FALHA] Relatorio: campos ausentes: {0}' -f ($faltando -join ', ')) -ForegroundColor Red
        $script:falhas++
        return
    }

    Write-Host '[OK] Relatorio JSON sem BOM e com os campos esperados' -ForegroundColor Green
}

Invoke-Smoke -Nome 'Ajuda (--ajuda)' -Argumentos @('--ajuda') -CodigoEsperado 0 -PadraoSaida 'Uso: atualizacoes\.bat'
Invoke-Smoke -Nome 'Ajuda (-h)' -Argumentos @('-h') -CodigoEsperado 0 -PadraoSaida 'Uso: atualizacoes\.bat'
Invoke-Smoke -Nome 'Versao (--versao)' -Argumentos @('--versao') -CodigoEsperado 0 -PadraoSaida 'atualizacoes \d+\.\d+\.\d+'
Invoke-Smoke -Nome 'Versao (-V)' -Argumentos @('-V') -CodigoEsperado 0 -PadraoSaida 'atualizacoes \d+\.\d+\.\d+'
Invoke-Smoke -Nome 'Opcao invalida' -Argumentos @('--opcao-invalida') -CodigoEsperado 2 -PadraoSaida 'Opcao desconhecida'
Invoke-Smoke -Nome 'Timeout negativo' -Argumentos @('--timeout', '-5') -CodigoEsperado 2 -PadraoSaida 'Valor invalido'
Invoke-Smoke -Nome 'Etapa invalida' -Argumentos @('--somente', 'invalida') -CodigoEsperado 2 -PadraoSaida 'Etapa invalida'
Invoke-Smoke -Nome 'Falta valor --distro' -Argumentos @('--distro') -CodigoEsperado 2 -PadraoSaida 'Falta o valor'
Invoke-Smoke -Nome 'Falta valor --manter-logs' -Argumentos @('--manter-logs') -CodigoEsperado 2 -PadraoSaida 'Falta o valor'
Invoke-Smoke -Nome 'Valor invalido --manter-logs' -Argumentos @('--manter-logs', '-1') -CodigoEsperado 2 -PadraoSaida 'Valor invalido'
Invoke-Smoke -Nome 'Falta valor --relatorio' -Argumentos @('--relatorio') -CodigoEsperado 2 -PadraoSaida 'Falta o valor'
Invoke-Smoke -Nome 'Timeout inline invalido' -Argumentos @('--timeout=abc') -CodigoEsperado 2 -PadraoSaida 'Valor invalido'
Invoke-Smoke -Nome 'Etapa inline invalida' -Argumentos @('--somente=invalida') -CodigoEsperado 2 -PadraoSaida 'Etapa invalida'
Invoke-Smoke -Nome 'Alias de etapa invalido' -Argumentos @('--somente', 'python-invalido') -CodigoEsperado 2 -PadraoSaida 'Etapa invalida'
Invoke-Smoke -Nome 'Alias npm invalido' -Argumentos @('--somente', 'npm-invalido') -CodigoEsperado 2 -PadraoSaida 'Etapa invalida'
# --versao sai antes de qualquer etapa: valida a aceitacao sem executar o npm.
Invoke-Smoke -Nome 'Etapas npm aceitas' -Argumentos @('--somente', 'npm,npm-windows,npm-wsl', '--versao') -CodigoEsperado 0 -PadraoSaida 'atualizacoes \d+\.\d+\.\d+'
Invoke-Smoke -Nome 'Ajuda lista a etapa npm' -Argumentos @('--ajuda') -CodigoEsperado 0 -PadraoSaida 'winget,wsl,linux,python,npm'
Invoke-Smoke -Nome 'Opcao sem valor inline' -Argumentos @('--listar=1') -CodigoEsperado 2 -PadraoSaida 'nao aceita valor'
Invoke-Smoke -Nome 'Agendamento (--agendar 03:00)' -Argumentos @('--agendar', '03:00') -CodigoEsperado 0 -PadraoSaida 'schtasks /create'
Invoke-Smoke -Nome 'Horario invalido --agendar' -Argumentos @('--agendar=99:99') -CodigoEsperado 2 -PadraoSaida 'Horario invalido'
Invoke-Smoke -Nome 'Agendamento inclui log-dir e relatorio' -Argumentos @('--agendar', '03:00') -CodigoEsperado 0 -PadraoSaida '--log-dir'
Invoke-Smoke -Nome 'Falta valor --agendar-criar' -Argumentos @('--agendar-criar') -CodigoEsperado 2 -PadraoSaida 'Falta o valor'
Invoke-Smoke -Nome 'Horario invalido --agendar-criar' -Argumentos @('--agendar-criar', '25:00') -CodigoEsperado 2 -PadraoSaida 'Horario invalido'

# Relatorio JSON: o cancelamento (entrada fechada) grava o arquivo sem
# executar nenhuma etapa.
$relatorioTeste = Join-Path $env:TEMP ('atualizacoes-smoke-{0}.json' -f (Get-Random))
Invoke-Smoke -Nome 'Execucao cancelada grava relatorio' -Argumentos @('--sem-pausa', '--relatorio', $relatorioTeste) -CodigoEsperado 1 -EntradaVazia
Test-Relatorio -Caminho $relatorioTeste
Remove-Item -LiteralPath $relatorioTeste -Force -ErrorAction SilentlyContinue

# Trava orfa: um dono.txt com PID inexistente deve ser removido, nao bloquear.
$travaTeste = Join-Path $env:TEMP 'atualizacoes.lock'
New-Item -ItemType Directory -Path $travaTeste -Force | Out-Null
Set-Content -LiteralPath (Join-Path $travaTeste 'dono.txt') -Value 'PID 4194304 em 2026-01-01T00:00:00' -Encoding ascii
$relatorioOrfa = Join-Path $env:TEMP ('atualizacoes-smoke-{0}.json' -f (Get-Random))
Invoke-Smoke -Nome 'Trava orfa nao bloqueia a execucao' -Argumentos @('--sem-pausa', '--relatorio', $relatorioOrfa) -CodigoEsperado 1 -EntradaVazia
if (Test-Path -LiteralPath $travaTeste) {
    Write-Host '[FALHA] Trava orfa: diretorio continua presente' -ForegroundColor Red
    $falhas++
}
else {
    Write-Host '[OK] Trava orfa removida' -ForegroundColor Green
}
Remove-Item -LiteralPath $relatorioOrfa -Force -ErrorAction SilentlyContinue

if ($falhas -gt 0) {
    Write-Host "`nTotal de falhas: $falhas" -ForegroundColor Red
    exit 1
}

Write-Host "`nTodos os testes de fumaca passaram." -ForegroundColor Green
exit 0
