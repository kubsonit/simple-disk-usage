// Moves a folder to another disk: copy, compare every file, and only then delete the original. No UI here.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;

static class Mover
{
    // Why this folder must not be moved, or null.
    public static string Refuse(string path)
    {
        string[] p = path.Split('\\');
        if (Files.IsProtected(path) || Files.IsSystemArea(path)) return "To część Windows albo zainstalowany program. Po przeniesieniu przestałby działać.";
        if (p.Length > 3 && p[1].Equals("Users", StringComparison.OrdinalIgnoreCase) && p[3].Equals("AppData", StringComparison.OrdinalIgnoreCase)) return "To dane programów. Po przeniesieniu programy by ich nie znalazły.";
        if (Advice.IsOneDrive(path)) return "Ten folder synchronizuje OneDrive. Przeniesienie usunęłoby pliki z chmury.";
        if (p.Any(x => x.Equals("steamapps", StringComparison.OrdinalIgnoreCase))) return "Gry ze Steam przenieś w Steam: Właściwości gry, Zainstalowane pliki, Przenieś folder instalacji.";
        return null;
    }

    // Returns null when everything moved, otherwise what was left behind. Throws when nothing was deleted.
    public static string Move(string source, string target, Job job)
    {
        if (Directory.Exists(target) || File.Exists(target)) throw new IOException("W miejscu docelowym jest już „" + target + "”.");
        var scan = new Scanner();
        Node tree = scan.Scan(source);
        if (tree.Denied > 0) throw new IOException("Części folderu nie da się odczytać, więc kopia byłaby niepełna.");
        if (scan.Links > 0) throw new IOException("Folder zawiera dowiązania do innych miejsc. Przenieś go ręcznie.");
        if (scan.CloudFiles > 0) throw new IOException("Część plików jest tylko w chmurze.");

        string partial = target + ".przenoszenie";
        if (Directory.Exists(partial)) throw new IOException("Został folder po przerwanym przenoszeniu: " + partial + ". Sprawdź go i usuń.");
        var files = Analysis.AllFiles(tree, false).ToList();
        Func<Node, string> copyOf = n => partial + n.FullPath.Substring(source.Length);
        try
        {
            foreach (Node folder in Folders(tree)) if (!CreateDirectory(Native.LongPath(copyOf(folder)), IntPtr.Zero)) throw new Win32Exception();
            CopyProgress progress = (total, done, c, d, e, reason, g, h, data) => job.Cancel ? 1 : 0;
            foreach (Node n in files)
            {
                if (!CopyFileEx(Native.LongPath(n.FullPath), Native.LongPath(copyOf(n)), progress, IntPtr.Zero, IntPtr.Zero, 1) || job.Cancel) // 1: never overwrite
                {
                    if (job.Cancel) throw new OperationCanceledException();
                    throw new IOException(n.FullPath + ": " + new Win32Exception().Message);
                }
            }
            foreach (Node n in files)
            {
                string a = Analysis.FullHash(n.FullPath, job), b = Analysis.FullHash(copyOf(n), job);
                if (job.Cancel) throw new OperationCanceledException();
                if (a == null || a != b) throw new IOException("Kopia różni się od oryginału: " + n.FullPath);
            }
            Directory.Move(partial, target);
        }
        catch
        {
            // Our own unfinished copy. The original has not been touched.
            if (Directory.Exists(partial)) RemoveCopy(partial);
            throw;
        }

        int left = 0;
        foreach (Node n in files)
            if (!Cleaner.DeleteExact(n.FullPath, n.Modified)) left++; // in use, or changed after the copy was made
        // Refuses when a folder holds anything new.
        foreach (Node folder in Enumerable.Reverse(Folders(tree))) RemoveDirectory(Native.LongPath(folder.FullPath));
        return Files.IsGone(source) ? null : "Kopia jest gotowa i sprawdzona, ale w starym miejscu zostały pliki w użyciu lub zmienione w trakcie: " + left + ".";
    }

    static void RemoveCopy(string partial)
    {
        Node tree = new Scanner().Scan(partial);
        foreach (Node n in Analysis.AllFiles(tree, false)) Cleaner.DeleteExact(n.FullPath, null);
        foreach (Node folder in Enumerable.Reverse(Folders(tree))) RemoveDirectory(Native.LongPath(folder.FullPath));
    }

    // Parents before children.
    static List<Node> Folders(Node tree)
    {
        var all = new List<Node> { tree };
        for (int i = 0; i < all.Count; i++) all.AddRange(all[i].Children.Where(n => n.IsFolder));
        return all;
    }

    delegate int CopyProgress(long total, long done, long streamTotal, long streamDone, int stream, int reason, IntPtr from, IntPtr to, IntPtr data);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CopyFileEx(string from, string to, CopyProgress progress, IntPtr data, IntPtr cancel, int flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CreateDirectory(string path, IntPtr security);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool RemoveDirectory(string path);
}
