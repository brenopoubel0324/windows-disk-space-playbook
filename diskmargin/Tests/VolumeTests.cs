using System.Runtime.InteropServices;
using Xunit;

namespace DiskMargin;

public class VolumeTests
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateHardLink(string target, string source, IntPtr attributes);

    [Fact]
    public void ExcludesOnlyWindowsServicingTreeAndReportsIt()
    {
        if (!OperatingSystem.IsWindows()) return;
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var windows = Path.Combine(root.FullName, "Windows");
            var path = Path.Combine(windows, @"WinSxS\Temp\InFlight");
            foreach (var dir in new[] { path, path + "Backup", Path.Combine(root.FullName, "InFlight") })
                File.WriteAllBytes(Path.Combine(Directory.CreateDirectory(dir).FullName, "data"), new byte[8192]);
            var scan = VolumeInventory.ScanTree(root.FullName, DateTime.UtcNow, default, null, windows);
            Assert.Equal(2, scan.Files);
            Assert.Equal(path, scan.ExcludedPath);
            Assert.Contains(path, VolumeReport.Inventory(scan, root.FullName, 0, 0, DateTimeOffset.Now));
            Assert.Equal(3, VolumeInventory.Scan(root.FullName, DateTime.UtcNow).Files);
        }
        finally { root.Delete(true); }
    }

    [Fact]
    public void DoesNotSumParentAndChild()
    {
        var totals = new Dictionary<string, long>
        {
            [@"C:\"] = 200,
            [@"C:\A"] = 150,
            [@"C:\A\B"] = 140,
            [@"C:\Other"] = 50
        };
        var rows = VolumeReport.Largest(totals, @"C:\").ToArray();
        Assert.Equal(new[] { @"C:\A\B", @"C:\Other" }, rows.Select(x => x.Key));
    }

    [Fact]
    public void NtfsCountsOneAllocationAndCanCancel()
    {
        if (!OperatingSystem.IsWindows()) return;
        var root = Directory.CreateTempSubdirectory("diskmargin-volume-");
        var file = Path.Combine(root.FullName, "prova.bin");
        var link = Path.Combine(root.FullName, "alias.bin");
        try
        {
            File.WriteAllBytes(file, new byte[131072]);
            Assert.True(CreateHardLink(link, file, IntPtr.Zero));
            var scan = VolumeInventory.Scan(root.FullName, DateTime.UtcNow);
            Assert.Equal(1, scan.Files);
            Assert.Equal(1, scan.Duplicates);
            Assert.Equal(0, scan.Errors);
            Assert.Equal(scan.Allocated, scan.Totals[root.FullName]);
            Assert.InRange(scan.Allocated, 1, 131072);
            Assert.Throws<OperationCanceledException>(() => VolumeInventory.Scan(root.FullName, DateTime.UtcNow, new CancellationToken(true)));
            Assert.True(File.Exists(file) && File.Exists(link));
        }
        finally { File.Delete(link); File.Delete(file); root.Delete(); }
    }

    [Fact]
    public void ActivityIsBoundToItsFolderAndKeepsObservedGrowthSeparateFromIo()
    {
        if (!OperatingSystem.IsWindows()) return;
        var root = Directory.CreateTempSubdirectory("diskmargin-events-");
        var file = Path.Combine(root.FullName, "prova.txt");
        try
        {
            using var activity = new Activity(root.FullName);
            File.WriteAllText(file, "abc");
            Assert.True(SpinWait.SpinUntil(() => activity.HasObserved(file), TimeSpan.FromSeconds(8)));
            File.AppendAllText(file, "0123456789");
            activity.Sample();
            activity.Dispose();
            Assert.True(activity.Growth[file] >= 10);
            var report = VolumeReport.Window(activity, -1024, DateTimeOffset.Now, DateTimeOffset.Now);
            Assert.Contains("não comprova autoria", report);
            Assert.Contains(root.FullName, report);
            activity.Growth[@"C:\app\src\main\assets\required.apk"] = 100;
            Assert.DoesNotContain("Nova-Bancada", VolumeReport.Window(activity, 0, default, default));
            activity.Growth[@"C:\repo\artifacts\v2\history.APK"] = 200;
            activity.Growth[@"C:\repo\test-fixtures\upgrade.apk"] = 300;
            Assert.Contains("2 arquivos", VolumeReport.Window(activity, 0, default, default));
            Assert.True(File.Exists(file));
        }
        finally { File.Delete(file); root.Delete(); }
    }
}
