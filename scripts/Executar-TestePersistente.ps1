#requires -Version 5.1
<#
.SYNOPSIS
Executa um roteiro confiável que inicia e fecha seu próprio AVD em modo somente leitura.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Avd,
    [Parameter(Mandatory)][string]$Roteiro,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string[]]$EvidenciasObrigatorias,
    [string[]]$Argumentos = @(),
    [ValidateRange(1,2048)][int]$MargemGiB = 30,
    [ValidateRange(1,2048)][int]$PicoGiB = 8
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Compartilhado.ps1')
. (Join-Path $PSScriptRoot 'Gerenciar-Espaco-SSD.ps1')
$alvoLocal = Get-CaminhoLocal $Avd
$teste = Get-CaminhoLocal $Roteiro
if ([IO.Path]::GetExtension($teste) -ine '.ps1' -or ![IO.File]::Exists($teste)) { throw 'Roteiro .ps1 ausente.' }
$encontrados = @(Find-Avd | Where-Object { $_.Pasta.FullName -eq $alvoLocal })
if ($encontrados.Count -ne 1 -or $ambienteRestrito) { throw 'AVD fora dos laboratórios disponíveis.' }
$perfil = $encontrados[0]
$ram = Get-CaminhoLocal (Join-Path $alvoLocal 'snapshots\default_boot\ram.img')
$paramsPath = Get-CaminhoLocal (Join-Path $alvoLocal 'emu-launch-params.txt')
$pasta = Get-CaminhoLocal (Join-Path $pastaInstalacao ('Testes-Persistentes\' + [guid]::NewGuid().ToString('N')))
$registro = Join-Path $pasta 'Execucao.json'
$artefatos = Join-Path $pasta 'artefatos'
foreach ($nome in $EvidenciasObrigatorias) { [void](Get-CaminhoDeEvidencia $artefatos $nome) }
$volumes = Get-VolumeDasSaidas @($pasta,$alvoLocal,$teste,$env:TEMP,(Get-Location).ProviderPath)
$reserva = Enter-ReservaDeEspaco $volumes $MargemGiB $PicoGiB
try {
    if (Test-EmuladorAtivo) { throw 'Há um emulador ativo.' }
    $pendencia = Get-CaminhoLocal (Get-PendenciaAvd $perfil.Pasta.FullName)
    if (Test-Path -LiteralPath $pendencia) { throw 'Há uma rodada pendente para este AVD.' }
    $anterior = Test-Path -LiteralPath $ram
    $inicio = [datetime]::UtcNow
    [void][IO.Directory]::CreateDirectory($artefatos)
    $r = [ordered]@{
        Avd = $alvoLocal; InicioUtc = $inicio.ToString('o'); RamAnterior = $anterior
        CodigoSaida = $null; Evidencias = @(); Limpeza = 'Pendente'; PreVoo = $reserva.Volumes
    }
    Save-Registro $registro $r
    # Uma interrupção ou evidência ausente também bloqueia o monitor agendado.
    $protege = [IO.File]::Open($pendencia,'CreateNew','Write','None')
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($registro)
        $protege.Write($bytes,0,$bytes.Length)
    } finally { $protege.Dispose() }
    $antigaPasta = $env:ANDROID_LAB_EVIDENCE
    $antigoAvd = $env:ANDROID_LAB_AVD_PATH
    $log = Join-Path $pasta 'Teste.log'
    try {
        $env:ANDROID_LAB_EVIDENCE = $artefatos
        $env:ANDROID_LAB_AVD_PATH = $alvoLocal
        $shell = (Get-Process -Id $PID).Path
        $PSNativeCommandUseErrorActionPreference = $false
        & $shell -NoProfile -NonInteractive -File $teste @Argumentos > $log 2> (Join-Path $pasta 'Erros.log')
        $r.CodigoSaida = $LASTEXITCODE
    } catch {
        $r.Erro = $_.Exception.Message
    } finally {
        $env:ANDROID_LAB_EVIDENCE = $antigaPasta
        $env:ANDROID_LAB_AVD_PATH = $antigoAvd
        try {
            if ($null -eq $r.CodigoSaida) { throw 'Execução interrompida.' }
            $r.Evidencias = @(
                Read-Evidencia $log 'Teste.log' -PermitirVazio
                Read-Evidencia (Join-Path $pasta 'Erros.log') 'Erros.log' -PermitirVazio
                foreach ($nome in $EvidenciasObrigatorias) {
                    Read-Evidencia (Get-CaminhoDeEvidencia $artefatos $nome) $nome
                }
            )
            Save-Registro $registro $r
            if ([IO.File]::ReadAllText((Get-CaminhoLocal $pendencia)) -ne $registro) { throw 'Marcador alterado.' }
            [IO.File]::Delete($pendencia)
            if ($anterior) { $r.Limpeza = 'RAM preexistente preservada' }
            elseif (Test-EmuladorAtivo) { throw 'Emulador ainda em uso.' }
            elseif (!(Test-Path -LiteralPath $ram)) { $r.Limpeza = 'Sem RAM nova' }
            else {
                $fim = [datetime]::UtcNow
                $c = Get-RamQuickBoot $perfil.Pasta $perfil.Laboratorio $fim
                if (!$c -or $c.AlteradoUtc -lt $inicio -or [IO.File]::GetCreationTimeUtc($ram) -lt $inicio -or
                    [IO.File]::GetLastWriteTimeUtc($paramsPath) -lt $inicio -or
                    [IO.File]::ReadAllLines($paramsPath) -cnotcontains '-read-only') {
                    throw 'Propriedade ou modo de inicialização não confirmado.'
                }
                $antes = $volume.AvailableFreeSpace
                $item = Remove-RamQuickBoot $c $fim
                if (!$item) { throw 'RAM em uso ou alterada.' }
                $r.Limpeza = 'RAM da rodada removida'
                $r.VariacaoLivreBytes = $volume.AvailableFreeSpace - $antes
            }
        } catch { $r.Pendencia = $_.Exception.Message }
        $r.FimUtc = [datetime]::UtcNow.ToString('o')
        try { Save-Registro $registro $r } catch { $r.Limpeza = 'Pendente'; Write-Warning $_.Exception.Message }
        Write-Host "Registro da execução em $registro"
    }
    if ($null -eq $r.CodigoSaida) { exit 1 }
    if ($r.CodigoSaida -ne 0) { exit $r.CodigoSaida }
    if ($r.Limpeza -eq 'Pendente') { exit 2 }
    exit 0
} finally { Exit-ReservaDeEspaco $reserva.Travas }
