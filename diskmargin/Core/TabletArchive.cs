using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace DiskMargin;

public record TabletItem(string Hash, long Size, string Name)
{
    public override string ToString() => $"{Name} · {Display.Bytes(Size)} · {Hash[..10]}";
}

public sealed partial class TabletArchive
{
    public const long GiB = 1L << 30, Limit = 150 * GiB, Reserve = 120 * GiB;
    const int Chunk = 64 * 1024 * 1024;
    const string Root = "/sdcard/Download/DiskMargin";
    readonly string home, adb, serial, model;
    readonly CancellationToken token;
    readonly Action<string> progress;

    readonly Func<string[],string>? transport;

    internal TabletArchive(string folder, Func<string[],string> execute)
    {
        (home, adb, serial, model) = (folder, "", "usb", "test");
        progress = _ => { };
        transport = execute;
    }

    public static string Home => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Gerenciador-Espaco-SSD", "Tablet");

    public TabletArchive(string folder, Action<string> report, CancellationToken cancel)
    {
        home = folder;
        var config = File.ReadAllLines(Path.Combine(home, "device.txt"));
        if (config.Length != 3 || !Path.IsPathFullyQualified(config[0]) || !File.Exists(config[0])
            || !Path.GetFileName(config[0]).Equals("adb.exe", StringComparison.OrdinalIgnoreCase)
            || !Regex.IsMatch(config[1], "^[A-Za-z0-9_-]+$") || string.IsNullOrWhiteSpace(config[2]))
            throw new InvalidDataException("Configuração inválida do tablet.");
        (adb, serial, model) = (config[0], config[1], config[2]);
        progress = report;
        token = cancel;
    }

    internal static bool Fits(long used, long free, long add) =>
        used >= 0 && free >= Reserve && add >= 0 && add <= Limit &&
        used <= Limit - add && free - Reserve >= add;

    string Run(params string[] args)
    {
        token.ThrowIfCancellationRequested();
        if (transport != null) return transport(args);
        var info = new ProcessStartInfo(adb) { UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var arg in new[] { "-s", serial }.Concat(args)) info.ArgumentList.Add(arg);
        using var proc = Process.Start(info) ?? throw new IOException("ADB indisponível.");
        var output = proc.StandardOutput.ReadToEndAsync();
        var errors = proc.StandardError.ReadToEndAsync();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromMinutes(3));
        try { proc.WaitForExitAsync(timeout.Token).GetAwaiter().GetResult(); }
        catch (OperationCanceledException)
        {
            if (!proc.HasExited) { proc.Kill(); proc.WaitForExit(); }
            token.ThrowIfCancellationRequested();
            throw new IOException("Tempo esgotado. Reconecte o tablet e repita.");
        }
        if (proc.ExitCode != 0)
            throw new IOException("Falha no ADB. Verifique o tablet, a autorização USB e o espaço. Repita a operação.");
        _ = errors.GetAwaiter().GetResult();
        return output.GetAwaiter().GetResult().Trim();
    }

    string Shell(string command) => Run("shell", command);

    void Identify()
    {
        if (Shell("getprop ro.product.model") != model || Shell("am get-current-user") != "0"
            || Shell("getprop ro.serialno") != serial)
            throw new IOException("Tablet ou perfil diferente do configurado.");
    }

    static long KiB(string line, int index)
    {
        var fields = line.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        if (fields.Length <= index || !long.TryParse(fields[index], out var value) || value < 0)
            throw new InvalidDataException("Medição de espaço inválida.");
        return checked(value * 1024);
    }

    (long used, long free) Space()
    {
        var used = KiB(Shell($"du -sk {Root}"), 0);
        var free = KiB(Shell("df -k /sdcard").Split('\n')[^1], 3);
        return (used, free);
    }

    public string Status()
    {
        Identify();
        var free = KiB(Shell("df -k /sdcard").Split('\n')[^1], 3);
        var used = KiB(Shell($"if test -d {Root}; then du -sk {Root}; else echo 0; fi"), 0);
        return $"{model} · {Display.Bytes(used)} de 150 GiB usados · {Display.Bytes(free)} livres no tablet";
    }

    static bool Valid(TabletItem item) => item.Size > 0 && item.Size <= Limit &&
        item.Hash != null && Regex.IsMatch(item.Hash, @"\A[A-F0-9]{64}\z") && !string.IsNullOrWhiteSpace(item.Name)
        && item.Name == Path.GetFileName(item.Name) && item.Name.IndexOfAny(Path.GetInvalidFileNameChars()) < 0;

    public static List<TabletItem> Catalog(string folder)
    {
        var result = new List<TabletItem>();
        if (Directory.Exists(folder))
            foreach (var file in Directory.EnumerateFiles(folder, "*.json"))
            {
                var item = JsonSerializer.Deserialize<TabletItem>(File.ReadAllText(file));
                if (item == null || !Valid(item) || item.Hash != Path.GetFileNameWithoutExtension(file))
                    throw new InvalidDataException("Registro de catálogo inválido.");
                result.Add(item);
            }
        return result.OrderBy(i => i.Name).ToList();
    }

    FileStream Lock() => File.Open(Path.Combine(home,"transfer.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
    static string Digest(Stream file) => Convert.ToHexString(SHA256.HashData(file));
    static string Block(string hash, int i) => $"{Root}/{hash}/{i:D5}.bin";

    public TabletItem Send(string source)
    {
        using var guard = Lock();
        Identify();
        using var input = File.Open(source, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (input.Length <= 0 || input.Length > Limit) throw new IOException("Tamanho fora do limite.");
        if (new DriveInfo(Path.GetPathRoot(home)!).AvailableFreeSpace < GiB + Chunk)
            throw new IOException("Reserve pelo menos 1 GiB e 64 MiB para preparar os blocos.");
        progress("Conferindo o arquivo local…");
        var item = new TabletItem(Digest(input), input.Length, Path.GetFileName(source));
        if (!Valid(item)) throw new InvalidDataException();
        input.Position = 0;
        string dir = $"{Root}/{item.Hash}";
        Shell($"mkdir -p {dir}");
        var tmp = Path.Combine(home, Guid.NewGuid().ToString("N") + ".part");
        var buf = new byte[Math.Min(input.Length, Chunk)];
        for (int i = 0; input.Position < item.Size; i++)
        {
            token.ThrowIfCancellationRequested();
            var path = Block(item.Hash, i);
            int count = (int)Math.Min(Chunk, item.Size - input.Position);
            input.ReadExactly(buf, 0, count);
            var sha = Convert.ToHexString(SHA256.HashData(buf.AsSpan(0, count)));
            progress($"Bloco {i+1} de {(item.Size+Chunk-1)/Chunk} · verificando cópia");
            if (Shell($"if test -f {path}; then sha256sum {path}; fi").StartsWith(sha, StringComparison.OrdinalIgnoreCase))
                continue;
            var (used, free) = Space();
            if (!Fits(used, free, item.Size - (long)i*Chunk + 1048576))
                throw new IOException("Limite de 150 GiB ou reserva de 120 GiB atingida.");
            try
            {
                using (var block = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write))
                    block.Write(buf, 0, count);
                var part = path + ".part";
                Run("push", "-Z", tmp, part);
                var remote = Shell($"sha256sum {part}").Split(' ')[0];
                if (!sha.Equals(remote, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Falha de integridade no tablet.");
                Shell($"mv -f {part} {path}");
            }
            finally { File.Delete(tmp); }
        }
        token.ThrowIfCancellationRequested();
        var final = Space();
        if (!Fits(final.used, final.free, 0)) throw new IOException("Reserva alterada durante a cópia.");
        var catalog = Path.Combine(home, item.Hash + ".json");
        try
        {
            File.WriteAllText(tmp, JsonSerializer.Serialize(item));
            File.Move(tmp, catalog, true);
        }
        finally { File.Delete(tmp); }
        return item;
    }

    public void Restore(TabletItem item, string destination)
    {
        if (!Valid(item) || File.Exists(destination) || Directory.Exists(destination))
            throw new IOException("Escolha um destino novo.");
        using var guard = Lock();
        Identify();
        var volume = Path.GetPathRoot(Path.GetFullPath(destination))!;
        if (new DriveInfo(Path.GetPathRoot(home)!).AvailableFreeSpace < Chunk + GiB ||
            !Path.IsPathFullyQualified(destination) || volume.StartsWith(@"\\") ||
            new DriveInfo(volume).AvailableFreeSpace < item.Size + Chunk + GiB)
            throw new IOException("Escolha um disco local com espaço para restaurar e 1 GiB de folga.");
        var partial = destination + "." + Guid.NewGuid().ToString("N") + ".part";
        var tmp = Path.Combine(home, Guid.NewGuid().ToString("N") + ".part");
        using (File.Open(partial, FileMode.CreateNew)) { }
        try
        {
            using (var output = File.Open(partial, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                for (int i = 0; output.Position < item.Size; i++)
                {
                    progress($"Restaurando bloco {i+1} de {(item.Size+Chunk-1)/Chunk}");
                    Run("pull", "-Z", Block(item.Hash,i), tmp);
                    using var block = File.OpenRead(tmp);
                    if (block.Length != Math.Min(Chunk, item.Size-output.Position))
                        throw new InvalidDataException("Bloco incompleto.");
                    block.CopyTo(output);
                }
                output.Position = 0;
                if (Digest(output) != item.Hash) throw new InvalidDataException("SHA-256 divergente. Restauração recusada.");
            }
            token.ThrowIfCancellationRequested();
            File.Move(partial, destination);
        }
        finally { File.Delete(tmp); File.Delete(partial); }
    }
}
