// Disk scanning and the folder tree. No UI here.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;

sealed class Node
{
    public string Name; // the full path for the scanned root
    public Node Parent;
    public List<Node> Children; // null for a file, otherwise sorted from the largest
    public long Size, Modified, Used; // Used: the latest of opened, modified and created
    public int Files, Denied; // Denied: folders below (or this one) that could not be read

    public bool IsFolder { get { return Children != null; } }
    public string FullPath { get { return Parent == null ? Name : Join(Parent.FullPath, Name); } }

    // Path.Combine throws on names that Windows itself would not create but a disk can contain.
    public static string Join(string folder, string name) { return folder.EndsWith("\\") ? folder + name : folder + "\\" + name; }

    // Swaps a child for its rescanned version (null = deleted) and corrects the totals above it.
    public void Replace(Node old, Node fresh)
    {
        Children.Remove(old);
        old.Parent = null; // lists made earlier can tell that it is gone
        if (fresh != null) { fresh.Name = old.Name; fresh.Modified = old.Modified; fresh.Parent = this; Children.Add(fresh); }
        for (Node n = this; n != null; n = n.Parent)
        {
            n.Size += (fresh == null ? 0 : fresh.Size) - old.Size;
            n.Files += (fresh == null ? 0 : fresh.Files) - old.Files;
            n.Denied += (fresh == null ? 0 : fresh.Denied) - old.Denied;
            n.Sort();
        }
    }

    public void Sort() { Children.Sort((a, b) => b.Size.CompareTo(a.Size)); }

    public List<Node> LargestFiles(int count) { return Analysis.Largest(Analysis.AllFiles(this, false), count); }
}

// Something slow with a progress display and a stop button.
class Job
{
    public long Files, Bytes;
    public volatile bool Cancel;
}

// shortcut: hard-linked files (mostly C:\Windows\WinSxS) are counted once per link, read file IDs when exact Windows folder size matters
sealed class Scanner : Job
{
    public long Links, CloudFiles, CloudBytes, Encrypted; // things that a plain copy misses or breaks
    public int DeniedFolders;

    public Node Scan(string path)
    {
        var root = new Node { Name = path, Children = new List<Node>() };
        Fill(root, path, 0);
        DeniedFolders = root.Denied;
        return root;
    }

    void Fill(Node folder, string path, int depth)
    {
        if (Cancel) return;
        FindData d;
        long bytes = 0;
        // 1 = skip short names, 2 = large fetch
        IntPtr h = Native.FindFirstFileEx(Native.LongPath(Node.Join(path, "*")), 1, out d, 0, IntPtr.Zero, 2);
        if (h == (IntPtr)(-1))
        {
            if (Marshal.GetLastWin32Error() != 2) folder.Denied = 1; // 2: an empty drive has no entries at all
            return;
        }
        try
        {
            do
            {
                if (d.Name == "." || d.Name == "..") continue;
                // Junctions and symbolic links lead elsewhere; OneDrive folders are reparse points too, but hold real files.
                if ((d.Attributes & 0x400) != 0 && (d.ReparseTag & 0x20000000) != 0) { Interlocked.Increment(ref Links); continue; }
                var n = new Node { Name = d.Name, Parent = folder, Modified = (long)d.WriteHigh << 32 | d.WriteLow };
                n.Used = Math.Max(n.Modified, Math.Max((long)d.AccessHigh << 32 | d.AccessLow, (long)d.CreateHigh << 32 | d.CreateLow));
                if ((d.Attributes & 0x10) != 0) n.Children = new List<Node>();
                else
                {
                    n.Files = 1;
                    n.Size = (long)d.SizeHigh << 32 | d.SizeLow;
                    if ((d.Attributes & (0x1000 | 0x40000 | 0x400000)) != 0) { Interlocked.Increment(ref CloudFiles); Interlocked.Add(ref CloudBytes, n.Size); }
                    if ((d.Attributes & 0x4000) != 0) Interlocked.Increment(ref Encrypted);
                    // Sparse, compressed, offline and cloud-only files take less space than their length.
                    if ((d.Attributes & (0x200 | 0x800 | 0x1000 | 0x400000)) != 0)
                    {
                        uint high, low = Native.GetCompressedFileSize(Native.LongPath(Node.Join(path, d.Name)), out high);
                        if (low != uint.MaxValue || Marshal.GetLastWin32Error() == 0) n.Size = (long)high << 32 | low;
                    }
                    bytes += n.Size;
                }
                folder.Children.Add(n);
            } while (Native.FindNextFile(h, out d));
            if (Marshal.GetLastWin32Error() != 18) folder.Denied = 1; // 18: no more files; anything else is a read error
        }
        finally { Native.FindClose(h); }

        var folders = folder.Children.Where(n => n.IsFolder).ToList();
        Interlocked.Add(ref Files, folder.Children.Count - folders.Count);
        Interlocked.Add(ref Bytes, bytes);
        if (depth < 8) Parallel.ForEach(folders, n => Fill(n, Node.Join(path, n.Name), depth + 1));
        else foreach (Node n in folders) Fill(n, Node.Join(path, n.Name), depth + 1);

        foreach (Node n in folder.Children) { folder.Size += n.Size; folder.Files += n.Files; folder.Denied += n.Denied; }
        folder.Sort();
        folder.Children.TrimExcess();
    }
}

static class Files
{
    // Whole programs and Windows itself: their files look old or doubled, but are needed.
    static readonly string[] SystemAreas = { "windows", "program files", "program files (x86)", "programdata", "system volume information", "$recycle.bin", "recovery", "boot", "efi", "$winreagent" };
    public static bool IsSystemArea(string path)
    {
        var p = path.Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries);
        int first = path.StartsWith("\\\\") ? 2 : 1;
        return p.Length > first && SystemAreas.Contains(p[first].ToLowerInvariant());
    }

    static readonly string[] ProtectedTrees = { "system volume information", "$recycle.bin", "recovery", "boot", "efi", "$winreagent" };
    static readonly string[] ProtectedItems = { "program files", "program files (x86)", "programdata", "users", "documents and settings", "bootmgr", "pagefile.sys", "swapfile.sys", "hiberfil.sys" };

    // The rules look at the path only, so they also cover a customer's system disk connected under another letter.
    public static bool IsProtected(string path)
    {
        var all = path.Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries);
        // The shell drops trailing dots and spaces and would delete a different item.
        if (all.Any(x => x.EndsWith(".") || x.EndsWith(" "))) return true;
        var p = all.Skip(path.StartsWith("\\\\") ? 2 : 1).Select(x => x.ToLowerInvariant()).ToArray();
        if (p.Length == 0) return true;
        if (p[0] == "windows")
        {
            // Only the places where Windows keeps disposable files.
            if (p.Length == 2) return p[1] != "memory.dmp";
            if (p.Length > 2 && (p[1] == "temp" || p[1] == "minidump" || p[1] == "livekernelreports")) return false;
            return !(p.Length > 3 && p[1] == "softwaredistribution" && p[2] == "download");
        }
        return ProtectedTrees.Contains(p[0]) || p.Length == 1 && ProtectedItems.Contains(p[0]) || p.Length == 2 && p[0] == "users";
    }

    // Returns null on success, otherwise what went wrong. Callers must check IsGone: the shell can delete only a part.
    public static string Delete(IntPtr owner, IEnumerable<string> paths, bool permanently)
    {
        var op = new FileOperation
        {
            Owner = owner,
            Function = 3, // FO_DELETE
            From = string.Join("\0", paths) + "\0\0",
            // No second question from the shell, except when the item does not fit in the Recycle Bin.
            Flags = (ushort)(permanently ? 0x10 : 0x10 | 0x40 | 0x4000),
        };
        int error = Native.SHFileOperation(ref op);
        if (error == 0) return op.Aborted ? "Przerwano usuwanie." : null;
        return error == 0x78 || error == 5 ? "Brak dostępu." : error == 0x7C || error == 0x79 || error == 0xB7 ? "Nieprawidłowa lub zbyt długa ścieżka." : "Błąd Windows 0x" + error.ToString("X") + ".";
    }

    public static bool IsGone(string path)
    {
        if (Native.GetFileAttributes(Native.LongPath(path)) != uint.MaxValue) return false;
        int error = Marshal.GetLastWin32Error();
        return error == 2 || error == 3;
    }

    // A damaged file system can hold impossible dates.
    public static string Date(long fileTime)
    {
        try { return DateTime.FromFileTime(fileTime).ToString("g"); }
        catch (ArgumentOutOfRangeException) { return ""; }
    }

    // Same units as Windows Explorer: 1 GB = 1024 MB.
    public static string Format(long bytes)
    {
        string[] units = { "B", "KB", "MB", "GB", "TB" };
        double v = bytes;
        int u = 0;
        while (v >= 1000 && u < 4) { v /= 1024; u++; }
        return v.ToString(u == 0 || v >= 100 ? "0" : v >= 10 ? "0.0" : "0.00") + " " + units[u];
    }
}

[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
struct FindData
{
    public uint Attributes, CreateLow, CreateHigh, AccessLow, AccessHigh, WriteLow, WriteHigh, SizeHigh, SizeLow, ReparseTag, Reserved;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string ShortName;
}

[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
struct FileOperation
{
    public IntPtr Owner;
    public uint Function;
    public string From, To;
    public ushort Flags;
    [MarshalAs(UnmanagedType.Bool)] public bool Aborted;
    public IntPtr NameMappings;
    public string ProgressTitle;
}

[StructLayout(LayoutKind.Sequential, Pack = 4)]
struct TokenPrivilege { public int Count; public long Luid; public int Attributes; }

static class Native
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr FindFirstFileEx(string path, int level, out FindData data, int search, IntPtr filter, int flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool FindNextFile(IntPtr h, out FindData data);
    [DllImport("kernel32.dll")] public static extern bool FindClose(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern uint GetCompressedFileSize(string path, out uint high);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern uint GetFileAttributes(string path);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SHFileOperation(ref FileOperation op);
    [DllImport("ntdll.dll")] public static extern sbyte RtlSetProcessPlaceholderCompatibilityMode(sbyte mode);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll")] static extern bool OpenProcessToken(IntPtr process, int access, out IntPtr token);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string system, string name, out long luid);
    [DllImport("advapi32.dll")] static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TokenPrivilege state, int length, IntPtr previous, IntPtr returned);

    public static string LongPath(string path) { return path.StartsWith("\\\\") ? "\\\\?\\UNC\\" + path.Substring(2) : "\\\\?\\" + path; }

    // Lets an administrator list folders such as System Volume Information (restore points). Does nothing for other users.
    public static void EnableBackupPrivilege()
    {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) return;
        var p = new TokenPrivilege { Count = 1, Attributes = 2 };
        if (LookupPrivilegeValue(null, "SeBackupPrivilege", out p.Luid)) AdjustTokenPrivileges(token, false, ref p, 0, IntPtr.Zero, IntPtr.Zero);
        CloseHandle(token);
    }
}
