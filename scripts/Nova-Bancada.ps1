#requires -Version 5.1
<#
.SYNOPSIS
Cria uma bancada Git nova sem materializar APKs históricos em artifacts/.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Projeto,
    [Parameter(Mandatory)][string]$Destino,
    [string]$Revisao = 'HEAD',
    [string]$Branch,
    [switch]$SemApksDeTeste
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Compartilhado.ps1')
$origem = Get-CaminhoLocal $Projeto
$nova = Get-CaminhoLocal $Destino
if ((Test-Path -LiteralPath $nova) -or [IO.Path]::GetFileName($nova) -in '', '.', '..') {
    throw 'Escolha um destino novo. Nenhuma bancada existente será modificada.'
}
foreach ($chave in 'GIT_DIR','GIT_WORK_TREE','GIT_INDEX_FILE','GIT_COMMON_DIR') {
    if ([Environment]::GetEnvironmentVariable($chave)) { throw "Remova o redirecionamento $chave." }
}
function Invoke-GitBancada([string]$Pasta, [string[]]$Opcoes) {
    & git.exe -C $Pasta @Opcoes
    if ($LASTEXITCODE -ne 0) { throw "Falha em git $($Opcoes[0]). Confira a bancada antes de repetir." }
}

$sha = Invoke-GitBancada $origem @('rev-parse','--verify','--end-of-options',"$Revisao^{commit}")
if ($sha -notmatch '^[0-9a-f]{40,64}$') { throw 'Revisão inválida.' }
$opcoes = @('worktree','add','--no-checkout')
if ($Branch) {
    if ($Branch.StartsWith('-')) { throw 'Branch inválida.' }
    $opcoes += @('-b', $Branch)
} else { $opcoes += '--detach' }
Invoke-GitBancada $origem ($opcoes + @('--', $nova, $sha))
$null = Get-CaminhoLocal $nova
if (@(Get-ChildItem -LiteralPath $nova -Force | Where-Object Name -ne '.git').Count) {
    throw 'O destino ganhou conteúdo. Checkout interrompido.'
}
# Configure a seleção antes da primeira leitura da árvore. Não use reset --hard.
$pastas = @('artifacts')
if ($SemApksDeTeste) { $pastas += 'test-fixtures' }
$padroes = @($pastas | ForEach-Object { "!/$_/**/*.[aA][pP][kK]" })
$arquivos = @($pastas | ForEach-Object { ":(icase,glob)$_/**/*.apk" })
Invoke-GitBancada $nova (@('sparse-checkout','set','--no-cone','/*') + $padroes)
Invoke-GitBancada $nova @('read-tree','-mu','HEAD')
$skip = @(Invoke-GitBancada $nova (@('ls-files','-t','--') + $arquivos))
if (@($skip | Where-Object { $_ -cnotmatch '^S ' }).Count -or
    @(Invoke-GitBancada $nova @('status','--porcelain','--untracked-files=no')).Count) {
    throw 'Confira o índice da bancada. O checkout seletivo ficou incompleto.'
}
[pscustomobject]@{ Bancada = $nova; Revisao = $sha; ApksOmitidos = $skip.Count }
