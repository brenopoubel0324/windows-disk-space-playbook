using System.IO.Compression;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace DiskMargin;

public record FolderVersion(Guid Id, string Name, DateTime Created, long Bytes)
{
    public override string ToString() => $"{Name} · {Created.ToLocalTime():g} · {Display.Bytes(Bytes)} · {Id.ToString("N")[..6]}";
}

public record FolderTransfer(FolderVersion Version, long Sent, int Packs);

public sealed partial class TabletArchive
{
    const string Remote = Root + "/v2";
    const int BlockSize = 8 << 20;
    record Entry(string Path, long Length, DateTime Modified, string Hash, List<string> Blocks);
    record Snapshot(FolderVersion Version, List<Entry> Entries, Dictionary<string,string> Index);
    record Stamp(string Path, long Length, DateTime Modified);
    string Versions => Path.Combine(home, "Versions");
    static bool Hex(string value) => Regex.IsMatch(value, @"\A[A-F0-9]{64}\z");

    [SupportedOSPlatform("windows")]
    static Snapshot ReadVersion(string path)
    {
        var data = ProtectedData.Unprotect(File.ReadAllBytes(path), null, DataProtectionScope.CurrentUser);
        var s = JsonSerializer.Deserialize<Snapshot>(data) ?? throw new InvalidDataException();
        if (s.Version.Id.ToString("N") != Path.GetFileNameWithoutExtension(path)
            || s.Index.Any(p => !Hex(p.Key) || !Hex(p.Value))) throw new InvalidDataException();
        return s;
    }

    [SupportedOSPlatform("windows")]
    public List<FolderVersion> History() => !Directory.Exists(Versions) ? [] :
        Directory.EnumerateFiles(Versions, "*.version").Select(p => ReadVersion(p).Version)
            .OrderByDescending(v => v.Created).ToList();

    internal static string Child(string root, string path)
    {
        if (Path.IsPathRooted(path) || path.Split('/', '\\').Any(p => p.Length == 0 ||
            p.EndsWith('.') || p.EndsWith(' ') || p.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
            p.Contains(':') || Regex.IsMatch(p, @"^(CON|PRN|AUX|NUL|COM\d|LPT\d)(\.|$)", RegexOptions.IgnoreCase)))
            throw new InvalidDataException("Nome inseguro no arquivo.");
        return Path.Combine(root, path);
    }

    static void CheckDirectory(string path)
    {
        for (var dir = new DirectoryInfo(path); dir != null; dir = dir.Parent)
            if (!dir.Exists || dir.Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw new IOException("Use uma pasta local sem links.");
    }

    IEnumerable<Stamp> Scan(string root, string dir)
    {
        foreach (var p in Directory.EnumerateFileSystemEntries(dir).Order(StringComparer.Ordinal))
        {
            token.ThrowIfCancellationRequested();
            var attr = File.GetAttributes(p);
            if ((attr & (FileAttributes.ReparsePoint | FileAttributes.Offline)) != 0)
                throw new IOException("A pasta contém um link ou arquivo offline.");
            var name = Path.GetRelativePath(root, p);
            Child(root, name);
            var folder = attr.HasFlag(FileAttributes.Directory);
            yield return new(name, folder ? -1 : new FileInfo(p).Length, File.GetLastWriteTimeUtc(p));
            if (folder) foreach (var item in Scan(root, p)) yield return item;
        }
    }

    [SupportedOSPlatform("windows")]
    public FolderTransfer SendFolder(string source)
    {
        using var guard = Lock();
        source = Path.TrimEndingDirectorySeparator(Path.GetFullPath(source));
        CheckDirectory(source);
        if (Path.GetPathRoot(source) == source || Path.GetFullPath(home).StartsWith(source + Path.DirectorySeparatorChar,
            StringComparison.OrdinalIgnoreCase) || source.Equals(Path.GetFullPath(home), StringComparison.OrdinalIgnoreCase))
            throw new IOException("Escolha uma pasta de dados fora do catálogo.");
        Identify();
        Directory.CreateDirectory(Versions);
        var available = Shell($"mkdir -p {Remote} && ls -1 {Remote}").Split('\n').Select(s => s.Trim()).ToHashSet();
        var known = new Dictionary<string,string>();
        foreach (var receipt in Directory.EnumerateFiles(Versions, "*.pack"))
        {
            var hash = Path.GetFileNameWithoutExtension(receipt);
            if (!Hex(hash) || !available.Contains(hash)) continue;
            var data = ProtectedData.Unprotect(File.ReadAllBytes(receipt), null, DataProtectionScope.CurrentUser);
            var blocks = JsonSerializer.Deserialize<Dictionary<string,string>>(data) ?? throw new InvalidDataException();
            foreach (var pair in blocks)
                if (pair.Value == hash && Hex(pair.Key)) known[pair.Key] = hash;
        }
        var inventory = Scan(source, source).ToList();
        var index = new Dictionary<string,string>();
        var entries = new List<Entry>();
        var pending = new Dictionary<string,byte[]>();
        long sent = 0, size = 0;
        int count = 0, buffered = 0;
        void Flush()
        {
            if (pending.Count == 0) return;
            using var zip = new MemoryStream();
            using (var archive = new ZipArchive(zip, ZipArchiveMode.Create, true))
                foreach (var pair in pending)
                {
                    using var stream = archive.CreateEntry(pair.Key, CompressionLevel.Fastest).Open();
                    stream.Write(pair.Value);
                }
            var bytes = ProtectedData.Protect(zip.ToArray(), null, DataProtectionScope.CurrentUser);
            var hash = Convert.ToHexString(SHA256.HashData(bytes));
            var (used, free) = Space();
            if (!Fits(used, free, bytes.Length + 4096)) throw new IOException("Limite ou reserva do tablet atingido.");
            progress($"Enviando lote {count+1} · {Display.Bytes(bytes.Length)}");
            var tmp = Path.Combine(Versions, Guid.NewGuid().ToString("N") + ".tmp");
            try
            {
                File.WriteAllBytes(tmp, bytes);
                var remote = $"{Remote}/{hash}";
                Run("push", "-Z", tmp, remote + ".part");
                if (Shell($"sha256sum {remote}.part").Split(' ')[0].ToUpperInvariant() != hash)
                    throw new InvalidDataException("Lote divergente no tablet.");
                Shell($"mv {remote}.part {remote}");
                var receipt = pending.Keys.ToDictionary(k => k, k => hash);
                SaveRecord(tmp, Path.Combine(Versions, hash + ".pack"), receipt);
                foreach (var k in pending.Keys) known[k] = index[k] = hash;
                sent += bytes.Length;
                count++;
                buffered = 0;
                pending.Clear();
            }
            finally { File.Delete(tmp); }
        }
        var buffer = new byte[BlockSize];
        foreach (var item in inventory)
        {
            token.ThrowIfCancellationRequested();
            var blocks = new List<string>();
            using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            if (item.Length >= 0)
            {
                using var input = File.OpenRead(Child(source, item.Path));
                int n;
                while ((n = input.ReadAtLeast(buffer, BlockSize, false)) > 0)
                {
                    token.ThrowIfCancellationRequested();
                    digest.AppendData(buffer, 0, n);
                    var key = Convert.ToHexString(SHA256.HashData(buffer.AsSpan(0, n)));
                    blocks.Add(key);
                    if (known.TryGetValue(key, out var pack)) index[key] = pack;
                    else if (!pending.ContainsKey(key))
                    {
                        pending.Add(key, buffer[..n]);
                        buffered += n;
                        if (buffered >= 24 << 20 || pending.Count >= 4096) Flush();
                    }
                }
                if (input.Position != item.Length) throw new IOException("Origem alterada.");
                size = checked(size + item.Length);
            }
            entries.Add(new(item.Path, item.Length, item.Modified, Convert.ToHexString(digest.GetHashAndReset()), blocks));
        }
        Flush();
        if (!inventory.SequenceEqual(Scan(source, source))) throw new IOException("Origem alterada. Repita.");
        var version = new FolderVersion(Guid.NewGuid(), Path.GetFileName(source), DateTime.UtcNow, size);
        var path = Path.Combine(Versions, version.Id.ToString("N") + ".version");
        SaveRecord(path + ".tmp", path, new Snapshot(version, entries, index));
        return new(version, sent, count);
    }

    [SupportedOSPlatform("windows")]
    static void SaveRecord<T>(string temp, string path, T item)
    {
        try
        {
            File.WriteAllBytes(temp, ProtectedData.Protect(JsonSerializer.SerializeToUtf8Bytes(item), null, DataProtectionScope.CurrentUser));
            File.Move(temp, path);
        }
        finally { File.Delete(temp); }
    }

    [SupportedOSPlatform("windows")]
    public void RestoreFolder(Guid id, string destination)
    {
        using var guard = Lock();
        var s = ReadVersion(Path.Combine(Versions, id.ToString("N") + ".version"));
        destination = Path.GetFullPath(destination);
        var parent = Path.GetDirectoryName(destination) ?? throw new IOException();
        CheckDirectory(parent);
        if (Directory.Exists(destination) || File.Exists(destination)) throw new IOException("Destino já existe.");
        if (new DriveInfo(Path.GetPathRoot(parent)!).AvailableFreeSpace < checked(s.Version.Bytes + GiB))
            throw new IOException("Espaço insuficiente para restaurar.");
        Identify();
        var stage = Path.Combine(parent, ".restaurando-" + Guid.NewGuid().ToString("N"));
        var files = new List<string>();
        var dirs = new List<string>();
        var targets = new Dictionary<string,List<(string path,long offset)>>();
        Directory.CreateDirectory(stage);
        try
        {
            foreach (var entry in s.Entries)
            {
                token.ThrowIfCancellationRequested();
                var path = Child(stage, entry.Path);
                if (entry.Length < 0)
                {
                    Directory.CreateDirectory(path);
                    dirs.Add(path);
                    continue;
                }
                using var file = File.Open(path, FileMode.CreateNew);
                files.Add(path);
                file.SetLength(entry.Length);
                long offset = 0;
                foreach (var key in entry.Blocks)
                {
                    if (!targets.TryGetValue(key, out var list)) targets[key] = list = [];
                    list.Add((path, offset));
                    offset += BlockSize;
                }
            }
            var tmp = Path.Combine(stage, Guid.NewGuid().ToString("N") + ".part");
            foreach (var group in s.Index.GroupBy(p => p.Value))
            {
                progress($"Restaurando lote {group.Key[..8]}…");
                try
                {
                    Run("pull", "-Z", Remote + "/" + group.Key, tmp);
                    using (var stream = File.OpenRead(tmp))
                        if (stream.Length > Chunk || Digest(stream) != group.Key) throw new InvalidDataException("Lote divergente.");
                    using var plain = new MemoryStream(ProtectedData.Unprotect(File.ReadAllBytes(tmp), null, DataProtectionScope.CurrentUser));
                    using var zip = new ZipArchive(plain, ZipArchiveMode.Read);
                    foreach (var pair in group)
                    {
                        token.ThrowIfCancellationRequested();
                        using var input = (zip.GetEntry(pair.Key) ?? throw new InvalidDataException()).Open();
                        using var block = new MemoryStream();
                        input.CopyTo(block);
                        if (block.Length > BlockSize || Convert.ToHexString(SHA256.HashData(block.GetBuffer().AsSpan(0,(int)block.Length))) != pair.Key)
                            throw new InvalidDataException("Bloco divergente.");
                        foreach (var target in targets[pair.Key])
                        {
                            using var output = File.OpenWrite(target.path);
                            output.Position = target.offset;
                            block.WriteTo(output);
                        }
                    }
                }
                finally { File.Delete(tmp); }
            }
            foreach (var entry in s.Entries.AsEnumerable().Reverse())
            {
                token.ThrowIfCancellationRequested();
                var path = Child(stage, entry.Path);
                if (entry.Length >= 0)
                {
                    using var file = File.OpenRead(path);
                    if (file.Length != entry.Length || Digest(file) != entry.Hash)
                        throw new InvalidDataException("Arquivo restaurado divergente.");
                }
                if (entry.Length < 0) Directory.SetLastWriteTimeUtc(path, entry.Modified);
                else File.SetLastWriteTimeUtc(path, entry.Modified);
            }
            Directory.Move(stage, destination);
        }
        catch
        {
            foreach (var path in files) File.Delete(path);
            foreach (var path in dirs.AsEnumerable().Reverse()) Directory.Delete(path);
            Directory.Delete(stage);
            throw;
        }
    }
}
