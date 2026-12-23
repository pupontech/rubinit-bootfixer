// Stands in for diskpart, bcdedit, bcdboot ... when Test-Cmd.ps1 runs BootFix-Minimal.cmd. Compiled by the
// test and copied under each program's name. Logs every call; changes only files in the test folder
// and maps the "assigned" drive letter to a test folder with subst.
using System; using System.Diagnostics; using System.IO; using System.Linq;
static class FakeTool {
    static string dir, name;
    static bool Has(string f) { return File.Exists(Path.Combine(dir, f)); }
    static string Opt(string f) { return Has(f) ? File.ReadAllText(Path.Combine(dir, f)).Trim() : ""; }
    static void Subst(string args) { using (var p = Process.Start(new ProcessStartInfo("subst.exe", args) { UseShellExecute = false })) p.WaitForExit(); }
    static int Main(string[] a) {
        if (a.Length == 1 && a[0] == "--warm") return 0; // New-Pc: the first start of a new copy, not logged
        var exe = Process.GetCurrentProcess().MainModule.FileName;
        name = Path.GetFileNameWithoutExtension(exe).ToLowerInvariant();
        dir = Path.GetDirectoryName(Path.GetDirectoryName(exe));
        string[] script = name == "diskpart" ? File.ReadAllLines(a[1]) : new string[0];
        string line = name + " " + (script.Length > 0 ? string.Join("; ", script.Select(x => x.Trim())) : string.Join(" ", a));
        File.AppendAllText(Path.Combine(dir, "calls.log"), line + "\r\n");
        string fail = Opt("fail.txt");
        if (fail != "" && line.StartsWith(fail)) { Console.WriteLine("fake: told to fail"); return 5; }
        bool gpt = !Has("mbr");
        string win = Opt("win.txt");
        switch (name) {
            case "reg":
                if (line.Contains("MiniNT")) return 0;
                Console.WriteLine("\r\nHKEY_LOCAL_MACHINE\\SYSTEM\\CurrentControlSet\\Control\r\n    PEFirmwareType    REG_DWORD    " + (Has("fw") ? Opt("fw") : "0x2") + "\r\n");
                return 0;
            case "diskpart":
                string last = script[script.Length - 1].Trim();
                string head = "  Volume ###  Ltr  Label        Fs     Type        Size     Status     Info\r\n  ----------  ---  -----------  -----  ----------  -------  ---------  --------\r\n";
                Console.WriteLine("\r\nMicrosoft DiskPart version 10.0.26100.1\r\n\r\nCopyright (C) Microsoft Corporation.\r\nOn computer: MINWINPC\r\n");
                if (last == "detail disk")
                    Console.WriteLine((Has("german") ? "" : "Volume 1 is the selected volume.\r\n\r\n  Disk ###  Status         Size     Free     Dyn  Gpt\r\n  --------  -------------  -------  -------  ---  ---\r\n  Disk 0    Online         3726 GB      0 B        *\r\n* Disk 1    Online          476 GB      0 B        *\r\n") +
                        "\r\nExample NVMe 512GB\r\nDisk ID: " + (gpt ? "{4C05C4B0-7A11-4A5E-9C53-0123456789AB}" : "1A2B3C4D") + "\r\nType   : NVMe\r\n\r\n" + head + "* Volume 1     " + win + "   Windows      NTFS   Partition    475 GB  Healthy    \r\n");
                else if (last == "list partition")
                    Console.WriteLine("Disk 1 is now the selected disk.\r\n\r\n  Partition ###  Type              Size     Offset\r\n  -------------  ----------------  -------  -------\r\n  Partition 1    System             100 MB  1024 KB\r\n* Partition 2    Primary            475 GB   101 MB\r\n");
                else if (last == "detail partition") {
                    bool sys = script[1].Trim() == "select partition 1" && !Has("noesp");
                    Console.WriteLine("Partition " + script[1].Trim().Last() + "\r\n" + (gpt ? "Type    : " + (sys ? "c12a7328-f81f-11d2-ba4b-00a0c93ec93b" : "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7") + "\r\nHidden  : Yes\r\nRequired: No\r\nAttrib  : 0X8000000000000000" : "Type  : 07\r\nHidden: No\r\nActive: " + (sys ? "Yes" : "No")) +
                        "\r\nOffset in Bytes: 1048576\r\n\r\n" + head + (sys ? "* Volume 2         SYSTEM       FAT32  Partition    100 MB  Healthy    Hidden" : "* Volume 1     " + win + "   Windows      NTFS   Partition    475 GB  Healthy    ") + "\r\n");
                } else if (last == "list volume")
                    Console.WriteLine(head + "  Volume 1     " + win + "   Windows      NTFS   Partition    475 GB  Healthy    \r\n" + (script.Length > 1 ? "*" : " ") + " Volume 2         SYSTEM       FAT32  Partition    100 MB  Healthy    Hidden\r\n");
                else if (last.StartsWith("assign letter=")) { Subst(last.Substring(14) + ": \"" + Path.Combine(dir, "esp") + "\""); File.WriteAllText(Path.Combine(dir, "letter.txt"), last.Substring(14)); }
                else if (last.StartsWith("remove letter=")) { Subst(last.Substring(14) + ": /D"); File.Delete(Path.Combine(dir, "letter.txt")); }
                return 0;
            case "bcdedit":
                if (line.Contains("/enum") && Has("badbcd") && !Has("rebuilt")) { Console.WriteLine("The boot configuration data store could not be opened."); return 1; }
                if (line.Contains("/enum")) Console.WriteLine("\r\nWindows Boot Loader\r\n-------------------\r\nidentifier              {default}\r\nosdevice                partition=" + win + ":\r\n" + (Has("safeboot") ? "safeboot                Minimal\r\n" : ""));
                return 0;
            case "bcdboot":
                string store = Path.Combine(dir, a[4] == "UEFI" ? "esp\\EFI\\Microsoft\\Boot\\BCD" : "esp\\Boot\\BCD");
                if (File.Exists(store)) File.SetAttributes(store, FileAttributes.Normal);
                File.WriteAllText(store, "new"); File.WriteAllText(Path.Combine(dir, "rebuilt"), "");
                Console.WriteLine("Boot files successfully created."); return 0;
            case "attrib":
                var p2 = a.Last(); var at = File.GetAttributes(p2); var hs = FileAttributes.Hidden | FileAttributes.System;
                File.SetAttributes(p2, a[0] == "-h" ? at & ~(hs | FileAttributes.ReadOnly) : at | hs); return 0;
        }
        return 0;
    }
}
