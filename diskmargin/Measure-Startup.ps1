#requires -Version 7.2
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
    $env:RUNNER_OS -cne 'Windows' -or !$IsWindows -or !$env:GITHUB_STEP_SUMMARY) {
    throw 'Abertura restrita ao Windows hospedado do GitHub Actions.'
}
$exe = (Get-Item -LiteralPath "$PSScriptRoot/artifacts/win-x64/DiskMargin.exe").FullName
$hash = (Get-FileHash -LiteralPath $exe).Hash
"SHA-256 do executável $hash" >> $env:GITHUB_STEP_SUMMARY
'| Rodada | Janela (ms) | Privada (MiB) | Residente (MiB) | CPU (ms) |' >> $env:GITHUB_STEP_SUMMARY
'|---|---:|---:|---:|---:|' >> $env:GITHUB_STEP_SUMMARY
foreach ($i in 1..3) {
    if (Get-Process -Name DiskMargin -ErrorAction SilentlyContinue) { throw 'Instância já ativa.' }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -WindowStyle Hidden -PassThru
    try {
        do {
            $p.Refresh()
            if ($p.HasExited) { throw "Saída prematura na rodada $i" }
            if ($clock.Elapsed.TotalSeconds -gt 20) { throw 'Tempo de abertura esgotado.' }
            if ($p.MainWindowTitle -eq 'DiskMargin' -and $p.Responding) { break }
            Start-Sleep -Milliseconds 40
        } while ($true)
        $ms = $clock.ElapsedMilliseconds
        Start-Sleep -Seconds 5
        $p.Refresh()
        if ($p.HasExited -or !$p.Responding) { throw 'Janela indisponível.' }
        $line = '| {0} | {1} | {2:F2} | {3:F2} | {4:F0} |' -f $i, $ms,
            ($p.PrivateMemorySize64 / 1MB), ($p.WorkingSet64 / 1MB), $p.TotalProcessorTime.TotalMilliseconds
        $line
        $line >> $env:GITHUB_STEP_SUMMARY
    } finally {
        try {
            if (!$p.HasExited -and $p.Path -eq $exe) { $null = $p.CloseMainWindow() }
            if (!$p.WaitForExit(8000)) { throw 'O processo não encerrou normalmente.' }
            if ($p.ExitCode -ne 0) { throw "Código de saída $($p.ExitCode)" }
        } finally { $p.Dispose() }
    }
}
