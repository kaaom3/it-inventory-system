<#
.SYNOPSIS
    CE_Pos Version Checker - Standalone LAN Version Scanner & Excel Exporter
.DESCRIPTION
    ดึงรายชื่อเครื่องจากระบบ IT Inventory (Cloud) ให้เลือกเครื่องที่ต้องการ
    สแกนเวอร์ชันไฟล์ D$\CENTAMAN\CE_Pos.exe (FileVersion 4 หลัก) ผ่านวง LAN แบบ Multi-Thread
    และ Export ผลลัพธ์เป็นไฟล์ Excel (.xlsx) แท้ พร้อมหน้าสรุปเวอร์ชัน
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
$script:ServerUrl   = "https://it-inventory-system-ncd9.onrender.com"
$script:ApiKey      = "KAAOM321A"
$script:DefaultPath = "D$\CENTAMAN\CE_Pos.exe"
$script:MaxThreads  = 12

# =====================================================================
# C# MODEL CLASS (INotifyPropertyChanged สำหรับ WPF DataGrid)
# =====================================================================
$csharpModel = @"
using System;
using System.ComponentModel;

public class DeviceCheckItem : INotifyPropertyChanged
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
    private string _fileVersion = "";
    private string _productVersion = "";
    private string _fileModified = "";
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
    public string FileVersion { get { return _fileVersion; } set { _fileVersion = value ?? ""; OnPropertyChanged("FileVersion"); } }
    public string ProductVersion { get { return _productVersion; } set { _productVersion = value ?? ""; OnPropertyChanged("ProductVersion"); } }
    public string FileModified { get { return _fileModified; } set { _fileModified = value ?? ""; OnPropertyChanged("FileModified"); } }
    public string CheckedAt { get { return _checkedAt; } set { _checkedAt = value ?? ""; OnPropertyChanged("CheckedAt"); } }
    public string TargetUsed { get { return _targetUsed; } set { _targetUsed = value ?? ""; OnPropertyChanged("TargetUsed"); } }
    public string Note { get { return _note; } set { _note = value ?? ""; OnPropertyChanged("Note"); } }
}
"@

if (-not ([System.Management.Automation.PSTypeName]'DeviceCheckItem').Type) {
    Add-Type -TypeDefinition $csharpModel -Language CSharp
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
    # ลบ control characters ที่ไม่รองรับใน XML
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
        [string]$TargetRelativePath = "D$\CENTAMAN\CE_Pos.exe"
    )

    if (Test-Path -LiteralPath $FilePath) {
        Remove-Item -LiteralPath $FilePath -Force
    }

    # เตรียมข้อมูล Sheet 1: รายละเอียดเครื่อง
    $headers = @(
        "ลำดับ",
        "หมวดหมู่",
        "ชื่อเครื่อง (ComputerName)",
        "IP Address",
        "Serial Number",
        "Location",
        "สถานะการตรวจสอบ",
        "File Version (CE_Pos)",
        "Product Version",
        "วันที่แก้ไขไฟล์",
        "เวลาที่ตรวจสอบ",
        "หมายเหตุ / พาธไฟล์"
    )
    $colWidths = @(8, 14, 22, 16, 18, 24, 18, 20, 15, 18, 20, 40)

    $sbSheet1 = New-Object System.Text.StringBuilder
    [void]$sbSheet1.Append('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
    [void]$sbSheet1.Append('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
    [void]$sbSheet1.Append('<sheetViews><sheetView tabSelected="1" workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>')
    [void]$sbSheet1.Append('<sheetFormatPr defaultRowHeight="20"/>')

    # Column widths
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

    # Data Rows
    $rowNum = 1
    $versionCounts = @{}
    $statusCounts = @{
        "พบไฟล์" = 0
        "ไม่พบไฟล์" = 0
        "ออฟไลน์" = 0
        "Access Denied" = 0
        "ผิดพลาด" = 0
        "รอตรวจสอบ" = 0
    }

    foreach ($it in $Items) {
        $rowNum++
        $idx = $rowNum - 1

        $st = if ($it.CheckStatus) { $it.CheckStatus } else { "รอตรวจสอบ" }
        if ($statusCounts.ContainsKey($st)) { $statusCounts[$st]++ } else { $statusCounts[$st] = 1 }

        if ($st -eq "พบไฟล์" -and -not [string]::IsNullOrWhiteSpace($it.FileVersion)) {
            $verKey = $it.FileVersion
            if ($versionCounts.ContainsKey($verKey)) { $versionCounts[$verKey]++ } else { $versionCounts[$verKey] = 1 }
        }

        $statusStyle = 5
        if ($st -eq "พบไฟล์") { $statusStyle = 2 }
        elseif ($st -eq "ไม่พบไฟล์") { $statusStyle = 3 }
        elseif ($st -eq "ออฟไลน์" -or $st -eq "Access Denied" -or $st -eq "ผิดพลาด") { $statusStyle = 4 }

        $noteText = $it.Note
        if ($it.TargetUsed -and $st -eq "พบไฟล์") {
            $noteText = if ($noteText) { "$noteText | $($it.TargetUsed)" } else { $it.TargetUsed }
        }

        $vals = @(
            $idx.ToString(),
            $it.Category,
            $it.ComputerName,
            $it.IPAddress,
            $it.SerialNumber,
            $it.Location,
            $st,
            $it.FileVersion,
            $it.ProductVersion,
            $it.FileModified,
            $it.CheckedAt,
            $noteText
        )

        [void]$sbSheet1.Append("<row r=`"$rowNum`" ht=`"20`" customHeight=`"1`">")
        for ($c = 0; $c -lt $vals.Count; $c++) {
            $colLet = Convert-ColIndexToLetter ($c + 1)
            $cellRef = "${colLet}${rowNum}"
            $styleId = 5
            if ($c -eq 0) { $styleId = 8 } # center
            elseif ($c -eq 6) { $styleId = $statusStyle }
            elseif ($c -eq 7 -and -not [string]::IsNullOrWhiteSpace($vals[$c])) { $styleId = 6 } # bold version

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

    # เตรียมข้อมูล Sheet 2: สรุปเวอร์ชัน (Summary)
    $sbSheet2 = New-Object System.Text.StringBuilder
    [void]$sbSheet2.Append('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
    [void]$sbSheet2.Append('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
    [void]$sbSheet2.Append('<sheetFormatPr defaultRowHeight="20"/>')
    [void]$sbSheet2.Append('<cols><col min="1" max="1" width="32" customWidth="1"/><col min="2" max="2" width="18" customWidth="1"/><col min="3" max="3" width="22" customWidth="1"/></cols>')
    [void]$sbSheet2.Append('<sheetData>')

    $r2 = 1
    $nowText = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    [void]$sbSheet2.Append("<row r=`"$r2`" ht=`"26`" customHeight=`"1`"><c r=`"A$r2`" t=`"inlineStr`" s=`"1`"><is><t>$(Escape-XmlText 'รายงานสรุปเวอร์ชัน CE_Pos.exe')</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"1`"><is><t></t></is></c><c r=`"C$r2`" t=`"inlineStr`" s=`"1`"><is><t>$(Escape-XmlText $nowText)</t></is></c></row>")
    $r2++
    [void]$sbSheet2.Append("<row r=`"$r2`"><c r=`"A$r2`" t=`"inlineStr`" s=`"5`"><is><t>$(Escape-XmlText 'พาธไฟล์ที่ตรวจสอบ')</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"5`"><is><t>$(Escape-XmlText $TargetRelativePath)</t></is></c><c r=`"C$r2`" t=`"inlineStr`" s=`"5`"><is><t>$(Escape-XmlText "รวมทั้งหมด $($Items.Count) เครื่อง")</t></is></c></row>")
    $r2 += 2

    # ตารางสรุปแยกตาม File Version
    [void]$sbSheet2.Append("<row r=`"$r2`" ht=`"24`" customHeight=`"1`"><c r=`"A$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'File Version ที่พบ')</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'จำนวน (เครื่อง)')</t></is></c><c r=`"C$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'สัดส่วน (%)')</t></is></c></row>")
    $foundTotal = $statusCounts["พบไฟล์"]
    if ($versionCounts.Count -gt 0) {
        foreach ($kv in ($versionCounts.GetEnumerator() | Sort-Object Value -Descending)) {
            $r2++
            $pct = if ($foundTotal -gt 0) { [math]::Round(($kv.Value / $foundTotal) * 100, 1) } else { 0 }
            [void]$sbSheet2.Append("<row r=`"$r2`"><c r=`"A$r2`" t=`"inlineStr`" s=`"6`"><is><t>$(Escape-XmlText $kv.Key)</t></is></c><c r=`"B$r2`" s=`"8`"><v>$($kv.Value)</v></c><c r=`"C$r2`" t=`"inlineStr`" s=`"8`"><is><t>$pct%</t></is></c></row>")
        }
    } else {
        $r2++
        [void]$sbSheet2.Append("<row r=`"$r2`"><c r=`"A$r2`" t=`"inlineStr`" s=`"5`"><is><t>$(Escape-XmlText 'ยังไม่มีข้อมูลเวอร์ชันที่พบ')</t></is></c><c r=`"B$r2`" s=`"8`"><v>0</v></c><c r=`"C$r2`" t=`"inlineStr`" s=`"8`"><is><t>0%</t></is></c></row>")
    }

    $r2 += 2
    # ตารางสรุปแยกตามสถานะ
    [void]$sbSheet2.Append("<row r=`"$r2`" ht=`"24`" customHeight=`"1`"><c r=`"A$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'สรุปสถานะการตรวจสอบ')</t></is></c><c r=`"B$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'จำนวน (เครื่อง)')</t></is></c><c r=`"C$r2`" t=`"inlineStr`" s=`"7`"><is><t>$(Escape-XmlText 'สัดส่วน (%)')</t></is></c></row>")
    foreach ($stKey in @("พบไฟล์", "ไม่พบไฟล์", "ออฟไลน์", "Access Denied", "ผิดพลาด", "รอตรวจสอบ")) {
        $cnt = $statusCounts[$stKey]
        if ($cnt -eq 0 -and $stKey -in @("ผิดพลาด", "รอตรวจสอบ")) { continue }
        $r2++
        $pct = if ($Items.Count -gt 0) { [math]::Round(($cnt / $Items.Count) * 100, 1) } else { 0 }
        $stStyle = 5
        if ($stKey -eq "พบไฟล์") { $stStyle = 2 }
        elseif ($stKey -eq "ไม่พบไฟล์") { $stStyle = 3 }
        elseif ($stKey -in @("ออฟไลน์", "Access Denied", "ผิดพลาด")) { $stStyle = 4 }
        [void]$sbSheet2.Append("<row r=`"$r2`"><c r=`"A$r2`" t=`"inlineStr`" s=`"$stStyle`"><is><t>$(Escape-XmlText $stKey)</t></is></c><c r=`"B$r2`" s=`"8`"><v>$cnt</v></c><c r=`"C$r2`" t=`"inlineStr`" s=`"8`"><is><t>$pct%</t></is></c></row>")
    }

    [void]$sbSheet2.Append('</sheetData></worksheet>')

    # Styles XML
    $stylesXml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <fonts count="6">
    <font><sz val="11"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF166534"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF92400E"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF991B1B"/><name val="Tahoma"/></font>
    <font><b/><sz val="11"/><color rgb="FF1E3A8A"/><name val="Tahoma"/></font>
  </fonts>
  <fills count="7">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF1E3A8A"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFDCFCE7"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFFEF3C7"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFFEE2E2"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF0F766E"/><bgColor indexed="64"/></patternFill></fill>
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
  <cellXfs count="9">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="2" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="3" fillId="4" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="4" fillId="5" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
    <xf numFmtId="0" fontId="5" fillId="0" borderId="1" xfId="0" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="1" fillId="6" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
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
    <sheet name="CE_Pos_Versions" sheetId="1" r:id="rId1"/>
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
        Title="CE_Pos Version Checker — ตรวจสอบเวอร์ชันโปรแกรมในวง LAN"
        Height="740" Width="1180" MinHeight="600" MinWidth="920"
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
        <Border Grid.Row="0" Background="#0F172A" Padding="18,14">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                    <TextBlock Text="CE_Pos Version Checker (LAN Scanner)" Foreground="#FFFFFF" FontSize="19" FontWeight="Bold"/>
                    <TextBlock Text="ดึงรายชื่อเครื่องจากระบบ IT Inventory • เลือกเครื่องที่ต้องการเช็กเวอร์ชัน (File Version 4 หลัก) • Export เป็น Excel (.xlsx)"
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
        <Border Grid.Row="1" Background="#FFFFFF" Margin="14,12,14,0" Padding="14,12" CornerRadius="10" BorderBrush="#E2E8F0" BorderThickness="1">
            <StackPanel>
                <!-- Filter & Selection Row -->
                <Grid Margin="0,0,0,10">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="150"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="150"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>

                    <TextBlock Grid.Column="0" Text="หมวดหมู่:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,6,0"/>
                    <ComboBox Grid.Column="1" x:Name="CmbCategory" Height="30" VerticalContentAlignment="Center" Margin="0,0,12,0"/>

                    <TextBlock Grid.Column="2" Text="สถานะเช็ก:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,6,0"/>
                    <ComboBox Grid.Column="3" x:Name="CmbCheckStatus" Height="30" VerticalContentAlignment="Center" Margin="0,0,12,0"/>

                    <TextBlock Grid.Column="4" Text="ค้นหา:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,6,0"/>
                    <TextBox Grid.Column="5" x:Name="TxtSearch" Height="30" VerticalContentAlignment="Center" Padding="8,0"
                             BorderBrush="#CBD5E1" Margin="0,0,12,0" ToolTip="ค้นหาตามชื่อเครื่อง, IP, Location, SN หรือเวอร์ชัน"/>

                    <StackPanel Grid.Column="6" Orientation="Horizontal">
                        <Button x:Name="BtnSelectAll" Content="☑ เลือกที่แสดงทั้งหมด" Style="{StaticResource OutlineButton}" Margin="0,0,6,0"/>
                        <Button x:Name="BtnDeselectAll" Content="☐ ยกเลิกทั้งหมด" Style="{StaticResource OutlineButton}"/>
                    </StackPanel>
                </Grid>

                <!-- Path, Credentials & Action Row -->
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="260"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>

                    <TextBlock Grid.Column="0" Text="พาธไฟล์ปลายทาง:" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,6,0"/>
                    <TextBox Grid.Column="1" x:Name="TxtFilePath" Text="D$\CENTAMAN\CE_Pos.exe" Height="32" VerticalContentAlignment="Center"
                             Padding="8,0" FontFamily="Consolas" FontSize="12.5" BorderBrush="#CBD5E1" Margin="0,0,12,0"
                             ToolTip="พาธแบบ Admin Share เช่น D$\CENTAMAN\CE_Pos.exe (ระบบจะเติม \\ชื่อเครื่อง\ ให้อัตโนมัติ)"/>

                    <CheckBox Grid.Column="2" x:Name="ChkUseCreds" Content="ใช้ User/Pass Admin อื่น" VerticalAlignment="Center"
                              Foreground="#475569" FontWeight="SemiBold" Margin="0,0,10,0"/>

                    <StackPanel Grid.Column="3" x:Name="PanelCreds" Orientation="Horizontal" Visibility="Collapsed" VerticalAlignment="Center">
                        <TextBlock Text="User:" VerticalAlignment="Center" Foreground="#475569" Margin="0,0,4,0"/>
                        <TextBox x:Name="TxtCredUser" Width="115" Height="28" VerticalContentAlignment="Center" Padding="6,0" Margin="0,0,8,0" BorderBrush="#CBD5E1"/>
                        <TextBlock Text="Pass:" VerticalAlignment="Center" Foreground="#475569" Margin="0,0,4,0"/>
                        <PasswordBox x:Name="TxtCredPass" Width="115" Height="28" VerticalContentAlignment="Center" Padding="6,0" BorderBrush="#CBD5E1"/>
                    </StackPanel>

                    <StackPanel Grid.Column="4" Orientation="Horizontal">
                        <Button x:Name="BtnStartScan" Content="▶ เริ่มตรวจสอบเวอร์ชัน" Style="{StaticResource ModernButton}"
                                Background="#059669" Foreground="White" Margin="0,0,6,0" Padding="16,8"/>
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
                        <TextBlock x:Name="LblStatFound" Text="พบไฟล์: 0" FontWeight="Bold" Foreground="#166534" FontSize="12"/>
                    </Border>
                    <Border Background="#FEF3C7" CornerRadius="6" Padding="8,4" Margin="0,0,6,0">
                        <TextBlock x:Name="LblStatNotFound" Text="ไม่พบไฟล์: 0" FontWeight="Bold" Foreground="#92400E" FontSize="12"/>
                    </Border>
                    <Border Background="#FEE2E2" CornerRadius="6" Padding="8,4" Margin="0,0,10,0">
                        <TextBlock x:Name="LblStatOffline" Text="ออฟไลน์/ติดสิทธิ์: 0" FontWeight="Bold" Foreground="#991B1B" FontSize="12"/>
                    </Border>
                </StackPanel>
                <TextBlock Grid.Column="1" x:Name="LblVersionSummary" Text="สรุปเวอร์ชันที่พบ: -"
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
                      FontSize="12.5">
                <DataGrid.ColumnHeaderStyle>
                    <Style TargetType="DataGridColumnHeader">
                        <Setter Property="Background" Value="#F8FAFC"/>
                        <Setter Property="Foreground" Value="#1E293B"/>
                        <Setter Property="FontWeight" Value="Bold"/>
                        <Setter Property="Padding" Value="8,4"/>
                        <Setter Property="BorderBrush" Value="#E2E8F0"/>
                        <Setter Property="BorderThickness" Value="0,0,0,1"/>
                    </Style>
                </DataGrid.ColumnHeaderStyle>
                <DataGrid.ContextMenu>
                    <ContextMenu>
                        <MenuItem x:Name="CtxScanSelectedRow" Header="▶ สแกนเฉพาะแถวที่ไฮไลต์นี้"/>
                        <MenuItem x:Name="CtxOpenFolder" Header="📂 เปิดโฟลเดอร์ CENTAMAN ของเครื่องนี้"/>
                        <Separator/>
                        <MenuItem x:Name="CtxCopyVersion" Header="📋 คัดลอกชื่อเครื่องและเวอร์ชัน"/>
                        <MenuItem x:Name="CtxCheckSelected" Header="☑ ติ๊กเลือกแถวที่ไฮไลต์"/>
                        <MenuItem x:Name="CtxUncheckSelected" Header="☐ เอาติ๊กออกแถวที่ไฮไลต์"/>
                    </ContextMenu>
                </DataGrid.ContextMenu>
                <DataGrid.Columns>
                    <DataGridTemplateColumn Header="เลือก" Width="52" CanUserSort="True" SortMemberPath="IsSelected">
                        <DataGridTemplateColumn.CellTemplate>
                            <DataTemplate>
                                <CheckBox IsChecked="{Binding IsSelected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                                          HorizontalAlignment="Center" VerticalAlignment="Center" Cursor="Hand"/>
                            </DataTemplate>
                        </DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                    <DataGridTextColumn Header="หมวดหมู่" Binding="{Binding Category}" Width="88" IsReadOnly="True"/>
                    <DataGridTextColumn Header="ชื่อเครื่อง" Binding="{Binding ComputerName}" Width="150" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontWeight" Value="SemiBold"/>
                                <Setter Property="Foreground" Value="#0F172A"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="Padding" Value="6,0"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="IP Address" Binding="{Binding IPAddress}" Width="115" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontFamily" Value="Consolas"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="Padding" Value="4,0"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="Location" Binding="{Binding Location}" Width="145" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="Padding" Value="4,0"/>
                                <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="Serial Number" Binding="{Binding SerialNumber}" Width="115" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontFamily" Value="Consolas"/>
                                <Setter Property="Foreground" Value="#475569"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="Padding" Value="4,0"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="สถานะเช็ก" Binding="{Binding CheckStatus}" Width="115" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontWeight" Value="Bold"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="HorizontalAlignment" Value="Center"/>
                                <Setter Property="Foreground" Value="#64748B"/>
                                <Style.Triggers>
                                    <Trigger Property="Text" Value="พบไฟล์">
                                        <Setter Property="Foreground" Value="#15803D"/>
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
                                </Style.Triggers>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="File Version" Binding="{Binding FileVersion}" Width="125" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontFamily" Value="Consolas"/>
                                <Setter Property="FontWeight" Value="Bold"/>
                                <Setter Property="FontSize" Value="13"/>
                                <Setter Property="Foreground" Value="#1D4ED8"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="HorizontalAlignment" Value="Center"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="Product Ver." Binding="{Binding ProductVersion}" Width="88" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="FontFamily" Value="Consolas"/>
                                <Setter Property="Foreground" Value="#64748B"/>
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="HorizontalAlignment" Value="Center"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
                    <DataGridTextColumn Header="วันที่แก้ไขไฟล์" Binding="{Binding FileModified}" Width="125" IsReadOnly="True">
                        <DataGridTextColumn.ElementStyle>
                            <Style TargetType="TextBlock">
                                <Setter Property="VerticalAlignment" Value="Center"/>
                                <Setter Property="HorizontalAlignment" Value="Center"/>
                                <Setter Property="Foreground" Value="#475569"/>
                            </Style>
                        </DataGridTextColumn.ElementStyle>
                    </DataGridTextColumn>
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

$btnRefreshCloud = $window.FindName("BtnRefreshCloud")
$btnAddManual    = $window.FindName("BtnAddManual")
$cmbCategory     = $window.FindName("CmbCategory")
$cmbCheckStatus  = $window.FindName("CmbCheckStatus")
$txtSearch       = $window.FindName("TxtSearch")
$btnSelectAll    = $window.FindName("BtnSelectAll")
$btnDeselectAll  = $window.FindName("BtnDeselectAll")
$txtFilePath     = $window.FindName("TxtFilePath")
$chkUseCreds     = $window.FindName("ChkUseCreds")
$panelCreds      = $window.FindName("PanelCreds")
$txtCredUser     = $window.FindName("TxtCredUser")
$txtCredPass     = $window.FindName("TxtCredPass")
$btnStartScan    = $window.FindName("BtnStartScan")
$btnStopScan     = $window.FindName("BtnStopScan")
$btnExportXlsx   = $window.FindName("BtnExportXlsx")
$btnExportCsv    = $window.FindName("BtnExportCsv")
$lblStatTotal    = $window.FindName("LblStatTotal")
$lblStatSelected = $window.FindName("LblStatSelected")
$lblStatFound    = $window.FindName("LblStatFound")
$lblStatNotFound = $window.FindName("LblStatNotFound")
$lblStatOffline  = $window.FindName("LblStatOffline")
$lblVersionSum   = $window.FindName("LblVersionSummary")
$gridDevices     = $window.FindName("GridDevices")
$lblStatus       = $window.FindName("LblStatus")
$progBar         = $window.FindName("ProgBar")

$ctxScanSelectedRow = $window.FindName("CtxScanSelectedRow")
$ctxOpenFolder      = $window.FindName("CtxOpenFolder")
$ctxCopyVersion     = $window.FindName("CtxCopyVersion")
$ctxCheckSelected   = $window.FindName("CtxCheckSelected")
$ctxUncheckSelected = $window.FindName("CtxUncheckSelected")

# Data collection & view
$script:AllItems = New-Object 'System.Collections.ObjectModel.ObservableCollection[DeviceCheckItem]'
$gridDevices.ItemsSource = $script:AllItems
$script:CollectionView = [System.Windows.Data.CollectionViewSource]::GetDefaultView($script:AllItems)

# Initialize dropdowns
@("ทั้งหมด", "พบไฟล์", "ไม่พบไฟล์", "ออฟไลน์", "Access Denied", "รอตรวจสอบ") | ForEach-Object { [void]$cmbCheckStatus.Items.Add($_) }
$cmbCheckStatus.SelectedIndex = 0
[void]$cmbCategory.Items.Add("ทั้งหมด")
$cmbCategory.SelectedIndex = 0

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
function Update-Stats {
    $total = $script:AllItems.Count
    $selected = 0
    $found = 0
    $notFound = 0
    $offline = 0
    $verMap = @{}

    foreach ($it in $script:AllItems) {
        if ($it.IsSelected) { $selected++ }
        switch ($it.CheckStatus) {
            "พบไฟล์" {
                $found++
                if ($it.FileVersion) {
                    if ($verMap.ContainsKey($it.FileVersion)) { $verMap[$it.FileVersion]++ } else { $verMap[$it.FileVersion] = 1 }
                }
            }
            "ไม่พบไฟล์" { $notFound++ }
            "ออฟไลน์" { $offline++ }
            "Access Denied" { $offline++ }
            "ผิดพลาด" { $offline++ }
        }
    }

    $lblStatTotal.Text    = "ทั้งหมด: $total"
    $lblStatSelected.Text = "ที่เลือก: $selected"
    $lblStatFound.Text    = "พบไฟล์: $found"
    $lblStatNotFound.Text = "ไม่พบไฟล์: $notFound"
    $lblStatOffline.Text  = "ออฟไลน์/ติดสิทธิ์: $offline"

    if ($verMap.Count -gt 0) {
        $parts = $verMap.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "$($_.Key) ($($_.Value) เครื่อง)" }
        $lblVersionSum.Text = "สรุปเวอร์ชันที่พบ: " + ($parts -join "  |  ")
    } else {
        $lblVersionSum.Text = "สรุปเวอร์ชันที่พบ: -"
    }
}

$script:CollectionView.Filter = [Predicate[object]]{
    param($obj)
    $item = [DeviceCheckItem]$obj
    $cat = [string]$cmbCategory.SelectedItem
    if ($cat -and $cat -ne "ทั้งหมด" -and $item.Category -ne $cat) { return $false }

    $stFilter = [string]$cmbCheckStatus.SelectedItem
    if ($stFilter -and $stFilter -ne "ทั้งหมด" -and $item.CheckStatus -ne $stFilter) { return $false }

    $q = $txtSearch.Text
    if (-not [string]::IsNullOrWhiteSpace($q)) {
        $qLow = $q.Trim().ToLower()
        $match = ($item.ComputerName.ToLower().Contains($qLow)) -or
                 ($item.IPAddress.ToLower().Contains($qLow)) -or
                 ($item.Location.ToLower().Contains($qLow)) -or
                 ($item.SerialNumber.ToLower().Contains($qLow)) -or
                 ($item.FileVersion.ToLower().Contains($qLow)) -or
                 ($item.Category.ToLower().Contains($qLow))
        if (-not $match) { return $false }
    }
    return $true
}

function Apply-Filter {
    $script:CollectionView.Refresh()
    Update-Stats
}

function Refresh-CategoryDropdown {
    $prev = [string]$cmbCategory.SelectedItem
    $cats = @("ทั้งหมด")
    $unique = $script:AllItems | Select-Object -ExpandProperty Category -Unique | Sort-Object
    # จัดให้ POS ขึ้นก่อนเสมอถ้ามี
    if ($unique -contains "POS") { $cats += "POS" }
    foreach ($u in $unique) {
        if ($u -and $u -ne "POS") { $cats += $u }
    }

    $cmbCategory.Items.Clear()
    foreach ($c in $cats) { [void]$cmbCategory.Items.Add($c) }

    if ($prev -and $cats -contains $prev) {
        $cmbCategory.SelectedItem = $prev
    } elseif ($cats -contains "POS") {
        $cmbCategory.SelectedItem = "POS"
    } else {
        $cmbCategory.SelectedIndex = 0
    }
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
                $item = New-Object DeviceCheckItem
                $item.IsSelected   = $true
                $item.Category     = if ($d.collection) { [string]$d.collection } else { "Unknown" }
                $item.ComputerName = if ($d.ComputerName) { [string]$d.ComputerName } elseif ($d.Name) { [string]$d.Name } else { "" }
                $item.IPAddress    = if ($d.IPAddress -and $d.IPAddress -ne "N/A") { [string]$d.IPAddress } else { "" }
                $item.SerialNumber = if ($d.SerialNumber) { [string]$d.SerialNumber } else { "" }
                $item.Location     = if ($d.Location) { [string]$d.Location } else { "" }
                $item.UserName     = if ($d.UserName) { [string]$d.UserName } else { "" }
                $item.DeviceStatus = if ($d.Status) { [string]$d.Status } else { "" }
                $item.CheckStatus  = "รอตรวจสอบ"

                # Subscribe to IsSelected changes for live counter
                $item.add_PropertyChanged({
                    param($s, $e)
                    if ($e.PropertyName -eq "IsSelected") { Update-Stats }
                })
                $script:AllItems.Add($item)
            }
            Refresh-CategoryDropdown
            Apply-Filter
            $srcNote = if ($payload.Source -eq "computers") { "จาก /api/relay/computers" } else { "จาก /api/relay/devices (สำรอง)" }
            $lblStatus.Text = "โหลดรายชื่อจากระบบสำเร็จ ($($script:AllItems.Count) เครื่อง $srcNote) — เลือกเครื่องที่ต้องการแล้วกด 'เริ่มตรวจสอบเวอร์ชัน'"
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
            # Fallback ไปยัง /api/relay/devices กรณี Server ยังไม่ได้อัปเดต endpoint ใหม่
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
# PARALLEL LAN SCANNER ENGINE (RunspacePool + DispatcherTimer)
# =====================================================================
$script:ScanWorkerBlock = {
    param($ComputerName, $IPAddress, $RelativePath, $UseCreds, $CredUser, $CredPass)

    $checkedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $relClean = $RelativePath.Trim().TrimStart('\')
    $shareRoot = ($relClean -split '\\')[0]

    # เตรียมรายชื่อ Target ที่จะลองติดต่อ (ลองชื่อเครื่องก่อน แล้วค่อย fallback เป็น IP)
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($ComputerName) -and $ComputerName -ne "N/A") {
        $candidates.Add($ComputerName.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($IPAddress) -and $IPAddress -ne "N/A" -and -not $candidates.Contains($IPAddress.Trim())) {
        $candidates.Add($IPAddress.Trim())
    }

    if ($candidates.Count -eq 0) {
        return [PSCustomObject]@{
            CheckStatus = "ผิดพลาด"; FileVersion = ""; ProductVersion = ""; FileModified = ""; CheckedAt = $checkedAt; TargetUsed = ""; Note = "ไม่มีทั้งชื่อเครื่องและ IP"
        }
    }

    # 1. ทดสอบ Ping หรือ TCP Port 445 (เผื่อเครื่องปลายทางบล็อก ICMP)
    $resolvedHost = $null
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        foreach ($cand in $candidates) {
            $online = $false
            try {
                $reply = $ping.Send($cand, 1000)
                if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                    $online = $true
                }
            } catch {}

            if (-not $online) {
                # ลองทดสอบ TCP 445 (SMB)
                $tcp = New-Object System.Net.Sockets.TcpClient
                try {
                    $ar = $tcp.BeginConnect($cand, 445, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(800, $false) -and $tcp.Connected) {
                        $online = $true
                    }
                } catch {} finally {
                    $tcp.Close()
                }
            }

            if ($online) {
                $resolvedHost = $cand
                break
            }
        }
    } finally {
        $ping.Dispose()
    }

    if (-not $resolvedHost) {
        return [PSCustomObject]@{
            CheckStatus = "ออฟไลน์"; FileVersion = ""; ProductVersion = ""; FileModified = ""; CheckedAt = $checkedAt; TargetUsed = ""; Note = "ไม่สามารถ Ping หรือเชื่อมต่อพอร์ต 445 ได้"
        }
    }

    # 2. กรณีระบุ Credential เพิ่มเติม ให้เชื่อมต่อ IPC$ ก่อน
    $didNetUse = $false
    if ($UseCreds -and -not [string]::IsNullOrWhiteSpace($CredUser)) {
        try {
            $null = & net use "\\$resolvedHost\IPC$" $CredPass "/user:$CredUser" 2>&1
            if ($LASTEXITCODE -eq 0) { $didNetUse = $true }
        } catch {}
    }

    # 3. ตรวจสอบไฟล์และดึง FileVersion 4 หลัก
    $uncPath = "\\$resolvedHost\$relClean"
    try {
        $fi = Get-Item -LiteralPath $uncPath -ErrorAction Stop
        $v = $fi.VersionInfo
        $fileVer = "$($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart).$($v.FilePrivatePart)"
        if ($fileVer -eq "0.0.0.0" -and -not [string]::IsNullOrWhiteSpace($v.FileVersion)) {
            $fileVer = $v.FileVersion.Trim()
        }
        $prodVer = if ($v.ProductVersion) { $v.ProductVersion.Trim() } else { "" }
        $modDate = $fi.LastWriteTime.ToString("yyyy-MM-dd HH:mm")
        $sizeMB  = [math]::Round($fi.Length / 1MB, 2)

        return [PSCustomObject]@{
            CheckStatus    = "พบไฟล์"
            FileVersion    = $fileVer
            ProductVersion = $prodVer
            FileModified   = $modDate
            CheckedAt      = $checkedAt
            TargetUsed     = $uncPath
            Note           = "$sizeMB MB"
        }
    } catch {
        $errMsg = $_.Exception.Message
        $isAccessDenied = ($_.Exception -is [System.UnauthorizedAccessException]) -or
                          ($errMsg -match "Access is denied|denied|logon|password|สิทธิ์|ปฏิเสธ")

        if (-not $isAccessDenied) {
            # เช็กซ้ำที่ระดับ Share Root (เช่น \\host\D$) เพื่อแยกให้ออกระหว่าง "ติดสิทธิ์" กับ "ไม่พบไฟล์จริง"
            try {
                $null = Get-Item -LiteralPath "\\$resolvedHost\$shareRoot" -ErrorAction Stop
                # เข้าถึง D$ ได้ แสดงว่าไม่พบไฟล์จริงๆ
                return [PSCustomObject]@{
                    CheckStatus    = "ไม่พบไฟล์"
                    FileVersion    = ""
                    ProductVersion = ""
                    FileModified   = ""
                    CheckedAt      = $checkedAt
                    TargetUsed     = $uncPath
                    Note           = "เครื่องออนไลน์ แต่ไม่พบไฟล์ตามพาธ $relClean"
                }
            } catch {
                $rootErr = $_.Exception.Message
                if (($_.Exception -is [System.UnauthorizedAccessException]) -or ($rootErr -match "Access is denied|denied|logon|password|สิทธิ์|ปฏิเสธ")) {
                    $isAccessDenied = $true
                    $errMsg = $rootErr
                } else {
                    return [PSCustomObject]@{
                        CheckStatus    = "ไม่พบไฟล์"
                        FileVersion    = ""
                        ProductVersion = ""
                        FileModified   = ""
                        CheckedAt      = $checkedAt
                        TargetUsed     = $uncPath
                        Note           = $rootErr
                    }
                }
            }
        }

        if ($isAccessDenied) {
            return [PSCustomObject]@{
                CheckStatus    = "Access Denied"
                FileVersion    = ""
                ProductVersion = ""
                FileModified   = ""
                CheckedAt      = $checkedAt
                TargetUsed     = $uncPath
                Note           = "ไม่มีสิทธิ์เข้าถึง Share ($errMsg)"
            }
        }

        return [PSCustomObject]@{
            CheckStatus    = "ผิดพลาด"
            FileVersion    = ""
            ProductVersion = ""
            FileModified   = ""
            CheckedAt      = $checkedAt
            TargetUsed     = $uncPath
            Note           = $errMsg
        }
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
                    $job.Item.CheckStatus    = $out.CheckStatus
                    $job.Item.FileVersion    = $out.FileVersion
                    $job.Item.ProductVersion = $out.ProductVersion
                    $job.Item.FileModified   = $out.FileModified
                    $job.Item.CheckedAt      = $out.CheckedAt
                    $job.Item.TargetUsed     = $out.TargetUsed
                    $job.Item.Note           = $out.Note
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
        $lblStatus.Text = "กำลังตรวจสอบเวอร์ชัน... ($($script:DoneScanCount) / $($script:TotalScanCount) เครื่อง)"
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
            if ($job.Item.CheckStatus -eq "กำลังสแกน...") {
                $job.Item.CheckStatus = "รอตรวจสอบ"
                $job.Item.Note = "ยกเลิกการสแกน"
            }
        }
        $script:ActiveJobs = @()
    }

    if ($script:RunspacePool) {
        try { $script:RunspacePool.Close(); $script:RunspacePool.Dispose() } catch {}
        $script:RunspacePool = $null
    }

    $btnStartScan.IsEnabled    = $true
    $btnRefreshCloud.IsEnabled = $true
    $btnStopScan.IsEnabled     = $false
    $progBar.Value             = if ($Completed) { 100 } else { 0 }

    Update-Stats
    $script:CollectionView.Refresh()

    if ($Completed) {
        $lblStatus.Text = "ตรวจสอบเสร็จสิ้นทั้งหมด $($script:TotalScanCount) เครื่อง — สามารถกด 'Export Excel (.xlsx)' ได้ทันที"
    } else {
        $lblStatus.Text = "หยุดการสแกนแล้ว (ตรวจสอบไปแล้ว $($script:DoneScanCount) / $($script:TotalScanCount) เครื่อง)"
    }
}

function Start-ScanTargets {
    param([array]$Targets)

    if ($script:IsScanning) { return }
    if ($null -eq $Targets -or $Targets.Count -eq 0) {
        [System.Windows.MessageBox]::Show("กรุณาติ๊กเลือกอย่างน้อย 1 เครื่องก่อนเริ่มตรวจสอบครับ", "ยังไม่ได้เลือกเครื่อง", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information) | Out-Null
        return
    }

    $relPath = $txtFilePath.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($relPath)) {
        [System.Windows.MessageBox]::Show("กรุณาระบุพาธไฟล์ปลายทาง เช่น D$\CENTAMAN\CE_Pos.exe", "ข้อมูลไม่ครบ", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) | Out-Null
        return
    }

    $useCreds = [bool]$chkUseCreds.IsChecked
    $credUser = $txtCredUser.Text.Trim()
    $credPass = $txtCredPass.Password

    $script:IsScanning      = $true
    $script:TotalScanCount  = $Targets.Count
    $script:DoneScanCount   = 0
    $btnStartScan.IsEnabled = $false
    $btnRefreshCloud.IsEnabled = $false
    $btnStopScan.IsEnabled  = $true
    $progBar.IsIndeterminate = $false
    $progBar.Value          = 0
    $lblStatus.Text         = "กำลังเริ่มตรวจสอบ $($Targets.Count) เครื่องพร้อมกัน ($($script:MaxThreads) เธรด)..."

    $script:RunspacePool = [runspacefactory]::CreateRunspacePool(1, $script:MaxThreads)
    $script:RunspacePool.Open()

    $jobs = New-Object System.Collections.Generic.List[object]
    foreach ($item in $Targets) {
        $item.CheckStatus    = "กำลังสแกน..."
        $item.FileVersion    = ""
        $item.ProductVersion = ""
        $item.FileModified   = ""
        $item.Note           = ""

        $ps = [powershell]::Create()
        $ps.RunspacePool = $script:RunspacePool
        [void]$ps.AddScript($script:ScanWorkerBlock)
        [void]$ps.AddArgument($item.ComputerName)
        [void]$ps.AddArgument($item.IPAddress)
        [void]$ps.AddArgument($relPath)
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
    $txtList = $dlg.FindName("TxtManualList")
    $btnOk   = $dlg.FindName("BtnOk")
    $btnCancel = $dlg.FindName("BtnCancel")

    $btnOk.Add_Click({ $dlg.DialogResult = $true; $dlg.Close() })
    $btnCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    if ($dlg.ShowDialog() -eq $true) {
        $lines = $txtList.Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
        $added = 0
        foreach ($line in $lines) {
            $exists = $script:AllItems | Where-Object { $_.ComputerName -eq $line -or $_.IPAddress -eq $line }
            if ($exists) { continue }

            $item = New-Object DeviceCheckItem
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
            Refresh-CategoryDropdown
            $cmbCategory.SelectedItem = "ทั้งหมด"
            Apply-Filter
            $lblStatus.Text = "เพิ่มเครื่องเองจำนวน $added เครื่องเรียบร้อยแล้ว"
        }
    }
}

# =====================================================================
# EXPORT HELPERS
# =====================================================================
function Get-ItemsForExport {
    # ดึงรายการที่แสดงอยู่ตามตัวกรอง หรือเลือกเฉพาะที่ติ๊ก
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

$cmbCategory.Add_SelectionChanged({ Apply-Filter })
$cmbCheckStatus.Add_SelectionChanged({ Apply-Filter })
$txtSearch.Add_TextChanged({ Apply-Filter })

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

$btnStopScan.Add_Click({ Stop-Scan -Completed $false })

$btnExportXlsx.Add_Click({
    $exportList = Get-ItemsForExport
    if ($null -eq $exportList -or $exportList.Count -eq 0) { return }

    $sfd = New-Object System.Windows.Forms.SaveFileDialog
    $sfd.Filter = "Excel Workbook (*.xlsx)|*.xlsx"
    $sfd.FileName = "CE_Pos_Versions_$((Get-Date).ToString('yyyy-MM-dd_HHmm')).xlsx"
    if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        try {
            Export-ItemsToXlsx -Items $exportList -FilePath $sfd.FileName -TargetRelativePath $txtFilePath.Text.Trim()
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
    $sfd.FileName = "CE_Pos_Versions_$((Get-Date).ToString('yyyy-MM-dd_HHmm')).csv"
    if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        try {
            $rows = $exportList | Select-Object Category, ComputerName, IPAddress, SerialNumber, Location, CheckStatus, FileVersion, ProductVersion, FileModified, CheckedAt, Note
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
    $sel = @($gridDevices.SelectedItems | ForEach-Object { [DeviceCheckItem]$_ })
    if ($sel.Count -gt 0) { Start-ScanTargets -Targets $sel }
})

$ctxOpenFolder.Add_Click({
    $sel = $gridDevices.SelectedItem
    if ($null -eq $sel) { return }
    $hostTarget = if ($sel.ComputerName) { $sel.ComputerName } else { $sel.IPAddress }
    if (-not $hostTarget) { return }
    $relFolder = Split-Path ($txtFilePath.Text.Trim().TrimStart('\')) -Parent
    $uncFolder = "\\$hostTarget\$relFolder"
    try { Start-Process "explorer.exe" $uncFolder } catch {}
})

$ctxCopyVersion.Add_Click({
    $sel = @($gridDevices.SelectedItems | ForEach-Object { "$($_.ComputerName)`t$($_.FileVersion)`t$($_.CheckStatus)" })
    if ($sel.Count -gt 0) {
        [System.Windows.Clipboard]::SetText(($sel -join "`r`n"))
        $lblStatus.Text = "คัดลอกข้อมูล $($sel.Count) รายการลงคลิปบอร์ดแล้ว"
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
