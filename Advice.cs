// Explanations and recommendations in plain words. No UI here.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

// A change that must be made the Windows way, not by deleting files.
sealed class SystemAction
{
    public string Name, Effect, File, Arguments;

    static readonly string System32 = Environment.SystemDirectory;
    const string OldWindows = "\"HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\VolumeCaches\\Previous Installations\" /v StateFlags0777";

    public static readonly SystemAction Hibernation = new SystemAction { Name = "Wyłącz hibernację", Effect = "Zniknie opcja hibernacji i szybkie uruchamianie Windows. Można to cofnąć poleceniem powercfg /h on.", File = Path.Combine(System32, "powercfg.exe"), Arguments = "/hibernate off" };
    public static readonly SystemAction Components = new SystemAction { Name = "Usuń stare składniki aktualizacji", Effect = "Windows usunie zastąpione wersje składników. Potrwa to od kilku do kilkunastu minut. Części aktualizacji nie da się potem odinstalować.", File = Path.Combine(System32, "Dism.exe"), Arguments = "/Online /Cleanup-Image /StartComponentCleanup" };
    public static readonly SystemAction PreviousWindows = new SystemAction { Name = "Usuń poprzednią wersję Windows", Effect = "Nie będzie można wrócić do poprzedniej wersji Windows. Pliki, które zostały tylko w Windows.old, znikną.", File = Path.Combine(System32, "cmd.exe"), Arguments = "/d /c \"reg add " + OldWindows + " /t REG_DWORD /d 2 /f && cleanmgr /sagerun:777 & reg delete " + OldWindows + " /f\"" };
    // Only opens the window: programs that delete restore points themselves look like ransomware to antivirus software.
    public static readonly SystemAction RestorePoints = new SystemAction { Name = "Otwórz ustawienia punktów przywracania", Effect = "W oknie Windows wybierz dysk, potem Konfiguruj i Usuń. Bez punktów przywracania nie cofniesz zmian w systemie.", File = Path.Combine(System32, "SystemPropertiesProtection.exe"), Arguments = "" };

    public Process Start()
    {
        return Process.Start(new ProcessStartInfo(File, Arguments) { UseShellExecute = true, Verb = Snapshot.IsAdmin ? "" : "runas", WorkingDirectory = System32 });
    }
}

sealed class Explanation
{
    public string Text;
    public SystemAction Action; // null: nothing to run
}

static class Advice
{
    static readonly string SystemRoot = Path.GetPathRoot(Environment.SystemDirectory);

    // Path below the disk (regular expression) -> explanation. The first match wins.
    static readonly List<Tuple<string, string, SystemAction>> Known = new List<Tuple<string, string, SystemAction>>
    {
        T(@"hiberfil\.sys", "Plik hibernacji. Windows zapisuje w nim pamięć przy hibernacji i szybkim uruchamianiu. Nie usuwaj go ręcznie, wystarczy wyłączyć hibernację.", SystemAction.Hibernation),
        T(@"(pagefile|swapfile)\.sys", "Pamięć wirtualna. Windows używa jej, gdy brakuje pamięci RAM. Zostaw ten plik w spokoju.", null),
        T(@"windows\\winsxs(\\.*)?", "Magazyn składników Windows. Bez niego nie działają aktualizacje i naprawa systemu. Jest mniejszy, niż wygląda, bo wiele plików to drugie nazwy tych samych plików. Nigdy nie usuwaj go ręcznie.", SystemAction.Components),
        T(@"windows\.old(\\.*)?", "Poprzednia wersja Windows, zachowana po dużej aktualizacji. Windows zwykle usuwa ją sam po 10 dniach.", SystemAction.PreviousWindows),
        T(@"system volume information(\\.*)?", "Punkty przywracania systemu i kopie w tle.", SystemAction.RestorePoints),
        T(@"\$recycle\.bin(\\.*)?", "Kosz. Opróżnisz go w oknie Czyszczenie.", null),
        T(@"windows\\softwaredistribution(\\.*)?", "Pobrane aktualizacje Windows. Stare pliki usuwa okno Czyszczenie, a Windows w razie potrzeby pobierze je ponownie.", null),
        T(@"windows\\installer(\\.*)?", "Instalatory zainstalowanych programów. Bez nich nie da się ich naprawić, zaktualizować ani odinstalować. Nie usuwaj.", null),
        T(@"windows\\system32\\driverstore(\\.*)?", "Magazyn sterowników. Nie usuwaj ręcznie.", null),
        T(@"windows\\(memory\.dmp|minidump(\\.*)?|livekernelreports(\\.*)?)", "Zapis awarii Windows (niebieskiego ekranu). Przydaje się przy szukaniu przyczyny. Po diagnozie można go usunąć.", null),
        T(@"windows\\temp(\\.*)?|users\\[^\\]+\\appdata\\local\\temp(\\.*)?", "Pliki tymczasowe. Stare zwykle można usunąć, najbezpieczniej w oknie Czyszczenie. Uwaga: programy do archiwów rozpakowują tu otwierane pliki i ktoś mógł na nich pracować.", null),
        T(@"windows(\\.*)?", "Windows. Nie usuwaj ręcznie niczego z tego folderu.", null),
        T(@".*\\mobilesync(\\.*)?", "Kopie zapasowe iPhone'ów i iPadów. Mogą być jedyną kopią zdjęć i wiadomości. Usuwaj je w iTunes lub aplikacji Urządzenia Apple, po rozmowie z właścicielem.", null),
        T(@"(.*\\)?steamapps(\\.*)?", "Gry ze Steam. Odinstaluj je w Steam, wtedy nie zostaną resztki. Zapisy gier są zwykle w chmurze Steam, ale nie zawsze.", null),
        T(@"program files( \(x86\))?(\\.*)?", "Zainstalowane programy. Odinstaluj je w Ustawieniach Windows, w sekcji Aplikacje. Usunięcie samego folderu zostawia resztki i błędy.", null),
        T(@"programdata\\package cache(\\.*)?", "Instalatory składników, na przykład Visual C++. Są potrzebne do aktualizacji i odinstalowania. Nie usuwaj.", null),
        T(@"programdata(\\.*)?", "Wspólne dane programów. Bez wiedzy, do czego służy dany podfolder, lepiej go nie usuwać.", null),
        T(@".*\\node_modules(\\.*)?", "Biblioteki projektu programistycznego. Odtworzy je polecenie npm install, jeśli projekt nadal jest potrzebny.", null),
        T(@"users\\[^\\]+\\appdata(\\.*)?", "Ustawienia i dane programów tego użytkownika. Usunięcie może skasować hasła, pocztę albo zapisy gier.", null),
        T(@"users\\[^\\]+", "Profil użytkownika: dokumenty, zdjęcia, pulpit i ustawienia. Nie usuwaj całego folderu.", null),
        T(@"users", "Profile wszystkich użytkowników tego komputera.", null),
        T(@".*\.(pst|ost)", "Poczta Outlook. Plik PST bywa jedyną kopią wiadomości. OST odtwarza się z serwera.", null),
        T(@".*\.(vhdx?|vmdk|vdi|qcow2)", "Dysk maszyny wirtualnej, WSL albo Dockera. W środku jest cały osobny system z danymi.", null),
        T(@".*\.(iso|img)", "Obraz płyty lub instalatora. Jeśli da się go pobrać ponownie, zwykle można go usunąć.", null),
        T(@".*\.(msi|msix|appx)", "Instalator programu. Jeśli program jest już zainstalowany, a plik leży w Pobranych, zwykle można go usunąć.", null),
        T(@".*\.(bak|tib|tibx|mrimg|wim)", "Kopia zapasowa lub obraz dysku. Sprawdź, czy nie jest jedyna.", null),
    };

    static Tuple<string, string, SystemAction> T(string pattern, string text, SystemAction action) { return Tuple.Create(pattern, text, action); }

    public static Explanation Explain(Node n)
    {
        string path = n.FullPath, below = path.Substring(Path.GetPathRoot(path).Length).TrimStart('\\');
        if (below == "") return new Explanation { Text = "Cały dysk." };
        foreach (var k in Known)
            if (Regex.IsMatch(below, "^(" + k.Item1 + ")$", RegexOptions.IgnoreCase | RegexOptions.Singleline))
                // The Windows tools change the running system, not a customer's disk under another letter.
                return new Explanation { Text = k.Item2, Action = path.StartsWith(SystemRoot, StringComparison.OrdinalIgnoreCase) ? k.Item3 : null };
        if (IsOneDrive(path)) return new Explanation { Text = "Folder synchronizowany z OneDrive. Usunięcie tutaj usuwa pliki także z chmury i innych urządzeń. Żeby zwolnić miejsce, kliknij go prawym przyciskiem w Eksploratorze i wybierz „Zwolnij miejsce”." };
        string type = n.IsFolder ? Analysis.ByType(n).OrderByDescending(t => t.Value.Sum(f => f.Size)).Select(t => t.Key).FirstOrDefault() : Analysis.TypeOf(n, Analysis.TypeOfFolder(path), 0);
        return new Explanation { Text = "Nie znam tego miejsca. " + (type == null ? "Folder jest pusty." : (n.IsFolder ? "Najwięcej zajmuje tu: " : "Rodzaj: ") + type.ToLower() + ".") + " Ostatnio używane: " + Files.Date(LastUsed(n)) + ". Zapytaj właściciela, zanim coś usuniesz." };
    }

    static long LastUsed(Node n) { return n.IsFolder ? Analysis.AllFiles(n, false).Select(f => f.Used).DefaultIfEmpty(n.Used).Max() : n.Used; }

    public static bool IsOneDrive(string path)
    {
        return new[] { "OneDrive", "OneDriveConsumer", "OneDriveCommercial" }.Select(Environment.GetEnvironmentVariable).Any(r => !string.IsNullOrEmpty(r) && (path + "\\").StartsWith(r.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase));
    }

    // Recommendations for the customer. Never a made-up date: a healthy disk can fail tomorrow.
    public static List<string> Recommend(List<Disk> disks, IEnumerable<DriveInfo> drives, Dictionary<string, List<SpacePoint>> space, DateTime today)
    {
        var r = new List<string>();
        foreach (Disk d in disks)
            if (d.Health == Health.Bad) r.Add(d.Model + ": wymień dysk jak najszybciej. Najpierw skopiuj dane.");
            else if (d.Worsening) r.Add(d.Model + ": błędów przybywa. Zrób kopię danych i wymień dysk.");
            else if (d.LifeLeft <= 20) r.Add(d.Model + ": zaplanuj wymianę, zostało " + d.LifeLeft + "% żywotności.");
            else if (d.Health == Health.Warning) r.Add(d.Model + ": zrób kopię danych i skontroluj dysk za 3 miesiące.");
            else if (!d.Ssd && d.Hours > 40000) r.Add(d.Model + ": działa bez błędów, ale ma " + d.Hours.Value.ToString("N0") + " godzin pracy. Zaplanuj wymianę w ciągu roku.");
        foreach (DriveInfo d in drives)
        {
            string key = Snapshot.VolumeKey(d.Name);
            int? days = key != null && space.ContainsKey(key) ? SpaceHistory.DaysLeft(space[key], today) : null;
            if (days <= 180) r.Add("Dysk " + d.Name + " w obecnym tempie zapełni się " + SpaceHistory.InWords(days.Value) + ".");
            else if (d.TotalFreeSpace < d.TotalSize / 10) r.Add("Dysk " + d.Name + " ma mało wolnego miejsca. Rozważ większy dysk albo przeniesienie części danych.");
        }
        if (r.Count == 0) r.Add(disks.All(d => d.Health == Health.Good) ? "Dyski nie zgłaszają problemów. Następna kontrola za rok." : "Nie wszystkie dyski podały dane o swoim stanie, więc nie da się ich ocenić.");
        r.Add("Regularnie rób kopię ważnych danych na innym dysku lub w chmurze.");
        return r;
    }

    // --- before replacing a disk ---

    static readonly int[] Sizes = { 256, 512, 1000, 2000, 4000, 8000, 12000, 16000, 20000, 24000 }; // GB as makers count them

    public static int NewDiskSize(long used) { return Sizes.FirstOrDefault(s => s * 1e9 * 0.8 >= used); } // keeps 20% free; 0: too big for one disk

    public static string Replacement(Disk disk, long used, string letters, Scanner scan, string scanned, bool? bitLocker)
    {
        int size = NewDiskSize(used);
        var t = new List<string> { disk.Model + " (" + letters + ")", "", "Danych do przeniesienia: " + Files.Format(used), "Najmniejszy sensowny dysk: " + (size == 0 ? "jeden dysk nie wystarczy" : size >= 1000 ? size / 1000 + " TB" : size + " GB") + " (zostawia 20% wolnego)", "Złącze obecnego dysku: " + disk.Bus, "Stan obecnego dysku: " + disk.HealthText + (disk.Notes.Count > 0 ? ". " + string.Join("; ", disk.Notes) : ""), "", "Na co uważać (sprawdzono " + scanned + "):" };
        if (disk.Health == Health.Bad || disk.Worsening) t.Add("• Dysk może zawieść w trakcie. Najpierw skopiuj najważniejsze dane, dopiero potem klonuj.");
        if (scan.CloudFiles > 0) t.Add("• Pliki tylko w chmurze: " + scan.CloudFiles.ToString("N0") + " (" + Files.Format(scan.CloudBytes) + "). Kopia ich nie obejmie. Upewnij się, że klient zna hasło do konta.");
        if (scan.Encrypted > 0) t.Add("• Pliki zaszyfrowane w Windows (EFS): " + scan.Encrypted.ToString("N0") + ". Bez certyfikatu użytkownika nie otworzą się na innym systemie.");
        if (bitLocker == true) t.Add("• BitLocker jest włączony. Przed pracą zapisz klucz odzyskiwania.");
        if (bitLocker == null) t.Add("• Nie udało się sprawdzić BitLockera. Sprawdź go ręcznie.");
        if (scan.DeniedFolders > 0) t.Add("• Foldery bez dostępu: " + scan.DeniedFolders.ToString("N0") + ". Zwykłe kopiowanie je pominie, klonowanie dysku nie.");
        t.Add("• Skopiowanie samych plików nie przenosi programów. Do tego trzeba sklonować cały dysk.");
        return string.Join("\n", t);
    }

    // The same value Explorer uses for the padlock on a drive. Works without administrator rights.
    public static bool? BitLocker(string root)
    {
        try
        {
            dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
            object v = shell.NameSpace(root).Self.ExtendedProperty("System.Volume.BitLockerProtection");
            if (v == null) return null;
            int state = Convert.ToInt32(v); // 2: off, 0: this Windows cannot encrypt; anything else is on or changing
            return state != 2 && state != 0;
        }
        catch (Exception) { return null; } // unavailable in this Windows edition
    }
}
