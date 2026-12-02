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
        [string]$PadraoSaida = ''
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $psExe
    $psi.Arguments = (@('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"") + $Argumentos) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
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
Invoke-Smoke -Nome 'Opcao sem valor inline' -Argumentos @('--listar=1') -CodigoEsperado 2 -PadraoSaida 'nao aceita valor'
Invoke-Smoke -Nome 'Agendamento (--agendar 03:00)' -Argumentos @('--agendar', '03:00') -CodigoEsperado 0 -PadraoSaida 'schtasks /create'
Invoke-Smoke -Nome 'Horario invalido --agendar' -Argumentos @('--agendar=99:99') -CodigoEsperado 2 -PadraoSaida 'Horario invalido'

if ($falhas -gt 0) {
    Write-Host "`nTotal de falhas: $falhas" -ForegroundColor Red
    exit 1
}

Write-Host "`nTodos os testes de fumaca passaram." -ForegroundColor Green
exit 0
