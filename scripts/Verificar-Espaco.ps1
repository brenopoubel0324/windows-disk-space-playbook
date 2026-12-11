#requires -Version 5.1
[CmdletBinding()]
param(
    [string[]]$Caminhos = @((Get-Location).ProviderPath, $env:TEMP),
    [ValidateRange(1, 2048)][int]$MargemGiB = 30,
    [ValidateRange(1, 2048)][int]$PicoGiB = 8
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Compartilhado.ps1')
$volumes = Get-VolumeDasSaidas $Caminhos
ConvertTo-Json -InputObject @(Get-PlanoDeEspaco $volumes $MargemGiB $PicoGiB)
