using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace DiskMargin;

internal static class DiagnosticsRunner
{
    private const string Verify = "Verificar-Espaco.ps1";
    private const string Simulate = "Gerenciar-Espaco-SSD.ps1";
    private static readonly string ScriptDirectory = Path.Combine(AppContext.BaseDirectory, "scripts");

    internal static async Task<DiskPlan[]> PlanAsync(string[] selected, int margin, int peak, CancellationToken token)
    {
        if (selected.Length == 0 || margin is < 1 or > 2048 || peak is < 1 or > 2048)
            throw new InvalidDataException("Informe as pastas e valores entre 1 e 2048 GiB.");
        var folders = DiskPlan.IncludeTemporaryFolders(selected,
            Environment.GetEnvironmentVariable("TEMP"), Environment.GetEnvironmentVariable("TMP"));
        var roots = new List<string> { Path.GetPathRoot(Environment.SystemDirectory)! };
        foreach (var folder in folders)
        {
            var root = Path.GetPathRoot(folder);
            if (!DiskPlan.IsRoot(root) || new DriveInfo(root!).DriveType != DriveType.Fixed || !Directory.Exists(folder))
                throw new InvalidDataException("Confira as pastas escolhidas, TEMP e TMP. Todas devem existir em volumes locais fixos e acessíveis.");
            roots.Add(root!);
        }
        var args = JsonSerializer.Serialize(new { folders, margin, peak });
        var json = await RunAsync(args, token);
        return DiskPlan.Parse(json, roots, margin, peak);
    }

    internal static async Task<Scan> ScanAsync(CancellationToken token) => Scan.Parse(await RunAsync(null, token));

    // Manter a cópia conferida aberta, sem compartilhamento de escrita ou exclusão.
    private static FileStream OpenChecked(string name)
    {
        var path = Path.Combine(ScriptDirectory, name);
        if (((File.GetAttributes(path) | File.GetAttributes(ScriptDirectory)) & FileAttributes.ReparsePoint) != 0)
            throw new InvalidDataException("A pasta scripts ou o arquivo está redirecionado.");
        using var expected = typeof(DiagnosticsRunner).Assembly.GetManifestResourceStream(name);
        var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        try
        {
            if (expected == null || !SHA256.HashData(expected).SequenceEqual(SHA256.HashData(file)))
                throw new InvalidDataException("Script diferente do pacote. Extraia novamente o DiskMargin completo.");
            return file;
        }
        catch { file.Dispose(); throw; }
    }

    private static async Task<string> RunAsync(string? plan, CancellationToken token)
    {
        using var script = OpenChecked(plan == null ? Simulate : Verify);
        using var helper = plan == null ? null : OpenChecked("Compartilhado.ps1");
        // Nunca interpolar caminhos ou dados do monitor no código do PowerShell.
        const string setup = """
            $ErrorActionPreference = 'Stop'
            [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

            """;
        var command = setup + (plan == null
            ? "& $env:DISKMARGIN_SCRIPT -Acao Simular"
            : """
              $a = ConvertFrom-Json -InputObject $env:DISKMARGIN_INPUT
              & $env:DISKMARGIN_SCRIPT -Caminhos ([string[]]$a.folders) -MargemGiB $a.margin -PicoGiB $a.peak
              """);
        var info = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"))
        {
            WorkingDirectory = ScriptDirectory,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8
        };
        foreach (var arg in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", command })
            info.ArgumentList.Add(arg);
        info.Environment["DISKMARGIN_SCRIPT"] = script.Name;
        if (plan != null) info.Environment["DISKMARGIN_INPUT"] = plan;

        token.ThrowIfCancellationRequested();
        using var child = Process.Start(info) ?? throw new IOException("Não foi possível iniciar o PowerShell.");
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
        limit.CancelAfter(TimeSpan.FromSeconds(60));
        using var stop = limit.Token.Register(() =>
        {
            try { if (!child.HasExited) child.Kill(); }
            catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }
        });
        var output = child.StandardOutput.ReadToEndAsync(limit.Token);
        var error = child.StandardError.ReadToEndAsync(limit.Token);
        await child.WaitForExitAsync(limit.Token);
        await Task.WhenAll(output, error);
        if (child.ExitCode != 0 || !string.IsNullOrWhiteSpace(await error))
            throw new InvalidDataException("Consulta recusada. Confira a política do PowerShell, as permissões e possíveis redirecionamentos.");
        return await output;
    }
}
