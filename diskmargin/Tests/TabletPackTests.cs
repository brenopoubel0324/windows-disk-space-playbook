using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Runtime.Versioning;
using Xunit;

namespace DiskMargin;

public class TabletPackTests
{
    [Fact]
    public void ReadsLegacyAndAuthenticatedPacks()
    {
        if (OperatingSystem.IsWindows()) RoundTrip();
    }

    [SupportedOSPlatform("windows")]
    static void RoundTrip()
    {
        var data = RandomNumberGenerator.GetBytes(16000);
        var legacy = ProtectedData.Protect(data, null, DataProtectionScope.CurrentUser);
        Assert.Equal(data, TabletPack.Open(legacy));
        var pack = TabletPack.Seal(data);
        Assert.True(pack.AsSpan().StartsWith("DMPACK03"u8));
        Assert.False(pack.SequenceEqual(TabletPack.Seal(data)));
        Assert.Equal(data, TabletPack.Open(pack));
        Assert.Empty(TabletPack.Open(TabletPack.Seal([])));
        Assert.Throws<InvalidDataException>(() => TabletPack.Open(pack[..8]));
        var invalid = pack.ToArray();
        BinaryPrimitives.WriteInt32LittleEndian(invalid.AsSpan(8), int.MaxValue);
        Assert.Throws<InvalidDataException>(() => TabletPack.Open(invalid));
        var headerLength = pack.Length - data.Length - 16;
        foreach (int pos in new[] { headerLength - 1, headerLength, pack.Length - 1 })
        {
            var damaged = pack.ToArray();
            damaged[pos] ^= 1;
            Assert.Throws<AuthenticationTagMismatchException>(() => TabletPack.Open(damaged));
        }
    }
}
