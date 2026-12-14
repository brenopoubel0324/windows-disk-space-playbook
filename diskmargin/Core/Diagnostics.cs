using System.Text.Json;
using System.Text.Json.Serialization;

namespace DiskMargin;

public record DiskPlan(string Volume, [property: JsonRequired] long LivreBytes, long MargemBytes, long PicoBytes,
    long NecessarioBytes, bool? Liberado)
{
    public const long GiB = 1L << 30;
    [JsonIgnore] public long Balance => LivreBytes - NecessarioBytes;
    public static bool IsRoot(string? path) => path is { Length: 3 } && char.IsAsciiLetter(path[0])
        && path[1] == ':' && path[2] == '\\';

    // Os executores usam TEMP. A pasta temporária do Windows pode vir de TMP em outro disco.
    public static string[] IncludeTemporaryFolders(string[] folders, string? temp, string? tmp)
    {
        var paths = new List<string>(folders);
        if (!string.IsNullOrEmpty(temp)) paths.Add(temp);
        if (!string.IsNullOrEmpty(tmp)) paths.Add(tmp);
        if (paths.Count == folders.Length) paths.Add(Path.GetTempPath());
        return paths.Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
    }

    public static DiskPlan[] Parse(string json, IEnumerable<string> roots, int margin, int peak)
    {
        var missing = roots.ToHashSet(StringComparer.OrdinalIgnoreCase);
        var plans = JsonSerializer.Deserialize<DiskPlan[]>(json);
        if (margin is < 1 or > 2048 || peak is < 1 or > 2048 || plans is not { Length: > 0 })
            throw new InvalidDataException("Simulação indisponível.");
        foreach (var p in plans)
        {
            if (p is null || !IsRoot(p.Volume) || !missing.Remove(p.Volume) || p.LivreBytes < 0 ||
                p.MargemBytes != margin * GiB || p.PicoBytes != peak * GiB ||
                p.NecessarioBytes != (margin + peak) * GiB || p.Liberado != (p.LivreBytes >= p.NecessarioBytes))
                throw new InvalidDataException("Resultado de espaço inconsistente.");
        }
        if (missing.Count != 0) throw new InvalidDataException("Falta a medição de um dos volumes.");
        return plans;
    }
}

public record Candidate(string Laboratorio, string Avd, decimal? GiB);
public record Scan(string Volume, string[] Avds, string[] FalhasBusca, decimal? CandidatosGiB, Candidate[] Arquivos)
{
    public static Scan Parse(string json)
    {
        var scan = JsonSerializer.Deserialize<Scan>(json);
        if (scan is not { Avds: not null, FalhasBusca: not null, Arquivos: not null, CandidatosGiB: >= 0 }
            || !DiskPlan.IsRoot(scan.Volume) || scan.Avds.Any(string.IsNullOrWhiteSpace)
            || scan.Arquivos.Length > scan.Avds.Length
            || (scan.Arquivos.Length == 0 && scan.CandidatosGiB > 0)
            || scan.Arquivos.Any(f => f is not { GiB: >= 0 } ||
                string.IsNullOrWhiteSpace(f.Laboratorio) || string.IsNullOrWhiteSpace(f.Avd)))
            throw new InvalidDataException("Resposta incompleta da busca de candidatos.");
        return scan;
    }
}
