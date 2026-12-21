using System;
using System.IO;
using System.Diagnostics;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace DiskMargin
{
    public sealed class Activity : IDisposable
    {
        [StructLayout(LayoutKind.Sequential)]
        struct Io { public ulong Reads, Writes, Other, InBytes, OutBytes, OtherBytes; }
        [DllImport("kernel32.dll")] static extern SafeProcessHandle OpenProcess(uint rights, bool inherit, int id);
        [DllImport("kernel32.dll")] static extern bool GetProcessIoCounters(SafeProcessHandle h, out Io io);
        readonly object gate = new object();
        FileSystemWatcher? watcher;
        readonly Dictionary<string, long> start = new Dictionary<string, long>();
        public Dictionary<string, long> Writes = new Dictionary<string, long>();
        public Dictionary<string, long> Growth = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        readonly Dictionary<string, long> first = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        public Dictionary<string, long> Peaks = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        public volatile bool Incomplete;
        public int Denied;
        public Activity(string root)
        {
            Sample();
            watcher = new FileSystemWatcher(root);
            watcher.IncludeSubdirectories = true;
            watcher.InternalBufferSize = 65536;
            watcher.NotifyFilter = NotifyFilters.Size | NotifyFilters.FileName | NotifyFilters.LastWrite;
            watcher.Created += Changed;
            watcher.Changed += Changed;
            watcher.Error += delegate { Incomplete = true; };
            try { watcher.EnableRaisingEvents = true; } catch { watcher.Dispose(); throw; }
        }
        void Changed(object? sender, FileSystemEventArgs args)
        {
            lock (gate)
            {
                if (watcher == null) return;
                if (first.Count >= 30000) { Incomplete = true; return; }
                if (args.FullPath.Length == 0) return;
                try
                {
                    var f = new FileInfo(args.FullPath);
                    if ((f.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Offline | FileAttributes.Directory)) != 0) return;
                    long length = f.Length;
                    if (!first.ContainsKey(args.FullPath)) first[args.FullPath] = args.ChangeType == WatcherChangeTypes.Created ? 0 : length;
                    long change = length - first[args.FullPath];
                    if (change > 0 && (!Peaks.TryGetValue(args.FullPath, out long old) || change > old)) Peaks[args.FullPath] = change;
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
        public bool HasObserved(string file) { lock (gate) return first.ContainsKey(file); }
        public void Sample()
        {
            foreach (var p in Process.GetProcesses()) using (p)
            {
                try
                {
                    using (var h = OpenProcess(0x1000, false, p.Id))
                    {
                        Io io;
                        if (h.IsInvalid || !GetProcessIoCounters(h, out io)) { Denied++; continue; }
                        string key = p.ProcessName + " #" + p.Id + " " + p.StartTime.ToString("HH:mm:ss");
                        long old;
                        if (start.TryGetValue(key, out old)) Writes[key] = (long)io.OutBytes - old;
                        else start[key] = (long)io.OutBytes;
                    }
                }
                catch (InvalidOperationException) { Denied++; }
                catch (System.ComponentModel.Win32Exception) { Denied++; }
                catch (NotSupportedException) { Denied++; }
            }
        }
        public void Dispose()
        {
            var w = watcher;
            if (w == null) return;
            w.Dispose();
            lock (gate)
            {
                watcher = null;
                foreach (var pair in first)
                {
                    try
                    {
                        var f = new FileInfo(pair.Key);
                        if (f.Exists && f.Length > pair.Value) Growth[pair.Key] = f.Length - pair.Value;
                    }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }
        }
    }
}
