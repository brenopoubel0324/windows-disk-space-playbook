using System.Text.Json;
using Xunit;

namespace DiskMargin;

public class TabletTests
{
    [Fact]
    public void QuotaAndReserveAreIndependentAndIncludeIncompleteData()
    {
        const long g = TabletArchive.GiB;
        Assert.True(TabletArchive.Fits(149*g, 121*g, g));
        Assert.False(TabletArchive.Fits(149*g+1, 200*g, g));
        Assert.False(TabletArchive.Fits(0, 121*g-1, g));
        Assert.False(TabletArchive.Fits(-1, 300*g, 1));
        Assert.False(TabletArchive.Fits(1, long.MaxValue, long.MaxValue));
        Assert.False(TabletArchive.Fits(151*g, 250*g, 0));
    }

    [Fact]
    public void OnlyCompletedEntriesWithMatchingIdentityCanBeRestored()
    {
        var dir = Directory.CreateTempSubdirectory();
        var item = new TabletItem(new string('A',64), 123, "cópia.zip");
        var json = Path.Combine(dir.FullName, item.Hash + ".json");
        var part = json + ".part";
        try
        {
            File.WriteAllText(part, JsonSerializer.Serialize(item));
            Assert.Empty(TabletArchive.Catalog(dir.FullName));
            File.Move(part, json);
            Assert.Equal(item, Assert.Single(TabletArchive.Catalog(dir.FullName)));
            foreach (var bad in new[] { item with { Hash = new string('B',64) },
                item with { Name = "../test" }, item with { Size = -1 } })
            {
                File.WriteAllText(json, JsonSerializer.Serialize(bad));
                Assert.Throws<InvalidDataException>(() => TabletArchive.Catalog(dir.FullName));
            }
        }
        finally { File.Delete(json); File.Delete(part); dir.Delete(); }
    }
}
