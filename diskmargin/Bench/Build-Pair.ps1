#requires -Version 7.2
param([Parameter(Mandatory)][string]$Destination)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path "$PSScriptRoot/../..").Path
$base = 'ef9ba18ae193af6697d9aa3f4ac5462933a8bdbc'
$root = (New-Item -ItemType Directory -Path $Destination).FullName
if (git -C $root rev-parse --is-inside-work-tree 2>$null) {
    throw 'Use uma pasta nova fora de qualquer repositório.'
}
$signal = @'
        ShowDetails();
        _ = Dispatcher.InvokeAsync(() =>
        {
            bool valid = state is not null && Chart.Children.Count == 8 && IsLoaded &&
                         ChartInfo.Text.Contains("7/8 dias");
            var output = Path.Combine(AppContext.BaseDirectory, $"ready-{Environment.ProcessId}");
            var args = Environment.GetCommandLineArgs();
            if (!int.TryParse(args[^1], out var seconds) || seconds is < 0 or > 300)
                throw new InvalidDataException("Duração inválida.");
            var timer = new System.Windows.Threading.DispatcherTimer
            {
                Interval = TimeSpan.FromSeconds(seconds + 2)
            };
            timer.Tick += (_, _) =>
            {
                timer.Stop();
                Close();
            };
            timer.Start();
            File.WriteAllText(output + ".tmp", valid ? "ok" : $"loaded={IsLoaded} columns={Chart.Children.Count}");
            File.Move(output + ".tmp", output);
        }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
'@
foreach ($name in 'A','B') {
    $revision = if ($name -eq 'A') { $base } else { 'HEAD' }
    $dir = Join-Path $root $name
    $zip = Join-Path $root "$name.zip"
    git -C $repo -c core.autocrlf=false archive --format=zip -o $zip $revision -- diskmargin/App diskmargin/Core diskmargin/Directory.Build.props scripts/Verificar-Espaco.ps1 scripts/Compartilhado.ps1 scripts/Gerenciar-Espaco-SSD.ps1
    if ($LASTEXITCODE) { throw "Revisão indisponível $revision" }
    Expand-Archive -LiteralPath $zip -DestinationPath $dir
    $version = ([xml](Get-Content "$dir/diskmargin/Directory.Build.props" -Raw)).Project.PropertyGroup.Version
    if ($name -eq 'A' -and $version -ne '0.1.3') { throw 'Versão de referência inválida.' }
    $file = "$dir/diskmargin/App/MainWindow.xaml.cs"
    $src = (Get-Content -LiteralPath $file -Raw).Replace("`r", '')
    $anchorDetails = "        ShowDetails();`n    }"
    foreach ($anchor in $anchorDetails,'Snapshot.Read(path)','now = timestamp;') {
        if ([regex]::Matches($src, [regex]::Escape($anchor)).Count -ne 1) { throw "Rever o adaptador de ensaio ($anchor)." }
    }
    Copy-Item "$repo/diskmargin/Tests/SampleData.cs" "$dir/diskmargin/App/SampleData.cs"
    $src.Replace($anchorDetails,($signal + "`n    }")).Replace('Snapshot.Read(path)',
        'SampleData.Read()').Replace('now = timestamp;', 'now = SampleData.Now;') |
        Set-Content -LiteralPath $file -Encoding utf8NoBOM -NoNewline
    dotnet publish "$dir/diskmargin/App" -c Release -o "$dir/out" -m:1
    if ($LASTEXITCODE) { throw "Falha na compilação $name" }
    Copy-Item "$repo/diskmargin/Tests/sample.json" "$dir/out/sample.json"
    $hash = (Get-FileHash "$dir/out/DiskMargin.exe").Hash
    "$name $version SHA-256 $hash"
}
