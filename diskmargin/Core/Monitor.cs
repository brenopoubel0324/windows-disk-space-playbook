using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DiskMargin;

public record MonitorState(
    int Esquema, string? Volume, DateTimeOffset? HorarioUtc, long? LivreBytes,
    string? Situacao, decimal? QuedaEmAte30MinGiB, DayEntry?[]? HistoricoDiario,
    Measurement? MedicaoAreas, Drop? UltimaQuedaPorArea, string[]? FalhasBusca,
    decimal? CandidatosGiB, DateTimeOffset? UltimaAnaliseUtc, string? Adiamento,
    Cleanup? UltimaLimpeza, TrimStatus? Otimizacao, bool? RetomarGradle = null,
    CleanupEvent? UltimaRetomadaGradle = null, CleanupEvent?[]? HistoricoLimpezas = null,
    bool? LimpezaAtiva = null, CleanupEvent?[]? LimpezasGradle = null)
{
    public const string Free = "LivreBytes";
    public IEnumerable<AreaEntry> Areas => (MedicaoAreas?.Areas ?? []).OfType<AreaEntry>()
        .Where(a => !string.IsNullOrWhiteSpace(a.Area));
    private IEnumerable<DayEntry> History => (HistoricoDiario ?? []).OfType<DayEntry>()
        .Where(d => !string.IsNullOrWhiteSpace(d.Area));

    public string[] Series => History.Select(d => d.Area).Concat(Areas.Select(a => a.Area))
        .Where(a => a != Free).Distinct().Order().Prepend(Free).ToArray();

    public PointDay[] Week(string area, DateTimeOffset now) => Week(area, now, TimeZoneInfo.Local);

    public PointDay[] Week(string area, DateTimeOffset now, TimeZoneInfo zone)
    {
        // O monitor agrupa por data local. Não preencher lacunas com o último valor.
        DateOnly LocalDate(DateTimeOffset instant) => DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(instant, zone).DateTime);
        var today = LocalDate(now);
        var entries = History.Where(d => d.Area == area).ToLookup(d => d.Dia);
        return Enumerable.Range(-7, 8).Select(offset =>
        {
            var date = today.AddDays(offset);
            var rows = entries[date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)];
            var row = rows.Count() == 1 ? rows.First() : null;
            var valid = row is { Ultimo: >= 0, HorarioUtc: { } at } && at <= now
                && LocalDate(at) == date;
            return new PointDay(date, valid ? row : null);
        }).ToArray();
    }
}

public record PointDay(DateOnly Date, DayEntry? Reading);
public record DayEntry(string Area, string Dia, long? Ultimo, DateTimeOffset? HorarioUtc);
public record Measurement(DateTimeOffset? HorarioUtc, AreaEntry?[]? Areas);
public record AreaEntry(string Area, long? BytesLogicos, string? Motivo, long? UltimoValido, DateTimeOffset? UltimoValidoUtc,
    bool EmLote = false, DateTimeOffset? InicioLoteUtc = null);
public record Drop(DateTimeOffset? HorarioUtc, decimal? QuedaLivreGiB, Growth?[]? Areas, string[]? AreasSemComparacao,
    DateTimeOffset? ReferenciaUtc = null);
public record Growth(string Area, decimal? AumentoLogicoGiB);
public record Cleanup(DateTimeOffset? HorarioUtc, long? VariacaoLivreBytes);
public record CleanupEvent(DateTimeOffset? HorarioUtc, string? Origem, string? Situacao,
    long? ArquivosRemovidos, long? BytesLogicosRemovidos, long? VariacaoLivreBytes);
public record TrimStatus(string? Situacao, DateTimeOffset? ConsultaUtc, DateTimeOffset? UltimoSucessoUtc,
    string? Motivo, DateTimeOffset? ReverUtc, string? Falha, bool? Atrasada);

public record Snapshot(MonitorState? State, string? Error)
{
    public static Snapshot Read(string path)
    {
        try
        {
            using var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (file.Length > 16 * 1024 * 1024)
                return new(null, "Registro muito grande para abrir com segurança.");
            return Parse(new StreamReader(file).ReadToEnd());
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException)
        {
            return new(null, "Sem registro do monitor. O espaço livre e a simulação continuam disponíveis.");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return new(null, "Não foi possível ler Estado.json. Confira o acesso e atualize.");
        }
    }

    public static Snapshot Parse(string json)
    {
        try
        {
            var state = JsonSerializer.Deserialize<MonitorState>(json, new JsonSerializerOptions
            {
                Converters = { new TimestampConverter() }
            });
            return state switch
            {
                null => new(null, "Registro vazio."),
                { Esquema: not 2 } => new(null, "Versão de Estado.json incompatível. Esperado esquema 2."),
                { LivreBytes: null or < 0 } => new(null, "Registro incompleto. Espaço livre inválido."),
                _ when !DiskPlan.IsRoot(state.Volume) => new(null, "Volume do monitor inválido."),
                _ => new(state, null)
            };
        }
        catch (JsonException) { return new(null, "Estado.json inválido. Aguarde a próxima medição."); }
    }

    // Uma data inválida não deve invalidar outras seções independentes.
    private sealed class TimestampConverter : JsonConverter<DateTimeOffset?>
    {
        public override DateTimeOffset? Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options)
        {
            if (reader.TokenType == JsonTokenType.String && reader.TryGetDateTimeOffset(out var value))
                return value;
            reader.Skip();
            return null;
        }

        public override void Write(Utf8JsonWriter writer, DateTimeOffset? value, JsonSerializerOptions options)
            => throw new NotSupportedException();
    }
}
