using System.Text.Json;
using Xunit;

namespace DiskMargin;

public class Contracts
{
    [Fact]
    public void CleanupHistorySeparatesMissingEvidenceAndObservedDelta()
    {
        Assert.Contains("Sem histórico", Display.CleanupReport(Sample, Now));
        var blocked = new CleanupEvent(Now, "Gradle", "Bloqueada", null, null, null);
        var done = new CleanupEvent(Now.AddHours(-1), "Gradle", "Limpeza realizada", 3, DiskPlan.GiB, -DiskPlan.GiB);
        var report = Display.CleanupReport(Sample with { RetomarGradle = true, UltimaRetomadaGradle = blocked,
            LimpezasGradle = [done], HistoricoLimpezas = [null, blocked, blocked with { HorarioUtc = Now.AddHours(1), Situacao = "futuro" }] }, Now);
        Assert.Contains("Bloqueada", report);
        Assert.Contains("arquivos removidos: 3", report);
        Assert.Contains("saldo livre -1,00 GiB", report);
        Assert.DoesNotContain("futuro", report);
    }

    private static string FileText(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));
    private static MonitorState Sample => SampleData.Read().State!;
    private static readonly DateTimeOffset Now = SampleData.Now;

    [Fact]
    public void CombinedMeasurementsDoNotLookInstantaneous()
    {
        var area = new AreaEntry("TestesGradle", DiskPlan.GiB, null, null, null, true, Now.AddMinutes(-5));
        Assert.Contains("lote iniciado", Display.AreaValue(area));
        Assert.DoesNotContain("lote iniciado", Display.AreaValue(area with { EmLote = false }));
        Assert.Contains("Incompleta", Display.AreaValue(area with { BytesLogicos = null }));
    }

    [Fact]
    public void UnknownCauseAndLimitingVolumeAreIndependent()
    {
        var s = Sample with
        {
            HorarioUtc = Now, LivreBytes = 36 * DiskPlan.GiB, QuedaEmAte30MinGiB = 8,
            UltimaQuedaPorArea = new(Now, 8, [], ["BancadasGit", "TestesGradle"], Now.AddMinutes(-20)),
            UltimaAnaliseUtc = Now, CandidatosGiB = 0
        };
        var text = Display.DropReport(s, Now);
        Assert.Contains("Origem indeterminada", text);
        Assert.Contains("Bancadas Git", text);
        Assert.Contains("Testes Gradle", text);
        Assert.Contains(Display.Time(Now.AddMinutes(-20)), text);
        Assert.Contains("0,00 GiB estimado", Display.CandidateReport(s, Now));
        var plans = DiskPlan.Parse(FileText("plan.json"), Roots, 30, 8);
        Assert.Contains("1 byte", Display.PlanResult(plans));
        Assert.Contains(plans[1].Volume, Display.PlanResult(plans));
        Assert.Contains("Margem exata", Display.PlanResult([plans[0]]));
        Assert.Contains("Déficit de 2,00 GiB", Display.PlanResult([plans[0] with { LivreBytes = s.LivreBytes.Value, Liberado = false }]));
    }

    [Fact]
    public void IncompleteCoverageDoesNotBecomeZero()
    {
        var s = Sample with { HorarioUtc = Now, UltimaAnaliseUtc = Now, CandidatosGiB = 0 };
        foreach (var changed in new[] {
            s with { FalhasBusca = ["Lab"] }, s with { FalhasBusca = null },
            s with { Adiamento = "Emulador ativo" }, s with { CandidatosGiB = null },
            s with { UltimaAnaliseUtc = null }, s with { UltimaAnaliseUtc = Now.AddMinutes(-16) },
            s with { UltimaAnaliseUtc = Now.AddMinutes(1) }, s with { HorarioUtc = null },
            s with { HorarioUtc = Now.AddMinutes(1) } })
        {
            var result = Display.CandidateReport(changed, Now);
            Assert.Contains("inconclusiva", result);
            Assert.DoesNotContain("0,00 GiB", result);
        }
        var scan = new Scan(@"C:\", ["Pixel"], [], 0, []);
        Assert.Throws<InvalidDataException>(() => Scan.Parse(JsonSerializer.Serialize(scan with { CandidatosGiB = 2 })));
        Assert.Throws<InvalidDataException>(() => Scan.Parse(JsonSerializer.Serialize(scan with { Avds = [""] })));
        Assert.Contains("Nenhum candidato", Display.ScanReport(scan));
        Assert.DoesNotContain("Nenhum candidato", Display.ScanReport(scan with { FalhasBusca = ["Lab"] }));
        Assert.DoesNotContain("Nenhum candidato", Display.ScanReport(scan with { Avds = [] }));
    }

    [Fact]
    public void DropRespectsTimestampsAndClearsWhenMonitorDisappears()
    {
        var old = Sample.UltimaQuedaPorArea!;
        Assert.Contains("início indisponível", Display.DropReport(Sample, Now));
        Assert.Contains("Sem acesso", Display.DropReport(Sample, Now));
        Assert.Contains("inválida", Display.DropReport(Sample with { UltimaQuedaPorArea = old with { ReferenciaUtc = Now } }, Now));
        Assert.Contains("inválida", Display.DropReport(Sample with { UltimaQuedaPorArea = old with { HorarioUtc = Now.AddMinutes(1) } }, Now));
        Assert.DoesNotContain("Testes Gradle", Display.DropReport(null, Now));
        Assert.Contains("Sem comparação por área", Display.DropReport(Sample with { UltimaQuedaPorArea = null }, Now));
    }
    private static readonly string[] Roots = [@"C:\", @"D:\"];

    [Fact]
    public void MissingMonitorDoesNotCreateFiles()
    {
        var path = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString(), "Estado.json");
        Assert.Null(Snapshot.Read(path).State);
        Assert.False(Directory.Exists(Path.GetDirectoryName(path)));
    }

    [Theory]
    [InlineData("null")]
    [InlineData("broken")]
    [InlineData("""{"Esquema":1}""")]
    [InlineData("""{"Esquema":2,"Volume":"C:\\","LivreBytes":-1}""")]
    [InlineData("""{"Esquema":2,"Volume":"\\\\remote","LivreBytes":1}""")]
    [InlineData("""{"Esquema":2,"Volume":"D:\\"}""")]
    public void BadStateHasNoReading(string input)
    {
        var snapshot = Snapshot.Parse(input);
        Assert.Null(snapshot.State);
        Assert.NotNull(snapshot.Error);
    }

    [Fact]
    public void TimestampsAreIndependent()
    {
        var s = Sample;
        var t = s.HorarioUtc!.Value;
        Assert.DoesNotContain("desatualizado", Display.Age(t, t.AddMinutes(10)));
        Assert.Contains("desatualizado", Display.Age(t, t.AddMinutes(10).AddTicks(1)));
        Assert.Contains("futura", Display.Age(t, t.AddSeconds(-1)));
        Assert.Contains("desatualizado", Display.Age(s.UltimaAnaliseUtc, t, 15));
        var bad = Snapshot.Parse(FileText("sample.json").Replace("2026-05-08T16:00:00Z", "??")).State!;
        Assert.Null(bad.HorarioUtc);
        Assert.NotNull(bad.MedicaoAreas?.HorarioUtc);
    }

    [Fact]
    public void TrimCanExpireBeforeOneDay()
    {
        var trim = Sample.Otimizacao! with { ConsultaUtc = Now.AddMinutes(-6), ReverUtc = Now.AddMinutes(-1) };
        Assert.Contains("desatualizada", Display.TrimAge(trim, Now));
        Assert.DoesNotContain("desatualizada", Display.TrimAge(trim, Now.AddMinutes(-2)));
    }

    [Fact]
    public void TrimAlertsSurviveParsingAlongsideTheOverallStatus()
    {
        const string json = """
            {"Volume":"C:\\","Esquema":2,"LivreBytes":42,"Otimizacao":{
              "Situacao":"GerenciadoPeloWindows","Falha":"Erro do Agendador","Atrasada":true,
              "Motivo":"Processo ativo","UltimoSucessoUtc":"2026-04-01T14:00:00Z","ConsultaUtc":"2026-05-06T16:00:00Z"}}
            """;
        var report = Display.TrimReport(Snapshot.Parse(json).State!.Otimizacao, Now);
        Assert.Contains("Gerenciado pelo Windows", report);
        Assert.Contains("Erro do Agendador", report);
        Assert.Contains("14 dias", report);
        Assert.Contains("Processo ativo", report);
        Assert.Contains("Última confirmação", report);
        Assert.Contains("desatualizado", report);
    }

    [Fact]
    public void TrimWithNoAlertsDoesNotInventWarnings()
    {
        var report = Display.TrimReport(Sample.Otimizacao, Now);
        Assert.Contains("Aguardando confirmação", report);
        Assert.DoesNotContain("Falha registrada", report);
        Assert.DoesNotContain("atrasada", report);
        Assert.Contains("Sem consulta", Display.TrimReport(null, Now));
    }

    [Fact]
    public void EightLocalDaysKeepGapsAndActualZeroes()
    {
        var s = Sample;
        var week = s.Week(MonitorState.Free, Now);
        Assert.Equal(8, week.Length);
        Assert.Equal(7, week.Count(day => day.Reading != null));
        Assert.Equal(s.LivreBytes, week[^1].Reading?.Ultimo);
        Assert.Null(week[3].Reading);
        var logical = s.Week("TestesGradle", Now);
        Assert.Equal(0L, logical[0].Reading?.Ultimo);
        Assert.Equal(3 * DiskPlan.GiB, logical[^1].Reading?.Ultimo);
        Assert.All(s.Week(MonitorState.Free, Now.AddDays(8)), day => Assert.Null(day.Reading));
    }

    [Theory]
    [InlineData("UTC", 0)]
    [InlineData("America/Sao_Paulo", -3)]
    [InlineData("Asia/Tokyo", 9)]
    [InlineData("Pacific/Kiritimati", 14)]
    [InlineData("Pacific/Pago_Pago", -11)]
    public void MidnightSplitsReadingsByTheMonitorsCalendar(string id, int offset)
    {
        var zone = TimeZoneInfo.FindSystemTimeZoneById(id);
        var midnight = new DateTimeOffset(2026, 5, 8, 0, 0, 0, TimeSpan.FromHours(offset)).ToUniversalTime();
        var state = Sample with
        {
            HistoricoDiario = [
                new(MonitorState.Free, "2026-05-07", 123, midnight.AddSeconds(-1)),
                new(MonitorState.Free, "2026-05-08", 0, midnight)
            ]
        };
        var before = state.Week(MonitorState.Free, midnight.AddSeconds(-1), zone);
        Assert.Equal(new DateOnly(2026, 5, 7), before[^1].Date);
        Assert.Equal(123L, before[^1].Reading?.Ultimo);
        var after = state.Week(MonitorState.Free, midnight, zone);
        Assert.Equal(new DateOnly(2026, 5, 8), after[^1].Date);
        Assert.Equal(123L, after[^2].Reading?.Ultimo);
        Assert.Equal(0L, after[^1].Reading?.Ultimo);
    }

    [Fact]
    public void HistoryRejectsAReadingFromAnotherLocalDate()
    {
        var midnight = new DateTimeOffset(Now.LocalDateTime.Date).ToUniversalTime();
        var entry = new DayEntry(MonitorState.Free, "2026-05-08", 42, midnight);
        var correct = Sample with { HistoricoDiario = [entry] };
        var wrong = Sample with { HistoricoDiario = [entry with { HorarioUtc = midnight.AddTicks(-1) }] };
        Assert.Equal(entry, correct.Week(MonitorState.Free, Now)[^1].Reading);
        Assert.Null(wrong.Week(MonitorState.Free, Now)[^1].Reading);
        Assert.Null(wrong.Week(MonitorState.Free, Now)[^2].Reading);
    }

    [Fact]
    public void FutureAndDuplicateSamplesDoNotCount()
    {
        var today = new DayEntry(MonitorState.Free, "2026-05-08", 30, Now);
        var duplicate = Sample with { HistoricoDiario = [today, today] };
        var future = Sample with { HistoricoDiario = [today with { HorarioUtc = Now.AddHours(1) }] };
        Assert.Null(duplicate.Week(MonitorState.Free, Now)[^1].Reading);
        Assert.Null(future.Week(MonitorState.Free, Now)[^1].Reading);
    }

    [Fact]
    public void PartialDataAndNegativeNetChangeArePreserved()
    {
        var s = Sample;
        var partial = s.Areas.Single(a => a.Area == "TempUsuario");
        Assert.Null(partial.BytesLogicos);
        Assert.Contains("Sem acesso", Display.AreaValue(partial));
        Assert.Contains("última válida 1,00 GiB", Display.AreaValue(partial));
        Assert.Equal("-1,00 GiB", Display.Delta(s.UltimaLimpeza!.VariacaoLivreBytes!.Value));
        Assert.Equal("Aguardando confirmação", Display.Name(s.Otimizacao?.Situacao));
        Assert.Contains("BancadasGit", s.UltimaQuedaPorArea!.AreasSemComparacao!);
    }

    [Fact]
    public void TempOnASeparateDriveCannotBeOmittedWhenTmpIsOnWindows()
    {
        var paths = DiskPlan.IncludeTemporaryFolders([@"C:\Projeto"], @"D:\Temp", @"C:\Tmp");
        Assert.Contains(@"D:\Temp", paths);
        Assert.Contains(@"C:\Tmp", paths);
        var roots = paths.Select(p => p[..3]).ToArray();
        var plans = DiskPlan.Parse(FileText("plan.json"), roots, 30, 8);
        Assert.False(plans.Single(p => p.Volume == @"D:\").Liberado);
        var incomplete = JsonSerializer.Serialize(plans.Take(1));
        Assert.Throws<InvalidDataException>(() => DiskPlan.Parse(incomplete, roots, 30, 8));
    }

    [Fact]
    public void TemporaryFoldersAreDeduplicatedAndHaveAFallback()
    {
        string[] selected = [@"C:\Projeto"];
        Assert.Equal(2, DiskPlan.IncludeTemporaryFolders(selected, @"D:\Temp", @"d:\TEMP").Length);
        Assert.Contains(@"D:\Temp", DiskPlan.IncludeTemporaryFolders(selected, @"D:\Temp", null));
        Assert.Contains(@"E:\Tmp", DiskPlan.IncludeTemporaryFolders(selected, "", @"E:\Tmp"));
        Assert.Contains(Path.GetTempPath(), DiskPlan.IncludeTemporaryFolders(selected, null, ""));
    }

    [Fact]
    public void OneByteShortFailsEvenIfAnotherDriveHasCapacity()
    {
        var plans = DiskPlan.Parse(FileText("plan.json"), [@"C:\", @"c:\", @"D:\"], 30, 8);
        Assert.True(plans[0].Liberado);
        Assert.False(plans[1].Liberado);
        Assert.Equal(1, plans[1].NecessarioBytes - plans[1].LivreBytes);
    }

    [Fact]
    public void RejectMissingExtraDuplicateAndInconsistentVolumes()
    {
        var text = FileText("plan.json");
        Assert.Throws<InvalidDataException>(() => DiskPlan.Parse(text, [.. Roots, @"E:\"], 30, 8));
        Assert.Throws<InvalidDataException>(() => DiskPlan.Parse(text, [@"C:\"], 30, 8));
        Assert.Throws<InvalidDataException>(() => DiskPlan.Parse(text.Replace("D:", "C:"), Roots, 30, 8));
        Assert.Throws<InvalidDataException>(() => DiskPlan.Parse(text.Replace("false", "true"), Roots, 30, 8));
        Assert.Throws<InvalidDataException>(() => DiskPlan.Parse(text, Roots, 1, 37));
        Assert.Throws<JsonException>(() => DiskPlan.Parse("[]...", Roots, 30, 8));
    }

    [Fact]
    public void ScanKeepsPartialCoverage()
    {
        const string json = """{"Volume":"C:\\","FalhasBusca":["Lab"],"Avds":["Pixel"],"CandidatosGiB":2.5,"Arquivos":[{"Laboratorio":"A","Avd":"Pixel","GiB":2.5}]}""";
        var result = Scan.Parse(json);
        Assert.Single(result.FalhasBusca);
        Assert.Equal(2.5m, Assert.Single(result.Arquivos).GiB);
        Assert.Throws<InvalidDataException>(() => Scan.Parse("{}"));
    }
}
