using System;
using System.IO;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace DiskMargin
{
    public sealed class VolumeInventory
    {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr sec, uint mode, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GetFileInformationByHandleEx(SafeFileHandle h, int cls, IntPtr buffer, int length);

        public string? ExcludedPath { get; private set; }
        public long Files, Folders, Duplicates, Skipped, Errors, Allocated;
        public Dictionary<string, long> Totals = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        public Dictionary<string, long> Recent = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        public List<string> Gaps = new List<string>();
        HashSet<long> seen = new();
        void Gap(string path, int code)
        {
            Errors++;
            if (Gaps.Count < 60) Gaps.Add(code + " " + path);
        }
        // FILE_ID_BOTH_DIR_INFO on NTFS. Skip reparse points, including volume mounts.
        public static VolumeInventory Scan(string root, DateTime since, CancellationToken token = default, IProgress<long>? progress = null)
        {
            root = Path.GetFullPath(root);
            if (root.StartsWith(@"\\") || !Directory.Exists(root) ||
                (File.GetAttributes(root) & FileAttributes.ReparsePoint) != 0 ||
                new DriveInfo(Path.GetPathRoot(root)!).DriveFormat != "NTFS")
                throw new ArgumentException("Use uma pasta local NTFS sem redirecionamento.");
            return ScanTree(root, since, token, progress, Environment.GetFolderPath(Environment.SpecialFolder.Windows));
        }

        internal static VolumeInventory ScanTree(string root, DateTime since, CancellationToken token,
            IProgress<long>? progress, string windows)
        {
            string? inflight = string.IsNullOrEmpty(windows) ? null :
                Path.Combine(windows, @"WinSxS\Temp\InFlight");
            var result = new VolumeInventory();
            var cutoff = since.ToFileTimeUtc();
            var stack = new Stack<string>();
            stack.Push(root);
            const int cap = 65536;
            var buf = Marshal.AllocHGlobal(cap);
            try
            {
                while (stack.Count > 0)
                {
                    token.ThrowIfCancellationRequested();
                    if (result.Folders % 2048 == 0) progress?.Report(result.Folders);
                    string path = stack.Pop();
                    long direct = 0;
                    using (var h = CreateFile(@"\\?\" + path, 1, 7, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero))
                    {
                        if (h.IsInvalid) { result.Gap(path, Marshal.GetLastWin32Error()); continue; }
                        result.Folders++;
                        long lastId = 0;
                        string? lastName = null;
                        while (true)
                        {
                            token.ThrowIfCancellationRequested();
                            if (!GetFileInformationByHandleEx(h, 10, buf, cap))
                            {
                                int err = Marshal.GetLastWin32Error();
                                if (err != 18) result.Gap(path, err);
                                break;
                            }
                            int firstLen = Marshal.ReadInt32(buf, 60);
                            if (firstLen < 0 || firstLen > cap - 104 || (firstLen & 1) != 0) throw new InvalidDataException();
                            var firstId = Marshal.ReadInt64(buf, 96);
                            var firstName = Marshal.PtrToStringUni(IntPtr.Add(buf, 104), firstLen / 2);
                            if (lastId == firstId && lastName == firstName) { result.Gap(path, -2); break; }
                            lastId = firstId;
                            lastName = firstName;
                            int pos = 0;
                            while (true)
                            {
                                int next = Marshal.ReadInt32(buf, pos);
                                int attr = Marshal.ReadInt32(buf, pos + 56);
                                int len = Marshal.ReadInt32(buf, pos + 60);
                                if (len < 0 || len > cap - pos - 104 || (len & 1) != 0) throw new InvalidDataException();
                                if ((attr & 0x1400) != 0) result.Skipped++;
                                else if ((attr & 16) != 0)
                                {
                                    string name = Marshal.PtrToStringUni(IntPtr.Add(buf, pos + 104), len / 2)!;
                                    if (name != "." && name != "..")
                                    {
                                        var child = Path.Combine(path, name);
                                        if (child.Equals(inflight, StringComparison.OrdinalIgnoreCase))
                                            result.ExcludedPath = child;
                                        else stack.Push(child);
                                    }
                                }
                                else
                                {
                                    long size = Marshal.ReadInt64(buf, pos + 48);
                                    long id = Marshal.ReadInt64(buf, pos + 96);
                                    if (id == 0 || size < 0) result.Gap(path, -1);
                                    else if (size > 0 && !result.seen.Add(id)) result.Duplicates++;
                                    else
                                    {
                                        result.Files++;
                                        direct += size;
                                        if (size >= 33554432 || (size >= 8388608 && Marshal.ReadInt64(buf, pos + 24) >= cutoff))
                                        {
                                            string name = Marshal.PtrToStringUni(IntPtr.Add(buf, pos + 104), len / 2)!;
                                            result.Recent[Path.Combine(path, name)] = size;
                                        }
                                    }
                                }
                                if (next == 0) break;
                                if (next < 104 || next > cap - pos - 104) throw new InvalidDataException();
                                pos += next;
                            }
                        }
                    }
                    if (direct == 0) continue;
                    result.Allocated += direct;
                    for (string? p = path; p != null; p = Path.GetDirectoryName(p))
                    {
                        long before;
                        result.Totals.TryGetValue(p, out before);
                        result.Totals[p] = before + direct;
                        if (p.Equals(root, StringComparison.OrdinalIgnoreCase)) break;
                    }
                }
            }
            finally { Marshal.FreeHGlobal(buf); }
            result.seen = new();
            return result;
        }
    }
}
