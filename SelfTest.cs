// SimpleDiskUsage.exe --selftest: run by build.ps1, exit code 0 when everything passes.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;

static class SelfTest
{
    static void Check(bool ok, string what) { if (!ok) throw new Exception(what); }

    public static void Run()
    {
        foreach (string p in new[] { @"C:\", @"D:\Windows", @"D:\windows\System32\a.dll", @"C:\Windows\Temp", @"C:\Windows\SoftwareDistribution\Download", @"C:\Program Files", @"C:\Users", @"E:\Users\Jan", @"C:\pagefile.sys", @"C:\System Volume Information\x", @"\\pc\c$", @"\\pc\c$\Windows\x", @"C:\data\file.", @"C:\data \x" })
            Check(Files.IsProtected(p), "should be protected: " + p);
        foreach (string p in new[] { @"C:\Windows\Temp\a", @"C:\Windows\SoftwareDistribution\Download\a", @"C:\Windows\MEMORY.DMP", @"C:\Windows.old", @"C:\Users\Jan\Downloads", @"C:\Program Files\Game", @"D:\film.mkv", @"\\pc\share\a" })
            Check(!Files.IsProtected(p), "should not be protected: " + p);
        Check(Files.Format(0) == "0 B" && Files.Format(1536) == 1.5.ToString("0.00") + " KB" && Files.Format(1L << 40) == 1.0.ToString("0.00") + " TB", "Format");

        Updating();
        string root = Path.Combine(Path.GetTempPath(), "sdu-" + Guid.NewGuid().ToString("N"));
        string outside = root + "-outside";
        try
        {
            Directory.CreateDirectory(root + @"\a\b");
            Directory.CreateDirectory(root + @"\empty");
            Directory.CreateDirectory(outside);
            File.WriteAllBytes(root + @"\a\b\big", new byte[5000]);
            File.WriteAllBytes(root + @"\a\small", new byte[100]);
            File.WriteAllBytes(root + @"\top", new byte[1000]);
            File.WriteAllBytes(outside + @"\foreign", new byte[9999]);
            // One link back to the root (a loop) and one to files that must survive.
            Link(root + @"\a\loop", root);
            Link(root + @"\a\out", outside);

            Node tree = new Scanner().Scan(root);
            Check(tree.Size == 6100 && tree.Files == 3 && tree.Denied == 0, "totals: " + tree.Size + " B, " + tree.Files + " files, " + tree.Denied + " denied");
            Check(tree.Children[0].Name == "a" && tree.Children[0].Size == 5100, "order");
            var top = tree.LargestFiles(1);
            Check(top.Count == 1 && top[0].FullPath == root + @"\a\b\big", "largest file");
            Check(new Scanner().Scan(root + @"\missing").Denied == 1, "missing folder");

            Questions(root + "-q");
            Cleaning(root + "-c", outside);

            Node a = tree.Children[0], small = a.Children.Single(n => n.Name == "small");
            Check(Files.Delete(IntPtr.Zero, new[] { small.FullPath }, true) == null && Files.IsGone(small.FullPath), "delete file");
            a.Replace(small, null);
            Check(tree.Size == 6000 && tree.Files == 2 && a.Size == 5000, "totals after delete");
            Check(Files.Delete(IntPtr.Zero, new[] { a.FullPath }, true) == null && Files.IsGone(a.FullPath), "delete folder");
            Check(File.Exists(outside + @"\foreign") && File.Exists(root + @"\top"), "delete followed a link");
        }
        finally
        {
            foreach (string link in new[] { root + @"\a\loop", root + @"\a\out" }) if (Directory.Exists(link)) Directory.Delete(link);
            foreach (string d in new[] { root + "-q", root + "-c", root, outside }) if (Directory.Exists(d)) Directory.Delete(d, true);
        }
    }

    static void Put(string file, int size, byte fill = 0, int daysOld = 0)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file));
        File.WriteAllBytes(file, Enumerable.Repeat(fill, size).ToArray());
        DateTime t = DateTime.Now.AddDays(-daysOld);
        File.SetCreationTime(file, t);
        File.SetLastWriteTime(file, t);
        File.SetLastAccessTime(file, t);
    }

    static void Updating()
    {
        Func<string, string, string, string> json = (tag, repo, digest) => "{\"tag_name\":\"" + tag + "\",\"assets\":[{\"name\":\"SimpleDiskUsage-Setup.exe\",\"browser_download_url\":\"https://github.com/" + repo + "/releases/download/x/SimpleDiskUsage-Setup.exe\",\"digest\":" + digest + "}]}";
        const string mine = "kubsonit/simple-disk-usage", digestText = "\"sha256:AB\"";
        Check(Release.Parse(json("v1.10.0", mine, digestText), "1.9.0").Version == "1.10.0", "newer version");
        Check(Release.Parse(json("v1.9.0", mine, digestText), "1.9.0") == null && Release.Parse(json("v1.8.0", mine, digestText), "1.9.0") == null, "same or older version");
        Check(Release.Parse(json("v2.0.0", "someone/else", digestText), "1.9.0") == null && Release.Parse(json("v2.0.0", mine, "null"), "1.9.0") == null && Release.Parse("{\"tag_name\":\"v2.0.0\",\"assets\":[]}", "1.9.0") == null, "unsafe release");

        string source = Path.GetTempFileName(), copy = null;
        try
        {
            File.WriteAllText(source, "abc");
            var u = new Release { Url = new Uri(source).AbsoluteUri, Sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" };
            copy = u.Download(new Job());
            bool started = false;
            u.Run(copy, f =>
            {
                started = true;
                try { File.WriteAllText(f, "evil"); Check(false, "installer can be replaced"); } catch (IOException) { }
            });
            Check(started, "download");
            File.WriteAllText(copy, "abd");
            started = false;
            try { u.Run(copy, f => started = true); Check(false, "damaged installer accepted"); } catch (InvalidDataException) { }
            Check(!started, "damaged installer started");
        }
        finally { File.Delete(source); if (copy != null) Directory.Delete(Path.GetDirectoryName(copy), true); }
    }

    static void Questions(string root)
    {
        const int M = 1024 * 1024;
        Put(root + @"\steamapps\intro.mp4", 2 * M, 1);
        Put(root + @"\film.mp4", 2 * M, 2);
        Put(root + @"\a&b\film copy.mp4", 2 * M, 2);
        Put(root + @"\a&b\old.bin", 60 * M, 3, 500);
        Put(root + @"\a&b\touched.bin", 60 * M, 4, 500);
        File.SetLastWriteTime(root + @"\a&b\touched.bin", DateTime.Now);
        // same size and start, different end
        Put(root + @"\almost.bin", 2 * M, 2);
        using (var f = File.OpenWrite(root + @"\almost.bin")) { f.Seek(-1, SeekOrigin.End); f.WriteByte(9); }
        Run("cmd.exe", "/c mklink /H \"" + root + "\\hard.mp4\" \"" + root + "\\film.mp4\"");
        Check(File.Exists(root + @"\hard.mp4"), "hard link");

        Node tree = new Scanner().Scan(root);
        var types = Analysis.ByType(tree);
        Check(types[Analysis.Games].Count == 1 && types[Analysis.Video].Count == 3 && types[Analysis.Other].Count == 3, "types");
        Check(Analysis.TypeOfFolder(@"C:\Windows\x") == Analysis.Programs && Analysis.TypeOfFolder(@"D:\a\Windows") == null && Analysis.TypeOfFolder(@"C:\Program Files (x86)\Steam\steamapps") == Analysis.Games, "type of folder");
        var old = Analysis.Old(tree, 10);
        Check(old.Count == 1 && old[0].Name == "old.bin", "old files");
        var twins = Analysis.Duplicates(tree, new Job());
        Check(twins.Count == 1 && twins[0].Count == 2 && twins[0].Any(n => n.Name == "film copy.mp4"), "duplicates");

        string keep = Snapshot.Folder;
        Snapshot.Folder = root + @"\snapshots";
        try
        {
            var disk = new Node { Name = Path.GetPathRoot(root), Children = new List<Node>() };
            var x = new Node { Name = "x", Parent = disk, Size = 50 * M, Children = new List<Node>() };
            disk.Children.Add(x);
            DateTime today = DateTime.Today;
            Snapshot.Save(disk, today.AddDays(-9));
            x.Size = 70 * M;
            Snapshot.Save(disk, today.AddDays(-2));
            x.Size = 100 * M;
            Snapshot.Save(disk, today);
            Snapshot s = Snapshot.LoadBefore(disk.Name, today);
            Check(s.Date == today.AddDays(-2) && s.Growth(x, "X") == 30 * M && s.Growth(x, "new") == 100 * M, "snapshot");
            Check(Snapshot.LoadBefore(disk.Name, today.AddDays(-9)) == null, "no earlier snapshot");
            Check(Analysis.TopFolders(disk, s.Growth, 5).Single().Value == 30 * M, "growth");
        }
        finally { Snapshot.Folder = keep; }

        var top = Analysis.TopFolders(tree, (n, p) => n.Size, 5);
        Check(top[0].Key.Name == "a&b", "top folders");
        string html = Report.Build(tree, null, new List<Disk> { new Disk { Model = "<x>" } });
        Check(html.Contains("a&amp;b") && !html.Contains("a&b") && html.Contains("&lt;x&gt;") && html.Contains("data:image/"), "report");

        var ata = new byte[512];
        new byte[] { 5, 0, 0, 100, 100, 7 }.CopyTo(ata, 2);
        new byte[] { 9, 0, 0, 90, 90, 0x10, 0x27 }.CopyTo(ata, 14);
        new byte[] { 194, 0, 0, 60, 60, 41, 0, 20, 0, 50 }.CopyTo(ata, 26);
        var disk1 = new Disk();
        disk1.ParseAta(ata);
        Check(disk1.Health == Health.Warning && disk1.Hours == 10000 && disk1.Temperature == 41, "ATA");
        var nvme = new byte[512];
        nvme[1] = 0x3B; nvme[2] = 1; nvme[3] = 100; nvme[4] = 10; nvme[5] = 100; // 42 C, worn out
        var disk2 = new Disk { Ssd = true };
        disk2.ParseNvme(nvme);
        Check(disk2.Health == Health.Bad && disk2.Temperature == 42 && disk2.LifeLeft == 0, "NVMe");
    }

    static void Cleaning(string root, string outside)
    {
        Put(root + @"\sub\old.tmp", 1000, 0, 30);
        Put(root + @"\swapped\foreign", 1000, 0, 30);
        Put(root + @"\new.tmp", 1000);
        Put(root + @"\7zECF0CB7E8\project.docx", 1000, 0, 30);
        Put(root + @"\Rar$DIa1.2\project.docx", 1000, 0, 30);
        Put(root + @"\Temp1_photos.zip\a.jpg", 1000, 0, 30);
        Put(root + @"\busy.tmp", 1000, 0, 30);
        CleanGroup g = Cleaner.Group("t", "", null, true, root);
        Check(g.Count == 3 && g.Size == 3000, "cleaning preview " + g.Count);
        // After the preview someone replaces a folder with a link to data that must survive.
        Directory.Delete(root + @"\swapped", true);
        Link(root + @"\swapped", outside);
        int skipped = 0;
        long freed;
        try { using (File.Open(root + @"\busy.tmp", FileMode.Open, FileAccess.Read, FileShare.None)) freed = Cleaner.Clean(g, IntPtr.Zero, ref skipped); }
        finally { Directory.Delete(root + @"\swapped"); }
        Check(freed == 1000 && skipped == 2, "cleaning freed " + freed + ", skipped " + skipped);
        Check(File.Exists(outside + @"\foreign") && File.Exists(root + @"\new.tmp") && File.Exists(root + @"\busy.tmp") && !Directory.Exists(root + @"\sub"), "cleaning result");
    }

    static void Link(string link, string target)
    {
        Run("cmd.exe", "/c mklink /J \"" + link + "\" \"" + target + "\"");
        Check(Directory.Exists(link), "junction");
    }

    static void Run(string exe, string arguments)
    {
        using (var p = Process.Start(new ProcessStartInfo(exe, arguments) { UseShellExecute = false, CreateNoWindow = true })) p.WaitForExit();
    }
}
