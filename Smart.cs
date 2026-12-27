// Disk health read straight from the disks: the NVMe health log or the ATA SMART attributes.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

enum Health { Unknown, Good, Warning, Bad }

sealed class Disk
{
    public const string CableErrors = "Błędy transmisji (zwykle kabel)";

    public string Model = "", Serial = "", Bus = "", Letters = "";
    public long Size;
    public bool Ssd;
    public int? Temperature, LifeLeft; // Celsius, percent
    public long? Hours, Written;
    public Health Health;
    public List<string> Notes = new List<string>();
    public Dictionary<string, long> Errors = new Dictionary<string, long>(); // counters that should stay at zero
    public bool Worsening; // the counters grew since an earlier day

    public string Key { get { return Model + "|" + Serial + "|" + Size; } } // the same disk in any computer or dock

    public string HealthText { get { return new[] { "Brak danych", "Dobry", "Uwaga", "Zły" }[(int)Health]; } }

    public void Raise(Health level, string note) { if (level > Health) Health = level; Notes.Add(note); }

    public static List<Disk> ReadAll()
    {
        var letters = new Dictionary<int, string>();
        foreach (DriveInfo d in DriveInfo.GetDrives().Where(x => x.DriveType == DriveType.Fixed || x.DriveType == DriveType.Removable))
            using (SafeFileHandle h = Open(@"\\.\" + d.Name.TrimEnd('\\'), false))
            {
                byte[] b = Query(h, 0x2D1080, new byte[0], 12); // IOCTL_STORAGE_GET_DEVICE_NUMBER
                if (b == null || BitConverter.ToInt32(b, 0) != 7) continue; // 7: a real disk, not a virtual drive such as Google Drive
                int n = BitConverter.ToInt32(b, 4);
                letters[n] = (letters.ContainsKey(n) ? letters[n] + " " : "") + d.Name.TrimEnd('\\');
            }
        var disks = new List<Disk>();
        for (int i = 0; i < 32; i++)
            using (SafeFileHandle h = Open(@"\\.\PhysicalDrive" + i, false))
                if (!h.IsInvalid) disks.Add(Read(h, i, letters.ContainsKey(i) ? letters[i] : ""));
        return disks;
    }

    static Disk Read(SafeFileHandle h, int index, string letters)
    {
        var disk = new Disk { Letters = letters };
        int bus = 0;
        byte[] b = Query(h, 0x2D1400, new byte[12], 1024); // STORAGE_DEVICE_DESCRIPTOR
        if (b != null)
        {
            bus = BitConverter.ToInt32(b, 28);
            disk.Model = (Text(b, 12) + " " + Text(b, 16)).Trim();
            disk.Serial = Text(b, 24);
        }
        disk.Bus = bus == 17 ? "NVMe" : bus == 11 || bus == 3 ? "SATA" : bus == 7 ? "USB" : bus == 8 ? "RAID" : bus == 12 || bus == 13 ? "Karta pamięci" : bus == 14 || bus == 15 ? "Wirtualny" : "Inne";
        b = Query(h, 0x700A0, new byte[0], 256); // IOCTL_DISK_GET_DRIVE_GEOMETRY_EX
        if (b != null) disk.Size = BitConverter.ToInt64(b, 24);
        var seek = new byte[12];
        seek[0] = 7; // StorageDeviceSeekPenaltyProperty
        b = Query(h, 0x2D1400, seek, 12);
        disk.Ssd = bus == 17 || b != null && b[8] == 0;

        // StorageDeviceProtocolSpecificProperty: NVMe (3), log page (2), number 2 = health
        var q = new byte[8 + 40 + 512];
        int[] head = { 50, 0, 3, 2, 2, 0, 40, 512 };
        Buffer.BlockCopy(head, 0, q, 0, 32);
        b = Query(h, 0x2D1400, q, q.Length);
        if (b != null) { disk.ParseNvme(b.Skip(48).ToArray()); return disk; }

        b = Query(h, 0x2D1100, new byte[0], 516); // IOCTL_STORAGE_PREDICT_FAILURE: a flag, then the SMART data
        bool failing = b != null && BitConverter.ToInt32(b, 0) != 0;
        byte[] smart = b == null ? null : b.Skip(4).ToArray();
        if (!IsSmart(smart)) smart = ReadThroughBridge(index);
        if (IsSmart(smart)) disk.ParseAta(smart);
        else disk.Notes.Add("Dysk nie podał danych SMART");
        if (failing) disk.Raise(Health.Bad, "Dysk sam zgłasza zbliżającą się awarię");
        return disk;
    }

    // SAT "ATA PASS-THROUGH (16)" with SMART READ DATA: works for most USB docks. Needs administrator rights.
    static byte[] ReadThroughBridge(int index)
    {
        using (SafeFileHandle h = Open(@"\\.\PhysicalDrive" + index, true))
        {
            var p = new byte[88 + 512]; // SCSI_PASS_THROUGH (x64), 32 bytes of sense data, sector
            p[0] = 56; p[6] = 16; p[7] = 32; p[8] = 1;
            BitConverter.GetBytes(512).CopyTo(p, 12);
            p[16] = 10; // seconds
            p[24] = 88; p[32] = 56;
            new byte[] { 0x85, 8, 0x0E, 0, 0xD0, 0, 1, 0, 0, 0, 0x4F, 0, 0xC2, 0, 0xB0, 0 }.CopyTo(p, 36);
            byte[] b = Query(h, 0x4D004, p, p.Length);
            return b == null ? null : b.Skip(88).ToArray();
        }
    }

    // The bytes of a SMART sector add up to zero.
    static bool IsSmart(byte[] d) { return d != null && d.Any(x => x != 0) && d.Sum(x => x) % 256 == 0; }

    public void ParseNvme(byte[] d)
    {
        if (d.All(x => x == 0)) { Notes.Add("Dysk nie podał danych SMART"); return; }
        Health = Health.Good;
        int kelvin = BitConverter.ToUInt16(d, 1);
        if (kelvin > 0) Temperature = kelvin - 273;
        LifeLeft = Math.Max(0, 100 - d[5]);
        Written = (long)Math.Min(long.MaxValue / 2, BitConverter.ToUInt64(d, 48) * 512000.0);
        Hours = BitConverter.ToInt64(d, 128);
        long errors = BitConverter.ToInt64(d, 160);
        if ((d[0] & ~2) != 0) Raise(Health.Bad, "Dysk zgłasza stan krytyczny"); // bit 1 is temperature only
        if (d[3] < d[4]) Raise(Health.Bad, "Kończą się komórki zapasowe: " + d[3] + "%");
        Errors["Błędy odczytu danych"] = errors;
        if (errors > 0) Raise(Health.Warning, "Błędy odczytu danych: " + errors);
        Judge(70);
    }

    public void ParseAta(byte[] d)
    {
        Health = Health.Good;
        var raw = new Dictionary<int, long>();
        var value = new Dictionary<int, int>();
        for (int i = 2; i < 362; i += 12)
            if (d[i] != 0) { value[d[i]] = d[i + 3]; raw[d[i]] = BitConverter.ToUInt32(d, i + 5); } // the upper raw bytes hold vendor extras
        if (raw.ContainsKey(9)) Hours = raw[9];
        foreach (int id in new[] { 194, 190 })
            if (Temperature == null && raw.ContainsKey(id) && (raw[id] & 255) > 0) Temperature = (int)(raw[id] & 255);
        // Makers use different attributes for the remaining life; the normalized value counts down from 100.
        if (Ssd) foreach (int id in new[] { 231, 202, 177, 233 })
            if (LifeLeft == null && value.ContainsKey(id) && value[id] <= 100) LifeLeft = value[id];
        Action<int, string> check = (id, text) => { if (!raw.ContainsKey(id)) return; Errors[text] = raw[id]; if (raw[id] > 0) Raise(Health.Warning, text + ": " + raw[id]); };
        check(5, "Wymienione uszkodzone sektory");
        check(197, "Sektory oczekujące na naprawę");
        check(198, "Sektory nie do odczytania");
        if (raw.ContainsKey(199)) Errors[CableErrors] = raw[199];
        if (raw.ContainsKey(199) && raw[199] > 0) Notes.Add(CableErrors + ": " + raw[199]);
        Judge(Ssd ? 65 : 55);
    }

    void Judge(int hot)
    {
        if (LifeLeft <= 10) Raise(LifeLeft == 0 ? Health.Bad : Health.Warning, "Dysk SSD jest prawie zużyty");
        if (Temperature >= hot) Raise(Health.Warning, "Wysoka temperatura");
    }

    static string Text(byte[] b, int at)
    {
        int from = BitConverter.ToInt32(b, at);
        if (from <= 0 || from >= b.Length) return "";
        int to = Array.IndexOf(b, (byte)0, from);
        return Encoding.ASCII.GetString(b, from, (to < 0 ? b.Length : to) - from).Trim();
    }

    // Without read access (0) Windows still answers most questions about a disk, also to a regular user.
    static SafeFileHandle Open(string path, bool access) { return CreateFile(path, access ? 0xC0000000 : 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero); }

    static byte[] Query(SafeFileHandle h, uint code, byte[] input, int size)
    {
        var output = new byte[size];
        int got;
        return !h.IsInvalid && DeviceIoControl(h, code, input, input.Length, output, size, out got, IntPtr.Zero) ? output : null;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern SafeFileHandle CreateFile(string path, uint access, int share, IntPtr security, int mode, int flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool DeviceIoControl(SafeFileHandle h, uint code, byte[] input, int inputSize, byte[] output, int outputSize, out int got, IntPtr overlapped);
}
