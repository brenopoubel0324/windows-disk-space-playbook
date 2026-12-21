using System.Security.Cryptography;
using Xunit;

namespace DiskMargin;

public class IncrementalTests
{
    [Theory]
    [InlineData("../outside")]
    [InlineData(@"sub\..\outside")]
    [InlineData("a:stream")]
    [InlineData("CON.txt")]
    [InlineData("file.")]
    [InlineData("/absolute")]
    public void RejectsUnsafeNames(string name) =>
        Assert.Throws<InvalidDataException>(() => TabletArchive.Child("folder", name));

    [Fact]
    public void IncrementalVersionsAndCorruption()
    {
        if (OperatingSystem.IsWindows()) ExerciseVersions();
    }

    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    static void ExerciseVersions()
    {
        var temp = Directory.CreateTempSubdirectory();
        var root = temp.FullName;
        var remote = new Dictionary<string,byte[]>();
        string Execute(string[] args)
        {
            if (args[0] == "push") { remote[args[3]] = File.ReadAllBytes(args[2]); return ""; }
            if (args[0] == "pull") { File.WriteAllBytes(args[3], remote[args[2]]); return ""; }
            string cmd = args[1];
            var fields = cmd.Split(' ');
            if (cmd.StartsWith("mkdir")) return string.Join('\n',remote.Keys.Select(Path.GetFileName));
            if (cmd.StartsWith("sha256sum")) return Convert.ToHexString(SHA256.HashData(remote[fields[1]]));
            if (cmd.StartsWith("mv")) { remote.Add(fields[2], remote[fields[1]]); remote.Remove(fields[1]); return ""; }
            return cmd switch {
                "getprop ro.product.model" => "test",
                "am get-current-user" => "0",
                "getprop ro.serialno" => "usb",
                "df -k /sdcard" => "fs 0 0 400000000",
                _ when cmd.StartsWith("du ") => "0",
                _ => throw new InvalidOperationException(cmd)
            };
        }
        try
        {
            var source = temp.CreateSubdirectory("src").FullName;
            Directory.CreateDirectory(Path.Combine(source, "empty"));
            File.WriteAllText(Path.Combine(source, "old"), "first");
            var t = new TabletArchive(root, Execute);
            var first = t.SendFolder(source);
            Assert.Single(remote);
            File.Move(Path.Combine(source,"old"), Path.Combine(source,"new"));
            Assert.Equal(0, t.SendFolder(source).Sent);
            File.WriteAllText(Path.Combine(source, "added"), "another");
            var last = t.SendFolder(source);
            Assert.Equal(1, last.Packs);
            Assert.Equal(3, t.History().Count);
            t.RestoreFolder(first.Version.Id, Path.Combine(root,"original"));
            Assert.Equal("first", File.ReadAllText(Path.Combine(root,"original","old")));
            t.RestoreFolder(last.Version.Id, Path.Combine(root,"restored"));
            Assert.True(Directory.Exists(Path.Combine(root,"restored","empty")));
            Assert.Equal("another", File.ReadAllText(Path.Combine(root,"restored","added")));
            Assert.Throws<IOException>(() => t.RestoreFolder(last.Version.Id,source));
            remote.Values.First()[0] ^= 1;
            var bad = Path.Combine(root,"bad");
            Assert.Throws<InvalidDataException>(() => t.RestoreFolder(last.Version.Id,bad));
            Assert.False(Directory.Exists(bad));
            Assert.Empty(Directory.GetDirectories(root,".restaurando-*"));
            remote.Clear();
            Assert.True(t.SendFolder(source).Sent > 0);
        }
        finally { temp.Delete(true); }
    }
}
