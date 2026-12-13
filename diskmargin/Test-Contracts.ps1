#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/Compartilhado.ps1')
$fixture = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Tests/plan.json') -Raw | ConvertFrom-Json
foreach ($entrada in $fixture) {
    $medicao = Get-MedicaoDeReserva $entrada.Volume $entrada.LivreBytes 30GB 8GB
    foreach ($campo in 'Volume','LivreBytes','MargemBytes','PicoBytes','NecessarioBytes','Liberado') {
        if ($entrada.$campo -ne $medicao.$campo) { throw "Divergencia em $campo" }
    }
}
Write-Output 'OK - DiskMargin / Get-MedicaoDeReserva'

# Extrair apenas o agregador de dados. Nenhuma acao do monitor e executada.
$arquivo = Join-Path $PSScriptRoot '../scripts/Gerenciar-Espaco-SSD.ps1'
$erros = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($arquivo, [ref]$null, [ref]$erros)
if ($erros.Count) { throw $erros[0] }
$fn = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Update-Historico'}, $false)
. ([scriptblock]::Create($fn.Extent.Text))
$estado = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Tests/sample.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$agora = ([datetime]::new(2026,5,8,12,0,0,[DateTimeKind]::Local)).ToUniversalTime()
$linhas = @(Update-Historico $null $agora $estado.LivreBytes $estado.MedicaoAreas.Areas)
foreach ($area in 'LivreBytes','TestesGradle') {
    $registro = $linhas | Where-Object Area -eq $area
    $esperado = $estado.HistoricoDiario | Where-Object { $_.Area -eq $area -and $_.Dia -eq '2026-05-08' }
    if (!$registro -or $registro.Dia -ne $esperado.Dia -or $registro.Ultimo -ne $esperado.Ultimo) { throw "Historico de $area" }
}
if ($linhas | Where-Object Area -eq 'TempUsuario') { throw 'Area parcial entrou como zero' }
Write-Output 'OK - DiskMargin / Update-Historico'
