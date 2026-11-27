Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ("Win32Helper" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public struct IO_COUNTERS {
    public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount;
    public ulong ReadTransferCount, WriteTransferCount, OtherTransferCount;
}

[StructLayout(LayoutKind.Sequential)]
public struct FLASHWINFO {
    public uint cbSize;
    public IntPtr hwnd;
    public uint dwFlags;
    public uint uCount;
    public uint dwTimeout;
}

public class Win32Helper {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetProcessIoCounters(IntPtr hProcess, out IO_COUNTERS lpIoCounters);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool FlashWindowEx(ref FLASHWINFO pwfi);

    public static long GetWrittenBytes(IntPtr handle) {
        IO_COUNTERS c;
        return GetProcessIoCounters(handle, out c) ? (long)c.WriteTransferCount : 0;
    }

    public static void FlashTaskbar(IntPtr hwnd) {
        FLASHWINFO fw = new FLASHWINFO();
        fw.cbSize = (uint)Marshal.SizeOf(typeof(FLASHWINFO));
        fw.hwnd = hwnd;
        fw.dwFlags = 3;
        fw.uCount = 3;
        fw.dwTimeout = 0;
        FlashWindowEx(ref fw);
    }
}
"@
}

$AppRoot = $PSScriptRoot
$DefaultKeysDir = Join-Path $AppRoot "Keys"
$DefaultOutDir = Join-Path $AppRoot "Outputs"
$Ps3DecExe = Join-Path $AppRoot "PS3Dec.exe"
$ReadmeFile = Join-Path $AppRoot "README.md"
$SettingsFile = Join-Path $AppRoot "settings.json"
$NL = [Environment]::NewLine
$script:proc = $null
$script:cancelled = $false

function Load-Settings {
    $cfg = [PSCustomObject]@{
        KeysDir = $DefaultKeysDir
        OutDir  = $DefaultOutDir
        LastIsoDir = ""
        DeleteSource = $false
    }
    if (Test-Path $SettingsFile) {
        try {
            $saved = Get-Content $SettingsFile -Raw | ConvertFrom-Json
            if ($saved.KeysDir -and (Test-Path $saved.KeysDir)) { $cfg.KeysDir = $saved.KeysDir }
            if ($saved.OutDir) { $cfg.OutDir = $saved.OutDir }
            if ($saved.LastIsoDir -and (Test-Path $saved.LastIsoDir)) { $cfg.LastIsoDir = $saved.LastIsoDir }
            if ($null -ne $saved.DeleteSource) { $cfg.DeleteSource = [bool]$saved.DeleteSource }
        } catch { }
    }
    return $cfg
}

function Save-Settings {
    try {
        $isoPath = $txtIso.Text.Trim()
        $lastIsoFolder = if ($isoPath -and (Test-Path $isoPath)) { [IO.Path]::GetDirectoryName($isoPath) } else { $script:cfg.LastIsoDir }
        $delSrc = if ($chkDeleteSrc) { [bool]$chkDeleteSrc.Checked } else { $false }
        $script:cfg = [PSCustomObject]@{
            KeysDir = $txtDkeyDir.Text.Trim()
            OutDir  = $txtOut.Text.Trim()
            LastIsoDir = $lastIsoFolder
            DeleteSource = $delSrc
        }
        $script:cfg | ConvertTo-Json | Set-Content $SettingsFile -Encoding UTF8
    } catch { }
}

$script:cfg = Load-Settings

$form = New-Object System.Windows.Forms.Form
$form.Text = "PS3ISOdecrypt"
$form.Size = New-Object System.Drawing.Size(550, 595)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false



function Find-Dkey([string]$isoPath) {
    if ([string]::IsNullOrWhiteSpace($isoPath)) { return }
    $txtLog.Clear()

    if (Test-Path $isoPath) {
        $size = (Get-Item $isoPath).Length
        if (Test-DecryptedIso $isoPath $size) {
            $txtDkey.Text = ""
            $txtLog.AppendText("*** NOTICE: This ISO is ALREADY decrypted! ***" + $NL)
            $txtLog.AppendText("Do not run PS3Dec on it again or it will scramble the game." + $NL)
            $lblStatus.Text = "Ready (ISO is already decrypted)."
            return
        }
    }

    $baseName = [IO.Path]::GetFileNameWithoutExtension($isoPath)
    $isoDir = [IO.Path]::GetDirectoryName($isoPath)
    $dkeyFolder = $txtDkeyDir.Text.Trim()
    $paths = @(
        (Join-Path $dkeyFolder "$baseName.dkey"),
        (Join-Path $isoDir "$baseName.dkey"),
        (Join-Path (Join-Path $isoDir "Keys") "$baseName.dkey")
    )
    foreach ($p in $paths) {
        if ($p -and (Test-Path $p)) {
            $txtDkey.Text = (Get-Content $p -Raw).Trim()
            $txtLog.AppendText("Auto-loaded DKEY from:$NL$p$NL")
            $lblStatus.Text = "Ready (DKEY auto-loaded)."
            return
        }
    }
    $txtLog.AppendText("No matching .dkey file found - paste key manually.$NL")
    $lblStatus.Text = "Ready (Manual DKEY required)."
}

function Read-BE32([byte[]]$buf, [int]$offset) {
    $b0 = [uint32]$buf.GetValue($offset)
    $b1 = [uint32]$buf.GetValue($offset + 1)
    $b2 = [uint32]$buf.GetValue($offset + 2)
    $b3 = [uint32]$buf.GetValue($offset + 3)
    return ($b0 -shl 24) -bor ($b1 -shl 16) -bor ($b2 -shl 8) -bor $b3
}

function Get-Ps3Regions([string]$isoPath) {
    $regions = @()
    try {
        $fs = [IO.File]::OpenRead($isoPath)
        $h = New-Object byte[] 4096
        $fs.Read($h, 0, 4096) | Out-Null
        $fs.Close()
        $plainCount = Read-BE32 $h 0
        if ($plainCount -gt 0 -and $plainCount -lt 64) {
            for ($i = 0; $i -lt $plainCount; $i++) {
                $b = 8 + ($i * 8)
                $s = Read-BE32 $h $b
                $e = Read-BE32 $h ($b + 4)
                $regions += [PSCustomObject]@{ Type = "Copying"; Start = [long]$s; End = [long]$e; Logged = $false }
                if ($i -lt ($plainCount - 1)) {
                    $ns = Read-BE32 $h ($b + 8)
                    if (($e + 1) -lt $ns) {
                        $regions += [PSCustomObject]@{ Type = "Decrypting"; Start = ([long]$e + 1); End = ([long]$ns - 1); Logged = $false }
                    }
                }
            }
        }
    } catch { }
    return $regions
}

function Test-DecryptedIso([string]$isoPath, [long]$expectedBytes) {
    if (-not (Test-Path $isoPath)) { return $false }

    $actualBytes = 0L
    for ($try = 0; $try -lt 10; $try++) {
        $actualBytes = (Get-Item $isoPath).Length
        if ($actualBytes -eq $expectedBytes) { break }
        Start-Sleep -Milliseconds 200
    }
    if ($actualBytes -ne $expectedBytes) { return $false }

    $fs = $null
    for ($try = 0; $try -lt 10; $try++) {
        try {
            $fs = [IO.File]::Open($isoPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            break
        } catch {
            Start-Sleep -Milliseconds 200
        }
    }
    if (-not $fs) { return $false }

    try {
        $pvd = New-Object byte[] 2048
        $fs.Position = 32768
        $fs.Read($pvd, 0, 2048) | Out-Null

        $r0 = [uint32]$pvd.GetValue(158)
        $r1 = [uint32]$pvd.GetValue(159)
        $r2 = [uint32]$pvd.GetValue(160)
        $r3 = [uint32]$pvd.GetValue(161)
        $rootLba = $r0 -bor ($r1 -shl 8) -bor ($r2 -shl 16) -bor ($r3 -shl 24)

        $startPos = if ($rootLba -gt 0) { [long]$rootLba * 2048L } else { 0L }
        if ($startPos -ge $actualBytes) { $startPos = 0L }
        $fs.Position = $startPos

        $dirBuf = New-Object byte[] 4194304
        $read = $fs.Read($dirBuf, 0, $dirBuf.Length)

        $asciiTarget = [System.Text.Encoding]::ASCII.GetBytes("EBOOT.BIN")
        $utf16Target = [System.Text.Encoding]::BigEndianUnicode.GetBytes("EBOOT.BIN")

        foreach ($target in @($asciiTarget, $utf16Target)) {
            for ($i = 33; $i -lt ($read - $target.Length); $i++) {
                $match = $true
                for ($j = 0; $j -lt $target.Length; $j++) {
                    if ($dirBuf.GetValue($i + $j) -ne $target.GetValue($j)) { $match = $false; break }
                }
                if ($match) {
                    $recStart = $i - 33
                    if ($recStart -ge 0) {
                        $b0 = [uint32]$dirBuf.GetValue($recStart + 2)
                        $b1 = [uint32]$dirBuf.GetValue($recStart + 3)
                        $b2 = [uint32]$dirBuf.GetValue($recStart + 4)
                        $b3 = [uint32]$dirBuf.GetValue($recStart + 5)
                        $lba = $b0 -bor ($b1 -shl 8) -bor ($b2 -shl 16) -bor ($b3 -shl 24)

                        $byteOffset = [long]$lba * 2048L
                        if ($byteOffset -gt 0 -and ($byteOffset + 8) -lt $actualBytes) {
                            $fs.Position = $byteOffset
                            $magic = New-Object byte[] 8
                            $fs.Read($magic, 0, 8) | Out-Null
                            if ($magic.GetValue(0) -eq 0x53 -and $magic.GetValue(1) -eq 0x43 -and $magic.GetValue(2) -eq 0x45 -and $magic.GetValue(3) -eq 0x00) {
                                return $true
                            }
                        }
                    }
                }
            }
        }
    } finally {
        $fs.Close()
    }
    return $false
}

function Show-DeleteConfirm([string]$isoFilePath, [double]$sizeGB) {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Verification Complete"
    $dlg.Size = New-Object System.Drawing.Size(430, 185)
    $dlg.StartPosition = "CenterScreen"
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.ControlBox = $false

    $fileName = [IO.Path]::GetFileName($isoFilePath)
    $lbl = New-Object System.Windows.Forms.Label -Property @{
        Text = "Decryption complete and verified (Valid SCE header)!$NL$NL" + "Delete encrypted source ISO ($sizeGB GB)?$NL$fileName"
        Location = "20,18"
        Size = "380,75"
    }

    $btnDel = New-Object System.Windows.Forms.Button -Property @{
        Text = "Delete Source ISO"
        Location = "85,105"
        Size = "130,32"
        DialogResult = [System.Windows.Forms.DialogResult]::Yes
    }

    $btnKeep = New-Object System.Windows.Forms.Button -Property @{
        Text = "Keep Source ISO"
        Location = "225,105"
        Size = "130,32"
        DialogResult = [System.Windows.Forms.DialogResult]::No
    }

    $dlg.Controls.AddRange(@($lbl, $btnDel, $btnKeep))
    $dlg.AcceptButton = $btnKeep
    return $dlg.ShowDialog($form)
}



$menuStrip = New-Object System.Windows.Forms.MenuStrip
$menuFile = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "&File" }
$miOpenIso = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "Open &ISO..." }
$miOpenOut = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "Open &Output Folder" }
$miResetDirs = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "&Reset Default Folders" }
$miExit = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "E&xit" }
$menuFile.DropDownItems.AddRange(@($miOpenIso, $miOpenOut, (New-Object System.Windows.Forms.ToolStripSeparator), $miResetDirs, (New-Object System.Windows.Forms.ToolStripSeparator), $miExit))

$menuHelp = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "&Help" }
$miReadme = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "Open &README" }
$miAbout = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "&About" }
$menuHelp.DropDownItems.AddRange(@($miReadme, $miAbout))

$menuStrip.Items.AddRange(@($menuFile, $menuHelp))
$form.MainMenuStrip = $menuStrip

$lblIso = New-Object System.Windows.Forms.Label -Property @{ Text = "Encrypted Redump ISO:"; Location = "20,35"; AutoSize = $true }
$txtIso = New-Object System.Windows.Forms.TextBox -Property @{ Location = "20,55"; Size = "410,23" }
$btnIso = New-Object System.Windows.Forms.Button -Property @{ Text = "Browse..."; Location = "440,53"; Size = "75,25" }

$pickIsoAction = {
    $d = New-Object System.Windows.Forms.OpenFileDialog -Property @{ Filter = "ISO Files (*.iso)|*.iso|All Files (*.*)|*.*" }
    if ($script:cfg.LastIsoDir -and (Test-Path $script:cfg.LastIsoDir)) { $d.InitialDirectory = $script:cfg.LastIsoDir }
    if ($d.ShowDialog() -eq "OK") {
        $txtIso.Text = $d.FileName
        Save-Settings
        Find-Dkey $d.FileName
    }
}
$btnIso.Add_Click($pickIsoAction)
$miOpenIso.Add_Click($pickIsoAction)

$lblDkeyDir = New-Object System.Windows.Forms.Label -Property @{ Text = "DKEY Search Folder (Checks here and next to ISO):"; Location = "20,90"; AutoSize = $true }
$txtDkeyDir = New-Object System.Windows.Forms.TextBox -Property @{ Text = $script:cfg.KeysDir; Location = "20,110"; Size = "410,23" }
$btnDkeyDir = New-Object System.Windows.Forms.Button -Property @{ Text = "Browse..."; Location = "440,108"; Size = "75,25" }
$btnDkeyDir.Add_Click({
    $f = New-Object System.Windows.Forms.FolderBrowserDialog
    if ($f.ShowDialog() -eq "OK") {
        $txtDkeyDir.Text = $f.SelectedPath
        Save-Settings
        Find-Dkey $txtIso.Text
    }
})

$lblDkey = New-Object System.Windows.Forms.Label -Property @{ Text = "32-Character DKEY:"; Location = "20,145"; AutoSize = $true }
$txtDkey = New-Object System.Windows.Forms.TextBox -Property @{ Location = "20,165"; Size = "495,23" }

$lblOut = New-Object System.Windows.Forms.Label -Property @{ Text = "Output Folder:"; Location = "20,200"; AutoSize = $true }
$txtOut = New-Object System.Windows.Forms.TextBox -Property @{ Text = $script:cfg.OutDir; Location = "20,220"; Size = "325,23" }
$btnOut = New-Object System.Windows.Forms.Button -Property @{ Text = "Browse..."; Location = "355,218"; Size = "75,25" }
$btnOut.Add_Click({
    $f = New-Object System.Windows.Forms.FolderBrowserDialog
    if ($f.ShowDialog() -eq "OK") {
        $txtOut.Text = $f.SelectedPath
        Save-Settings
    }
})

$openOutAction = {
    $dir = $txtOut.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($dir)) { return }
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    Start-Process explorer.exe "`"$dir`""
}
$btnOpenOut = New-Object System.Windows.Forms.Button -Property @{ Text = "Open Folder"; Location = "435,218"; Size = "80,25" }
$btnOpenOut.Add_Click($openOutAction)
$miOpenOut.Add_Click($openOutAction)

$chkDeleteSrc = New-Object System.Windows.Forms.CheckBox -Property @{
    Text = "Ask to delete encrypted source ISO after successful SCE verification"
    Location = "20,252"
    AutoSize = $true
    Checked = $script:cfg.DeleteSource
}
$chkDeleteSrc.Add_CheckedChanged({ Save-Settings })

$miResetDirs.Add_Click({
    $txtDkeyDir.Text = $DefaultKeysDir
    $txtOut.Text = $DefaultOutDir
    $script:cfg.LastIsoDir = ""
    Save-Settings
    $lblStatus.Text = "Folders reset to default (Keys / Outputs)."
})
$miExit.Add_Click({ $form.Close() })
$miReadme.Add_Click({
    if (Test-Path $ReadmeFile) {
        Start-Process notepad.exe "`"$ReadmeFile`""
    } else {
        [System.Windows.Forms.MessageBox]::Show("README.txt not found in:`n$AppRoot", "README Missing")
    }
})
$miAbout.Add_Click({
    [System.Windows.Forms.MessageBox]::Show("PS3ISOdecrypt`nA lightweight PS3Dec GUI with auto DKEY lookup and ISO9660 SCE verification.", "About PS3ISOdecrypt")
})

$btnRun = New-Object System.Windows.Forms.Button -Property @{ Text = "Decrypt ISO"; Location = "20,282"; Size = "375,35"; Font = (New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)) }
$btnCancel = New-Object System.Windows.Forms.Button -Property @{ Text = "Cancel"; Location = "405,282"; Size = "110,35"; Font = (New-Object System.Drawing.Font("Segoe UI", 10)); Enabled = $false }

$progressBar = New-Object System.Windows.Forms.ProgressBar -Property @{ Location = "20,326"; Size = "495,20"; Minimum = 0; Maximum = 100 }
$lblLog = New-Object System.Windows.Forms.Label -Property @{ Text = "Decryption Log:"; Location = "20,354"; AutoSize = $true }
$txtLog = New-Object System.Windows.Forms.TextBox -Property @{
    Location = "20,374"; Size = "495,138"; Multiline = $true; ScrollBars = "Vertical"; ReadOnly = $true
    BackColor = [System.Drawing.Color]::FromArgb(24, 24, 24); ForeColor = [System.Drawing.Color]::FromArgb(220, 220, 220)
    Font = (New-Object System.Drawing.Font("Consolas", 9))
}

$logMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miCopyLog = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "Copy Log" }
$miClearLog = New-Object System.Windows.Forms.ToolStripMenuItem -Property @{ Text = "Clear Log" }
$miCopyLog.Add_Click({
    if (-not [string]::IsNullOrEmpty($txtLog.Text)) {
        [System.Windows.Forms.Clipboard]::SetText($txtLog.Text)
        $lblStatus.Text = "Log copied to clipboard."
    }
})
$miClearLog.Add_Click({
    $txtLog.Clear()
    $lblStatus.Text = "Log cleared."
})
$logMenu.Items.AddRange(@($miCopyLog, $miClearLog))
$txtLog.ContextMenuStrip = $logMenu

$lblStatus = New-Object System.Windows.Forms.Label -Property @{ Text = "Ready."; Location = "20,520"; Size = "495,22" }

$form.Controls.AddRange(@($menuStrip,$lblIso,$txtIso,$btnIso,$lblDkeyDir,$txtDkeyDir,$btnDkeyDir,$lblDkey,$txtDkey,$lblOut,$txtOut,$btnOut,$btnOpenOut,$chkDeleteSrc,$btnRun,$btnCancel,$progressBar,$lblLog,$txtLog,$lblStatus))

$btnCancel.Add_Click({
    if ($script:proc -and -not $script:proc.HasExited) { $script:cancelled = $true; $script:proc.Kill() }
})



$btnRun.Add_Click({
    $iso = $txtIso.Text.Trim()
    $dkey = $txtDkey.Text.Trim()
    $outDir = $txtOut.Text.Trim()

    if (-not (Test-Path $Ps3DecExe)) { [System.Windows.Forms.MessageBox]::Show("PS3Dec.exe not found inside PS3ISOdecrypt folder!"); return }
    if (-not (Test-Path $iso)) { [System.Windows.Forms.MessageBox]::Show("Please select a valid ISO file."); return }

    $totalBytes = (Get-Item $iso).Length
    if (Test-DecryptedIso $iso $totalBytes) {
        [System.Windows.Forms.MessageBox]::Show("This ISO is ALREADY decrypted! Running PS3Dec on it will scramble the game.", "Already Decrypted")
        return
    }

    if ($dkey.Length -ne 32) { [System.Windows.Forms.MessageBox]::Show("DKEY must be 32 characters."); return }
    if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }

    $outFile = Join-Path $outDir ([IO.Path]::GetFileName($iso))
    if ($iso -eq $outFile) { [System.Windows.Forms.MessageBox]::Show("Input ISO and output file cannot be the exact same path!"); return }
    if (Test-Path $outFile) { Remove-Item $outFile -Force }

    Save-Settings
    $totalGB = [Math]::Round($totalBytes / 1GB, 2)
    $regions = Get-Ps3Regions $iso

    $txtLog.Clear()
    $txtLog.AppendText("Starting decryption of $([IO.Path]::GetFileName($iso)) ($totalGB GB)...$NL")
    $txtLog.AppendText("Decryption key: $($dkey.ToLower())$NL$NL")
    $progressBar.Value = 0
    $lblStatus.Text = "Decrypting... 0% (0.00 / $totalGB GB) | Starting..."
    $btnRun.Enabled = $false
    $btnCancel.Enabled = $true
    $script:cancelled = $false

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $psi = New-Object System.Diagnostics.ProcessStartInfo -Property @{
        FileName = $Ps3DecExe
        Arguments = "d key $dkey `"$iso`" `"$outFile`""
        UseShellExecute = $false
        CreateNoWindow = $true
    }
    $script:proc = New-Object System.Diagnostics.Process -Property @{ StartInfo = $psi }
    $script:proc.Start() | Out-Null

    while (-not $script:proc.HasExited) {
        $curBytes = [Win32Helper]::GetWrittenBytes($script:proc.Handle)
        if ($curBytes -gt 0) {
            $curSector = [long]($curBytes / 2048)
            $pct = [Math]::Min(100, [int](($curBytes / $totalBytes) * 100))
            $curGB = [Math]::Round(([Math]::Min($curBytes, $totalBytes)) / 1GB, 2)
            $elapsed = $sw.Elapsed.TotalSeconds

            if ($elapsed -gt 0.5) {
                $mbPerSec = [Math]::Round(($curBytes / 1MB) / $elapsed, 1)
                $remBytes = if ($totalBytes -gt $curBytes) { $totalBytes - $curBytes } else { 0 }
                $etaSec = if ($mbPerSec -gt 0) { [int](($remBytes / 1MB) / $mbPerSec) } else { 0 }
                $etaMins = [int][Math]::Floor($etaSec / 60)
                $etaSecs = [int]($etaSec % 60)
                $etaStr = $etaMins.ToString("00") + "m " + $etaSecs.ToString("00") + "s"
                $lblStatus.Text = "Decrypting... $pct% ($curGB / $totalGB GB) | $mbPerSec MB/s | ETA: $etaStr"
            } else {
                $lblStatus.Text = "Decrypting... $pct% ($curGB / $totalGB GB)"
            }
            $progressBar.Value = $pct

            foreach ($r in $regions) {
                if (-not $r.Logged -and $curSector -ge $r.Start) {
                    $r.Logged = $true
                    $txtLog.AppendText("$($r.Type.PadLeft(10)) sectors $($r.Start.ToString().PadLeft(8)) to $($r.End.ToString().PadLeft(8))$NL")
                }
            }
        }
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 40
    }

    $sw.Stop()
    $btnRun.Enabled = $true
    $btnCancel.Enabled = $false

    if ($script:cancelled) {
        if (Test-Path $outFile) { Remove-Item $outFile -Force -ErrorAction SilentlyContinue }
        $progressBar.Value = 0
        $txtLog.AppendText($NL + "*** Cancelled by user ***" + $NL)
        $lblStatus.Text = "Cancelled."
    } else {
        foreach ($r in $regions) {
            if (-not $r.Logged) {
                $r.Logged = $true
                $txtLog.AppendText("$($r.Type.PadLeft(10)) sectors $($r.Start.ToString().PadLeft(8)) to $($r.End.ToString().PadLeft(8))$NL")
            }
        }
        $progressBar.Value = 100
        $lblStatus.Text = "Verifying decrypted ISO header..."
        [System.Windows.Forms.Application]::DoEvents()

        $isValid = Test-DecryptedIso $outFile $totalBytes
        $totSec = [int]$sw.Elapsed.TotalSeconds
        $totMins = [int][Math]::Floor($totSec / 60)
        $totSecs = [int]($totSec % 60)
        $totalTime = $totMins.ToString("00") + "m " + $totSecs.ToString("00") + "s"

        [Win32Helper]::FlashTaskbar($form.Handle)
        if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) {
            $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
        }
        $form.Activate()

        if ($isValid) {
            (New-Object System.Media.SoundPlayer "$env:windir\Media\Windows Notify System Generic.wav").Play()
            $txtLog.AppendText($NL + "*** VERIFIED: Exact byte match & valid SCE header ***" + $NL)
            $txtLog.AppendText("Finished in $totalTime! Saved to:" + $NL + $outFile + $NL)
            $lblStatus.Text = "Done & Verified! ($totalGB GB in $totalTime)"

            if ($chkDeleteSrc.Checked -and (Test-Path $iso)) {
                $choice = Show-DeleteConfirm $iso $totalGB
                if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
                    try {
                        Remove-Item $iso -Force
                        $txtLog.AppendText("*** Deleted encrypted source ISO ***" + $NL)
                        $lblStatus.Text = "Done, Verified & Source ISO Deleted!"
                    } catch {
                        $txtLog.AppendText("*** Warning: Could not delete source ISO (file in use) ***" + $NL)
                    }
                } else {
                    $txtLog.AppendText("*** Kept encrypted source ISO ***" + $NL)
                }
            } else {
                [System.Windows.Forms.MessageBox]::Show("Decryption complete and verified (Valid SCE header)!", "Done")
            }
        } else {
            [console]::Beep(330, 350)
            $txtLog.AppendText($NL + "*** WARNING: Verification failed - source ISO kept safe! ***" + $NL)
            $lblStatus.Text = "Verification failed - wrong DKEY or incomplete file."
            [System.Windows.Forms.MessageBox]::Show("Decryption finished, but verification failed. Your source ISO was NOT deleted.", "Verification Warning")
        }
    }
})

$form.ShowDialog() | Out-Null
