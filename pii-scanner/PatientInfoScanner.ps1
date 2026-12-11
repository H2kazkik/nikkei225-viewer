# 要配慮情報（患者情報など）検出ツール  -  読み取り専用
# ・ファイルの移動/削除/変更は一切行いません（CSV保存のみ、保存先は自分で選択）
# ・検出した「値」そのものは画面にもCSVにも出しません（項目名と件数のみ）
# ・通信は一切行いません
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------- 設定 ----------------
$MaxBytes   = 5MB          # 1ファイルから読む最大量
$TextExt    = 'txt','csv','tsv','log','json','xml','md','sql','ini','html','htm','rtf','py','r','ipynb','ps1','bat','cfg','conf','env','yaml','yml'
$ZipOffExt  = 'xlsx','xlsm','docx','pptx'
$OldOffExt  = 'xls','doc','ppt'
$RiskyExt   = @{ 'dcm'='医用画像(DICOM)'; 'pst'='メールデータ'; 'ost'='メールデータ'; 'accdb'='DB'; 'mdb'='DB'; 'sqlite'='DB'; 'db'='DB'; 'bak'='バックアップ'; 'sql'='DB'; 'kdbx'='パスワード管理'; 'pem'='秘密鍵/証明書'; 'key'='秘密鍵'; 'pfx'='証明書'; 'zip'='圧縮(中身未検査)'; '7z'='圧縮(中身未検査)'; 'rar'='圧縮(中身未検査)'; 'pdf'='PDF(本文未検査)'; 'mp3'='音声'; 'm4a'='音声'; 'wav'='音声'; 'mp4'='動画'; 'mov'='動画'; 'jpg'='画像'; 'jpeg'='画像'; 'png'='画像' }
$NameWords  = '患者','カルテ','診察券','診療','症例','紹介状','同意書','検査結果','入院','退院','サマリ','処方','レセプト','病棟','手術','マイナンバー','個人番号','保険証','名簿','個人情報','patient','karte','chart','mrn','dicom','password','パスワード','passwd','credential'
$SkipDirs   = '\windows\','\program files\','\program files (x86)\','\programdata\microsoft\','\appdata\local\microsoft\','\appdata\local\packages\','\appdata\local\temp\','\node_modules\','\.git\','\$recycle.bin\','\system volume information\'
$CloudWords = 'onedrive','google drive','googledrive','dropbox','icloud','box sync','マイドライブ'

$Patterns = [ordered]@{
  '氏名項目'      = @{ rx='氏名|患者名|フリガナ|ふりがな|お名前|被保険者名|patient\s*name'; w=3; min=1 }
  '生年月日項目'  = @{ rx='生年月日|誕生日|date\s*of\s*birth|\bDOB\b|(昭和|平成|令和)\s*\d{1,2}\s*年\s*\d{1,2}\s*月|\b[SHR]\d{1,2}[./]\d{1,2}[./]\d{1,2}\b'; w=3; min=1 }
  '患者/診療語'   = @{ rx='患者|カルテ|診察券|病名|診断|処方|入院|外来|主治医|既往|検査結果|紹介状|症例|病棟|\bMRN\b|\bID\b'; w=2; min=3 }
  '保険/番号'     = @{ rx='保険者番号|被保険者|保険証|記号番号|マイナンバー|個人番号'; w=3; min=1 }
  '住所'          = @{ rx='〒?\s?\d{3}-\d{4}|(都|道|府|県).{1,20}(市|区|町|村).{0,20}\d'; w=2; min=2 }
  '電話番号'      = @{ rx='(?<![\d-])0\d{1,4}-\d{1,4}-\d{4}(?![\d-])'; w=1; min=1 }
  'メールアドレス'= @{ rx='[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'; w=1; min=1 }
  '認証情報'      = @{ rx='password\s*[:=]|パスワード\s*[:：=]|api[_-]?key|secret\s*[:=]|BEGIN (RSA |OPENSSH |EC )?PRIVATE KEY'; w=3; min=1 }
}
foreach ($k in @($Patterns.Keys)) {
  $Patterns[$k].re = New-Object System.Text.RegularExpressions.Regex($Patterns[$k].rx, 'IgnoreCase,Compiled')
}

# ---------------- 検査関数 ----------------
function Read-Head([string]$path) {
  $fs = New-Object System.IO.FileStream($path,'Open','Read','ReadWrite')
  try {
    $n = [int][Math]::Min($fs.Length,$MaxBytes)
    $buf = New-Object byte[] $n
    $r = 0; while ($r -lt $n) { $k = $fs.Read($buf,$r,$n-$r); if ($k -le 0) { break }; $r += $k }
    return ,$buf
  } finally { $fs.Dispose() }
}
function Decode-Bytes([byte[]]$b) {
  if ($b.Length -ge 2 -and $b[0] -eq 0xFF -and $b[1] -eq 0xFE) { return [System.Text.Encoding]::Unicode.GetString($b) }
  try { return (New-Object System.Text.UTF8Encoding($false,$true)).GetString($b) }
  catch { return [System.Text.Encoding]::GetEncoding(932).GetString($b) }
}
function Get-ZipOfficeText([string]$path) {
  $sb = New-Object System.Text.StringBuilder
  $fs = New-Object System.IO.FileStream($path,'Open','Read','ReadWrite')
  try {
    $zip = New-Object System.IO.Compression.ZipArchive($fs,[System.IO.Compression.ZipArchiveMode]::Read)
    foreach ($e in $zip.Entries) {
      if ($e.FullName -match '^(xl/sharedStrings\.xml|xl/worksheets/.+\.xml|word/document\.xml|ppt/slides/.+\.xml|ppt/notesSlides/.+\.xml)$') {
        $sr = New-Object System.IO.StreamReader($e.Open(),[System.Text.Encoding]::UTF8)
        try { $t = $sr.ReadToEnd() } finally { $sr.Dispose() }
        [void]$sb.Append(([regex]::Replace($t,'<[^>]+>',' ')))
        [void]$sb.Append("`n")
        if ($sb.Length -gt 5000000) { break }
      }
    }
    $zip.Dispose()
  } finally { $fs.Dispose() }
  return $sb.ToString()
}
function Analyze-Text([string]$text) {
  $score = 0; $hits = @()
  foreach ($k in $Patterns.Keys) {
    $p = $Patterns[$k]
    $c = $p.re.Matches($text).Count
    if ($c -ge $p.min) { $score += $p.w; $hits += ("{0}x{1}" -f $k,$c) }
  }
  return @{ score=$score; hits=$hits }
}
function Inspect-File([string]$path,[bool]$deep) {
  $fi = New-Object System.IO.FileInfo($path)
  $ext = $fi.Extension.TrimStart('.').ToLower()
  $score = 0; $reasons = New-Object System.Collections.ArrayList; $checked = '名前のみ'
  $lower = $fi.Name.ToLower()
  foreach ($w in $NameWords) { if ($lower.Contains($w.ToLower())) { $score += 2; [void]$reasons.Add("ファイル名に「$w」"); break } }
  $full = $fi.FullName.ToLower()
  foreach ($w in $CloudWords) { if ($full.Contains($w)) { [void]$reasons.Add('クラウド同期フォルダ内'); break } }
  if ($RiskyExt.ContainsKey($ext)) {
    $add = 1; if ($ext -in 'dcm','pst','ost','kdbx','pem','key','pfx') { $add = 4 }
    if ($ext -eq 'dcm') { $add = 6 }
    if ($ext -in 'jpg','jpeg','png','mp3','m4a','wav','mp4','mov','pdf','zip','7z','rar' -and $score -eq 0) { $add = 0 }
    $score += $add
    if ($add -gt 0 -or $score -gt 0) { [void]$reasons.Add("種類:" + $RiskyExt[$ext]) }
  }
  $attr = [int]$fi.Attributes
  $cloudOnly = (($attr -band 0x400000) -ne 0) -or (($attr -band 0x40000) -ne 0) -or (($attr -band 0x1000) -ne 0)
  if ($cloudOnly) { $checked = 'クラウド上のみ(未検査)' }
  elseif ($deep -and $fi.Length -gt 0) {
    $text = $null
    try {
      if ($TextExt -contains $ext) { $text = Decode-Bytes (Read-Head $path); $checked = '内容検査' }
      elseif ($ZipOffExt -contains $ext) { $text = Get-ZipOfficeText $path; $checked = '内容検査' }
      elseif ($OldOffExt -contains $ext) {
        $b = Read-Head $path
        $text = [System.Text.Encoding]::GetEncoding(932).GetString($b) + "`n" + [System.Text.Encoding]::Unicode.GetString($b)
        $checked = '簡易検査'
      }
    } catch { $checked = '読取不可' }
    if ($text) {
      $a = Analyze-Text $text
      $score += $a.score
      foreach ($h in $a.hits) { [void]$reasons.Add($h) }
    }
  }
  if ($score -le 0) { return $null }
  $lv = if ($score -ge 6) { '高' } elseif ($score -ge 3) { '中' } else { '低' }
  return [pscustomobject]@{ Level=$lv; Score=$score; Name=$fi.Name; Dir=$fi.DirectoryName; Modified=$fi.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); SizeKB=[int]($fi.Length/1KB); Reasons=($reasons -join ' / '); Checked=$checked }
}

# ---------------- GUI ----------------
$form = New-Object System.Windows.Forms.Form
$form.Text = '患者情報など 要配慮ファイル検出ツール（読み取り専用）'
$form.Size = New-Object System.Drawing.Size(1100,720)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Meiryo UI',9)

$lbl = New-Object System.Windows.Forms.Label
$lbl.Text = '① 調べるフォルダ（フォルダツリーから選択）'
$lbl.Location = '10,10'; $lbl.AutoSize = $true
$form.Controls.Add($lbl)

$list = New-Object System.Windows.Forms.ListBox
$list.Location = '10,32'; $list.Size = '760,90'; $list.HorizontalScrollbar = $true
$form.Controls.Add($list)

function New-Btn($text,$x,$y,$w,$h) {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = $text; $b.Location = New-Object System.Drawing.Point($x,$y); $b.Size = New-Object System.Drawing.Size($w,$h)
  $form.Controls.Add($b); return $b
}
$btnAdd  = New-Btn 'フォルダを追加…' 780 32 150 28
$btnUser = New-Btn 'ユーザーフォルダ一式' 940 32 140 28
$btnDel  = New-Btn '選択を外す' 780 64 150 28
$btnClr  = New-Btn 'すべて外す' 940 64 140 28

$chkDeep = New-Object System.Windows.Forms.CheckBox
$chkDeep.Text = 'ファイルの中身も検査する（遅いが精度が高い）'; $chkDeep.Checked = $true
$chkDeep.Location = '10,128'; $chkDeep.AutoSize = $true
$form.Controls.Add($chkDeep)

$btnScan = New-Btn '② 検査開始' 10 154 150 34
$btnStop = New-Btn '中止' 170 154 80 34; $btnStop.Enabled = $false
$btnCsv  = New-Btn '③ 結果をCSV保存…' 260 154 160 34
$btnOpen = New-Btn '選択行の場所を開く' 430 154 160 34

$status = New-Object System.Windows.Forms.Label
$status.Location = '600,162'; $status.Size = '480,22'; $status.Text = '待機中'
$form.Controls.Add($status)

$table = New-Object System.Data.DataTable
foreach ($c in '危険度','スコア','ファイル名','フォルダ','更新日時','サイズKB','検出理由(値は表示しません)','検査') { [void]$table.Columns.Add($c) }
$table.Columns['スコア'].DataType = [int]
$table.Columns['サイズKB'].DataType = [int]
$grid = New-Object System.Windows.Forms.DataGridView
$grid.Location = '10,198'; $grid.Size = '1065,470'
$grid.Anchor = 'Top,Bottom,Left,Right'
$grid.ReadOnly = $true; $grid.AllowUserToAddRows = $false; $grid.SelectionMode = 'FullRowSelect'
$grid.AutoSizeColumnsMode = 'None'; $grid.RowHeadersVisible = $false
$grid.DataSource = $table
$form.Controls.Add($grid)
$widths = 60,55,220,300,120,70,380,110
for ($i=0;$i -lt $widths.Count;$i++) { $grid.Columns[$i].Width = $widths[$i] }

$grid.Add_CellFormatting({
  param($s,$e)
  if ($e.RowIndex -ge 0) {
    $v = $s.Rows[$e.RowIndex].Cells[0].Value
    $col = switch ($v) { '高' { [System.Drawing.Color]::FromArgb(255,205,205) } '中' { [System.Drawing.Color]::FromArgb(255,235,190) } default { [System.Drawing.Color]::White } }
    $e.CellStyle.BackColor = $col
  }
})

$script:cancel = $false
function Add-Dir([string]$p) { if ($p -and -not $list.Items.Contains($p)) { [void]$list.Items.Add($p) } }

$btnAdd.Add_Click({
  $d = New-Object System.Windows.Forms.FolderBrowserDialog
  $d.Description = '調べたいフォルダを選んでください（その配下すべてを検査します）'
  $d.RootFolder = 'MyComputer'; $d.ShowNewFolderButton = $false
  if ($d.ShowDialog() -eq 'OK') { Add-Dir $d.SelectedPath }
})
$btnUser.Add_Click({
  foreach ($sp in 'Desktop','MyDocuments','MyPictures') { Add-Dir ([Environment]::GetFolderPath($sp)) }
  Add-Dir (Join-Path $env:USERPROFILE 'Downloads')
  Add-Dir (Join-Path $env:USERPROFILE 'OneDrive')
})
$btnDel.Add_Click({ if ($list.SelectedIndex -ge 0) { $list.Items.RemoveAt($list.SelectedIndex) } })
$btnClr.Add_Click({ $list.Items.Clear() })
$btnStop.Add_Click({ $script:cancel = $true })

$btnScan.Add_Click({
  if ($list.Items.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show('先に調べるフォルダを追加してください。'); return }
  $table.Clear(); $script:cancel = $false
  $btnScan.Enabled = $false; $btnStop.Enabled = $true
  $deep = $chkDeep.Checked
  $nFiles = 0; $nHit = 0
  $stack = New-Object System.Collections.Generic.Stack[string]
  foreach ($r in $list.Items) { $stack.Push([string]$r) }
  while ($stack.Count -gt 0 -and -not $script:cancel) {
    $dir = $stack.Pop()
    $dl = ($dir.TrimEnd('\') + '\').ToLower()
    $skip = $false; foreach ($s in $SkipDirs) { if ($dl.Contains($s)) { $skip = $true; break } }
    if ($skip) { continue }
    try {
      foreach ($sd in [System.IO.Directory]::EnumerateDirectories($dir)) {
        $a = [System.IO.File]::GetAttributes($sd)
        if (($a -band [System.IO.FileAttributes]::ReparsePoint) -eq 0 -or ($a -band 0x400000) -ne 0) { $stack.Push($sd) }
      }
      foreach ($f in [System.IO.Directory]::EnumerateFiles($dir)) {
        if ($script:cancel) { break }
        $nFiles++
        try { $res = Inspect-File $f $deep } catch { $res = $null }
        if ($res) {
          $nHit++
          [void]$table.Rows.Add($res.Level,$res.Score,$res.Name,$res.Dir,$res.Modified,$res.SizeKB,$res.Reasons,$res.Checked)
        }
        if ($nFiles % 25 -eq 0) {
          $status.Text = "検査中… $nFiles 件確認 / 要確認 $nHit 件  ($dir)"
          [System.Windows.Forms.Application]::DoEvents()
        }
      }
    } catch { }
    [System.Windows.Forms.Application]::DoEvents()
  }
  $table.DefaultView.Sort = 'スコア DESC'
  $msg = if ($script:cancel) { '中止' } else { '完了' }
  $status.Text = "$msg：$nFiles 件確認 / 要確認 $nHit 件"
  $btnScan.Enabled = $true; $btnStop.Enabled = $false
})

function Open-Selected {
  if ($grid.SelectedRows.Count -gt 0) {
    $row = $grid.SelectedRows[0]
    $p = Join-Path $row.Cells[3].Value $row.Cells[2].Value
    if (Test-Path -LiteralPath $p) { Start-Process explorer.exe -ArgumentList "/select,`"$p`"" }
  }
}
$btnOpen.Add_Click({ Open-Selected })
$grid.Add_CellDoubleClick({ Open-Selected })

$btnCsv.Add_Click({
  if ($table.Rows.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show('保存する結果がありません。'); return }
  $d = New-Object System.Windows.Forms.SaveFileDialog
  $d.Filter = 'CSV (*.csv)|*.csv'; $d.FileName = "scan_result_$($env:COMPUTERNAME)_$(Get-Date -Format yyyyMMdd).csv"
  if ($d.ShowDialog() -eq 'OK') {
    $table.DefaultView.ToTable() | Export-Csv -Path $d.FileName -NoTypeInformation -Encoding UTF8
    [void][System.Windows.Forms.MessageBox]::Show("保存しました。`n$($d.FileName)`n※ファイルの中身（値）は含まれません。パスと検出理由のみです。")
  }
})

[void]$form.ShowDialog()
