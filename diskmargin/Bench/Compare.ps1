#requires -Version 7.2
param([Parameter(Mandatory)][string]$Directory)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
    $env:RUNNER_OS -cne 'Windows' -or !$IsWindows -or !$env:GITHUB_STEP_SUMMARY) {
    throw 'Abertura restrita ao Windows hospedado do GitHub Actions.'
}
. "$PSScriptRoot/Statistics.ps1"
function Write-Result([string]$Text) {
    Write-Host $Text
    $Text >> $env:GITHUB_STEP_SUMMARY
}
function Measure-App([string]$Name, [int]$Seconds) {
    $exe = (Get-Item -LiteralPath "$Directory/$Name/out/DiskMargin.exe").FullName
    if (Get-Process DiskMargin -ErrorAction SilentlyContinue) { throw 'Instância já ativa.' }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $exe -ArgumentList "$Seconds" -WorkingDirectory (Split-Path $exe) -WindowStyle Hidden -PassThru
    $sampled = $false
    try {
        $signal = Join-Path (Split-Path $exe) "ready-$($p.Id)"
        $window = $ready = $null
        do {
            $p.Refresh()
            if ($p.HasExited) { throw "Saída prematura de $Name ($($p.ExitCode))" }
            if ($clock.Elapsed.TotalSeconds -gt 20) { throw "Limite em $Name (janela=$window, dados=$ready)" }
            if ($null -eq $window -and $p.MainWindowTitle -eq 'DiskMargin' -and $p.Responding) {
                $window = $clock.ElapsedMilliseconds
            }
            if ($null -eq $ready -and [IO.File]::Exists($signal)) {
                $ready = $clock.ElapsedMilliseconds
                $state = [IO.File]::ReadAllText($signal)
                if ($state -ne 'ok') { throw "Gráfico inválido em $Name ($state)" }
            }
            if ($null -ne $ready -and $null -ne $window) { break }
            Start-Sleep -Milliseconds 20
        } while ($true)
        $cpu = $p.TotalProcessorTime.TotalMilliseconds
        $initial = $p.PrivateMemorySize64 / 1MB
        for ($elapsed = 0; $elapsed -lt $Seconds; $elapsed += 5) {
            Start-Sleep -Seconds 5
            $p.Refresh()
            if ($p.HasExited -or !$p.Responding) { throw "Sem resposta em $Name" }
        }
        $sampled = $true
        [pscustomobject]@{
            App=$Name; WindowMs=$window; ReadyMs=$ready
            PrivateMiB=$p.PrivateMemorySize64 / 1MB; WorkingMiB=$p.WorkingSet64 / 1MB
            StartCpuMs=$cpu; IdleCpuMs=$p.TotalProcessorTime.TotalMilliseconds - $cpu
            DeltaMiB=$p.PrivateMemorySize64 / 1MB - $initial
        }
    } finally {
        try {
            if (!$sampled -and !$p.HasExited -and $p.Path -eq $exe) { $null = $p.CloseMainWindow() }
            $closed = $p.WaitForExit(10000)
            if ($sampled -and !$closed) { throw "A janela de $Name não encerrou no prazo." }
            if ($sampled -and $p.ExitCode -ne 0) { throw "Saída de $Name com código $($p.ExitCode)" }
            if ([IO.File]::Exists($signal)) { Remove-Item -LiteralPath $signal }
        } finally { $p.Dispose() }
    }
}

Write-Result '### Comparativo instrumentado no mesmo Windows'
foreach ($name in 'A','B') {
    $file = Get-Item "$Directory/$name/out/DiskMargin.exe"
    Write-Result "$name $($file.VersionInfo.ProductVersion) SHA-256 $((Get-FileHash $file.FullName).Hash)"
    $null = Measure-App $name 0
}
$rows = foreach ($id in 'ABBAABBAABBA'.ToCharArray()) {
    $r = Measure-App $id 5
    Write-Host ($r | ConvertTo-Json -Compress)
    $r
}
Write-Result ''
Write-Result '| Mediana | A | B | Variação |'
Write-Result '|---|---:|---:|---:|'
foreach ($row in Compare-Pair $rows) {
    $pct = if ($null -eq $row.Percent) { '—' } else { '{0:+0.0;-0.0;0}%' -f $row.Percent }
    Write-Result ('| {0} | {1:F2} | {2:F2} | {3} |' -f $row.Metric,$row.A,$row.B,$pct)
    if ($row.Review) { Write-Host "::warning::Rever $($row.Metric) em outra rodada independente." }
}
$steady = Measure-App B 300
Write-Result ''
Write-Result ('B em 300 s · 60 respostas · variação privada {0:F2} MiB · CPU {1:F2} ms' -f $steady.DeltaMiB,$steady.IdleCpuMs)
