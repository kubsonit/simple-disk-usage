// What we remember between runs: SMART readings, free space and the current service visit. No UI here.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Web.Script.Serialization;

static class Store
{
    static string PathOf(string name) { return Path.Combine(Snapshot.Folder, name + ".json"); }

    // A missing or damaged file means a fresh start.
    public static T Load<T>(string name) where T : class, new()
    {
        try { return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.Deserialize<T>(File.ReadAllText(PathOf(name))) ?? new T(); }
        catch (Exception e) { if (e is IOException || e is UnauthorizedAccessException || e is ArgumentException || e is InvalidOperationException) return new T(); throw; }
    }

    public static void Save(string name, object value)
    {
        Directory.CreateDirectory(Snapshot.Folder);
        string file = PathOf(name), temp = file + ".tmp";
        File.WriteAllText(temp, new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.Serialize(value));
        if (File.Exists(file)) File.Replace(temp, file, null); else File.Move(temp, file);
    }

    // A finished visit stays on the disk under its date.
    public static void Archive(string name, string suffix)
    {
        string to = PathOf(name + "-" + suffix);
        File.Delete(to);
        File.Move(PathOf(name), to);
    }

    public static string Day(DateTime d) { return d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture); }
    public static DateTime Day(string s) { return DateTime.ParseExact(s, "yyyy-MM-dd", CultureInfo.InvariantCulture); }
}

sealed class Reading
{
    public string Date;
    public long? Hours, Written;
    public int? Temperature, LifeLeft;
    public Dictionary<string, long> Errors = new Dictionary<string, long>();
}

static class SmartHistory
{
    public static List<Reading> Of(Disk d)
    {
        List<Reading> list;
        return Store.Load<Dictionary<string, List<Reading>>>("smart").TryGetValue(d.Key, out list) ? list : new List<Reading>();
    }

    // Stores today's readings and marks disks whose error counters grew. Returns what grew since the last look.
    public static List<string> Update(List<Disk> disks, DateTime today)
    {
        var all = Store.Load<Dictionary<string, List<Reading>>>("smart");
        var news = new List<string>();
        string day = Store.Day(today);
        foreach (Disk d in disks.Where(x => x.Health != Health.Unknown))
        {
            List<Reading> list;
            if (!all.TryGetValue(d.Key, out list)) all[d.Key] = list = new List<Reading>();
            Reading last = list.LastOrDefault(), earlier = list.LastOrDefault(r => r.Date != day);
            foreach (var e in d.Errors)
            {
                long before;
                if (last != null && last.Errors.TryGetValue(e.Key, out before) && e.Value > before) news.Add(d.Model + ": " + e.Key.ToLower() + " +" + (e.Value - before));
                if (earlier != null && earlier.Errors.TryGetValue(e.Key, out before) && e.Value > before)
                {
                    d.Worsening |= e.Key != Disk.CableErrors;
                    d.Raise(Health.Warning, "Od " + Store.Day(earlier.Date).ToString("d MMM yyyy") + " przybyło: " + e.Key.ToLower() + " +" + (e.Value - before));
                }
            }
            list.RemoveAll(r => r.Date == day);
            list.Add(new Reading { Date = day, Hours = d.Hours, Written = d.Written, Temperature = d.Temperature, LifeLeft = d.LifeLeft, Errors = d.Errors });
            if (list.Count > 400) list.RemoveAt(0);
        }
        Store.Save("smart", all);
        return news;
    }
}

sealed class SpacePoint { public string Date; public long Free; }

static class SpaceHistory
{
    // Remembers today's free space. Letters: real disks only, a virtual cloud drive never runs out in this way.
    public static Dictionary<string, List<SpacePoint>> Update(IEnumerable<DriveInfo> drives, DateTime today)
    {
        var all = Store.Load<Dictionary<string, List<SpacePoint>>>("space");
        string day = Store.Day(today);
        foreach (DriveInfo d in drives)
        {
            string key = Snapshot.VolumeKey(d.Name);
            if (key == null) continue;
            if (!all.ContainsKey(key)) all[key] = new List<SpacePoint>();
            all[key].RemoveAll(p => p.Date == day);
            all[key].Add(new SpacePoint { Date = day, Free = d.TotalFreeSpace });
            if (all[key].Count > 400) all[key].RemoveAt(0);
        }
        Store.Save("space", all);
        return all;
    }

    public static IEnumerable<DriveInfo> RealDrives(List<Disk> disks)
    {
        return DriveInfo.GetDrives().Where(d => disks.Any(x => x.Letters.Split(' ').Contains(d.Name.TrimEnd('\\'))) && d.IsReady && d.TotalSize > 0);
    }

    // Days until the disk is full, from a straight line through the last 30 days. Null: too little data or no decline.
    public static int? DaysLeft(List<SpacePoint> points, DateTime today)
    {
        var p = points.Select(x => new { X = (Store.Day(x.Date) - today.Date).TotalDays, Y = (double)x.Free }).Where(x => x.X >= -30).ToList();
        if (p.Count < 5 || p.Max(x => x.X) - p.Min(x => x.X) < 7) return null;
        double mx = p.Average(x => x.X), my = p.Average(x => x.Y);
        double slope = p.Sum(x => (x.X - mx) * (x.Y - my)) / p.Sum(x => (x.X - mx) * (x.X - mx));
        if (slope >= -10.0 * Analysis.MB) return null; // 10 MB a day is noise
        double days = p.Last().Y / -slope;
        return days > 3650 ? (int?)null : (int)days;
    }

    public static string InWords(int days) { return days < 14 ? "za około " + Math.Max(1, days) + " dni" : days < 60 ? "za około " + days / 7 + " tyg." : "za około " + days / 30 + " mies."; }
}

sealed class VisitDisk { public string Model, Health; public Dictionary<string, long> Errors; }
sealed class VisitWork { public string What; public long Bytes; }

// From taking a computer in to handing it back.
sealed class Visit
{
    public string Started; // null: no visit is open
    public Dictionary<string, long> Free = new Dictionary<string, long>();
    public Dictionary<string, VisitDisk> Disks = new Dictionary<string, VisitDisk>();
    public List<VisitWork> Work = new List<VisitWork>();

    public static Visit Current { get { return Store.Load<Visit>("visit"); } }

    public static Visit Start(List<Disk> disks, DateTime now)
    {
        var v = new Visit { Started = now.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture) };
        foreach (DriveInfo d in SpaceHistory.RealDrives(disks)) v.Free[d.Name] = d.TotalFreeSpace;
        foreach (Disk d in disks) v.Disks[d.Key] = new VisitDisk { Model = d.Model, Health = d.HealthText, Errors = d.Errors };
        Store.Save("visit", v);
        return v;
    }

    // Everything the program does during a visit ends up in the customer's report.
    public static void Log(string what, long bytes)
    {
        Visit v = Current;
        if (v.Started == null || bytes <= 0) return;
        VisitWork w = v.Work.FirstOrDefault(x => x.What == what);
        if (w == null) v.Work.Add(w = new VisitWork { What = what });
        w.Bytes += bytes;
        try { Store.Save("visit", v); } catch (IOException) { } catch (UnauthorizedAccessException) { } // the work itself succeeded
    }

    public void Finish() { Store.Archive("visit", Started.Replace(":", "").Replace(" ", "-")); }
}
