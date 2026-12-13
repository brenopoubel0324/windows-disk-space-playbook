#requires -Version 7.2
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Statistics.ps1"
$rows = foreach ($n in 1..6) {
    foreach ($app in 'A','B') {
        [pscustomobject]@{
            App=$app; WindowMs=500; ReadyMs=if ($app -eq 'A') { 600 } else { 740 }
            PrivateMiB=if ($app -eq 'A') { 20 } else { 24 }
            WorkingMiB=80; StartCpuMs=$n; IdleCpuMs=0
        }
    }
}
$result = @(Compare-Pair $rows)
if ($result.Count -ne 6 -or $result[4].A -ne 3.5 -or $null -ne $result[5].Percent -or
    ($result.Where({$_.Review}).Metric -join ',') -ne 'ReadyMs') { throw 'Mediana ou alerta inválido.' }
foreach ($case in 'incompleto','ausente') {
    $bad = $rows[0..10]
    if ($case -eq 'ausente') { $bad = $rows; $bad[0].WindowMs = $null }
    $rejected = $false
    try { $null = Compare-Pair $bad } catch { $rejected = $true }
    if (!$rejected) { throw "Aceitou caso $case" }
}
'OK - mediana, alertas, referência zero, amostras ausentes e série incompleta'
