// Questions about a scanned tree: file types, old files, duplicates, growth since an earlier scan. No UI here.
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

static class Analysis
{
    public const string Video = "Wideo", Games = "Gry", Phones = "Kopie telefonów", Programs = "Programy i system", Other = "Inne";
    public const long MB = 1024 * 1024;

    static readonly Dictionary<string, string> Extensions = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
    static readonly Dictionary<string, string> Folders = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

    static Analysis()
    {
        Action<Dictionary<string, string>, string, string> add = (map, type, names) => { foreach (string n in names.Split('|')) map[n] = type; };
        add(Extensions, Video, ".mp4|.mkv|.avi|.mov|.wmv|.m4v|.webm|.mpg|.mpeg|.m2ts|.mts|.vob|.flv|.3gp|.braw|.r3d");
        add(Extensions, "Zdjęcia", ".jpg|.jpeg|.png|.heic|.heif|.gif|.bmp|.tif|.tiff|.webp|.avif|.raw|.cr2|.cr3|.nef|.arw|.dng|.orf|.rw2|.psd");
        add(Extensions, "Muzyka", ".mp3|.flac|.wav|.m4a|.aac|.ogg|.opus|.wma|.aiff");
        add(Extensions, "Dokumenty i poczta", ".pdf|.doc|.docx|.xls|.xlsx|.ppt|.pptx|.odt|.ods|.txt|.csv|.rtf|.epub|.pst|.ost");
        add(Extensions, "Archiwa i obrazy dysków", ".zip|.rar|.7z|.tar|.gz|.xz|.zst|.iso|.img|.vhd|.vhdx|.vmdk|.vdi|.qcow2|.wim|.esd|.bak|.tib|.tibx|.mrimg");
        add(Extensions, Programs, ".exe|.dll|.msi|.msp|.msix|.appx|.sys|.cab");
        // A folder decides for everything in it, so a film inside a game counts as the game.
        add(Folders, Games, "steamapps|epic games|gog games|gog galaxy|xboxgames|riot games|ea games|origin games|ubisoft game launcher|battle.net|games|gry");
        add(Folders, Phones, "mobilesync|smartswitch|smart switch");
        add(Folders, Programs, "program files|program files (x86)");
    }

    static string FolderType(string name, int level, string inherited)
    {
        string type;
        if (Folders.TryGetValue(name, out type)) return type;
        return level == 1 && string.Equals(name, "Windows", StringComparison.OrdinalIgnoreCase) ? Programs : inherited;
    }

    public static string TypeOfFolder(string path)
    {
        string type = null;
        string[] parts = path.TrimEnd('\\').Split('\\');
        for (int i = 1; i < parts.Length; i++) type = FolderType(parts[i], i, type);
        return type;
    }

    public static string TypeOf(Node n, string inherited, int level)
    {
        if (n.IsFolder) return FolderType(n.Name, level, inherited);
        if (inherited != null) return inherited;
        int dot = n.Name.LastIndexOf('.');
        string type;
        return dot >= 0 && Extensions.TryGetValue(n.Name.Substring(dot), out type) ? type : Other;
    }

    // Photos, films, music, documents and archives, judged by the extension alone.
    public static bool IsPersonal(string name)
    {
        int dot = name.LastIndexOf('.');
        string type;
        return dot >= 0 && Extensions.TryGetValue(name.Substring(dot), out type) && type != Programs;
    }

    public static int Level(string path) { return path.TrimEnd('\\').Split('\\').Length; } // level of the items inside: C:\ -> 1

    public static Dictionary<string, List<Node>> ByType(Node folder)
    {
        var result = new Dictionary<string, List<Node>>();
        string path = folder.FullPath;
        var pending = new Stack<Tuple<Node, string, int>>();
        pending.Push(Tuple.Create(folder, TypeOfFolder(path), Level(path)));
        while (pending.Count > 0)
        {
            var t = pending.Pop();
            foreach (Node n in t.Item1.Children)
            {
                string type = TypeOf(n, t.Item2, t.Item3);
                if (n.IsFolder) { pending.Push(Tuple.Create(n, type, t.Item3 + 1)); continue; }
                List<Node> list;
                if (!result.TryGetValue(type, out list)) result[type] = list = new List<Node>();
                list.Add(n);
            }
        }
        return result;
    }

    public static IEnumerable<Node> AllFiles(Node folder, bool skipSystem)
    {
        if (skipSystem && Files.IsSystemArea(folder.FullPath)) yield break;
        var pending = new Stack<Node>();
        pending.Push(folder);
        while (pending.Count > 0)
        {
            Node parent = pending.Pop();
            foreach (Node n in parent.Children)
                if (!n.IsFolder) yield return n;
                else if (!skipSystem || parent.Parent != null || !Files.IsSystemArea(n.FullPath)) pending.Push(n);
        }
    }

    public static List<Node> Largest(IEnumerable<Node> files, int count)
    {
        var top = new List<Node>();
        long min = -1;
        foreach (Node n in files)
        {
            if (n.Size <= min) continue;
            top.Add(n);
            if (top.Count == count * 2) { top = top.OrderByDescending(x => x.Size).Take(count).ToList(); min = top[count - 1].Size; }
        }
        return top.OrderByDescending(x => x.Size).Take(count).ToList();
    }

    // --- old files ---

    public static List<Node> Old(Node folder, int count)
    {
        long limit = DateTime.Now.AddYears(-1).ToFileTime();
        return Largest(AllFiles(folder, true).Where(n => n.Size >= 50 * MB && n.Used < limit), count);
    }

    // Most Windows installations do not record when a file was opened.
    public static bool OpenDatesRecorded
    {
        get { return ((Registry.GetValue(@"HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\FileSystem", "NtfsDisableLastAccessUpdate", 1) as int? ?? 1) & 1) == 0; }
    }

    // --- duplicates ---

    // Groups of identical files from 1 MB up, the most wasted space first.
    // shortcut: reading a file can refresh its "opened" date where Windows records it, look at old files before duplicates there
    public static List<List<Node>> Duplicates(IEnumerable<Node> files, Job job)
    {
        var result = new List<List<Node>>();
        foreach (var sameSize in files.Where(n => n.Size >= MB).GroupBy(n => n.Size).Where(g => g.Count() > 1).ToList())
        {
            var ids = new HashSet<string>(); // two names of one file (hard links) are not two copies
            foreach (var sameStart in GroupByHash(sameSize, 65536, ids, job))
                result.AddRange(GroupByHash(sameStart, long.MaxValue, null, job));
            if (job.Cancel) return null;
        }
        return result.OrderByDescending(g => g[0].Size * (g.Count - 1)).ToList();
    }

    // Null when the file cannot be read.
    public static string FullHash(string path, Job job) { return Hash(path, long.MaxValue, null, job); }

    static List<List<Node>> GroupByHash(IEnumerable<Node> files, long limit, HashSet<string> ids, Job job)
    {
        var groups = new Dictionary<string, List<Node>>();
        foreach (Node n in files)
        {
            string key = Hash(n.FullPath, limit, ids, job);
            if (job.Cancel) break;
            if (key == null) continue;
            if (!groups.ContainsKey(key)) groups[key] = new List<Node>();
            groups[key].Add(n);
        }
        return groups.Values.Where(g => g.Count > 1).ToList();
    }

    static string Hash(string path, long limit, HashSet<string> ids, Job job)
    {
        // 0x80000000 read, share everything, open existing, 0x100000 do not download from the cloud
        using (SafeFileHandle h = CreateFile(Native.LongPath(path), 0x80000000, 7, IntPtr.Zero, 3, 0x100000, IntPtr.Zero))
        {
            FileInfoByHandle info;
            if (h.IsInvalid || !GetFileInformationByHandle(h, out info)) return null;
            if ((info.Attributes & (0x1000 | 0x40000 | 0x400000)) != 0) return null; // the content is only in the cloud
            if (ids != null && !ids.Add(info.Volume + ":" + info.IndexHigh + ":" + info.IndexLow)) return null;
            job.Files++;
            try
            {
                using (var stream = new FileStream(h, FileAccess.Read, 1))
                using (var sha = new SHA256Cng())
                {
                    var buffer = new byte[1 << 20];
                    long left = limit;
                    int got;
                    while (left > 0 && !job.Cancel && (got = stream.Read(buffer, 0, (int)Math.Min(left, buffer.Length))) > 0)
                    {
                        sha.TransformBlock(buffer, 0, got, null, 0);
                        left -= got;
                        job.Bytes += got;
                    }
                    sha.TransformFinalBlock(buffer, 0, 0);
                    return stream.Length + ":" + Convert.ToBase64String(sha.Hash);
                }
            }
            catch (IOException) { return null; } // locked or unreadable
            catch (UnauthorizedAccessException) { return null; }
        }
    }

    // --- the folders that matter ---

    // Skips a folder when nearly everything in it sits in one subfolder: that subfolder is the useful answer.
    public static List<KeyValuePair<Node, long>> TopFolders(Node root, Func<Node, string, long> value, int count)
    {
        var found = new List<KeyValuePair<Node, long>>();
        Collect(root, "", value, found);
        return found.OrderByDescending(x => x.Value).Take(count).ToList();
    }

    static void Collect(Node folder, string path, Func<Node, string, long> value, List<KeyValuePair<Node, long>> found)
    {
        long own = path == "" ? long.MaxValue : value(folder, path), biggest = 0;
        foreach (Node n in folder.Children)
        {
            if (!n.IsFolder || n.Size < MB) continue;
            string p = path == "" ? n.Name : path + "\\" + n.Name;
            biggest = Math.Max(biggest, value(n, p));
            Collect(n, p, value, found);
        }
        if (path != "" && own >= MB && biggest < own * 0.9) found.Add(new KeyValuePair<Node, long>(folder, own));
    }

    [StructLayout(LayoutKind.Sequential)]
    struct FileInfoByHandle { public uint Attributes; public long Created, Accessed, Written; public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow; }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern SafeFileHandle CreateFile(string path, uint access, int share, IntPtr security, int mode, int flags, IntPtr template);
    [DllImport("kernel32.dll")] static extern bool GetFileInformationByHandle(SafeFileHandle h, out FileInfoByHandle info);
}

// Folder sizes from one day. One file per disk and day, recognized by the volume serial number, because letters change.
sealed class Snapshot
{
    public static string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), App.Name);
    const int Keep = 12;

    public DateTime Date;
    public bool Admin;
    readonly Dictionary<string, long> sizes = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);

    public static bool IsAdmin { get { using (var id = WindowsIdentity.GetCurrent()) return new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator); } }

    // Path relative to the disk. Folders below 1 MB are not stored, so they count as 0.
    public long Growth(Node n, string path)
    {
        long old;
        sizes.TryGetValue(path, out old);
        return n.Size - old;
    }

    // The serial number of a disk partition: the same under any letter.
    public static string VolumeKey(string root) { string p = Prefix(root); return p == null ? null : p.TrimEnd('_'); }

    static string Prefix(string root)
    {
        uint serial;
        int a, b;
        return GetVolumeInformation(root, null, 0, out serial, out a, out b, null, 0) ? serial.ToString("X8") + "_" : null;
    }

    public static void Save(Node root, DateTime day)
    {
        string prefix = Prefix(root.Name);
        if (prefix == null) return;
        Directory.CreateDirectory(Folder);
        string file = Path.Combine(Folder, prefix + day.ToString("yyyy-MM-dd") + ".gz"), temp = file + ".tmp";
        using (var w = new StreamWriter(new GZipStream(File.Create(temp), CompressionLevel.Optimal), new UTF8Encoding(false)))
        {
            w.WriteLine(IsAdmin ? "admin" : "user");
            Write(w, root, "");
        }
        File.Delete(file);
        File.Move(temp, file);
        foreach (string old in Directory.GetFiles(Folder, prefix + "*.gz").OrderByDescending(x => x).Skip(Keep)) File.Delete(old);
    }

    static void Write(TextWriter w, Node folder, string path)
    {
        foreach (Node n in folder.Children)
        {
            if (!n.IsFolder || n.Size < Analysis.MB) continue;
            string p = path == "" ? n.Name : path + "\\" + n.Name;
            w.WriteLine(n.Size + "\t" + p);
            Write(w, n, p);
        }
    }

    // The latest scan from an earlier day, or null.
    public static Snapshot LoadBefore(string root, DateTime day)
    {
        string prefix = Prefix(root);
        if (prefix == null || !Directory.Exists(Folder)) return null;
        foreach (string file in Directory.GetFiles(Folder, prefix + "*.gz").OrderByDescending(x => x))
        {
            DateTime date;
            if (!DateTime.TryParseExact(Path.GetFileNameWithoutExtension(file).Substring(prefix.Length), "yyyy-MM-dd", null, System.Globalization.DateTimeStyles.None, out date) || date >= day.Date) continue;
            try
            {
                var s = new Snapshot { Date = date };
                using (var r = new StreamReader(new GZipStream(File.OpenRead(file), CompressionMode.Decompress)))
                {
                    s.Admin = r.ReadLine() == "admin";
                    for (string line; (line = r.ReadLine()) != null;)
                    {
                        int tab = line.IndexOf('\t');
                        s.sizes[line.Substring(tab + 1)] = long.Parse(line.Substring(0, tab));
                    }
                }
                return s;
            }
            catch (Exception e) { if (!(e is IOException || e is InvalidDataException || e is FormatException || e is ArgumentException || e is UnauthorizedAccessException)) throw; } // damaged: use an older one
        }
        return null;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool GetVolumeInformation(string root, StringBuilder name, int size, out uint serial, out int maxName, out int flags, StringBuilder system, int systemSize);
}
