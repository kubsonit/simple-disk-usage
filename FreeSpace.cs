// "Free 50 GB for me": everything that could go, ordered from the safest. No UI here.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Microsoft.Win32;

static class FreeSpace
{
    public static readonly string[] Levels = { "", "Bezpieczne", "Zwykle bezpieczne", "Najpierw sprawdź", "Decyzja właściciela" };

    public static List<CleanGroup> Find(Node root, Job job)
    {
        var all = new List<CleanGroup>();
        bool system = root.Name.Equals(Path.GetPathRoot(Environment.SystemDirectory), StringComparison.OrdinalIgnoreCase);
        if (system)
        {
            all.AddRange(Cleaner.Find());
            AddAction(all, root, "hiberfil.sys", "Plik hibernacji", SystemAction.Hibernation, 2);
            AddAction(all, root, "Windows.old", "Poprzednia wersja Windows", SystemAction.PreviousWindows, 3);
        }
        string profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        Node downloads = FindNode(root, Path.Combine(profile, "Downloads"));
        var installers = new List<Node>();
        if (downloads != null)
        {
            long limit = DateTime.Now.AddDays(-90).ToFileTime();
            installers = Analysis.AllFiles(downloads, true).Where(n => n.Used < limit && Regex.IsMatch(n.Name, @"\.(exe|msi|msix|iso)$", RegexOptions.IgnoreCase)).ToList();
            all.Add(FromFiles("Stare instalatory w Pobranych", 2, "Nieużywane od 90 dni. W razie potrzeby trzeba je pobrać ponownie.", installers));
        }
        // Personal files only: programs and projects often need their second copies.
        var personal = new[] { "Downloads", "Documents", "Desktop", "Pictures", "Videos", "Music" }.Select(f => FindNode(root, Path.Combine(profile, f))).Where(n => n != null && !Advice.IsOneDrive(n.FullPath))
            .SelectMany(n => Analysis.AllFiles(n, true)).Where(n => !installers.Contains(n) && Analysis.IsPersonal(n.Name) && !Regex.IsMatch(n.FullPath, @"\\(\.[^\\]+|node_modules)\\"));
        var twins = Analysis.Duplicates(personal, job);
        if (job.Cancel) return null;
        var copies = FromFiles("Zbędne kopie plików", 3, "Zostaje jedna, najstarsza kopia każdego pliku. Jeśli kopie były celowe, znikną.", new List<Node>());
        copies.Keep = new Dictionary<Node, Node>();
        foreach (var g in twins)
        {
            Node keep = g.OrderBy(n => n.Modified).ThenBy(n => n.FullPath.Length).First();
            foreach (Node n in g.Where(n => n != keep)) { copies.Keep[n] = keep; copies.Files.Add(n); }
        }
        copies.Count = copies.Files.Count;
        copies.Size = copies.Files.Sum(n => n.Size);
        all.Add(copies);
        all.AddRange(SteamGames(root.Name, DateTime.UtcNow.AddDays(-180)));
        var known = new HashSet<Node>(installers.Concat(twins.SelectMany(g => g)));
        foreach (Node n in Analysis.Old(root, 30).Where(n => !known.Contains(n) && !Advice.IsOneDrive(n.FullPath) && n.FullPath.IndexOf(@"\AppData\", StringComparison.OrdinalIgnoreCase) < 0 && !Files.IsProtected(n.FullPath)))
            all.Add(FromFiles("Stary plik: " + n.Name, 4, "Nieużywany od " + Files.Date(n.Used) + ". Po usunięciu nie da się go odzyskać.", new List<Node> { n }));
        return all.Where(g => g.Size > 0).OrderBy(g => g.Level).ThenByDescending(g => g.Size).ToList();
    }

    // Preselects only what programs recreate by themselves. Everything else a person has to tick.
    public static List<CleanGroup> Choose(IEnumerable<CleanGroup> groups, long goal)
    {
        var chosen = new List<CleanGroup>();
        foreach (CleanGroup g in groups.Where(g => g.Level == 1 && !g.InUse).OrderByDescending(g => g.Size))
            if (chosen.Sum(c => c.Size) < goal) chosen.Add(g);
        return chosen;
    }

    static CleanGroup FromFiles(string name, int level, string effect, List<Node> files) { return new CleanGroup { Name = name, Level = level, Note = effect, Files = files, Count = files.Count, Size = files.Sum(n => n.Size) }; }

    static void AddAction(List<CleanGroup> all, Node root, string item, string name, SystemAction action, int level)
    {
        Node n = root.Children.FirstOrDefault(c => c.Name.Equals(item, StringComparison.OrdinalIgnoreCase));
        if (n != null) all.Add(new CleanGroup { Name = name, Level = level, Note = action.Effect, Action = action, Size = n.Size, Count = n.Files });
    }

    static Node FindNode(Node root, string path)
    {
        if (!path.StartsWith(root.Name, StringComparison.OrdinalIgnoreCase)) return null;
        Node n = root;
        foreach (string part in path.Substring(root.Name.Length).Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries))
        {
            n = n.Children.FirstOrDefault(c => c.IsFolder && c.Name.Equals(part, StringComparison.OrdinalIgnoreCase));
            if (n == null) return null;
        }
        return n;
    }

    // --- Steam: the only store that writes down when a game was last played ---

    static IEnumerable<CleanGroup> SteamGames(string drive, DateTime notSince)
    {
        string steam = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Valve\Steam", "SteamPath", null) as string;
        if (steam == null) yield break;
        foreach (string file in ManifestFiles(steam.Replace('/', '\\'), drive))
        {
            CleanGroup g = null;
            try { g = SteamGame(File.ReadAllText(file), File.GetLastWriteTimeUtc(file), notSince); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            if (g != null) yield return g;
        }
    }

    static List<string> ManifestFiles(string steam, string drive)
    {
        try
        {
            string list = Path.Combine(steam, @"steamapps\libraryfolders.vdf");
            if (!File.Exists(list)) return new List<string>();
            return Regex.Matches(File.ReadAllText(list), "\"path\"\\s+\"([^\"]+)\"").Cast<Match>().Select(m => Path.Combine(m.Groups[1].Value.Replace(@"\\", @"\"), "steamapps"))
                .Where(p => p.StartsWith(drive, StringComparison.OrdinalIgnoreCase) && Directory.Exists(p)).SelectMany(p => Directory.GetFiles(p, "appmanifest_*.acf")).ToList();
        }
        catch (IOException) { return new List<string>(); }
        catch (UnauthorizedAccessException) { return new List<string>(); }
    }

    public static CleanGroup SteamGame(string manifest, DateTime installed, DateTime notSince)
    {
        Func<string, string> value = key => { Match m = Regex.Match(manifest, "\"" + key + "\"\\s+\"([^\"]*)\"", RegexOptions.IgnoreCase); return m.Success ? m.Groups[1].Value : ""; };
        long id, size, played;
        if (!long.TryParse(value("appid"), out id) || !long.TryParse(value("SizeOnDisk"), out size)) return null;
        long.TryParse(value("LastPlayed"), out played);
        DateTime used = played > 0 ? new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(played) : installed;
        if (used >= notSince || size < 100 * Analysis.MB) return null;
        return new CleanGroup { Name = "Gra: " + value("name"), Level = 4, Size = size, Url = "steam://uninstall/" + id, Note = (played > 0 ? "Ostatnio uruchomiona " + used.ToLocalTime().ToString("d MMM yyyy") : "Nigdy nieuruchomiona") + ". Steam sam zapyta o odinstalowanie. Grę można pobrać ponownie, zapisy nie zawsze są w chmurze." };
    }
}
