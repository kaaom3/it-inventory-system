<#
.SYNOPSIS
    CENTAMAN Version Checker - Standalone LAN Version Scanner & Excel Exporter
.DESCRIPTION
    ดึงรายชื่อเครื่องจากระบบ IT Inventory (Cloud) ให้เลือกเครื่องที่ต้องการ
    สแกนเวอร์ชันไฟล์โปรแกรม CENTAMAN ทั้ง 5 ตัวใน D$\CENTAMAN\ (FileVersion 4 หลัก):
      - CE_Pos.exe
      - CE_Dms.exe
      - CE_Book.exe
      - CE_Reptr.exe
      - CE_Lnch.exe
    ผ่านวง LAN แบบ Multi-Thread และ Export ผลลัพธ์เป็นไฟล์ Excel (.xlsx) แท้ พร้อมหน้าสรุปแยกตามโปรแกรม
#>

[CmdletBinding()]
param()

# บังคับ TLS 1.2 สำหรับเชื่อมต่อ HTTPS
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

# =====================================================================
# CONFIGURATION
# =====================================================================
$script:ServerUrl     = "https://it-inventory-system-ncd9.onrender.com"
$script:ApiKey        = "KAAOM321A"
$script:DefaultFolder = 'D$\CENTAMAN'
$script:TargetFiles   = @("CE_Pos.exe", "CE_Dms.exe", "CE_Book.exe", "CE_Reptr.exe", "CE_Lnch.exe")
$script:MaxThreads    = 12

# =====================================================================
# C# MODEL CLASS (INotifyPropertyChanged สำหรับ WPF DataGrid)
# =====================================================================
$csharpModel = @"
using System;
using System.ComponentModel;

public class DeviceCheckItemV2 : INotifyPropertyChanged
{
    private bool _isSelected = true;
    private string _category = "";
    private string _computerName = "";
    private string _ipAddress = "";
    private string _serialNumber = "";
    private string _location = "";
    private string _userName = "";
    private string _deviceStatus = "";
    private string _checkStatus = "รอตรวจสอบ";
    private string _verCePos = "";
    private string _verCeDms = "";
    private string _verCeBook = "";
    private string _verCeReptr = "";
    private string _verCeLnch = "";
    private string _checkedAt = "";
    private string _targetUsed = "";
    private string _note = "";

    public event PropertyChangedEventHandler PropertyChanged;
    protected void OnPropertyChanged(string name)
    {
        var handler = PropertyChanged;
        if (handler != null) handler(this, new PropertyChangedEventArgs(name));
    }

    public bool IsSelected { get { return _isSelected; } set { if (_isSelected != value) { _isSelected = value; OnPropertyChanged("IsSelected"); } } }
    public string Category { get { return _category; } set { _category = value ?? ""; OnPropertyChanged("Category"); } }
    public string ComputerName { get { return _computerName; } set { _computerName = value ?? ""; OnPropertyChanged("ComputerName"); } }
    public string IPAddress { get { return _ipAddress; } set { _ipAddress = value ?? ""; OnPropertyChanged("IPAddress"); } }
    public string SerialNumber { get { return _serialNumber; } set { _serialNumber = value ?? ""; OnPropertyChanged("SerialNumber"); } }
    public string Location { get { return _location; } set { _location = value ?? ""; OnPropertyChanged("Location"); } }
    public string UserName { get { return _userName; } set { _userName = value ?? ""; OnPropertyChanged("UserName"); } }
    public string DeviceStatus { get { return _deviceStatus; } set { _deviceStatus = value ?? ""; OnPropertyChanged("DeviceStatus"); } }
    public string CheckStatus { get { return _checkStatus; } set { _checkStatus = value ?? ""; OnPropertyChanged("CheckStatus"); } }
    public string VerCePos { get { return _verCePos; } set { _verCePos = value ?? ""; OnPropertyChanged("VerCePos"); } }
    public string VerCeDms { get { return _verCeDms; } set { _verCeDms = value ?? ""; OnPropertyChanged("VerCeDms"); } }
    public string VerCeBook { get { return _verCeBook; } set { _verCeBook = value ?? ""; OnPropertyChanged("VerCeBook"); } }
    public string VerCeReptr { get { return _verCeReptr; } set { _verCeReptr = value ?? ""; OnPropertyChanged("VerCeReptr"); } }
    public string VerCeLnch { get { return _verCeLnch; } set { _verCeLnch = value ?? ""; OnPropertyChanged("VerCeLnch"); } }
    public string CheckedAt { get { return _checkedAt; } set { _checkedAt = value ?? ""; OnPropertyChanged("CheckedAt"); } }
    public string TargetUsed { get { return _targetUsed; } set { _targetUsed = value ?? ""; OnPropertyChanged("TargetUsed"); } }
    public string Note { get { return _note; } set { _note = value ?? ""; OnPropertyChanged("Note"); } }
}
"@

if (-not ([System.Management.Automation.PSTypeName]'DeviceCheckItemV2').Type) {
    Add-Type -TypeDefinition $csharpModel -Language CSharp
}

$csharpDeployModel = @"
using System;
using System.ComponentModel;

public class DeploySourceFile : INotifyPropertyChanged
{
    private bool _isSelected = true;
    private string _fileName = "";
    private string _fileVersion = "";
    private string _fileSizeMB = "";
    private string _modifiedDate = "";
    private string _fullPath = "";

    public event PropertyChangedEventHandler PropertyChanged;
    protected void OnPropertyChanged(string name)
    {
        var handler = PropertyChanged;
        if (handler != null) handler(this, new PropertyChangedEventArgs(name));
    }

    public bool IsSelected { get { return _isSelected; } set { if (_isSelected != value) { _isSelected = value; OnPropertyChanged("IsSelected"); } } }
    public string FileName { get { return _fileName; } set { _fileName = value ?? ""; OnPropertyChanged("FileName"); } }
    public string FileVersion { get { return _fileVersion; } set { _fileVersion = value ?? ""; OnPropertyChanged("FileVersion"); } }
    public string FileSizeMB { get { return _fileSizeMB; } set { _fileSizeMB = value ?? ""; OnPropertyChanged("FileSizeMB"); } }
    public string ModifiedDate { get { return _modifiedDate; } set { _modifiedDate = value ?? ""; OnPropertyChanged("ModifiedDate"); } }
    public string FullPath { get { return _fullPath; } set { _fullPath = value ?? ""; OnPropertyChanged("FullPath"); } }
}
"@

if (-not ([System.Management.Automation.PSTypeName]'DeploySourceFile').Type) {
    Add-Type -TypeDefinition $csharpDeployModel -Language CSharp
}

# =====================================================================
# NATIVE OPENXML .XLSX EXPORTER (ไม่ต้องติดตั้ง Microsoft Excel)
# =====================================================================
function Convert-ColIndexToLetter {
    param([int]$Index)
    $letter = ""
    while ($Index -gt 0) {
        $mod = ($Index - 1) % 26
        $letter = [char](65 + $mod) + $letter
        $Index = [math]::Floor(($Index - 1) / 26)
    }
    return $letter
}

function Escape-XmlText {
    param([string]$Text)
    if ($null -eq $Text) { return "" }
    $clean = [regex]::Replace($Text, '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')
    return [System.Security.SecurityElement]::Escape($clean)
}

function Add-ZipEntryText {
    param(
        [System.IO.Compression.ZipArchive]$Archive,
        [string]$EntryPath,
        [string]$Content
    )
    $entry = $Archive.CreateEntry($EntryPath, [System.IO.Compression.CompressionLevel]::Optimal)
    $stream = $entry.Open()
    $writer = New-Object System.IO.StreamWriter($stream, (New-Object System.Text.UTF8Encoding($false)))
    $writer.Write($Content)
    $writer.Close()
    $stream.Close()
}

function Export-ItemsToXlsx {
    param(
        [Parameter(Mandatory=$true)][array]$Items,
        [Parameter(Mandatory=$true)][string]$FilePath,
        [string]$TargetFolder = 'D$\CENTAMAN'
    )

    if (Test-Path -LiteralPath $FilePath) {
        Remove-Item -LiteralPath $FilePath -Force
    }

    # Sheet 1: รายละเอียดทุกเครื่อง พร้อมคอลัมน์เวอร์ชันทั้ง 5 โปรแกรม
    $headers = @(
        "ลำดับ",
        "หมวดหมู่",
        "ชื่อเครื่อง (ComputerName)",
        "IP Address",
        "Serial Number",
        "Location",
        "สถานะการตรวจสอบ",
        "CE_Pos.exe",
        "CE_Dms.exe",
        "CE_Book.exe",
        "CE_Reptr.exe",
        "CE_Lnch.exe",
        "เวลาที่ตรวจสอบ",
        "หมายเหตุ"
    )
    $colWidths = @(8, 13, 21, 16, 17, 22, 16, 17, 17, 17, 17, 17, 20, 34)

    $sbSheet1 = New-Object System.Text.StringBuilder
    [void]$sbSheet1.Append('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
    [void]$sbSheet1.Append('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
    [void]$sbSheet1.Append('<sheetViews><sheetView tabSelected="1" workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>')
    [void]$sbSheet1.Append('<sheetFormatPr defaultRowHeight="20"/>')

    [void]$sbSheet1.Append('<cols>')
    for ($c = 0; $c -lt $colWidths.Count; $c++) {
        $ci = $c + 1
        [void]$sbSheet1.Append("<col min=`"$ci`" max=`"$ci`" width=`"$($colWidths[$c])`" customWidth=`"1`"/>")
    }
    [void]$sbSheet1.Append('</cols>')
    [void]$sbSheet1.Append('<sheetData>')

    # Header Row (Row 1)
    [void]$sbSheet1.Append('<row r="1" ht="26" customHeight="1">')
    for ($c = 0; $c -lt $headers.Count; $c++) {
        $colLet = Convert-ColIndexToLetter ($c + 1)
        $txt = Escape-XmlText $headers[$c]
        [void]$sbSheet1.Append("<c r=`"${colLet}1`" t=`"inlineStr`" s=`"1`"><is><t>$txt</t></is></c>")
    }
    [void]$sbSheet1.Append('</row>')

    # Counters สำหรับ Sheet 2 Summary
    $rowNum = 1
    $statusCounts = @{
        "อัปเดตสำเร็จ" = 0
        "เวอร์ชันล่าสุดแล้ว" = 0
        "พบครบ" = 0
        "พบบางส่วน" = 0
        "ติดใช้งาน" = 0
        "ไม่พบไฟล์" = 0
        "ออฟไลน์" = 0
        "Access Denied" = 0
        "ผิดพลาด" = 0
        "รอตรวจสอบ" = 0
    }
    $exeVersionMaps = [ordered]@{
        "CE_Pos.exe"   = @{}
        "CE_Dms.exe"   = @{}
        "CE_Book.exe"  = @{}
        "CE_Reptr.exe" = @{}
        "CE_Lnch.exe"  = @{}
    }

    foreach ($it in $Items) {
        $rowNum++
        $idx = $rowNum - 1

        $st = if ($it.CheckStatus) { $it.CheckStatus } else { "รอตรวจสอบ" }
        if ($statusCounts.ContainsKey($st)) { $statusCounts[$st]++ } else { $statusCounts[$st] = 1 }

        $verPairs = @(
            @("CE_Pos.exe",   $it.VerCePos),
            @("CE_Dms.exe",   $it.VerCeDms),
            @("CE_Book.exe",  $it.VerCeBook),
            @("CE_Reptr.exe", $it.VerCeReptr),
            @("CE_Lnch.exe",  $it.VerCeLnch)
        )
        foreach ($vp in $verPairs) {
            $exeName = $vp[0]
            $verVal  = $vp[1]
            if (-not [string]::IsNullOrWhiteSpace($verVal) -and $verVal -ne "-") {
                $map = $exeVersionMaps[$exeName]
                if ($map.ContainsKey($verVal)) { $map[$verVal]++ } else { $map[$verVal] = 1 }
            }
        }

        $statusStyle = 5
        if ($st -in @("พบครบ", "อัปเดตสำเร็จ", "เวอร์ชันล่าสุดแล้ว")) { $statusStyle = 2 }
        elseif ($st -eq "พบบางส่วน") { $statusStyle = 9 }
        elseif ($st -in @("ไม่พบไฟล์", "ติดใช้งาน")) { $statusStyle = 3 }
        elseif ($st -in @("ออฟไลน์", "Access Denied", "ผิดพลาด")) { $statusStyle = 4 }

        $vals = @(
            $idx.ToString(),
            $it.Category,
            $it.ComputerName,
            $it.IPAddress,
            $it.SerialNumber,
            $it.Location,
            $st,
            $it.VerCePos,
            $it.VerCeDms,
            $it.VerCeBook,
            $it.VerCeReptr,
            $it.VerCeLnch,
            $it.CheckedAt,
            $it.Note
        )

        [void]$sbSheet1.Append("<row r=`"$rowNum`" ht=`"20`" customHeight=`"1`">")
        for ($c = 0; $c -lt $vals.Count; $c++) {
            $colLet = Convert-ColIndexToLetter ($c + 1)
            $cellRef = "${colLet}${rowNum}"
            $styleId = 5
            if ($c -eq 0) { $styleId = 8 }
            elseif ($c -eq 6) { $styleId = $statusStyle }
            elseif ($c -ge 7 -and $c -le 11) {
                if ($vals[$c] -eq "ไม่พบ") { $styleId = 3 }
                elseif (-not [string]::IsNullOrWhiteSpace($vals[$c]) -and $vals[$c] -ne "-") { $styleId = 6 }
                else { $styleId = 8 }
            }

            if ($c -eq 0) {
                [void]$sbSheet1.Append("<c r=`"$cellRef`" s=`"$styleId`"><v>$idx</v></c>")
            } else {
                $txt = Escape-XmlText $vals[$c]
                [void]$sbSheet1.Append("<c r=`"$cellRef`" t=`"inlineStr`" s=`"$styleId`"><is><t>$txt</t></is></c>")
            }
        }
        [void]$sbSheet1.Append('</row>')
    }

    [void]$sbSheet1.Append('</sheetData>')
    $lastCol = Convert-ColIndexToLetter $headers.Count
    [void]$sbSheet1.Append("<autoFilter ref=`"A1:${lastCol}${rowNum}`"/>")
    [void]$sbSheet1.Append('</worksheet>')

    # Sheet 2: Summary แยกตามโปรแกรมทั้ง 5 ตัว และสรุปสถานะรวม
    $sbSheet2 = New-Object System.Text.StringBuilder
    [void]$sbSheet2.Append('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
    [void]$sbSheet2.Append('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
    [void]$sbSheet2.Append('<sheetFormatPr defaultRowHeight="20"/>')
    [void]$sbSheet2.Append('<cols><col min="1" max="1" width="24" customWidth="1"/><col min="2" max="2" width="24" customWidth="1"/><col min="3" max="3" width="18" customWidth="1"/><col min="4" max="4" width="18" customWidth="1"/></cols>')
    [void]$sbSheet2.Append('<sheetData>')

    $r2 = 1
    $nowText = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    [void]$sbSheet2.Append("<row r=`"$r2`" ht=`"26`" customHeight=`"1`"><c r=`"A$r2`" t=`"inlineStr`" s=`"1`"><is><t>$(Escape-XmlText 'รายงานสรุปเวอร์ชัน CENTAMAN')</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"1`"><is><t></t></is></c><c r=`"C$r2`" t=`"inlineStr`" s=`"1`"><is><t>$(Escape-XmlText "รวม $($Items.Count) เครื่อง")</t></is></c><c r=`"D$r2`" t=`"inlineStr`" s=`"1`"><is><t>$(Escape-XmlText $nowText)</t></is></c></row>")
    $r2++
    [void]$sbSheet2.Append("<row r=`"$r2`"><c r=`"A$r2`" t=`"inlineStr`" s=`"5`"><is><t>$(Escape-XmlText 'โฟลเดอร์ที่ตรวจสอบ')</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"5`"><is><t>$(Escape-XmlText $TargetFolder)</t></is></c><c r=`"C$r2`" t=`"inlineStr`" s=`"5`"><is><t></t></is></c><c r=`"D$r2`" t=`"inlineStr`" s=`"5`"><is><t></t></is></c></row>")
    $r2 += 2

    # ตารางที่ 1: สรุปสถานะรวม
    [void]$sbSheet2.Append("<row r=`"$r2`" ht=`"24`" customHeight=`"1`"><c r=`"A$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'สรุปสถานะการตรวจสอบ')</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'จำนวน (เครื่อง)')</t></is></c><c r=`"C$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'สัดส่วน (%)')</t></is></c></row>")
    foreach ($stKey in @("อัปเดตสำเร็จ", "เวอร์ชันล่าสุดแล้ว", "พบครบ", "พบบางส่วน", "ติดใช้งาน", "ไม่พบไฟล์", "ออฟไลน์", "Access Denied", "ผิดพลาด", "รอตรวจสอบ")) {
        $cnt = $statusCounts[$stKey]
        if ($cnt -eq 0 -and $stKey -in @("อัปเดตสำเร็จ", "เวอร์ชันล่าสุดแล้ว", "ติดใช้งาน", "ผิดพลาด", "รอตรวจสอบ")) { continue }
        $r2++
        $pct = if ($Items.Count -gt 0) { [math]::Round(($cnt / $Items.Count) * 100, 1) } else { 0 }
        $stStyle = 5
        if ($stKey -in @("พบครบ", "อัปเดตสำเร็จ", "เวอร์ชันล่าสุดแล้ว")) { $stStyle = 2 }
        elseif ($stKey -eq "พบบางส่วน") { $stStyle = 9 }
        elseif ($stKey -in @("ไม่พบไฟล์", "ติดใช้งาน")) { $stStyle = 3 }
        elseif ($stKey -in @("ออฟไลน์", "Access Denied", "ผิดพลาด")) { $stStyle = 4 }
        [void]$sbSheet2.Append("<row r=`"$r2`"><c r=`"A$r2`" t=`"inlineStr`" s=`"$stStyle`"><is><t>$(Escape-XmlText $stKey)</t></is></c><c r=`"B$r2`" s=`"8`"><v>$cnt</v></c><c r=`"C$r2`" t=`"inlineStr`" s=`"8`"><is><t>$pct%</t></is></c></row>")
    }

    $r2 += 2
    # ตารางที่ 2: สรุปเวอร์ชันแยกตามไฟล์ทั้ง 5 โปรแกรม
    [void]$sbSheet2.Append("<row r=`"$r2`" ht=`"24`" customHeight=`"1`"><c r=`"A$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'ชื่อโปรแกรม (.exe)')</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'File Version ที่พบ')</t></is></c><c r=`"C$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'จำนวน (เครื่อง)')</t></is></c></row>")

    foreach ($exeName in $exeVersionMaps.Keys) {
        $map = $exeVersionMaps[$exeName]
        if ($map.Count -eq 0) {
            $r2++
            [void]$sbSheet2.Append("<row r=`"$r2`"><c r=`"A$r2`" t=`"inlineStr`" s=`"5`"><is><t>$(Escape-XmlText $exeName)</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"8`"><is><t>-</t></is></c><c r=`"C$r2`" s=`"8`"><v>0</v></c></row>")
        } else {
            foreach ($kv in ($map.GetEnumerator() | Sort-Object Value -Descending)) {
                $r2++
                $vStyle = if ($kv.Key -eq "ไม่พบ") { 3 } else { 6 }
                [void]$sbSheet2.Append("<row r=`"$r2`"><c r=`"A$r2`" t=`"inlineStr`" s=`"5`"><is><t>$(Escape-XmlText $exeName)</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"$vStyle`"><is><t>$(Escape-XmlText $kv.Key)</t></is></c><c r=`"C$r2`" s=`"8`"><v>$($kv.Value)</v></c></row>")
            }
        }
    }

    [void]$sbSheet2.Append('</sheetData></worksheet>')

    # Styles XML (เพิ่ม style 9 = สีฟ้า/เขียวสำหรับ พบบางส่วน)
    $stylesXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <fonts count="7">
    <font><sz val="11"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF166534"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF92400E"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF991B1B"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF1E3A8A"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF075985"/><name val="Tahoma"/></font>
  </fonts>
  <fills count="8">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF1E3A8A"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFDCFCE7"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFFEF3C7"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFFEE2E2"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF0F766E"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFE0F2FE"/><bgColor indexed="64"/></patternFill></fill>
  </fills>
  <borders count="2">
    <border><left/><right/><top/><bottom/><diagonal/></border>
    <border>
      <left style="thin"><color rgb="FFD1D5DB"/></left>
      <right style="thin"><color rgb="FFD1D5DB"/></right>
      <top style="thin"><color rgb="FFD1D5DB"/></top>
      <bottom style="thin"><color rgb="FFD1D5DB"/></bottom>
      <diagonal/>
    </border>
  </borders>
  <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
  <cellXfs count="10">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="2" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="3" fillId="4" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="4" fillId="5" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
    <xf numFmtId="0" fontId="5" fillId="0" borderId="1" xfId="0" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="1" fillId="6" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="6" fillId="7" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
  </cellXfs>
</styleSheet>
'@

    $contentTypesXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
</Types>
'@

    $relsXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>
'@

    $workbookXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="CENTAMAN_Versions" sheetId="1" r:id="rId1"/>
    <sheet name="Summary" sheetId="2" r:id="rId2"/>
  </sheets>
</workbook>
'@

    $workbookRelsXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/>
  <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>
'@

    $zip = [System.IO.Compression.ZipFile]::Open($FilePath, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-ZipEntryText -Archive $zip -EntryPath "[Content_Types].xml" -Content $contentTypesXml
        Add-ZipEntryText -Archive $zip -EntryPath "_rels/.rels" -Content $relsXml
        Add-ZipEntryText -Archive $zip -EntryPath "xl/workbook.xml" -Content $workbookXml
        Add-ZipEntryText -Archive $zip -EntryPath "xl/_rels/workbook.xml.rels" -Content $workbookRelsXml
        Add-ZipEntryText -Archive $zip -EntryPath "xl/styles.xml" -Content $stylesXml
        Add-ZipEntryText -Archive $zip -EntryPath "xl/worksheets/sheet1.xml" -Content $sbSheet1.ToString()
        Add-ZipEntryText -Archive $zip -EntryPath "xl/worksheets/sheet2.xml" -Content $sbSheet2.ToString()
    } finally {
        $zip.Dispose()
    }
}

# =====================================================================
# WPF XAML UI
# =====================================================================
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="CENTAMAN Version Checker — ตรวจสอบเวอร์ชันโปรแกรมในวง LAN"
        Height="770" Width="1340" MinHeight="620" MinWidth="1020"
        WindowStartupLocation="CenterScreen"
        Background="#F1F5F9" FontFamily="Segoe UI, Tahoma">

    <Window.Resources>
        <Style x:Key="ModernButton" TargetType="Button">
            <Setter Property="Padding" Value="12,7"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="border" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="border" Property="Opacity" Value="0.88"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="border" Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="OutlineButton" TargetType="Button" BasedOn="{StaticResource ModernButton}">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="Foreground" Value="#334155"/>
            <Setter Property="BorderBrush" Value="#CBD5E1"/>
            <Setter Property="BorderThickness" Value="1"/>
        </Style>

        <Style x:Key="VersionCellStyle" TargetType="TextBlock">
            <Setter Property="FontFamily" Value="Consolas"/>
            <Setter Property="FontWeight" Value="Bold"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Foreground" Value="#1D4ED8"/>
            <Setter Property="VerticalAlignment" Value="Center"/>
            <Setter Property="HorizontalAlignment" Value="Center"/>
            <Style.Triggers>
                <Trigger Property="Text" Value="ไม่พบ">
                    <Setter Property="Foreground" Value="#D97706"/>
                    <Setter Property="FontWeight" Value="SemiBold"/>
                    <Setter Property="FontFamily" Value="Segoe UI, Tahoma"/>
                    <Setter Property="FontSize" Value="11.5"/>
                </Trigger>
                <Trigger Property="Text" Value="-">
                    <Setter Property="Foreground" Value="#94A3B8"/>
                    <Setter Property="FontWeight" Value="Normal"/>
                </Trigger>
            </Style.Triggers>
        </Style>
    </Window.Resources>

    <Grid>
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- ROW 0: HEADER -->
        <Border Grid.Row="0" Background="#0F172A" Padding="18,13">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                    <TextBlock Text="CENTAMAN Version Checker (LAN Scanner)" Foreground="#FFFFFF" FontSize="19" FontWeight="Bold"/>
                    <TextBlock Text="เช็กเวอร์ชัน (File Version 4 หลัก) ของ CE_Pos, CE_Dms, CE_Book, CE_Reptr และ CE_Lnch พร้อมกันทุกเครื่องในวง LAN • Export เป็น Excel (.xlsx)"
                               Foreground="#94A3B8" FontSize="12" Margin="0,3,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                    <Button x:Name="BtnRefreshCloud" Content="↻ โหลดรายชื่อจากระบบ" Style="{StaticResource ModernButton}"
                            Background="#2563EB" Foreground="White" Margin="0,0,8,0"/>
                    <Button x:Name="BtnAddManual" Content="+ เพิ่มเครื่องเอง" Style="{StaticResource ModernButton}"
                            Background="#334155" Foreground="White"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- ROW 1: CONTROLS CARD -->
        <Border Grid.Row="1" Background="#FFFFFF" Margin="14,12,14,0" Padding="14,11" CornerRadius="10" BorderBrush="#E2E8F0" BorderThickness="1">
            <StackPanel>
                <!-- Filter & Selection Row -->
                <Grid Margin="0,0,0,9">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="220"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="135"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>

                    <TextBlock Grid.Column="0" Text="หมวดหมู่:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,6,0"/>
                    <Grid Grid.Column="1" Margin="0,0,12,0">
                        <Button x:Name="BtnCategoryPicker" Height="30" Padding="8,0"
                                Background="#FFFFFF" BorderBrush="#CBD5E1" BorderThickness="1"
                                HorizontalContentAlignment="Stretch" VerticalContentAlignment="Center" Cursor="Hand"
                                ToolTip="คลิกเพื่อเลือกได้หลายหมวดพร้อมกัน">
                            <Button.Template>
                                <ControlTemplate TargetType="Button">
                                    <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
                                        <ContentPresenter HorizontalAlignment="Stretch" VerticalAlignment="Center"/>
                                    </Border>
                                </ControlTemplate>
                            </Button.Template>
                            <Grid>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="Auto"/>
                                </Grid.ColumnDefinitions>
                                <TextBlock x:Name="TxtCategorySummary" Grid.Column="0" Text="กำลังโหลดหมวด..."
                                           VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Foreground="#0F172A" FontSize="12" FontWeight="SemiBold"/>
                                <TextBlock Grid.Column="1" Text="▾" VerticalAlignment="Center" Foreground="#64748B" Margin="6,0,0,0"/>
                            </Grid>
                        </Button>
                        <Popup x:Name="PopupCategories"
                               PlacementTarget="{Binding ElementName=BtnCategoryPicker}"
                               Placement="Bottom" StaysOpen="False" AllowsTransparency="True">
                            <Border Background="#FFFFFF" BorderBrush="#CBD5E1" BorderThickness="1" CornerRadius="8"
                                    Padding="10" MinWidth="245" MaxHeight="340" Margin="0,3,0,0">
                                <Border.Effect>
                                    <DropShadowEffect BlurRadius="14" ShadowDepth="3" Opacity="0.18" Color="#0F172A"/>
                                </Border.Effect>
                                <Grid>
                                    <Grid.RowDefinitions>
                                        <RowDefinition Height="Auto"/>
                                        <RowDefinition Height="*"/>
                                        <RowDefinition Height="Auto"/>
                                    </Grid.RowDefinitions>
                                    <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,8">
                                        <Button x:Name="BtnCatSelectAll" Content="☑ เลือกทุกหมวด" Style="{StaticResource OutlineButton}" Padding="8,4" FontSize="11.5" Margin="0,0,6,0"/>
                                        <Button x:Name="BtnCatClearAll" Content="☐ ล้างทั้งหมด" Style="{StaticResource OutlineButton}" Padding="8,4" FontSize="11.5"/>
                                    </StackPanel>
                                    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                                        <StackPanel x:Name="PanelCategoryList"/>
                                    </ScrollViewer>
                                    <Border Grid.Row="2" BorderBrush="#E2E8F0" BorderThickness="0,1,0,0" Margin="0,8,0,0" Padding="0,8,0,0">
                                        <Button x:Name="BtnCatClose" Content="ตกลง" Style="{StaticResource ModernButton}"
                                                Background="#2563EB" Foreground="White" Padding="10,4" FontSize="11.5"/>
                                    </Border>
                                </Grid>
                            </Border>
                        </Popup>
                    </Grid>

                    <TextBlock Grid.Column="2" Text="สถานะเช็ก:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,6,0"/>
                    <ComboBox Grid.Column="3" x:Name="CmbCheckStatus" Height="30" VerticalContentAlignment="Center" Margin="0,0,12,0"/>

                    <TextBlock Grid.Column="4" Text="ค้นหา:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,6,0"/>
                    <TextBox Grid.Column="5" x:Name="TxtSearch" Height="30" VerticalContentAlignment="Center" Padding="8,0"
                             BorderBrush="#CBD5E1" Margin="0,0,12,0" ToolTip="ค้นหาตามชื่อเครื่อง, IP, Location, SN หรือเลขเวอร์ชัน"/>

                    <StackPanel Grid.Column="6" Orientation="Horizontal">
                        <Button x:Name="BtnSelectAll" Content="☑ เลือกที่แสดงทั้งหมด" Style="{StaticResource OutlineButton}" Margin="0,0,6,0"/>
                        <Button x:Name="BtnDeselectAll" Content="☐ ยกเลิกทั้งหมด" Style="{StaticResource OutlineButton}"/>
                    </StackPanel>
                </Grid>

                <!-- Target Folder & Executable Checkboxes Row -->
                <Grid Margin="0,0,0,9">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="180"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>

                    <TextBlock Grid.Column="0" Text="โฟลเดอร์ปลายทาง:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,6,0"/>
                    <TextBox Grid.Column="1" x:Name="TxtFolderPath" Text="D$\CENTAMAN" Height="30" VerticalContentAlignment="Center"
                             Padding="8,0" FontFamily="Consolas" FontSize="12.5" BorderBrush="#CBD5E1" Margin="0,0,14,0"
                             ToolTip="โฟลเดอร์แบบ Admin Share เช่น D$\CENTAMAN (ระบบจะเติม \\ชื่อเครื่อง\ ให้อัตโนมัติ)"/>

                    <TextBlock Grid.Column="2" Text="ไฟล์ที่ต้องการเช็ก:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,10,0"/>
                    <WrapPanel Grid.Column="3" Orientation="Horizontal" VerticalAlignment="Center">
                        <CheckBox x:Name="ChkExePos"   Content="CE_Pos.exe"   IsChecked="True" FontFamily="Consolas" FontWeight="Bold" Foreground="#0F172A" Margin="0,0,14,0" Cursor="Hand"/>
                        <CheckBox x:Name="ChkExeDms"   Content="CE_Dms.exe"   IsChecked="True" FontFamily="Consolas" FontWeight="Bold" Foreground="#0F172A" Margin="0,0,14,0" Cursor="Hand"/>
                        <CheckBox x:Name="ChkExeBook"  Content="CE_Book.exe"  IsChecked="True" FontFamily="Consolas" FontWeight="Bold" Foreground="#0F172A" Margin="0,0,14,0" Cursor="Hand"/>
                        <CheckBox x:Name="ChkExeReptr" Content="CE_Reptr.exe" IsChecked="True" FontFamily="Consolas" FontWeight="Bold" Foreground="#0F172A" Margin="0,0,14,0" Cursor="Hand"/>
                        <CheckBox x:Name="ChkExeLnch"  Content="CE_Lnch.exe"  IsChecked="True" FontFamily="Consolas" FontWeight="Bold" Foreground="#0F172A" Margin="0,0,8,0"  Cursor="Hand"/>
                    </WrapPanel>
                </Grid>

                <!-- Credentials & Action Row -->
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>

                    <CheckBox Grid.Column="0" x:Name="ChkUseCreds" Content="ใช้ User/Pass Admin อื่น (สำหรับเครื่อง Workgroup)" VerticalAlignment="Center"
                              Foreground="#475569" FontWeight="SemiBold" Margin="0,0,12,0"/>

                    <StackPanel Grid.Column="1" x:Name="PanelCreds" Orientation="Horizontal" Visibility="Collapsed" VerticalAlignment="Center">
                        <TextBlock Text="User:" VerticalAlignment="Center" Foreground="#475569" Margin="0,0,4,0"/>
                        <TextBox x:Name="TxtCredUser" Width="130" Height="28" VerticalContentAlignment="Center" Padding="6,0" Margin="0,0,8,0" BorderBrush="#CBD5E1"/>
                        <TextBlock Text="Pass:" VerticalAlignment="Center" Foreground="#475569" Margin="0,0,4,0"/>
                        <PasswordBox x:Name="TxtCredPass" Width="130" Height="28" VerticalContentAlignment="Center" Padding="6,0" BorderBrush="#CBD5E1"/>
                    </StackPanel>

                    <StackPanel Grid.Column="2" Orientation="Horizontal">
                        <Button x:Name="BtnStartScan" Content="▶ ตรวจสอบเวอร์ชัน" Style="{StaticResource ModernButton}"
                                Background="#059669" Foreground="White" Margin="0,0,6,0" Padding="14,8"/>
                        <Button x:Name="BtnDeployUpdate" Content="🚀 อัปเดตไฟล์ .exe" Style="{StaticResource ModernButton}"
                                Background="#4F46E5" Foreground="White" Margin="0,0,6,0" Padding="14,8"
                                ToolTip="ส่งไฟล์ .exe เวอร์ชันใหม่จากเครื่อง IT ไปอัปเดตให้เครื่องที่ติ๊กเลือกทั้งหมดพร้อมกัน"/>
                        <Button x:Name="BtnStopScan" Content="⏹ หยุด" Style="{StaticResource ModernButton}"
                                Background="#DC2626" Foreground="White" Margin="0,0,10,0" IsEnabled="False"/>
                        <Button x:Name="BtnExportXlsx" Content="📊 Export Excel (.xlsx)" Style="{StaticResource ModernButton}"
                                Background="#0F766E" Foreground="White" Margin="0,0,6,0"/>
                        <Button x:Name="BtnExportCsv" Content="📄 CSV" Style="{StaticResource OutlineButton}"/>
                    </StackPanel>
                </Grid>
            </StackPanel>
        </Border>

        <!-- ROW 2: STATS & VERSION SUMMARY BAR -->
        <Border Grid.Row="2" Background="#FFFFFF" Margin="14,10,14,0" Padding="12,8" CornerRadius="10" BorderBrush="#E2E8F0" BorderThickness="1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                    <Border Background="#F1F5F9" CornerRadius="6" Padding="8,4" Margin="0,0,6,0">
                        <TextBlock x:Name="LblStatTotal" Text="ทั้งหมด: 0" FontWeight="SemiBold" Foreground="#334155" FontSize="12"/>
                    </Border>
                    <Border Background="#EEF2FF" CornerRadius="6" Padding="8,4" Margin="0,0,6,0">
                        <TextBlock x:Name="LblStatSelected" Text="ที่เลือก: 0" FontWeight="Bold" Foreground="#3730A3" FontSize="12"/>
                    </Border>
                    <Border Background="#DCFCE7" CornerRadius="6" Padding="8,4" Margin="0,0,6,0">
                        <TextBlock x:Name="LblStatFoundAll" Text="พบครบ: 0" FontWeight="Bold" Foreground="#166534" FontSize="12"/>
                    </Border>
                    <Border Background="#E0F2FE" CornerRadius="6" Padding="8,4" Margin="0,0,6,0">
                        <TextBlock x:Name="LblStatPartial" Text="พบบางส่วน: 0" FontWeight="Bold" Foreground="#075985" FontSize="12"/>
                    </Border>
                    <Border Background="#FEF3C7" CornerRadius="6" Padding="8,4" Margin="0,0,6,0">
                        <TextBlock x:Name="LblStatNotFound" Text="ไม่พบไฟล์: 0" FontWeight="Bold" Foreground="#92400E" FontSize="12"/>
                    </Border>
                    <Border Background="#FEE2E2" CornerRadius="6" Padding="8,4" Margin="0,0,10,0">
                        <TextBlock x:Name="LblStatOffline" Text="ออฟไลน์/ติดสิทธิ์: 0" FontWeight="Bold" Foreground="#991B1B" FontSize="12"/>
                    </Border>
                </StackPanel>
                <TextBlock Grid.Column="1" x:Name="LblVersionSummary" Text="สรุปเวอร์ชัน CE_Pos: -"
                           VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Foreground="#1E3A8A" FontWeight="SemiBold" FontSize="12"
                           ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}"/>
            </Grid>
        </Border>

        <!-- ROW 3: DATA GRID -->
        <Border Grid.Row="3" Background="#FFFFFF" Margin="14,10,14,10" CornerRadius="10" BorderBrush="#E2E8F0" BorderThickness="1" Padding="4">
            <DataGrid x:Name="GridDevices" AutoGenerateColumns="False" CanUserAddRows="False" CanUserDeleteRows="False"
                      IsReadOnly="False" SelectionMode="Extended" SelectionUnit="FullRow"
                      GridLinesVisibility="Horizontal" HorizontalGridLinesBrush="#F1F5F9"
                      HeadersVisibility="Column" RowHeight="32" ColumnHeaderHeight="34"
                      Background="White" BorderThickness="0" AlternatingRowBackground="#FAFCFF"
                      FontSize="12">
                <DataGrid.ColumnHeaderStyle>
                    <Style TargetType="DataGridColumnHeader">
                        <Setter Property="Background" Value="#F8FAFC"/>
                        <Setter Property="Foreground" Value="#1E293B"/>
                        <Setter Property="FontWeight" Value="Bold"/>
                        <Setter Property="Padding" Value="6,4"/>
                        <Setter Property="BorderBrush" Value="#E2E8F0"/>
                        <Setter Property="BorderThickness" Value="0,0,0,1"/>
                    </Style>
                </DataGrid.ColumnHeaderStyle>
                <DataGrid.ContextMenu>
                    <ContextMenu>
                        <MenuItem x:Name="CtxScanSelectedRow" Header="▶ สแกนเฉพาะแถวที่ไฮไลต์นี้"/>
                        <MenuItem x:Name="CtxDeploySelectedRow" Header="🚀 อัปเดตไฟล์ .exe เฉพาะแถวที่ไฮไลต์นี้"/>
                        <MenuItem x:Name="CtxOpenFolder" Header="📂 เปิดโฟลเดอร์ CENTAMAN ของเครื่องนี้"/>
                        <Separator/>
                        <MenuItem x:Name="CtxCopyVersion" Header="📋 คัดลอกชื่อเครื่องและเวอร์ชันทั้ง 5 ตัว"/>
                        <MenuItem x:Name="CtxCheckSelected" Header="☑ ติ๊กเลือกแถวที่ไฮไลต์"/>
                        <MenuItem x:Name="CtxUncheckSelected" Header="☐ เอาติ๊กออกแถวที่ไฮไลต์"/>
                    </ContextMenu>
                </DataGrid.ContextMenu>
                <DataGrid.Columns>
                    <DataGridTemplateColumn Header="เลือก" Width="48" CanUserSort="True" SortMemberPath="IsSelected">
                        <DataGridTemplateColumn.CellTemplate>
                            <DataTemplate>
                                <CheckBox IsChecked="{Binding IsSelected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                                          HorizontalAlignment="Center" VerticalAlignment="Center" Cursor="Hand"/>
                            </DataTemplate>
                        </DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                    <DataGridTextColumn Header="หมวด" Binding="{Binding Category}" Width="72" IsReadOnly="True"/>
                    <DataGridTextColumn Header="ชื่อเครื่อง" Binding="{Binding ComputerName}" Width="130" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontWeight" Value="SemiBold"/>
                                <Setter Property="Foreground" Value="#0F172A"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="Padding" Value="4,0"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="IP Address" Binding="{Binding IPAddress}" Width="105" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontFamily" Value="Consolas"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="Padding" Value="4,0"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="Location" Binding="{Binding Location}" Width="120" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="Padding" Value="4,0"/>
                                <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="สถานะ" Binding="{Binding CheckStatus}" Width="112" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontWeight" Value="Bold"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="HorizontalAlignment" Value="Center"/>
                                <Setter Property="Foreground" Value="#64748B"/>
                                <Style.Triggers>
                                    <Trigger Property="Text" Value="พบครบ">
                                        <Setter Property="Foreground" Value="#15803D"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="อัปเดตสำเร็จ">
                                        <Setter Property="Foreground" Value="#059669"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="เวอร์ชันล่าสุดแล้ว">
                                        <Setter Property="Foreground" Value="#0F766E"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="พบบางส่วน">
                                        <Setter Property="Foreground" Value="#0284C7"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="ติดใช้งาน">
                                        <Setter Property="Foreground" Value="#EA580C"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="ไม่พบไฟล์">
                                        <Setter Property="Foreground" Value="#D97706"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="ออฟไลน์">
                                        <Setter Property="Foreground" Value="#DC2626"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="Access Denied">
                                        <Setter Property="Foreground" Value="#9333EA"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="ผิดพลาด">
                                        <Setter Property="Foreground" Value="#DC2626"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="กำลังสแกน...">
                                        <Setter Property="Foreground" Value="#2563EB"/>
                                    </Trigger>
                                    <Trigger Property="Text" Value="กำลังอัปเดต...">
                                        <Setter Property="Foreground" Value="#4F46E5"/>
                                    </Trigger>
                                </Style.Triggers>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn x:Name="ColCePos"   Header="CE_Pos.exe"   Binding="{Binding VerCePos}"   Width="108" IsReadOnly="True" ElementStyle="{StaticResource VersionCellStyle}"/>
                    <DataGridTextColumn x:Name="ColCeDms"   Header="CE_Dms.exe"   Binding="{Binding VerCeDms}"   Width="108" IsReadOnly="True" ElementStyle="{StaticResource VersionCellStyle}"/>
                    <DataGridTextColumn x:Name="ColCeBook"  Header="CE_Book.exe"  Binding="{Binding VerCeBook}"  Width="108" IsReadOnly="True" ElementStyle="{StaticResource VersionCellStyle}"/>
                    <DataGridTextColumn x:Name="ColCeReptr" Header="CE_Reptr.exe" Binding="{Binding VerCeReptr}" Width="108" IsReadOnly="True" ElementStyle="{StaticResource VersionCellStyle}"/>
                    <DataGridTextColumn x:Name="ColCeLnch"  Header="CE_Lnch.exe"  Binding="{Binding VerCeLnch}"  Width="108" IsReadOnly="True" ElementStyle="{StaticResource VersionCellStyle}"/>
                    <DataGridTextColumn Header="หมายเหตุ" Binding="{Binding Note}" Width="*" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="Padding" Value="6,0"/>
                                <Setter Property="Foreground" Value="#64748B"/>
                                <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                </DataGrid.Columns>
            </DataGrid>
        </Border>

        <!-- ROW 4: STATUS & PROGRESS BAR -->
        <Border Grid.Row="4" Background="#FFFFFF" BorderBrush="#E2E8F0" BorderThickness="0,1,0,0" Padding="14,8">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="260"/>
                </Grid.ColumnDefinitions>
                <TextBlock Grid.Column="0" x:Name="LblStatus" Text="พร้อมใช้งาน — กำลังโหลดรายชื่อเครื่องจากระบบ..."
                           VerticalAlignment="Center" Foreground="#334155" FontSize="12"/>
                <ProgressBar Grid.Column="1" x:Name="ProgBar" Height="16" Minimum="0" Maximum="100" Value="0"
                             Foreground="#059669" Background="#E2E8F0" BorderThickness="0"/>
            </Grid>
        </Border>
    </Grid>
</Window>
'@

# =====================================================================
# INITIALIZE WINDOW & CONTROLS
# =====================================================================
$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$btnRefreshCloud    = $window.FindName("BtnRefreshCloud")
$btnAddManual       = $window.FindName("BtnAddManual")
$btnCategoryPicker  = $window.FindName("BtnCategoryPicker")
$txtCategorySummary = $window.FindName("TxtCategorySummary")
$popupCategories    = $window.FindName("PopupCategories")
$panelCategoryList  = $window.FindName("PanelCategoryList")
$btnCatSelectAll    = $window.FindName("BtnCatSelectAll")
$btnCatClearAll     = $window.FindName("BtnCatClearAll")
$btnCatClose        = $window.FindName("BtnCatClose")
$cmbCheckStatus     = $window.FindName("CmbCheckStatus")
$txtSearch       = $window.FindName("TxtSearch")
$btnSelectAll    = $window.FindName("BtnSelectAll")
$btnDeselectAll  = $window.FindName("BtnDeselectAll")
$txtFolderPath   = $window.FindName("TxtFolderPath")
$chkExePos       = $window.FindName("ChkExePos")
$chkExeDms       = $window.FindName("ChkExeDms")
$chkExeBook      = $window.FindName("ChkExeBook")
$chkExeReptr     = $window.FindName("ChkExeReptr")
$chkExeLnch      = $window.FindName("ChkExeLnch")
$chkUseCreds     = $window.FindName("ChkUseCreds")
$panelCreds      = $window.FindName("PanelCreds")
$txtCredUser     = $window.FindName("TxtCredUser")
$txtCredPass     = $window.FindName("TxtCredPass")
$btnStartScan    = $window.FindName("BtnStartScan")
$btnDeployUpdate = $window.FindName("BtnDeployUpdate")
$btnStopScan     = $window.FindName("BtnStopScan")
$btnExportXlsx   = $window.FindName("BtnExportXlsx")
$btnExportCsv    = $window.FindName("BtnExportCsv")
$lblStatTotal    = $window.FindName("LblStatTotal")
$lblStatSelected = $window.FindName("LblStatSelected")
$lblStatFoundAll = $window.FindName("LblStatFoundAll")
$lblStatPartial  = $window.FindName("LblStatPartial")
$lblStatNotFound = $window.FindName("LblStatNotFound")
$lblStatOffline  = $window.FindName("LblStatOffline")
$lblVersionSum   = $window.FindName("LblVersionSummary")
$gridDevices     = $window.FindName("GridDevices")
$lblStatus       = $window.FindName("LblStatus")
$progBar         = $window.FindName("ProgBar")

$colCePos   = $window.FindName("ColCePos")
$colCeDms   = $window.FindName("ColCeDms")
$colCeBook  = $window.FindName("ColCeBook")
$colCeReptr = $window.FindName("ColCeReptr")
$colCeLnch  = $window.FindName("ColCeLnch")

$ctxScanSelectedRow   = $window.FindName("CtxScanSelectedRow")
$ctxDeploySelectedRow = $window.FindName("CtxDeploySelectedRow")
$ctxOpenFolder        = $window.FindName("CtxOpenFolder")
$ctxCopyVersion     = $window.FindName("CtxCopyVersion")
$ctxCheckSelected   = $window.FindName("CtxCheckSelected")
$ctxUncheckSelected = $window.FindName("CtxUncheckSelected")

# Data collection & view
$script:AllItems = New-Object 'System.Collections.ObjectModel.ObservableCollection[DeviceCheckItemV2]'
$gridDevices.ItemsSource = $script:AllItems
$script:CollectionView = [System.Windows.Data.CollectionViewSource]::GetDefaultView($script:AllItems)

# Initialize dropdowns & multi-category state
@("ทั้งหมด", "อัปเดตสำเร็จ", "เวอร์ชันล่าสุดแล้ว", "พบครบ", "พบบางส่วน", "ติดใช้งาน", "ไม่พบไฟล์", "ออฟไลน์", "Access Denied", "รอตรวจสอบ") | ForEach-Object { [void]$cmbCheckStatus.Items.Add($_) }
$cmbCheckStatus.SelectedIndex = 0
$script:SelectedCategories  = New-Object 'System.Collections.Generic.HashSet[string]'
$script:CategoryCheckboxes  = [ordered]@{}
$script:CategoryInitialized = $false
$script:SuppressCatEvent    = $false
$script:LastDeploySourceDir = ""
$script:CurrentJobMode      = "scan"

# Scanning state
$script:IsScanning = $false
$script:RunspacePool = $null
$script:ActiveJobs = @()
$script:TotalScanCount = 0
$script:DoneScanCount = 0

# Cloud loading state
$script:CloudPS = $null
$script:CloudAsync = $null

# =====================================================================
# HELPER FUNCTIONS (UI & FILTERING)
# =====================================================================
function Get-SelectedExecutables {
    $list = @()
    if ($chkExePos.IsChecked)   { $list += "CE_Pos.exe" }
    if ($chkExeDms.IsChecked)   { $list += "CE_Dms.exe" }
    if ($chkExeBook.IsChecked)  { $list += "CE_Book.exe" }
    if ($chkExeReptr.IsChecked) { $list += "CE_Reptr.exe" }
    if ($chkExeLnch.IsChecked)  { $list += "CE_Lnch.exe" }
    return $list
}

function Update-ColumnVisibility {
    $colCePos.Visibility   = if ($chkExePos.IsChecked)   { "Visible" } else { "Collapsed" }
    $colCeDms.Visibility   = if ($chkExeDms.IsChecked)   { "Visible" } else { "Collapsed" }
    $colCeBook.Visibility  = if ($chkExeBook.IsChecked)  { "Visible" } else { "Collapsed" }
    $colCeReptr.Visibility = if ($chkExeReptr.IsChecked) { "Visible" } else { "Collapsed" }
    $colCeLnch.Visibility  = if ($chkExeLnch.IsChecked)  { "Visible" } else { "Collapsed" }
}

function Update-Stats {
    $allTotal = $script:AllItems.Count
    $visibleItems = @($script:CollectionView)
    $visCount = $visibleItems.Count
    $selected = 0
    $foundAll = 0
    $partial = 0
    $notFound = 0
    $offline = 0
    $posVerMap = @{}

    foreach ($it in $visibleItems) {
        if ($it.IsSelected) { $selected++ }
        switch ($it.CheckStatus) {
            "พบครบ"            { $foundAll++ }
            "อัปเดตสำเร็จ"       { $foundAll++ }
            "เวอร์ชันล่าสุดแล้ว"  { $foundAll++ }
            "พบบางส่วน"         { $partial++ }
            "ติดใช้งาน"          { $notFound++ }
            "ไม่พบไฟล์"          { $notFound++ }
            "ออฟไลน์"           { $offline++ }
            "Access Denied"     { $offline++ }
            "ผิดพลาด"           { $offline++ }
        }
        if ($it.VerCePos -and $it.VerCePos -ne "ไม่พบ" -and $it.VerCePos -ne "-") {
            if ($posVerMap.ContainsKey($it.VerCePos)) { $posVerMap[$it.VerCePos]++ } else { $posVerMap[$it.VerCePos] = 1 }
        }
    }

    $lblStatTotal.Text    = "แสดง: $visCount / $allTotal"
    $lblStatSelected.Text = "ที่เลือก: $selected"
    $lblStatFoundAll.Text = "พบครบ: $foundAll"
    $lblStatPartial.Text  = "พบบางส่วน: $partial"
    $lblStatNotFound.Text = "ไม่พบไฟล์: $notFound"
    $lblStatOffline.Text  = "ออฟไลน์/ติดสิทธิ์: $offline"

    if ($posVerMap.Count -gt 0) {
        $parts = $posVerMap.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "$($_.Key) ($($_.Value) เครื่อง)" }
        $lblVersionSum.Text = "สรุปเวอร์ชัน CE_Pos: " + ($parts -join "  |  ")
    } else {
        $lblVersionSum.Text = "สรุปเวอร์ชัน CE_Pos: -"
    }
}

$script:CollectionView.Filter = [Predicate[object]]{
    param($obj)
    $item = [DeviceCheckItemV2]$obj
    if ($script:CategoryCheckboxes.Count -gt 0) {
        if (-not $script:SelectedCategories.Contains($item.Category)) { return $false }
    }

    $stFilter = [string]$cmbCheckStatus.SelectedItem
    if ($stFilter -and $stFilter -ne "ทั้งหมด" -and $item.CheckStatus -ne $stFilter) { return $false }

    $q = $txtSearch.Text
    if (-not [string]::IsNullOrWhiteSpace($q)) {
        $qLow = $q.Trim().ToLower()
        $match = ($item.ComputerName.ToLower().Contains($qLow)) -or
                 ($item.IPAddress.ToLower().Contains($qLow)) -or
                 ($item.Location.ToLower().Contains($qLow)) -or
                 ($item.SerialNumber.ToLower().Contains($qLow)) -or
                 ($item.VerCePos.ToLower().Contains($qLow)) -or
                 ($item.VerCeDms.ToLower().Contains($qLow)) -or
                 ($item.VerCeBook.ToLower().Contains($qLow)) -or
                 ($item.VerCeReptr.ToLower().Contains($qLow)) -or
                 ($item.VerCeLnch.ToLower().Contains($qLow)) -or
                 ($item.Category.ToLower().Contains($qLow))
        if (-not $match) { return $false }
    }
    return $true
}

function Apply-Filter {
    $script:CollectionView.Refresh()
    Update-Stats
}

function Update-CategorySummaryText {
    $totalCats = $script:CategoryCheckboxes.Count
    $orderedSelected = @()
    foreach ($k in $script:CategoryCheckboxes.Keys) {
        if ($script:SelectedCategories.Contains($k)) { $orderedSelected += $k }
    }
    $selCount = $orderedSelected.Count

    if ($totalCats -eq 0) {
        $txtCategorySummary.Text = "ไม่มีหมวดหมู่"
        $btnCategoryPicker.ToolTip = "ยังไม่มีข้อมูลหมวดหมู่"
    } elseif ($selCount -eq 0) {
        $txtCategorySummary.Text = "ไม่ได้เลือกหมวด (0/$totalCats)"
        $btnCategoryPicker.ToolTip = "คลิกเพื่อเลือกหมวดหมู่ที่ต้องการแสดง"
    } elseif ($selCount -eq $totalCats) {
        $txtCategorySummary.Text = "ทุกหมวด ($totalCats หมวด)"
        $btnCategoryPicker.ToolTip = "เลือกทั้งหมด: " + ($orderedSelected -join ", ")
    } elseif ($selCount -le 2) {
        $txtCategorySummary.Text = ($orderedSelected -join ", ")
        $btnCategoryPicker.ToolTip = "เลือกอยู่ ($selCount/$totalCats): " + ($orderedSelected -join ", ")
    } else {
        $txtCategorySummary.Text = "$($orderedSelected[0]), $($orderedSelected[1]) +$($selCount - 2) หมวด"
        $btnCategoryPicker.ToolTip = "เลือกอยู่ ($selCount/$totalCats): " + ($orderedSelected -join ", ")
    }
}

function Refresh-CategoryDropdown {
    param([string]$EnsureSelected = "")

    $catCounts = @{}
    foreach ($it in $script:AllItems) {
        $c = if ($it.Category) { $it.Category } else { "Unknown" }
        if ($catCounts.ContainsKey($c)) { $catCounts[$c]++ } else { $catCounts[$c] = 1 }
    }

    $orderedCats = @()
    if ($catCounts.ContainsKey("POS")) { $orderedCats += "POS" }
    foreach ($u in ($catCounts.Keys | Sort-Object)) {
        if ($u -ne "POS") { $orderedCats += $u }
    }

    if (-not $script:CategoryInitialized) {
        $script:SelectedCategories.Clear()
        if ($orderedCats -contains "POS") {
            [void]$script:SelectedCategories.Add("POS")
        } else {
            foreach ($c in $orderedCats) { [void]$script:SelectedCategories.Add($c) }
        }
        if ($orderedCats.Count -gt 0) { $script:CategoryInitialized = $true }
    } else {
        # ลบหมวดที่ไม่มีอยู่ในข้อมูลแล้ว
        $toRemove = @()
        foreach ($sc in $script:SelectedCategories) {
            if ($orderedCats -notcontains $sc) { $toRemove += $sc }
        }
        foreach ($r in $toRemove) { [void]$script:SelectedCategories.Remove($r) }
    }

    if (-not [string]::IsNullOrWhiteSpace($EnsureSelected) -and ($orderedCats -contains $EnsureSelected)) {
        [void]$script:SelectedCategories.Add($EnsureSelected)
    }

    $script:SuppressCatEvent = $true
    try {
        $panelCategoryList.Children.Clear()
        $script:CategoryCheckboxes.Clear()

        foreach ($c in $orderedCats) {
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Content = "$c ($($catCounts[$c]) เครื่อง)"
            $cb.Tag = $c
            $cb.IsChecked = $script:SelectedCategories.Contains($c)
            $cb.Margin = New-Object System.Windows.Thickness(2, 4, 2, 4)
            $cb.FontSize = 12.5
            $cb.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E293B")
            $cb.Cursor = [System.Windows.Input.Cursors]::Hand

            $cb.Add_Checked({
                param($sender, $e)
                if ($script:SuppressCatEvent) { return }
                [void]$script:SelectedCategories.Add([string]$sender.Tag)
                Update-CategorySummaryText
                Apply-Filter
            })
            $cb.Add_Unchecked({
                param($sender, $e)
                if ($script:SuppressCatEvent) { return }
                [void]$script:SelectedCategories.Remove([string]$sender.Tag)
                Update-CategorySummaryText
                Apply-Filter
            })

            [void]$panelCategoryList.Children.Add($cb)
            $script:CategoryCheckboxes[$c] = $cb
        }
    } finally {
        $script:SuppressCatEvent = $false
    }

    Update-CategorySummaryText
}

# =====================================================================
# ASYNC CLOUD LOADER
# =====================================================================
$script:CloudTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:CloudTimer.Interval = [TimeSpan]::FromMilliseconds(200)
$script:CloudTimer.Add_Tick({
    if ($null -eq $script:CloudAsync -or -not $script:CloudAsync.IsCompleted) { return }
    $script:CloudTimer.Stop()
    $btnRefreshCloud.IsEnabled = $true
    $progBar.IsIndeterminate = $false
    $progBar.Value = 0

    try {
        $res = $script:CloudPS.EndInvoke($script:CloudAsync)
        $payload = $res | Select-Object -First 1
        if ($payload -and $payload.Success) {
            $script:AllItems.Clear()
            foreach ($d in $payload.Devices) {
                $item = New-Object DeviceCheckItemV2
                $item.IsSelected   = $true
                $item.Category     = if ($d.collection) { [string]$d.collection } else { "Unknown" }
                $item.ComputerName = if ($d.ComputerName) { [string]$d.ComputerName } elseif ($d.Name) { [string]$d.Name } else { "" }
                $item.IPAddress    = if ($d.IPAddress -and $d.IPAddress -ne "N/A") { [string]$d.IPAddress } else { "" }
                $item.SerialNumber = if ($d.SerialNumber) { [string]$d.SerialNumber } else { "" }
                $item.Location     = if ($d.Location) { [string]$d.Location } else { "" }
                $item.UserName     = if ($d.UserName) { [string]$d.UserName } else { "" }
                $item.DeviceStatus = if ($d.Status) { [string]$d.Status } else { "" }
                $item.CheckStatus  = "รอตรวจสอบ"

                $item.add_PropertyChanged({
                    param($s, $e)
                    if ($e.PropertyName -eq "IsSelected") { Update-Stats }
                })
                $script:AllItems.Add($item)
            }
            Refresh-CategoryDropdown
            Apply-Filter
            $srcNote = if ($payload.Source -eq "computers") { "จาก /api/relay/computers" } else { "จาก /api/relay/devices (สำรอง)" }
            $lblStatus.Text = "โหลดรายชื่อจากระบบสำเร็จ ($($script:AllItems.Count) เครื่อง $srcNote) — เลือกเครื่องและไฟล์ที่ต้องการแล้วกด 'เริ่มตรวจสอบเวอร์ชัน'"
        } else {
            $errMsg = if ($payload) { $payload.Error } else { "ไม่สามารถเชื่อมต่อเซิร์ฟเวอร์ได้" }
            $lblStatus.Text = "โหลดรายชื่อไม่สำเร็จ: $errMsg (สามารถกด '+ เพิ่มเครื่องเอง' ได้)"
            [System.Windows.MessageBox]::Show(
                "ไม่สามารถดึงรายชื่อเครื่องจาก Cloud Server ได้:`n$errMsg`n`nคุณยังสามารถกดปุ่ม '+ เพิ่มเครื่องเอง' เพื่อพิมพ์ชื่อเครื่องหรือ IP ได้ทันทีครับ",
                "แจ้งเตือนการเชื่อมต่อ",
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Warning
            ) | Out-Null
        }
    } catch {
        $lblStatus.Text = "เกิดข้อผิดพลาดในการโหลดรายชื่อ: $($_.Exception.Message)"
    } finally {
        if ($script:CloudPS) { $script:CloudPS.Dispose(); $script:CloudPS = $null }
        $script:CloudAsync = $null
    }
})

function Start-LoadFromCloud {
    if ($script:IsScanning) { return }
    $btnRefreshCloud.IsEnabled = $false
    $progBar.IsIndeterminate = $true
    $lblStatus.Text = "กำลังดึงรายชื่อเครื่องจากระบบ IT Inventory (อาจใช้เวลา 10-30 วินาทีหากเซิร์ฟเวอร์กำลังตื่น)..."

    $script:CloudPS = [powershell]::Create()
    [void]$script:CloudPS.AddScript({
        param($serverUrl, $apiKey)
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $headers = @{ "x-api-key" = $apiKey }
        try {
            $list = Invoke-RestMethod -Uri "$serverUrl/api/relay/computers" -Headers $headers -Method Get -TimeoutSec 45 -ErrorAction Stop
            return [PSCustomObject]@{ Success = $true; Source = "computers"; Devices = @($list); Error = "" }
        } catch {
            try {
                $list2 = Invoke-RestMethod -Uri "$serverUrl/api/relay/devices" -Headers $headers -Method Get -TimeoutSec 45 -ErrorAction Stop
                return [PSCustomObject]@{ Success = $true; Source = "devices"; Devices = @($list2); Error = "" }
            } catch {
                return [PSCustomObject]@{ Success = $false; Source = ""; Devices = @(); Error = $_.Exception.Message }
            }
        }
    }).AddArgument($script:ServerUrl).AddArgument($script:ApiKey)

    $script:CloudAsync = $script:CloudPS.BeginInvoke()
    $script:CloudTimer.Start()
}

# =====================================================================
# PARALLEL LAN SCANNER ENGINE (สแกนทั้ง 5 ไฟล์ในรอบเดียวต่อเครื่อง)
# =====================================================================
$script:ScanWorkerBlock = {
    param($ComputerName, $IPAddress, $RelativeFolder, $SelectedExes, $UseCreds, $CredUser, $CredPass)

    $checkedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $relFolder = $RelativeFolder.Trim().Trim('\')
    $shareRoot = ($relFolder -split '\\')[0]

    $outObj = [ordered]@{
        CheckStatus = "ผิดพลาด"
        VerCePos    = "-"
        VerCeDms    = "-"
        VerCeBook   = "-"
        VerCeReptr  = "-"
        VerCeLnch   = "-"
        CheckedAt   = $checkedAt
        TargetUsed  = ""
        Note        = ""
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($ComputerName) -and $ComputerName -ne "N/A") {
        $candidates.Add($ComputerName.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($IPAddress) -and $IPAddress -ne "N/A" -and -not $candidates.Contains($IPAddress.Trim())) {
        $candidates.Add($IPAddress.Trim())
    }

    if ($candidates.Count -eq 0) {
        $outObj.Note = "ไม่มีทั้งชื่อเครื่องและ IP"
        return [PSCustomObject]$outObj
    }

    # 1. ทดสอบ Ping หรือ TCP Port 445
    $resolvedHost = $null
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        foreach ($cand in $candidates) {
            $online = $false
            try {
                $reply = $ping.Send($cand, 1000)
                if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) { $online = $true }
            } catch {}

            if (-not $online) {
                $tcp = New-Object System.Net.Sockets.TcpClient
                try {
                    $ar = $tcp.BeginConnect($cand, 445, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(800, $false) -and $tcp.Connected) { $online = $true }
                } catch {} finally { $tcp.Close() }
            }

            if ($online) { $resolvedHost = $cand; break }
        }
    } finally { $ping.Dispose() }

    if (-not $resolvedHost) {
        $outObj.CheckStatus = "ออฟไลน์"
        $outObj.Note = "ไม่สามารถ Ping หรือเชื่อมต่อพอร์ต 445 ได้"
        return [PSCustomObject]$outObj
    }

    # 2. กรณีระบุ Credential เพิ่มเติม
    $didNetUse = $false
    if ($UseCreds -and -not [string]::IsNullOrWhiteSpace($CredUser)) {
        try {
            $null = & net use "\\$resolvedHost\IPC$" $CredPass "/user:$CredUser" 2>&1
            if ($LASTEXITCODE -eq 0) { $didNetUse = $true }
        } catch {}
    }

    $uncFolder = "\\$resolvedHost\$relFolder"
    $outObj.TargetUsed = $uncFolder

    try {
        # ตรวจสอบสิทธิ์การเข้าถึงโฟลเดอร์หรือ Share Root ก่อน
        $folderExists = $false
        try {
            $null = Get-Item -LiteralPath $uncFolder -ErrorAction Stop
            $folderExists = $true
        } catch {
            $errMsg = $_.Exception.Message
            if (($_.Exception -is [System.UnauthorizedAccessException]) -or ($errMsg -match "Access is denied|denied|logon|password|สิทธิ์|ปฏิเสธ")) {
                $outObj.CheckStatus = "Access Denied"
                $outObj.Note = "ไม่มีสิทธิ์เข้าถึง Share ($errMsg)"
                return [PSCustomObject]$outObj
            }
            # ลองเช็กระดับ Share Root เช่น \\host\D$ เพื่อแยก Access Denied vs โฟลเดอร์ไม่มีอยู่จริง
            try {
                $null = Get-Item -LiteralPath "\\$resolvedHost\$shareRoot" -ErrorAction Stop
                $outObj.CheckStatus = "ไม่พบไฟล์"
                $outObj.Note = "ออนไลน์ แต่ไม่พบโฟลเดอร์ $relFolder"
                foreach ($exe in $SelectedExes) {
                    switch ($exe) {
                        "CE_Pos.exe"   { $outObj.VerCePos   = "ไม่พบ" }
                        "CE_Dms.exe"   { $outObj.VerCeDms   = "ไม่พบ" }
                        "CE_Book.exe"  { $outObj.VerCeBook  = "ไม่พบ" }
                        "CE_Reptr.exe" { $outObj.VerCeReptr = "ไม่พบ" }
                        "CE_Lnch.exe"  { $outObj.VerCeLnch  = "ไม่พบ" }
                    }
                }
                return [PSCustomObject]$outObj
            } catch {
                $rootErr = $_.Exception.Message
                if (($_.Exception -is [System.UnauthorizedAccessException]) -or ($rootErr -match "Access is denied|denied|logon|password|สิทธิ์|ปฏิเสธ")) {
                    $outObj.CheckStatus = "Access Denied"
                    $outObj.Note = "ไม่มีสิทธิ์เข้าถึง Share ($rootErr)"
                } else {
                    $outObj.CheckStatus = "ไม่พบไฟล์"
                    $outObj.Note = $rootErr
                }
                return [PSCustomObject]$outObj
            }
        }

        # 3. ไล่ดึง FileVersion 4 หลักของแต่ละไฟล์ที่เลือก
        $foundCount = 0
        $totalWanted = $SelectedExes.Count

        foreach ($exe in $SelectedExes) {
            $filePath = Join-Path $uncFolder $exe
            $verResult = "ไม่พบ"
            try {
                $fi = Get-Item -LiteralPath $filePath -ErrorAction Stop
                $v = $fi.VersionInfo
                $ver4 = "$($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart).$($v.FilePrivatePart)"
                if ($ver4 -eq "0.0.0.0" -and -not [string]::IsNullOrWhiteSpace($v.FileVersion)) {
                    $ver4 = $v.FileVersion.Trim()
                }
                $verResult = $ver4
                $foundCount++
            } catch {
                $verResult = "ไม่พบ"
            }

            switch ($exe) {
                "CE_Pos.exe"   { $outObj.VerCePos   = $verResult }
                "CE_Dms.exe"   { $outObj.VerCeDms   = $verResult }
                "CE_Book.exe"  { $outObj.VerCeBook  = $verResult }
                "CE_Reptr.exe" { $outObj.VerCeReptr = $verResult }
                "CE_Lnch.exe"  { $outObj.VerCeLnch  = $verResult }
            }
        }

        if ($foundCount -eq $totalWanted -and $totalWanted -gt 0) {
            $outObj.CheckStatus = "พบครบ"
            $outObj.Note = "พบครบ $foundCount/$totalWanted ไฟล์ ($resolvedHost)"
        } elseif ($foundCount -gt 0) {
            $outObj.CheckStatus = "พบบางส่วน"
            $outObj.Note = "พบ $foundCount/$totalWanted ไฟล์ ($resolvedHost)"
        } else {
            $outObj.CheckStatus = "ไม่พบไฟล์"
            $outObj.Note = "พบโฟลเดอร์ แต่ไม่พบไฟล์ที่เลือกทั้ง $totalWanted ไฟล์"
        }

        return [PSCustomObject]$outObj
    } finally {
        if ($didNetUse) {
            try { $null = & net use "\\$resolvedHost\IPC$" /delete /y 2>&1 } catch {}
        }
    }
}

$script:ScanTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ScanTimer.Interval = [TimeSpan]::FromMilliseconds(150)
$script:ScanTimer.Add_Tick({
    if (-not $script:IsScanning) { return }

    $remaining = New-Object System.Collections.Generic.List[object]
    $changedAny = $false

    foreach ($job in $script:ActiveJobs) {
        if ($job.Async.IsCompleted) {
            $changedAny = $true
            $script:DoneScanCount++
            try {
                $out = $job.PS.EndInvoke($job.Async) | Select-Object -First 1
                if ($out) {
                    $job.Item.CheckStatus = $out.CheckStatus
                    $job.Item.VerCePos    = $out.VerCePos
                    $job.Item.VerCeDms    = $out.VerCeDms
                    $job.Item.VerCeBook   = $out.VerCeBook
                    $job.Item.VerCeReptr  = $out.VerCeReptr
                    $job.Item.VerCeLnch   = $out.VerCeLnch
                    $job.Item.CheckedAt   = $out.CheckedAt
                    $job.Item.TargetUsed  = $out.TargetUsed
                    $job.Item.Note        = $out.Note
                } else {
                    $job.Item.CheckStatus = "ผิดพลาด"
                    $job.Item.Note = "ไม่ได้รับข้อมูลตอบกลับ"
                }
            } catch {
                $job.Item.CheckStatus = "ผิดพลาด"
                $job.Item.Note = $_.Exception.Message
            } finally {
                $job.PS.Dispose()
            }
        } else {
            $remaining.Add($job)
        }
    }

    $script:ActiveJobs = $remaining

    if ($changedAny) {
        $pct = if ($script:TotalScanCount -gt 0) { [math]::Round(($script:DoneScanCount / $script:TotalScanCount) * 100) } else { 100 }
        $progBar.Value = $pct
        $actionLabel = if ($script:CurrentJobMode -eq "deploy") { "กำลังอัปเดตไฟล์ .exe" } else { "กำลังตรวจสอบเวอร์ชัน" }
        $lblStatus.Text = "$actionLabel... ($($script:DoneScanCount) / $($script:TotalScanCount) เครื่อง)"
        Update-Stats
    }

    if ($script:ActiveJobs.Count -eq 0) {
        Stop-Scan -Completed $true
    }
})

function Stop-Scan {
    param([bool]$Completed = $false)
    $script:ScanTimer.Stop()
    $script:IsScanning = $false

    if (-not $Completed) {
        foreach ($job in $script:ActiveJobs) {
            try { $job.PS.Stop(); $job.PS.Dispose() } catch {}
            if ($job.Item.CheckStatus -in @("กำลังสแกน...", "กำลังอัปเดต...")) {
                $job.Item.CheckStatus = "รอตรวจสอบ"
                $job.Item.Note = if ($script:CurrentJobMode -eq "deploy") { "ยกเลิกการอัปเดต" } else { "ยกเลิกการสแกน" }
            }
        }
        $script:ActiveJobs = @()
    }

    if ($script:RunspacePool) {
        try { $script:RunspacePool.Close(); $script:RunspacePool.Dispose() } catch {}
        $script:RunspacePool = $null
    }

    $btnStartScan.IsEnabled    = $true
    $btnDeployUpdate.IsEnabled = $true
    $btnRefreshCloud.IsEnabled = $true
    $btnStopScan.IsEnabled     = $false
    $progBar.Value             = if ($Completed) { 100 } else { 0 }

    Update-Stats
    $script:CollectionView.Refresh()

    if ($Completed) {
        if ($script:CurrentJobMode -eq "deploy") {
            $lblStatus.Text = "อัปเดตไฟล์ .exe เสร็จสิ้นทั้งหมด $($script:TotalScanCount) เครื่อง — ตรวจสอบผลลัพธ์และกด 'Export Excel (.xlsx)' ได้ทันที"
        } else {
            $lblStatus.Text = "ตรวจสอบเสร็จสิ้นทั้งหมด $($script:TotalScanCount) เครื่อง — สามารถกด 'Export Excel (.xlsx)' ได้ทันที"
        }
    } else {
        $doneLabel = if ($script:CurrentJobMode -eq "deploy") { "หยุดการอัปเดตแล้ว (ดำเนินการไปแล้ว" } else { "หยุดการสแกนแล้ว (ตรวจสอบไปแล้ว" }
        $lblStatus.Text = "$doneLabel $($script:DoneScanCount) / $($script:TotalScanCount) เครื่อง)"
    }
}

function Start-ScanTargets {
    param([array]$Targets)

    if ($script:IsScanning) { return }
    if ($null -eq $Targets -or $Targets.Count -eq 0) {
        [System.Windows.MessageBox]::Show("กรุณาติ๊กเลือกอย่างน้อย 1 เครื่องก่อนเริ่มตรวจสอบครับ", "ยังไม่ได้เลือกเครื่อง", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information) | Out-Null
        return
    }

    $selectedExes = @(Get-SelectedExecutables)
    if ($selectedExes.Count -eq 0) {
        [System.Windows.MessageBox]::Show("กรุณาติ๊กเลือกอย่างน้อย 1 ไฟล์โปรแกรมที่ต้องการตรวจสอบครับ", "ยังไม่ได้เลือกไฟล์", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null
        return
    }

    $relFolder = $txtFolderPath.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($relFolder)) {
        [System.Windows.MessageBox]::Show('กรุณาระบุโฟลเดอร์ปลายทาง เช่น D$\CENTAMAN', "ข้อมูลไม่ครบ", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null
        return
    }

    $useCreds = [bool]$chkUseCreds.IsChecked
    $credUser = $txtCredUser.Text.Trim()
    $credPass = $txtCredPass.Password

    $script:CurrentJobMode     = "scan"
    $script:IsScanning         = $true
    $script:TotalScanCount     = $Targets.Count
    $script:DoneScanCount      = 0
    $btnStartScan.IsEnabled    = $false
    $btnDeployUpdate.IsEnabled = $false
    $btnRefreshCloud.IsEnabled = $false
    $btnStopScan.IsEnabled     = $true
    $progBar.IsIndeterminate   = $false
    $progBar.Value             = 0
    $lblStatus.Text            = "กำลังเริ่มตรวจสอบ $($Targets.Count) เครื่อง ($($selectedExes.Count) ไฟล์/เครื่อง, $($script:MaxThreads) เธรด)..."

    $script:RunspacePool = [runspacefactory]::CreateRunspacePool(1, $script:MaxThreads)
    $script:RunspacePool.Open()

    $jobs = New-Object System.Collections.Generic.List[object]
    foreach ($item in $Targets) {
        $item.CheckStatus = "กำลังสแกน..."
        $item.VerCePos    = ""
        $item.VerCeDms    = ""
        $item.VerCeBook   = ""
        $item.VerCeReptr  = ""
        $item.VerCeLnch   = ""
        $item.Note        = ""

        $ps = [powershell]::Create()
        $ps.RunspacePool = $script:RunspacePool
        [void]$ps.AddScript($script:ScanWorkerBlock)
        [void]$ps.AddArgument($item.ComputerName)
        [void]$ps.AddArgument($item.IPAddress)
        [void]$ps.AddArgument($relFolder)
        [void]$ps.AddArgument($selectedExes)
        [void]$ps.AddArgument($useCreds)
        [void]$ps.AddArgument($credUser)
        [void]$ps.AddArgument($credPass)

        $async = $ps.BeginInvoke()
        $jobs.Add([PSCustomObject]@{ Item = $item; PS = $ps; Async = $async })
    }

    $script:ActiveJobs = $jobs
    $script:ScanTimer.Start()
}

# =====================================================================
# REMOTE .EXE DEPLOY ENGINE (Parallel Push + Backup + Auto Verify)
# =====================================================================
$script:DeployWorkerBlock = {
    param(
        $ComputerName,
        $IPAddress,
        $RelativeFolder,
        $SourceFiles,
        $VerifyExes,
        $DoBackup,
        $SkipSameVersion,
        $OnlyExisting,
        $ForceKill,
        $BackupStamp,
        $UseCreds,
        $CredUser,
        $CredPass
    )

    $checkedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $relFolder = $RelativeFolder.Trim().Trim('\')
    $shareRoot = ($relFolder -split '\\')[0]

    $outObj = [ordered]@{
        CheckStatus = "ผิดพลาด"
        VerCePos    = "-"
        VerCeDms    = "-"
        VerCeBook   = "-"
        VerCeReptr  = "-"
        VerCeLnch   = "-"
        CheckedAt   = $checkedAt
        TargetUsed  = ""
        Note        = ""
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($ComputerName) -and $ComputerName -ne "N/A") { $candidates.Add($ComputerName.Trim()) }
    if (-not [string]::IsNullOrWhiteSpace($IPAddress) -and $IPAddress -ne "N/A" -and -not $candidates.Contains($IPAddress.Trim())) { $candidates.Add($IPAddress.Trim()) }

    if ($candidates.Count -eq 0) {
        $outObj.Note = "ไม่มีทั้งชื่อเครื่องและ IP"
        return [PSCustomObject]$outObj
    }

    # 1. ทดสอบ Ping หรือ TCP Port 445
    $resolvedHost = $null
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        foreach ($cand in $candidates) {
            $online = $false
            try {
                $reply = $ping.Send($cand, 1000)
                if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) { $online = $true }
            } catch {}
            if (-not $online) {
                $tcp = New-Object System.Net.Sockets.TcpClient
                try {
                    $ar = $tcp.BeginConnect($cand, 445, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(800, $false) -and $tcp.Connected) { $online = $true }
                } catch {} finally { $tcp.Close() }
            }
            if ($online) { $resolvedHost = $cand; break }
        }
    } finally { $ping.Dispose() }

    if (-not $resolvedHost) {
        $outObj.CheckStatus = "ออฟไลน์"
        $outObj.Note = "ไม่สามารถติดต่อเครื่องเพื่ออัปเดตได้"
        return [PSCustomObject]$outObj
    }

    # 2. กรณีระบุ Credential เพิ่มเติม
    $didNetUse = $false
    if ($UseCreds -and -not [string]::IsNullOrWhiteSpace($CredUser)) {
        try {
            $null = & net use "\\$resolvedHost\IPC$" $CredPass "/user:$CredUser" 2>&1
            if ($LASTEXITCODE -eq 0) { $didNetUse = $true }
        } catch {}
    }

    $uncFolder = "\\$resolvedHost\$relFolder"
    $outObj.TargetUsed = $uncFolder

    try {
        # ตรวจสอบสิทธิ์และโฟลเดอร์ปลายทาง
        try {
            $null = Get-Item -LiteralPath $uncFolder -ErrorAction Stop
        } catch {
            $errMsg = $_.Exception.Message
            if (($_.Exception -is [System.UnauthorizedAccessException]) -or ($errMsg -match "Access is denied|denied|logon|password|สิทธิ์|ปฏิเสธ")) {
                $outObj.CheckStatus = "Access Denied"
                $outObj.Note = "ไม่มีสิทธิ์เข้าถึง Share ($errMsg)"
                return [PSCustomObject]$outObj
            }
            try {
                $null = Get-Item -LiteralPath "\\$resolvedHost\$shareRoot" -ErrorAction Stop
                $outObj.CheckStatus = "ไม่พบไฟล์"
                $outObj.Note = "ออนไลน์ แต่ไม่พบโฟลเดอร์ $relFolder"
                return [PSCustomObject]$outObj
            } catch {
                $rootErr = $_.Exception.Message
                if (($_.Exception -is [System.UnauthorizedAccessException]) -or ($rootErr -match "Access is denied|denied|logon|password|สิทธิ์|ปฏิเสธ")) {
                    $outObj.CheckStatus = "Access Denied"
                    $outObj.Note = "ไม่มีสิทธิ์เข้าถึง Share ($rootErr)"
                } else {
                    $outObj.CheckStatus = "ไม่พบไฟล์"
                    $outObj.Note = $rootErr
                }
                return [PSCustomObject]$outObj
            }
        }

        # 3. ดำเนินการสำรองและคัดลอกไฟล์ .exe ทีละไฟล์
        $updatedFiles    = New-Object System.Collections.Generic.List[string]
        $lockedFiles     = New-Object System.Collections.Generic.List[string]
        $errorFiles      = New-Object System.Collections.Generic.List[string]
        $skippedSame     = 0
        $skippedNotExist = 0
        $backupCreated   = $false
        $backupDir       = Join-Path $uncFolder "Backup_$BackupStamp"

        foreach ($src in $SourceFiles) {
            $fileName = $src.FileName
            $srcPath  = $src.FullPath
            $srcVer   = $src.FileVersion
            $destPath = Join-Path $uncFolder $fileName

            $destExists = $false
            $destVer    = ""
            try {
                $dfi = Get-Item -LiteralPath $destPath -ErrorAction Stop
                $destExists = $true
                $dv = $dfi.VersionInfo
                $destVer = "$($dv.FileMajorPart).$($dv.FileMinorPart).$($dv.FileBuildPart).$($dv.FilePrivatePart)"
                if ($destVer -eq "0.0.0.0" -and -not [string]::IsNullOrWhiteSpace($dv.FileVersion)) {
                    $destVer = $dv.FileVersion.Trim()
                }
            } catch {
                $destExists = $false
            }

            if (-not $destExists -and $OnlyExisting) {
                $skippedNotExist++
                continue
            }

            if ($destExists -and $SkipSameVersion -and -not [string]::IsNullOrWhiteSpace($srcVer) -and $destVer -eq $srcVer) {
                $skippedSame++
                continue
            }

            # บังคับปิดโปรแกรมปลายทางถ้าติ๊ก ForceKill
            if ($ForceKill -and $destExists) {
                try {
                    if ($UseCreds -and -not [string]::IsNullOrWhiteSpace($CredUser)) {
                        $null = & taskkill.exe /S $resolvedHost /U $CredUser /P $CredPass /IM $fileName /F 2>&1
                    } else {
                        $null = & taskkill.exe /S $resolvedHost /IM $fileName /F 2>&1
                    }
                    Start-Sleep -Milliseconds 600
                } catch {}
            }

            # สำรองไฟล์เดิมก่อนทับ
            if ($DoBackup -and $destExists) {
                try {
                    if (-not $backupCreated) {
                        if (-not (Test-Path -LiteralPath $backupDir)) {
                            $null = New-Item -ItemType Directory -Path $backupDir -Force -ErrorAction Stop
                        }
                        $backupCreated = $true
                    }
                    $bakTarget = Join-Path $backupDir $fileName
                    [System.IO.File]::Copy($destPath, $bakTarget, $true)
                } catch {
                    $errorFiles.Add("${fileName}(Backup ล้มเหลว: $($_.Exception.Message))")
                    continue
                }
            }

            # คัดลอกไฟล์ .exe ใหม่ลงไปทับ
            try {
                [System.IO.File]::Copy($srcPath, $destPath, $true)
                $updatedFiles.Add($fileName)
            } catch [System.UnauthorizedAccessException] {
                $errorFiles.Add("${fileName}(Access Denied)")
            } catch [System.IO.IOException] {
                $lockedFiles.Add($fileName)
            } catch {
                $errMsg = $_.Exception.Message
                if ($errMsg -match "being used by another process|in use|locked|sharing violation") {
                    $lockedFiles.Add($fileName)
                } else {
                    $errorFiles.Add("${fileName}($errMsg)")
                }
            }
        }

        # 4. อ่านเวอร์ชันยืนยันหลังอัปเดตทันที (Auto Verify)
        foreach ($exe in $VerifyExes) {
            $checkPath = Join-Path $uncFolder $exe
            $verResult = "ไม่พบ"
            try {
                $fi = Get-Item -LiteralPath $checkPath -ErrorAction Stop
                $v = $fi.VersionInfo
                $ver4 = "$($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart).$($v.FilePrivatePart)"
                if ($ver4 -eq "0.0.0.0" -and -not [string]::IsNullOrWhiteSpace($v.FileVersion)) {
                    $ver4 = $v.FileVersion.Trim()
                }
                $verResult = $ver4
            } catch {
                $verResult = "ไม่พบ"
            }

            switch ($exe) {
                "CE_Pos.exe"   { $outObj.VerCePos   = $verResult }
                "CE_Dms.exe"   { $outObj.VerCeDms   = $verResult }
                "CE_Book.exe"  { $outObj.VerCeBook  = $verResult }
                "CE_Reptr.exe" { $outObj.VerCeReptr = $verResult }
                "CE_Lnch.exe"  { $outObj.VerCeLnch  = $verResult }
            }
        }

        # 5. สรุปสถานะและหมายเหตุ
        $noteParts = New-Object System.Collections.Generic.List[string]
        if ($updatedFiles.Count -gt 0) { $noteParts.Add("อัปเดตแล้ว: $($updatedFiles -join ', ')") }
        if ($lockedFiles.Count -gt 0)  { $noteParts.Add("กำลังเปิดใช้อยู่: $($lockedFiles -join ', ')") }
        if ($errorFiles.Count -gt 0)   { $noteParts.Add("ผิดพลาด: $($errorFiles -join '; ')") }
        if ($skippedSame -gt 0)        { $noteParts.Add("เวอร์ชันตรงอยู่แล้ว $skippedSame ไฟล์") }
        if ($skippedNotExist -gt 0)    { $noteParts.Add("ข้ามไม่มีไฟล์เดิม $skippedNotExist ไฟล์") }
        if ($backupCreated -and $updatedFiles.Count -gt 0) { $noteParts.Add("สำรองไว้ที่ Backup_$BackupStamp") }

        if ($lockedFiles.Count -gt 0) {
            $outObj.CheckStatus = "ติดใช้งาน"
        } elseif ($errorFiles.Count -gt 0) {
            $outObj.CheckStatus = "ผิดพลาด"
        } elseif ($updatedFiles.Count -gt 0) {
            $outObj.CheckStatus = "อัปเดตสำเร็จ"
        } elseif ($skippedSame -gt 0) {
            $outObj.CheckStatus = "เวอร์ชันล่าสุดแล้ว"
        } else {
            $outObj.CheckStatus = "ไม่พบไฟล์"
        }

        $outObj.Note = $noteParts -join " | "
        return [PSCustomObject]$outObj
    } finally {
        if ($didNetUse) {
            try { $null = & net use "\\$resolvedHost\IPC$" /delete /y 2>&1 } catch {}
        }
    }
}

function Start-DeployTargets {
    param(
        [array]$Targets,
        [array]$SourceFiles,
        [bool]$DoBackup,
        [bool]$SkipSameVersion,
        [bool]$OnlyExisting,
        [bool]$ForceKill
    )

    if ($script:IsScanning) { return }
    if ($null -eq $Targets -or $Targets.Count -eq 0) { return }
    if ($null -eq $SourceFiles -or $SourceFiles.Count -eq 0) { return }

    $relFolder = $txtFolderPath.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($relFolder)) {
        [System.Windows.MessageBox]::Show('กรุณาระบุโฟลเดอร์ปลายทาง เช่น D$\CENTAMAN', "ข้อมูลไม่ครบ", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null
        return
    }

    $verifyExes = @(Get-SelectedExecutables)
    if ($verifyExes.Count -eq 0) { $verifyExes = $script:TargetFiles }

    $useCreds = [bool]$chkUseCreds.IsChecked
    $credUser = $txtCredUser.Text.Trim()
    $credPass = $txtCredPass.Password
    $backupStamp = (Get-Date).ToString("yyyyMMdd_HHmm")

    # แปลงเป็น plain hashtable array เพื่อส่งเข้า RunspacePool ได้ 100% ปลอดภัย
    $plainSources = @()
    foreach ($sf in $SourceFiles) {
        $plainSources += @{
            FileName    = [string]$sf.FileName
            FullPath    = [string]$sf.FullPath
            FileVersion = [string]$sf.FileVersion
        }
    }

    $script:CurrentJobMode     = "deploy"
    $script:IsScanning         = $true
    $script:TotalScanCount     = $Targets.Count
    $script:DoneScanCount      = 0
    $btnStartScan.IsEnabled    = $false
    $btnDeployUpdate.IsEnabled = $false
    $btnRefreshCloud.IsEnabled = $false
    $btnStopScan.IsEnabled     = $true
    $progBar.IsIndeterminate   = $false
    $progBar.Value             = 0
    $lblStatus.Text            = "กำลังส่งไฟล์อัปเดต ($($plainSources.Count) ไฟล์) ไปยัง $($Targets.Count) เครื่องพร้อมกัน..."

    $deployThreads = [math]::Min(8, $script:MaxThreads)
    $script:RunspacePool = [runspacefactory]::CreateRunspacePool(1, $deployThreads)
    $script:RunspacePool.Open()

    $jobs = New-Object System.Collections.Generic.List[object]
    foreach ($item in $Targets) {
        $item.CheckStatus = "กำลังอัปเดต..."
        $item.Note        = "กำลังส่งไฟล์ .exe..."

        $ps = [powershell]::Create()
        $ps.RunspacePool = $script:RunspacePool
        [void]$ps.AddScript($script:DeployWorkerBlock)
        [void]$ps.AddArgument($item.ComputerName)
        [void]$ps.AddArgument($item.IPAddress)
        [void]$ps.AddArgument($relFolder)
        [void]$ps.AddArgument($plainSources)
        [void]$ps.AddArgument($verifyExes)
        [void]$ps.AddArgument($DoBackup)
        [void]$ps.AddArgument($SkipSameVersion)
        [void]$ps.AddArgument($OnlyExisting)
        [void]$ps.AddArgument($ForceKill)
        [void]$ps.AddArgument($backupStamp)
        [void]$ps.AddArgument($useCreds)
        [void]$ps.AddArgument($credUser)
        [void]$ps.AddArgument($credPass)

        $async = $ps.BeginInvoke()
        $jobs.Add([PSCustomObject]@{ Item = $item; PS = $ps; Async = $async })
    }

    $script:ActiveJobs = $jobs
    $script:ScanTimer.Start()
}

function Show-DeployUpdateDialog {
    param([array]$Targets)

    if ($script:IsScanning) { return }
    if ($null -eq $Targets -or $Targets.Count -eq 0) {
        [System.Windows.MessageBox]::Show("กรุณาติ๊กเลือกอย่างน้อย 1 เครื่องก่อนกดอัปเดตครับ", "ยังไม่ได้เลือกเครื่อง", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information) | Out-Null
        return
    }

    [xml]$deployXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="🚀 อัปเดตไฟล์ .exe ไปยังเครื่องปลายทาง (Deploy Update)"
        Height="590" Width="760" MinHeight="520" MinWidth="680"
        WindowStartupLocation="CenterOwner" Background="#F1F5F9" FontFamily="Segoe UI, Tahoma">
    <Grid>
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Header -->
        <Border Grid.Row="0" Background="#312E81" Padding="16,12">
            <StackPanel>
                <TextBlock x:Name="LblDeployTitle" Text="🚀 ส่งไฟล์อัปเดต (.exe) ไปยังเครื่องที่เลือก" Foreground="White" FontSize="16" FontWeight="Bold"/>
                <TextBlock x:Name="LblDeploySub" Text="เลือกไฟล์ .exe เวอร์ชันใหม่จากเครื่อง IT เพื่อกระจายลงโฟลเดอร์ปลายทางพร้อมสำรองไฟล์เดิมอัตโนมัติ"
                           Foreground="#C7D2FE" FontSize="11.5" Margin="0,2,0,0"/>
            </StackPanel>
        </Border>

        <!-- Source File Picker & Grid -->
        <Border Grid.Row="1" Background="White" Margin="14,12,14,0" Padding="12" CornerRadius="10" BorderBrush="#E2E8F0" BorderThickness="1">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>
                <Grid Grid.Row="0" Margin="0,0,0,10">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock Grid.Column="0" Text="1. เลือกไฟล์ .exe เวอร์ชันใหม่จากเครื่อง IT:" FontWeight="Bold" Foreground="#1E293B" VerticalAlignment="Center" FontSize="13"/>
                    <StackPanel Grid.Column="1" Orientation="Horizontal">
                        <Button x:Name="BtnPickFolder" Content="📂 เลือกจากโฟลเดอร์..." Padding="10,6" Margin="0,0,6,0" Background="#EEF2FF" Foreground="#3730A3" BorderBrush="#C7D2FE" BorderThickness="1" FontWeight="SemiBold" Cursor="Hand"/>
                        <Button x:Name="BtnPickFiles" Content="📄 เลือกไฟล์ .exe..." Padding="10,6" Margin="0,0,6,0" Background="#2563EB" Foreground="White" BorderThickness="0" FontWeight="SemiBold" Cursor="Hand"/>
                        <Button x:Name="BtnClearFiles" Content="ล้างรายการ" Padding="10,6" Background="White" Foreground="#64748B" BorderBrush="#CBD5E1" BorderThickness="1" Cursor="Hand"/>
                    </StackPanel>
                </Grid>

                <DataGrid Grid.Row="1" x:Name="GridSourceFiles" AutoGenerateColumns="False" CanUserAddRows="False" CanUserDeleteRows="False"
                          HeadersVisibility="Column" GridLinesVisibility="Horizontal" HorizontalGridLinesBrush="#F1F5F9"
                          RowHeight="30" ColumnHeaderHeight="32" Background="White" BorderBrush="#E2E8F0" BorderThickness="1" FontSize="12">
                    <DataGrid.Columns>
                        <DataGridTemplateColumn Header="ส่ง" Width="44">
                            <DataGridTemplateColumn.CellTemplate>
                                <DataTemplate>
                                    <CheckBox IsChecked="{Binding IsSelected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" HorizontalAlignment="Center" VerticalAlignment="Center" Cursor="Hand"/>
                                </DataTemplate>
                            </DataGridTemplateColumn.CellTemplate>
                        </DataGridTemplateColumn>
                        <DataGridTextColumn Header="ชื่อไฟล์ (.exe)" Binding="{Binding FileName}" Width="145" IsReadOnly="True">
                            <DataGridTextColumn.ElementStyle>
                                <Style TargetType="TextBlock">
                                    <Setter Property="FontFamily" Value="Consolas"/>
                                    <Setter Property="FontWeight" Value="Bold"/>
                                    <Setter Property="Foreground" Value="#0F172A"/>
                                    <Setter Property="VerticalAlignment" Value="Center"/>
                                    <Setter Property="Padding" Value="6,0"/>
                                </Style>
                            </DataGridTextColumn.ElementStyle>
                        </DataGridTextColumn>
                        <DataGridTextColumn Header="File Version ใหม่" Binding="{Binding FileVersion}" Width="130" IsReadOnly="True">
                            <DataGridTextColumn.ElementStyle>
                                <Style TargetType="TextBlock">
                                    <Setter Property="FontFamily" Value="Consolas"/>
                                    <Setter Property="FontWeight" Value="Bold"/>
                                    <Setter Property="Foreground" Value="#059669"/>
                                    <Setter Property="VerticalAlignment" Value="Center"/>
                                    <Setter Property="HorizontalAlignment" Value="Center"/>
                                </Style>
                            </DataGridTextColumn.ElementStyle>
                        </DataGridTextColumn>
                        <DataGridTextColumn Header="ขนาด" Binding="{Binding FileSizeMB}" Width="80" IsReadOnly="True">
                            <DataGridTextColumn.ElementStyle>
                                <Style TargetType="TextBlock">
                                    <Setter Property="VerticalAlignment" Value="Center"/>
                                    <Setter Property="HorizontalAlignment" Value="Center"/>
                                    <Setter Property="Foreground" Value="#475569"/>
                                </Style>
                            </DataGridTextColumn.ElementStyle>
                        </DataGridTextColumn>
                        <DataGridTextColumn Header="วันที่แก้ไข" Binding="{Binding ModifiedDate}" Width="125" IsReadOnly="True">
                            <DataGridTextColumn.ElementStyle>
                                <Style TargetType="TextBlock">
                                    <Setter Property="VerticalAlignment" Value="Center"/>
                                    <Setter Property="HorizontalAlignment" Value="Center"/>
                                    <Setter Property="Foreground" Value="#475569"/>
                                </Style>
                            </DataGridTextColumn.ElementStyle>
                        </DataGridTextColumn>
                        <DataGridTextColumn Header="พาธต้นทาง" Binding="{Binding FullPath}" Width="*" IsReadOnly="True">
                            <DataGridTextColumn.ElementStyle>
                                <Style TargetType="TextBlock">
                                    <Setter Property="VerticalAlignment" Value="Center"/>
                                    <Setter Property="Padding" Value="6,0"/>
                                    <Setter Property="Foreground" Value="#64748B"/>
                                    <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
                                </Style>
                            </DataGridTextColumn.ElementStyle>
                        </DataGridTextColumn>
                    </DataGrid.Columns>
                </DataGrid>
            </Grid>
        </Border>

        <!-- Safety Options -->
        <Border Grid.Row="2" Background="White" Margin="14,10,14,0" Padding="12" CornerRadius="10" BorderBrush="#E2E8F0" BorderThickness="1">
            <StackPanel>
                <TextBlock Text="2. ตัวเลือกความปลอดภัยก่อนอัปเดต:" FontWeight="Bold" Foreground="#1E293B" FontSize="13" Margin="0,0,0,8"/>
                <CheckBox x:Name="ChkDeployBackup" Content="💾 สำรองไฟล์เดิมอัตโนมัติก่อนทับ (เก็บไว้ใน Backup_YYYYMMDD_HHmm บนเครื่องปลายทาง)" IsChecked="True" Margin="0,0,0,6" FontSize="12" Foreground="#0F172A" Cursor="Hand"/>
                <CheckBox x:Name="ChkDeploySkipSame" Content="⏭ ข้ามไฟล์ที่เวอร์ชันตรงกับไฟล์ใหม่อยู่แล้ว (ไม่ต้องก๊อปปี้ทับซ้ำ)" IsChecked="True" Margin="0,0,0,6" FontSize="12" Foreground="#0F172A" Cursor="Hand"/>
                <CheckBox x:Name="ChkDeployOnlyExisting" Content="🎯 อัปเดตเฉพาะไฟล์ที่มีอยู่เดิมบนเครื่องปลายทาง (ไม่สร้างไฟล์ใหม่เพิ่มในเครื่องที่ไม่ได้ใช้โปรแกรมนั้น)" IsChecked="True" Margin="0,0,0,6" FontSize="12" Foreground="#0F172A" Cursor="Hand"/>
                <CheckBox x:Name="ChkDeployForceKill" Content="⚠️ บังคับปิดโปรแกรมปลายทางก่อนอัปเดต (taskkill — ใช้เฉพาะหลังปิดร้าน! หากไม่ติ๊ก เครื่องที่เปิดอยู่จะแจ้งว่า 'ติดใช้งาน')" IsChecked="False" FontSize="12" Foreground="#B91C1C" FontWeight="SemiBold" Cursor="Hand"/>
            </StackPanel>
        </Border>

        <!-- Footer Buttons -->
        <Grid Grid.Row="3" Margin="14,12,14,14">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <TextBlock x:Name="LblDeploySummary" Grid.Column="0" Text="กรุณาเลือกไฟล์ .exe ที่ต้องการส่งอัปเดต" VerticalAlignment="Center" Foreground="#475569" FontWeight="SemiBold" FontSize="12"/>
            <StackPanel Grid.Column="1" Orientation="Horizontal">
                <Button x:Name="BtnDeployCancel" Content="ยกเลิก" Width="90" Height="34" Margin="0,0,8,0" Background="White" Foreground="#334155" BorderBrush="#CBD5E1" BorderThickness="1" Cursor="Hand"/>
                <Button x:Name="BtnDeployConfirm" Content="🚀 เริ่มอัปเดตทันที" Padding="18,0" Height="34" Background="#4F46E5" Foreground="White" FontWeight="Bold" BorderThickness="0" Cursor="Hand"/>
            </StackPanel>
        </Grid>
    </Grid>
</Window>
'@

    $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $deployXaml))
    $dlg.Owner = $window

    $lblDeployTitle    = $dlg.FindName("LblDeployTitle")
    $lblDeploySub      = $dlg.FindName("LblDeploySub")
    $btnPickFolder     = $dlg.FindName("BtnPickFolder")
    $btnPickFiles      = $dlg.FindName("BtnPickFiles")
    $btnClearFiles     = $dlg.FindName("BtnClearFiles")
    $gridSourceFiles   = $dlg.FindName("GridSourceFiles")
    $chkDeployBackup   = $dlg.FindName("ChkDeployBackup")
    $chkDeploySkipSame = $dlg.FindName("ChkDeploySkipSame")
    $chkDeployOnlyEx   = $dlg.FindName("ChkDeployOnlyExisting")
    $chkDeployKill     = $dlg.FindName("ChkDeployForceKill")
    $lblDeploySummary  = $dlg.FindName("LblDeploySummary")
    $btnDeployCancel   = $dlg.FindName("BtnDeployCancel")
    $btnDeployConfirm  = $dlg.FindName("BtnDeployConfirm")

    $relFolder = $txtFolderPath.Text.Trim()
    $lblDeployTitle.Text = "🚀 ส่งไฟล์อัปเดต (.exe) ไปยัง $($Targets.Count) เครื่องที่เลือก"
    $lblDeploySub.Text   = "โฟลเดอร์ปลายทาง: \\<ชื่อเครื่อง>\$relFolder  •  ระบบจะเช็กเวอร์ชันยืนยันหลังอัปเดตให้อัตโนมัติ"

    $sourceList = New-Object 'System.Collections.ObjectModel.ObservableCollection[DeploySourceFile]'
    $gridSourceFiles.ItemsSource = $sourceList

    $updateDeploySum = {
        $selCnt = @($sourceList | Where-Object { $_.IsSelected }).Count
        if ($selCnt -gt 0) {
            $lblDeploySummary.Text = "พร้อมส่ง $selCnt ไฟล์ (.exe) ไปยัง $($Targets.Count) เครื่อง"
        } else {
            $lblDeploySummary.Text = "กรุณาเลือกไฟล์ .exe ที่ต้องการส่งอัปเดต"
        }
    }

    $addExeFile = {
        param([string]$FilePath)
        if (-not (Test-Path -LiteralPath $FilePath)) { return }
        $fi = Get-Item -LiteralPath $FilePath
        if ($fi.Extension.ToLower() -ne ".exe") { return }

        # ถ้าชื่อไฟล์ซ้ำ ให้แทนที่ด้วยอันใหม่
        $dup = $sourceList | Where-Object { $_.FileName.ToLower() -eq $fi.Name.ToLower() } | Select-Object -First 1
        if ($dup) { [void]$sourceList.Remove($dup) }

        $v = $fi.VersionInfo
        $ver4 = "$($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart).$($v.FilePrivatePart)"
        if ($ver4 -eq "0.0.0.0" -and -not [string]::IsNullOrWhiteSpace($v.FileVersion)) {
            $ver4 = $v.FileVersion.Trim()
        }

        $sf = New-Object DeploySourceFile
        $sf.IsSelected   = $true
        $sf.FileName     = $fi.Name
        $sf.FileVersion  = $ver4
        $sf.FileSizeMB   = "$([math]::Round($fi.Length / 1MB, 2)) MB"
        $sf.ModifiedDate = $fi.LastWriteTime.ToString("yyyy-MM-dd HH:mm")
        $sf.FullPath     = $fi.FullName
        $sf.add_PropertyChanged({ & $updateDeploySum })
        $sourceList.Add($sf)
    }

    $btnPickFolder.Add_Click({
        $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
        $fbd.Description = "เลือกโฟลเดอร์ที่เก็บไฟล์ .exe เวอร์ชันใหม่ของ CENTAMAN"
        if ($script:LastDeploySourceDir -and (Test-Path $script:LastDeploySourceDir)) {
            $fbd.SelectedPath = $script:LastDeploySourceDir
        }
        if ($fbd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $script:LastDeploySourceDir = $fbd.SelectedPath
            $knownFound = @()
            foreach ($kExe in $script:TargetFiles) {
                $p = Join-Path $fbd.SelectedPath $kExe
                if (Test-Path -LiteralPath $p) { $knownFound += $p }
            }
            if ($knownFound.Count -gt 0) {
                foreach ($p in $knownFound) { & $addExeFile $p }
            } else {
                $allExes = Get-ChildItem -LiteralPath $fbd.SelectedPath -Filter "*.exe" -File -ErrorAction SilentlyContinue
                if ($allExes.Count -eq 0) {
                    [System.Windows.MessageBox]::Show("ไม่พบไฟล์ .exe ในโฟลเดอร์นี้ครับ", "ไม่พบไฟล์", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information) | Out-Null
                } else {
                    foreach ($f in $allExes) { & $addExeFile $f.FullName }
                }
            }
            & $updateDeploySum
        }
    })

    $btnPickFiles.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Title = "เลือกไฟล์ .exe เวอร์ชันใหม่ (เลือกได้หลายไฟล์พร้อมกัน)"
        $ofd.Filter = "Executable Files (*.exe)|*.exe"
        $ofd.Multiselect = $true
        if ($script:LastDeploySourceDir -and (Test-Path $script:LastDeploySourceDir)) {
            $ofd.InitialDirectory = $script:LastDeploySourceDir
        }
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            if ($ofd.FileNames.Count -gt 0) {
                $script:LastDeploySourceDir = Split-Path $ofd.FileNames[0] -Parent
            }
            foreach ($fn in $ofd.FileNames) { & $addExeFile $fn }
            & $updateDeploySum
        }
    })

    $btnClearFiles.Add_Click({
        $sourceList.Clear()
        & $updateDeploySum
    })

    $btnDeployCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    $btnDeployConfirm.Add_Click({
        $chosenFiles = @($sourceList | Where-Object { $_.IsSelected })
        if ($chosenFiles.Count -eq 0) {
            [System.Windows.MessageBox]::Show("กรุณาเลือกอย่างน้อย 1 ไฟล์ .exe ก่อนเริ่มอัปเดตครับ", "ยังไม่ได้เลือกไฟล์", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null
            return
        }

        $fileLines = ($chosenFiles | ForEach-Object { "  • $($_.FileName)  (v$($_.FileVersion))" }) -join "`n"
        $killWarn = if ($chkDeployKill.IsChecked) { "`n⚠️ เปิดโหมดบังคับปิดโปรแกรม (taskkill) ก่อนอัปเดต!" } else { "`n• โหมดปลอดภัย: ไม่ปิดโปรแกรมที่เปิดค้างอยู่" }
        $bakNote  = if ($chkDeployBackup.IsChecked) { "`n• สำรองไฟล์เดิมอัตโนมัติก่อนทับ" } else { "`n• ไม่สำรองไฟล์เดิม" }

        $confirm = [System.Windows.MessageBox]::Show(
            "ยืนยันการส่งไฟล์อัปเดตไปยัง $($Targets.Count) เครื่องปลายทาง?`n`nไฟล์ที่จะส่ง:`n$fileLines$bakNote$killWarn",
            "ยืนยันการอัปเดต (.exe)",
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Question
        )
        if ($confirm -eq [System.Windows.MessageBoxResult]::Yes) {
            $dlg.DialogResult = $true
            $dlg.Close()
        }
    })

    if ($dlg.ShowDialog() -eq $true) {
        $chosenFiles = @($sourceList | Where-Object { $_.IsSelected })
        Start-DeployTargets -Targets $Targets `
                            -SourceFiles $chosenFiles `
                            -DoBackup ([bool]$chkDeployBackup.IsChecked) `
                            -SkipSameVersion ([bool]$chkDeploySkipSame.IsChecked) `
                            -OnlyExisting ([bool]$chkDeployOnlyEx.IsChecked) `
                            -ForceKill ([bool]$chkDeployKill.IsChecked)
    }
}

# =====================================================================
# MANUAL ADD DIALOG
# =====================================================================
function Show-AddManualDialog {
    [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="เพิ่มรายชื่อเครื่องเอง" Height="360" Width="430"
        WindowStartupLocation="CenterOwner" ResizeMode="NoResize" Background="#F8FAFC" FontFamily="Segoe UI, Tahoma">
    <Grid Margin="16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Text="พิมพ์ชื่อเครื่อง หรือ IP Address (บรรทัดละ 1 เครื่อง):" FontWeight="SemiBold" Foreground="#1E293B" Margin="0,0,0,8"/>
        <TextBox Grid.Row="1" x:Name="TxtManualList" AcceptsReturn="True" VerticalScrollBarVisibility="Auto"
                 FontFamily="Consolas" FontSize="13" Padding="8" BorderBrush="#CBD5E1"
                 ToolTip="ตัวอย่าง:&#x0a;VNADMPOS101&#x0a;VNADMPOS102&#x0a;192.168.1.50"/>
        <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
            <Button x:Name="BtnCancel" Content="ยกเลิก" Width="85" Height="32" Margin="0,0,8,0"/>
            <Button x:Name="BtnOk" Content="เพิ่มเข้ารายการ" Width="120" Height="32" Background="#2563EB" Foreground="White" FontWeight="SemiBold" BorderThickness="0"/>
        </StackPanel>
    </Grid>
</Window>
'@
    $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $dlgXaml))
    $dlg.Owner = $window
    $txtList   = $dlg.FindName("TxtManualList")
    $btnOk     = $dlg.FindName("BtnOk")
    $btnCancel = $dlg.FindName("BtnCancel")

    $btnOk.Add_Click({ $dlg.DialogResult = $true; $dlg.Close() })
    $btnCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    if ($dlg.ShowDialog() -eq $true) {
        $lines = $txtList.Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
        $added = 0
        foreach ($line in $lines) {
            $exists = $script:AllItems | Where-Object { $_.ComputerName -eq $line -or $_.IPAddress -eq $line }
            if ($exists) { continue }

            $item = New-Object DeviceCheckItemV2
            $item.IsSelected = $true
            $item.Category = "Manual"
            if ($line -match '^\d{1,3}(\.\d{1,3}){3}$') {
                $item.ComputerName = $line
                $item.IPAddress = $line
            } else {
                $item.ComputerName = $line
                $item.IPAddress = ""
            }
            $item.CheckStatus = "รอตรวจสอบ"
            $item.add_PropertyChanged({
                param($s, $e)
                if ($e.PropertyName -eq "IsSelected") { Update-Stats }
            })
            $script:AllItems.Add($item)
            $added++
        }
        if ($added -gt 0) {
            Refresh-CategoryDropdown -EnsureSelected "Manual"
            Apply-Filter
            $lblStatus.Text = "เพิ่มเครื่องเองจำนวน $added เครื่องเรียบร้อยแล้ว"
        }
    }
}

# =====================================================================
# EXPORT HELPERS
# =====================================================================
function Get-ItemsForExport {
    $visible = @($script:CollectionView)
    $selectedVisible = @($visible | Where-Object { $_.IsSelected })
    if ($selectedVisible.Count -gt 0 -and $selectedVisible.Count -lt $visible.Count) {
        $ans = [System.Windows.MessageBox]::Show(
            "คุณต้องการ Export เฉพาะเครื่องที่ติ๊กเลือก ($($selectedVisible.Count) เครื่อง) หรือ Export ทั้งหมดที่แสดงในตาราง ($($visible.Count) เครื่อง)?`n`n• กด Yes = เฉพาะที่ติ๊กเลือก ($($selectedVisible.Count) เครื่อง)`n• กด No = ทั้งหมดที่แสดงในตาราง ($($visible.Count) เครื่อง)",
            "เลือกขอบเขตการ Export",
            [System.Windows.MessageBoxButton]::YesNoCancel,
            [System.Windows.MessageBoxImage]::Question
        )
        if ($ans -eq [System.Windows.MessageBoxResult]::Cancel) { return $null }
        if ($ans -eq [System.Windows.MessageBoxResult]::Yes) { return $selectedVisible }
        return $visible
    }
    return $visible
}

# =====================================================================
# WIRE EVENTS
# =====================================================================
$btnRefreshCloud.Add_Click({ Start-LoadFromCloud })
$btnAddManual.Add_Click({ Show-AddManualDialog })

$btnCategoryPicker.Add_Click({
    $popupCategories.IsOpen = -not $popupCategories.IsOpen
})
$btnCatClose.Add_Click({
    $popupCategories.IsOpen = $false
})
$btnCatSelectAll.Add_Click({
    $script:SuppressCatEvent = $true
    try {
        foreach ($k in $script:CategoryCheckboxes.Keys) {
            [void]$script:SelectedCategories.Add($k)
            $script:CategoryCheckboxes[$k].IsChecked = $true
        }
    } finally {
        $script:SuppressCatEvent = $false
    }
    Update-CategorySummaryText
    Apply-Filter
})
$btnCatClearAll.Add_Click({
    $script:SuppressCatEvent = $true
    try {
        $script:SelectedCategories.Clear()
        foreach ($k in $script:CategoryCheckboxes.Keys) {
            $script:CategoryCheckboxes[$k].IsChecked = $false
        }
    } finally {
        $script:SuppressCatEvent = $false
    }
    Update-CategorySummaryText
    Apply-Filter
})

$cmbCheckStatus.Add_SelectionChanged({ Apply-Filter })
$txtSearch.Add_TextChanged({ Apply-Filter })

@($chkExePos, $chkExeDms, $chkExeBook, $chkExeReptr, $chkExeLnch) | ForEach-Object {
    $_.Add_Checked({ Update-ColumnVisibility })
    $_.Add_Unchecked({ Update-ColumnVisibility })
}

$chkUseCreds.Add_Checked({ $panelCreds.Visibility = "Visible" })
$chkUseCreds.Add_Unchecked({ $panelCreds.Visibility = "Collapsed" })

$btnSelectAll.Add_Click({
    foreach ($it in @($script:CollectionView)) { $it.IsSelected = $true }
    Update-Stats
})

$btnDeselectAll.Add_Click({
    foreach ($it in @($script:CollectionView)) { $it.IsSelected = $false }
    Update-Stats
})

$btnStartScan.Add_Click({
    $targets = @($script:CollectionView | Where-Object { $_.IsSelected })
    Start-ScanTargets -Targets $targets
})

$btnDeployUpdate.Add_Click({
    $targets = @($script:CollectionView | Where-Object { $_.IsSelected })
    Show-DeployUpdateDialog -Targets $targets
})

$btnStopScan.Add_Click({ Stop-Scan -Completed $false })

$btnExportXlsx.Add_Click({
    $exportList = Get-ItemsForExport
    if ($null -eq $exportList -or $exportList.Count -eq 0) { return }

    $sfd = New-Object System.Windows.Forms.SaveFileDialog
    $sfd.Filter = "Excel Workbook (*.xlsx)|*.xlsx"
    $sfd.FileName = "CENTAMAN_Versions_$((Get-Date).ToString('yyyy-MM-dd_HHmm')).xlsx"
    if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        try {
            Export-ItemsToXlsx -Items $exportList -FilePath $sfd.FileName -TargetFolder $txtFolderPath.Text.Trim()
            $lblStatus.Text = "Export Excel สำเร็จ: $($sfd.FileName) ($($exportList.Count) รายการ)"
            $open = [System.Windows.MessageBox]::Show(
                "บันทึกไฟล์ Excel เรียบร้อยแล้ว!`n$($sfd.FileName)`n`nต้องการเปิดไฟล์นี้ทันทีหรือไม่?",
                "Export Excel สำเร็จ",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Information
            )
            if ($open -eq [System.Windows.MessageBoxResult]::Yes) {
                Start-Process $sfd.FileName
            }
        } catch {
            [System.Windows.MessageBox]::Show("เกิดข้อผิดพลาดในการสร้างไฟล์ Excel:`n$($_.Exception.Message)", "ผิดพลาด", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error) | Out-Null
        }
    }
})

$btnExportCsv.Add_Click({
    $exportList = Get-ItemsForExport
    if ($null -eq $exportList -or $exportList.Count -eq 0) { return }

    $sfd = New-Object System.Windows.Forms.SaveFileDialog
    $sfd.Filter = "CSV UTF-8 (*.csv)|*.csv"
    $sfd.FileName = "CENTAMAN_Versions_$((Get-Date).ToString('yyyy-MM-dd_HHmm')).csv"
    if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        try {
            $rows = $exportList | Select-Object Category, ComputerName, IPAddress, SerialNumber, Location, CheckStatus,
                @{N="CE_Pos.exe";E={$_.VerCePos}},
                @{N="CE_Dms.exe";E={$_.VerCeDms}},
                @{N="CE_Book.exe";E={$_.VerCeBook}},
                @{N="CE_Reptr.exe";E={$_.VerCeReptr}},
                @{N="CE_Lnch.exe";E={$_.VerCeLnch}},
                CheckedAt, Note
            $csvLines = $rows | ConvertTo-Csv -NoTypeInformation
            [System.IO.File]::WriteAllLines($sfd.FileName, $csvLines, (New-Object System.Text.UTF8Encoding($true)))
            $lblStatus.Text = "Export CSV สำเร็จ: $($sfd.FileName)"
            Start-Process $sfd.FileName
        } catch {
            [System.Windows.MessageBox]::Show("เกิดข้อผิดพลาดในการสร้างไฟล์ CSV:`n$($_.Exception.Message)", "ผิดพลาด", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error) | Out-Null
        }
    }
})

# Context Menu Actions
$ctxScanSelectedRow.Add_Click({
    $sel = @($gridDevices.SelectedItems | ForEach-Object { [DeviceCheckItemV2]$_ })
    if ($sel.Count -gt 0) { Start-ScanTargets -Targets $sel }
})

$ctxDeploySelectedRow.Add_Click({
    $sel = @($gridDevices.SelectedItems | ForEach-Object { [DeviceCheckItemV2]$_ })
    if ($sel.Count -gt 0) { Show-DeployUpdateDialog -Targets $sel }
})

$ctxOpenFolder.Add_Click({
    $sel = $gridDevices.SelectedItem
    if ($null -eq $sel) { return }
    $hostTarget = if ($sel.ComputerName) { $sel.ComputerName } else { $sel.IPAddress }
    if (-not $hostTarget) { return }
    $relFolder = $txtFolderPath.Text.Trim().Trim('\')
    $uncFolder = "\\$hostTarget\$relFolder"
    try { Start-Process "explorer.exe" $uncFolder } catch {}
})

$ctxCopyVersion.Add_Click({
    $header = "ComputerName`tCE_Pos.exe`tCE_Dms.exe`tCE_Book.exe`tCE_Reptr.exe`tCE_Lnch.exe`tStatus"
    $lines = @($header) + @($gridDevices.SelectedItems | ForEach-Object {
        "$($_.ComputerName)`t$($_.VerCePos)`t$($_.VerCeDms)`t$($_.VerCeBook)`t$($_.VerCeReptr)`t$($_.VerCeLnch)`t$($_.CheckStatus)"
    })
    if ($lines.Count -gt 1) {
        [System.Windows.Clipboard]::SetText(($lines -join "`r`n"))
        $lblStatus.Text = "คัดลอกข้อมูล $($lines.Count - 1) รายการลงคลิปบอร์ดแล้ว (วางลง Excel ได้ทันที)"
    }
})

$ctxCheckSelected.Add_Click({
    foreach ($it in @($gridDevices.SelectedItems)) { $it.IsSelected = $true }
    Update-Stats
})

$ctxUncheckSelected.Add_Click({
    foreach ($it in @($gridDevices.SelectedItems)) { $it.IsSelected = $false }
    Update-Stats
})

# Cleanup on Window Close
$window.Add_Closing({
    Stop-Scan -Completed $false
    if ($script:CloudTimer) { $script:CloudTimer.Stop() }
    if ($script:CloudPS) { try { $script:CloudPS.Stop(); $script:CloudPS.Dispose() } catch {} }
})

# Auto-load from Cloud when window opens
$window.Add_ContentRendered({
    Start-LoadFromCloud
})

[void]$window.ShowDialog()
