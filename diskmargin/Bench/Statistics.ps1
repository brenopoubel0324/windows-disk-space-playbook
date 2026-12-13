function Get-Median([double[]]$Values) {
    if (!$Values.Count) { throw 'Sem amostras.' }
    $sorted = @($Values | Sort-Object)
    $mid = $sorted.Count -shr 1
    if ($sorted.Count % 2) { return $sorted[$mid] }
    return ($sorted[$mid - 1] + $sorted[$mid]) / 2
}

function Compare-Pair($Rows) {
    $a = @($Rows | Where-Object App -eq A)
    $b = @($Rows | Where-Object App -eq B)
    if ($a.Count -ne 6 -or $b.Count -ne 6) { throw 'Série incompleta.' }
    foreach ($key in 'WindowMs','ReadyMs','PrivateMiB','WorkingMiB','StartCpuMs','IdleCpuMs') {
        foreach ($r in $Rows) {
            if ($null -eq $r.$key -or ![double]::IsFinite($r.$key) -or $r.$key -lt 0) {
                throw "Leitura inválida de $key"
            }
        }
        $before = Get-Median $a.$key
        $after = Get-Median $b.$key
        $change = if ($before -gt 0) { 100 * ($after - $before) / $before }
        $alert = $null -ne $change -and $change -gt 15 -and (
            ($key -in 'WindowMs','ReadyMs' -and ($after - $before) -ge 100) -or
            ($key -in 'PrivateMiB','WorkingMiB' -and ($after - $before) -ge 5))
        [pscustomobject]@{Metric=$key; A=$before; B=$after; Percent=$change; Review=$alert}
    }
}
