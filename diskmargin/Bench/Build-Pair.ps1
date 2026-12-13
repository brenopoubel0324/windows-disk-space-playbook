#requires -Version 7.2
param([Parameter(Mandatory)][string]$Destination)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path "$PSScriptRoot/../..").Path
$base = 'e8024a63f9cd16d5670dd70fea3d33fb33c42ee6'
$root = (New-Item -ItemType Directory -Path $Destination).FullName
if (git -C $root rev-parse --is-inside-work-tree 2>$null) {
    throw 'Use uma pasta nova fora de qualquer repositório.'
}
$patch = Join-Path $PSScriptRoot 'reference-012.patch'
$signal = @'
        ShowDetails();
        _ = Dispatcher.InvokeAsync(() =>
        {
            if (state is null || Chart.Children.Count != 8 || !IsLoaded)
                throw new InvalidDataException("Histórico de ensaio ausente.");
            File.WriteAllText(Path.Combine(AppContext.BaseDirectory, $"ready-{Environment.ProcessId}"), "ok");
        }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
'@
foreach ($name in 'A','B') {
    $revision = if ($name -eq 'A') { $base } else { 'HEAD' }
    $dir = Join-Path $root $name
    $zip = Join-Path $root "$name.zip"
    git -C $repo -c core.autocrlf=false archive --format=zip -o $zip $revision -- diskmargin/App diskmargin/Core diskmargin/Directory.Build.props scripts/Verificar-Espaco.ps1 scripts/Compartilhado.ps1 scripts/Gerenciar-Espaco-SSD.ps1
    if ($LASTEXITCODE) { throw "Revisão indisponível $revision" }
    Expand-Archive -LiteralPath $zip -DestinationPath $dir
    if ($name -eq 'A') {
        git -C $dir apply --ignore-space-change $patch
        if ($LASTEXITCODE) { throw 'Não foi possível reconstruir a referência.' }
    }
    $version = ([xml](Get-Content "$dir/diskmargin/Directory.Build.props" -Raw)).Project.PropertyGroup.Version
    if ($name -eq 'A' -and $version -ne '0.1.2') { throw 'Versão de referência inválida.' }
    $file = "$dir/diskmargin/App/MainWindow.xaml.cs"
    $src = Get-Content -LiteralPath $file -Raw
    foreach ($anchor in '        ShowDetails();','Snapshot.Read(path)') {
        if ([regex]::Matches($src, [regex]::Escape($anchor)).Count -ne 1) { throw "Rever o adaptador de ensaio ($anchor)." }
    }
    $src.Replace('        ShowDetails();',$signal).Replace('Snapshot.Read(path)',
        'Snapshot.Read(Path.Combine(AppContext.BaseDirectory, "sample.json"))') |
        Set-Content -LiteralPath $file -Encoding utf8NoBOM -NoNewline
    dotnet publish "$dir/diskmargin/App" -c Release -o "$dir/out" -m:1
    if ($LASTEXITCODE) { throw "Falha na compilação $name" }
    Copy-Item "$repo/diskmargin/Tests/sample.json" "$dir/out/sample.json"
    $hash = (Get-FileHash "$dir/out/DiskMargin.exe").Hash
    "$name $version SHA-256 $hash"
}
