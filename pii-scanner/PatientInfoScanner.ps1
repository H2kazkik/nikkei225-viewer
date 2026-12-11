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
# ---------------- 画像/PDF/動画（Windows標準OCR・オフライン） ----------------
$ImgExt   = 'jpg','jpeg','png','bmp','gif','tif','tiff'
$VideoExt = 'mp4','mov','avi','wmv','mkv','m4v'
$script:ocrEngine = $null; $script:ocrInit = $false; $script:ocrJa = $false; $script:asTaskG = $null
$script:cancel = $false
$script:lastFrames = 0; $script:lastErr = ''; $script:Diag = $false; $script:Stat = @{}
function Init-Ocr {
  if ($script:ocrInit) { return ($null -ne $script:ocrEngine) }
  $script:ocrInit = $true
  try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [void][Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
    [void][Windows.Storage.FileAccessMode,Windows.Storage,ContentType=WindowsRuntime]
    [void][Windows.Storage.Streams.IRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]
    [void][Windows.Storage.Streams.InMemoryRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]
    [void][Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
    [void][Windows.Graphics.Imaging.SoftwareBitmap,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
    [void][Windows.Graphics.Imaging.BitmapTransform,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
    [void][Windows.Graphics.Imaging.ExifOrientationMode,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
    [void][Windows.Graphics.Imaging.ColorManagementMode,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
    [void][Windows.Media.Ocr.OcrEngine,Windows.Media.Ocr,ContentType=WindowsRuntime]
    [void][Windows.Media.Ocr.OcrResult,Windows.Media.Ocr,ContentType=WindowsRuntime]
    [void][Windows.Globalization.Language,Windows.Globalization,ContentType=WindowsRuntime]
    [void][Windows.Data.Pdf.PdfDocument,Windows.Data.Pdf,ContentType=WindowsRuntime]
    [void][Windows.Data.Pdf.PdfPageRenderOptions,Windows.Data.Pdf,ContentType=WindowsRuntime]
    $script:asTaskG = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
    $lang = New-Object Windows.Globalization.Language('ja')
    if ([Windows.Media.Ocr.OcrEngine]::IsLanguageSupported($lang)) {
      $script:ocrEngine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang); $script:ocrJa = $true
    } else {
      $script:ocrEngine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    }
  } catch { $script:ocrEngine = $null }
  return ($null -ne $script:ocrEngine)
}
function Wait-Task($t) {
  while (-not $t.IsCompleted) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 15 }
  if ($t.IsFaulted) { throw $t.Exception }
}
function Await($op,[Type]$type) {
  $t = $script:asTaskG.MakeGenericMethod($type).Invoke($null,@($op)); Wait-Task $t; return $t.Result
}
function AwaitAction($op) { $t = [System.WindowsRuntimeSystemExtensions]::AsTask($op); Wait-Task $t }
function Normalize-Ocr([string]$t) {
  # 日本語OCRは文字間に空白を入れるので、非ASCII同士の間の空白を除去
  return [regex]::Replace($t,'(?<=[^\x00-\x7F])\s+(?=[^\x00-\x7F])','')
}
function Ocr-Stream($stream) {
  $dec = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
  $max = [double][Windows.Media.Ocr.OcrEngine]::MaxImageDimension
  $w = [double]$dec.PixelWidth; $h = [double]$dec.PixelHeight
  if ($w -gt $max -or $h -gt $max) {
    $s = ($max - 16) / [Math]::Max($w,$h)
    $tr = New-Object Windows.Graphics.Imaging.BitmapTransform
    $tr.ScaledWidth = [uint32]($w*$s); $tr.ScaledHeight = [uint32]($h*$s)
    $bmp = Await ($dec.GetSoftwareBitmapAsync($dec.BitmapPixelFormat,$dec.BitmapAlphaMode,$tr,[Windows.Graphics.Imaging.ExifOrientationMode]::RespectExifOrientation,[Windows.Graphics.Imaging.ColorManagementMode]::DoNotColorManage)) ([Windows.Graphics.Imaging.SoftwareBitmap])
  } else {
    $bmp = Await ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
  }
  try { $r = Await ($script:ocrEngine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult]) } finally { $bmp.Dispose() }
  return (Normalize-Ocr $r.Text)
}
function Get-WinFile([string]$path) { return (Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($path)) ([Windows.Storage.StorageFile])) }
function Ocr-ImageFile([string]$path) {
  $file = Get-WinFile $path
  $stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
  try { return (Ocr-Stream $stream) } finally { $stream.Dispose() }
}
function Ocr-Pdf([string]$path) {
  $file = Get-WinFile $path
  $doc = Await ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
  $sb = New-Object System.Text.StringBuilder
  $n = [Math]::Min([int]$doc.PageCount,5)
  for ($i=0; $i -lt $n; $i++) {
    if ($script:cancel) { break }
    $page = $doc.GetPage($i)
    $ms = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
    try {
      $opt = New-Object Windows.Data.Pdf.PdfPageRenderOptions
      $opt.DestinationWidth = [uint32]1800
      AwaitAction ($page.RenderToStreamAsync($ms,$opt))
      $ms.Seek(0)
      [void]$sb.Append((Ocr-Stream $ms)); [void]$sb.Append("`n")
    } finally { $ms.Dispose(); $page.Dispose() }
  }
  return $sb.ToString()
}
function Find-Ffmpeg {
  $p = Join-Path $PSScriptRoot 'ffmpeg.exe'
  if (Test-Path -LiteralPath $p) { return $p }
  $c = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  return $null
}
function Run-Ffmpeg([string]$ff,[string]$path,[string]$tmp,[string]$vf,[int]$max) {
  Get-ChildItem -LiteralPath $tmp -Filter *.png -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  $a = "-nostdin -hide_banner -loglevel error -y -i `"$path`" -vf $vf -frames:v $max `"$tmp\f%03d.png`""
  $p = Start-Process -FilePath $ff -ArgumentList $a -PassThru -WindowStyle Hidden -RedirectStandardError "$tmp\err.txt"
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while (-not $p.HasExited) {
    [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50
    if ($script:cancel -or $sw.Elapsed.TotalSeconds -gt 180) { try { $p.Kill() } catch {}; break }
  }
  $ef = Join-Path $tmp 'err.txt'
  if (Test-Path -LiteralPath $ef) { try { $script:lastErr = ((Get-Content -LiteralPath $ef -TotalCount 2) -join ' ').Trim() } catch {} }
  return @(Get-ChildItem -LiteralPath $tmp -Filter *.png | Sort-Object Name)
}
function Ocr-Video([string]$path,[string]$ff) {
  # 10秒ごとに最大30フレーム。10秒未満の短い動画は1秒ごと最大5フレーム。一時フォルダは終わったら必ず削除
  $tmp = Join-Path $env:TEMP ('piiscan_' + [guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Path $tmp)
  $sb = New-Object System.Text.StringBuilder
  $script:lastErr = ''
  try {
    $frames = Run-Ffmpeg $ff $path $tmp 'fps=1/10,scale=1280:-2' 30
    if ($frames.Count -eq 0 -and -not $script:cancel) { $frames = Run-Ffmpeg $ff $path $tmp 'fps=1,scale=1280:-2' 5 }
    $script:lastFrames = $frames.Count
    foreach ($f in $frames) {
      if ($script:cancel) { break }
      [void]$sb.Append((Ocr-ImageFile $f.FullName)); [void]$sb.Append("`n")
    }
  } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
  return $sb.ToString()
}
function Get-ExifFlags([string]$path) {
  $flags = @()
  $fs = New-Object System.IO.FileStream($path,'Open','Read','ReadWrite')
  try {
    $img = [System.Drawing.Image]::FromStream($fs,$false,$false)
    try {
      foreach ($id in $img.PropertyIdList) {
        if ($id -in 0x010E,0x9286,0x9C9C,0x9C9B,0x9C9F) { if ($img.GetPropertyItem($id).Len -gt 8) { $flags += 'EXIFにコメント/題名あり' } }
        elseif ($id -in 0x013B,0x9C9D) { if ($img.GetPropertyItem($id).Len -gt 2) { $flags += 'EXIFに作者名あり' } }
        elseif ($id -eq 0x8825) { $flags += 'GPS位置情報あり' }
      }
    } finally { $img.Dispose() }
  } finally { $fs.Dispose() }
  return ($flags | Select-Object -Unique)
}
function Get-DicomFlags([string]$path) {
  $flags = @()
  $fs = New-Object System.IO.FileStream($path,'Open','Read','ReadWrite')
  try { $n = [int][Math]::Min($fs.Length,65536); $b = New-Object byte[] $n; [void]$fs.Read($b,0,$n) } finally { $fs.Dispose() }
  if ($b.Length -lt 140 -or [System.Text.Encoding]::ASCII.GetString($b,128,4) -ne 'DICM') { return @('DICOM(ヘッダ解析不可)') }
  $pos = 132
  while ($pos + 8 -le $b.Length) {
    $g = [BitConverter]::ToUInt16($b,$pos); $e = [BitConverter]::ToUInt16($b,$pos+2)
    if ($g -gt 0x10) { break }
    $vr = [System.Text.Encoding]::ASCII.GetString($b,$pos+4,2)
    if ($vr -cmatch '^[A-Z]{2}$') {
      if ($vr -in 'OB','OW','OF','SQ','UT','UN') { $len = [BitConverter]::ToUInt32($b,$pos+8); $hdr = 12 } else { $len = [BitConverter]::ToUInt16($b,$pos+6); $hdr = 8 }
    } else { $len = [BitConverter]::ToUInt32($b,$pos+4); $hdr = 8 }
    if ($len -eq [uint32]::MaxValue -or ($pos + $hdr + [int64]$len) -gt $b.Length) { break }
    if ($g -eq 0x10 -and $e -in 0x10,0x20,0x30) {
      $v = [System.Text.Encoding]::ASCII.GetString($b,$pos+$hdr,[int]$len).Trim(" `0")
      if ($v -ne '') { $flags += (@{16='DICOMタグに患者名あり';32='DICOMタグに患者IDあり';48='DICOMタグに生年月日あり'}[[int]$e]) }
    }
    $pos += $hdr + [int]$len
  }
  return $flags
}

function Inspect-File([string]$path,[bool]$deep,[bool]$ocr) {
  $ocrChars = 0
  $fi = New-Object System.IO.FileInfo($path)
  $ext = $fi.Extension.TrimStart('.').ToLower()
  if ($ext -eq 'pdf') { return $null }   # PDFは検査対象外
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
  elseif ($ext -eq 'dcm') {
    try { foreach ($f in (Get-DicomFlags $path)) { $score += 2; [void]$reasons.Add($f) }; $checked = 'ヘッダ検査' } catch { $checked = '読取不可' }
  }
  elseif ($ocr -and ($ImgExt -contains $ext -or $ext -eq 'pdf' -or $VideoExt -contains $ext)) {
    $text = $null
    try {
      if ($ImgExt -contains $ext) {
        if ($ext -in 'jpg','jpeg','tif','tiff') { foreach ($f in (Get-ExifFlags $path)) { $score += 1; [void]$reasons.Add($f) } }
        if ($fi.Length -lt 30KB) { $checked = '小さい画像(OCR省略)' }
        elseif ($fi.Length -gt 60MB) { $checked = '大きすぎ(OCR省略)' }
        else { $text = Ocr-ImageFile $path; $checked = 'OCR検査(顔写真は判定不可)' }
      }
      elseif ($ext -eq 'pdf') { $text = Ocr-Pdf $path; $checked = 'OCR検査(先頭5頁)' }
      else {
        $ff = Find-Ffmpeg
        if (-not $ff) { $checked = '動画:ffmpegなし(未検査)' }
        else {
          $text = Ocr-Video $path $ff; $checked = 'OCR検査(10秒毎30枚まで)'
          if ($script:lastFrames -eq 0) { $checked = 'フレーム取得失敗'; [void]$reasons.Add('ffmpeg: ' + $script:lastErr) }
        }
      }
    } catch { $checked = 'OCR失敗' }
    if ($text) {
      $a = Analyze-Text $text
      $score += $a.score
      foreach ($h in $a.hits) { [void]$reasons.Add($h + '(OCR)') }
    }
  }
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
    $ocrChars = 0; if ($text) { $ocrChars = $text.Length }
    if ($text) {
      $a = Analyze-Text $text
      $score += $a.score
      foreach ($h in $a.hits) { [void]$reasons.Add($h) }
    }
    if ($VideoExt -contains $ext -or $ImgExt -contains $ext) {
      $kind = if ($VideoExt -contains $ext) { '動画' } else { '画像' }
      $k = "$kind / $checked"; if ($script:Stat.ContainsKey($k)) { $script:Stat[$k]++ } else { $script:Stat[$k] = 1 }
    }
  }
  # 検査できなかったファイルを黙って見逃さない（動画/PDF/OCR失敗など）
  if ($score -le 0 -and ($checked -like '動画:*' -or $checked -like 'フレーム取得失敗*' -or ($checked -like 'クラウド上のみ*' -and $VideoExt -contains $ext) -or $checked -in 'OCR失敗','読取不可','大きすぎ(OCR省略)') -or ($score -le 0 -and $ocr -and ($ext -eq 'pdf' -or $VideoExt -contains $ext) -and $checked -notlike 'OCR検査*')) {
    $score = 1; [void]$reasons.Add('内容を検査できていません(手作業で確認)')
  }
  if ($score -le 0 -and $script:Diag -and $ocr -and ($VideoExt -contains $ext -or $ImgExt -contains $ext)) {
    [void]$reasons.Add("検出なし（OCRで読めた文字数 $ocrChars）")
    if ($VideoExt -contains $ext) { [void]$reasons.Add("取得フレーム $($script:lastFrames)枚") }
    return [pscustomobject]@{ Level='情報'; Score=0; Name=$fi.Name; Dir=$fi.DirectoryName; Modified=$fi.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); SizeKB=[int]($fi.Length/1KB); Reasons=($reasons -join ' / '); Checked=$checked }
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

$chkOcr = New-Object System.Windows.Forms.CheckBox
$chkOcr.Text = '画像・動画の文字をOCRで読む（遅い）'; $chkOcr.Checked = $true
$chkOcr.Location = '420,128'; $chkOcr.AutoSize = $true
$form.Controls.Add($chkOcr)

$btnScan = New-Btn '② 検査開始' 10 154 150 34
$btnStop = New-Btn '中止' 170 154 80 34; $btnStop.Enabled = $false
$btnCsv  = New-Btn '③ 結果をCSV保存…' 260 154 160 34
$btnOpen = New-Btn '選択行の場所を開く' 430 154 160 34

$status = New-Object System.Windows.Forms.Label
$status.Location = '600,162'; $status.Size = '480,22'; $status.Text = '待機中'
$form.Controls.Add($status)
$lblPath = New-Object System.Windows.Forms.Label
$lblPath.Location = '10,272'; $lblPath.Size = '1065,22'; $lblPath.Anchor = 'Top,Left,Right'
$lblPath.AutoEllipsis = $true; $lblPath.Text = ''
$form.Controls.Add($lblPath)
function Short-Path([string]$p,[int]$max=110) { if ($p.Length -le $max) { return $p }; return $p.Substring(0,30) + ' … ' + $p.Substring($p.Length-($max-34)) }

$chkDiag = New-Object System.Windows.Forms.CheckBox
$chkDiag.Text = '確認用:動画・画像も全件表示'; $chkDiag.Checked = $false
$chkDiag.Location = '740,128'; $chkDiag.AutoSize = $true
$form.Controls.Add($chkDiag)


# ---------------- 働くキャラクター（進捗アニメ） ----------------
$script:A = @{ mode='idle'; t=0; x=40.0; text='' }
$animPanel = New-Object System.Windows.Forms.Panel
$animPanel.Location = '10,194'; $animPanel.Size = '1065,72'; $animPanel.Anchor = 'Top,Left,Right'
$animPanel.BackColor = [System.Drawing.Color]::FromArgb(250,246,240)
$animPanel.BorderStyle = 'FixedSingle'
[System.Windows.Forms.Panel].GetProperty('DoubleBuffered',[Reflection.BindingFlags]'NonPublic,Instance').SetValue($animPanel,$true,$null)
$form.Controls.Add($animPanel)
$fBubble = New-Object System.Drawing.Font('Meiryo UI',9)
$fStat   = New-Object System.Drawing.Font('Meiryo UI',9,[System.Drawing.FontStyle]::Bold)
$bBody   = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(217,119,87))
$bWhite  = [System.Drawing.Brushes]::White
$bBlack  = [System.Drawing.Brushes]::Black
$bGray   = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(200,196,190))
$bGreen  = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(60,160,90))
$pLeg    = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(170,90,65),3); $pLeg.StartCap='Round'; $pLeg.EndCap='Round'
$pLens   = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(70,70,70),3)
$pTrack  = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(190,185,178),2)
$pBub    = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(180,170,160),1)
$phrases = 'ふむふむ…','これは大丈夫','怪しいファイルは…','ちゃんと見てるよ','サブフォルダも見るよ','OCRで読んでます','ひとつずつ確認中'

$animPanel.Add_Paint({
  param($sender,$e)
  $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
  $A = $script:A; $t = $A.t; $w = $sender.Width; $h = $sender.Height
  $mode = $A.mode; $base = $h - 14
  # トラック：ファイル(灰)→確認済み(緑のチェック)
  $g.DrawLine($pTrack,4,$base+2,$w-4,$base+2)
  for ($q = 40; $q -lt $w-20; $q += 48) {
    if ($mode -eq 'done' -or $q -lt $A.x - 10) { $g.DrawString([string][char]0x2713,$fStat,$bGreen,$q-6,$base-14) }
    else { $g.FillRectangle($bGray,$q,$base-11,10,13) }
  }
  # キャラクター
  $x = [single]$A.x
  $bob = 0; $jump = 0
  if ($mode -eq 'run') { $bob = [Math]::Sin($t*0.6)*2 } elseif ($mode -eq 'done') { $jump = [Math]::Abs([Math]::Sin($t*0.35))*14 } else { $bob = [Math]::Sin($t*0.12)*1 }
  $by = $base - 32 + $bob - $jump
  # 足
  $sw = 0; if ($mode -eq 'run') { $sw = [Math]::Sin($t*0.9)*5 }
  $g.DrawLine($pLeg,$x+10,$by+28,$x+10+$sw,$base+1-$jump)
  $g.DrawLine($pLeg,$x+24,$by+28,$x+24-$sw,$base+1-$jump)
  # 体（耳つき）
  $g.FillEllipse($bBody,$x+3,$by-4,9,10); $g.FillEllipse($bBody,$x+22,$by-4,9,10)
  $g.FillEllipse($bBody,$x,$by,34,30)
  # 目
  if ($mode -eq 'idle') {
    $g.DrawLine($pLeg,$x+7,$by+12,$x+13,$by+12); $g.DrawLine($pLeg,$x+21,$by+12,$x+27,$by+12)
  } elseif ($mode -eq 'done') {
    $g.DrawArc($pLens,$x+6,$by+9,8,7,200,140); $g.DrawArc($pLens,$x+20,$by+9,8,7,200,140)
  } elseif (($t % 55) -lt 3) {
    $g.DrawLine($pLeg,$x+7,$by+12,$x+13,$by+12); $g.DrawLine($pLeg,$x+21,$by+12,$x+27,$by+12)
  } else {
    $g.FillEllipse($bWhite,$x+6,$by+8,9,10); $g.FillEllipse($bWhite,$x+20,$by+8,9,10)
    $g.FillEllipse($bBlack,$x+10,$by+11,4,5); $g.FillEllipse($bBlack,$x+24,$by+11,4,5)
  }
  # 虫めがね
  $sx = $x + 36; $sy = $by + 8 + [Math]::Sin($t*0.4)*3
  if ($mode -eq 'idle') { $sy = $by + 16 }
  $g.DrawLine($pLeg,$x+30,$by+20,$sx,$sy+8)
  $g.FillEllipse($bWhite,$sx-2,$sy-10,18,18); $g.DrawEllipse($pLens,$sx-2,$sy-10,18,18)
  $g.DrawLine($pLens,$sx+12,$sy+6,$sx+20,$sy+14)
  # ふきだし
  $msg = switch ($mode) { 'idle' { 'zzz…（フォルダを追加して検査開始！）' } 'done' { '終わりました！ 結果を確認してね' } default { $phrases[[int][Math]::Floor($t/70) % $phrases.Count] } }
  $bx = [Math]::Max(4,[Math]::Min($x+50,$w-260)); $by2 = 4
  $sz = $g.MeasureString($msg,$fBubble)
  $g.FillRectangle($bWhite,$bx,$by2,$sz.Width+10,$sz.Height+2); $g.DrawRectangle($pBub,$bx,$by2,$sz.Width+10,$sz.Height+2)
  $g.DrawString($msg,$fBubble,$bBlack,$bx+5,$by2+1)
  # 統計
  if ($A.text) { $st = $g.MeasureString($A.text,$fStat); $g.DrawString($A.text,$fStat,$bBlack,$w-$st.Width-8,$h-$st.Height-18) }
})
$animTimer = New-Object System.Windows.Forms.Timer
$animTimer.Interval = 50
$animTimer.Add_Tick({
  $script:A.t++
  if ($script:A.mode -eq 'run') {
    $script:A.x += 5
    if ($script:A.x -gt $animPanel.Width - 60) { $script:A.x = 20 }
  }
  $animPanel.Invalidate()
})
$animTimer.Start()

$table = New-Object System.Data.DataTable
foreach ($c in '危険度','スコア','ファイル名','フォルダ','更新日時','サイズKB','検出理由(値は表示しません)','検査') { [void]$table.Columns.Add($c) }
$table.Columns['スコア'].DataType = [int]
$table.Columns['サイズKB'].DataType = [int]
$grid = New-Object System.Windows.Forms.DataGridView
$grid.Location = '10,298'; $grid.Size = '1065,371'
$grid.Anchor = 'Top,Bottom,Left,Right'
$grid.ReadOnly = $true; $grid.AllowUserToAddRows = $false; $grid.SelectionMode = 'FullRowSelect'
$grid.AutoSizeColumnsMode = 'None'; $grid.RowHeadersVisible = $false
$grid.DataSource = $table
$form.Controls.Add($grid)
$widths = 60,55,220,300,120,70,380,110
$form.Add_Shown({ for ($i=0;$i -lt $widths.Count -and $i -lt $grid.Columns.Count;$i++) { $grid.Columns[$i].Width = $widths[$i] } })

$grid.Add_CellFormatting({
  param($s,$e)
  if ($e.RowIndex -ge 0) {
    $v = $s.Rows[$e.RowIndex].Cells[0].Value
    $col = switch ($v) { '高' { [System.Drawing.Color]::FromArgb(255,205,205) } '中' { [System.Drawing.Color]::FromArgb(255,235,190) } default { [System.Drawing.Color]::White } }
    $e.CellStyle.BackColor = $col
  }
})

function Add-Dir([string]$p) { if ($p -and -not $list.Items.Contains($p)) { [void]$list.Items.Add($p) } }

$btnAdd.Add_Click({
  $d = New-Object System.Windows.Forms.FolderBrowserDialog
  $d.Description = '調べたいフォルダを選んでください（その配下すべてを検査します）'
  $d.RootFolder = 'MyComputer'; $d.ShowNewFolderButton = $false
  if ($d.ShowDialog() -eq 'OK') { Add-Dir $d.SelectedPath }
})
$btnOne = New-Btn 'OneDriveを追加' 940 96 140 28
$btnFav = New-Btn 'よく使う ▼' 780 96 150 28
$favFile = Join-Path $env:APPDATA 'PatientInfoScanner\favorites.txt'
function Load-Favs { if (Test-Path -LiteralPath $favFile) { return @(Get-Content -LiteralPath $favFile -Encoding UTF8 | Where-Object { $_.Trim() }) } else { return @() } }
function Save-Favs($arr) {
  [void](New-Item -ItemType Directory -Force -Path (Split-Path $favFile))
  Set-Content -LiteralPath $favFile -Value @($arr) -Encoding UTF8
}
function Get-OneDrivePaths {
  $r = @()
  foreach ($n in 'OneDrive','OneDriveConsumer','OneDriveCommercial') {
    $v = [Environment]::GetEnvironmentVariable($n)
    if ($v -and (Test-Path -LiteralPath $v) -and ($r -notcontains $v)) { $r += $v }
  }
  return $r
}
$btnOne.Add_Click({
  $o = @(Get-OneDrivePaths)
  if ($o.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show('OneDriveのフォルダが見つかりません。「フォルダを追加…」から選んでください。'); return }
  foreach ($x in $o) { Add-Dir $x }
})
$cms = New-Object System.Windows.Forms.ContextMenuStrip
$btnFav.Add_Click({
  $cms.Items.Clear()
  $favs = @(Load-Favs)
  if ($favs.Count -eq 0) { $i = $cms.Items.Add('（登録なし）'); $i.Enabled = $false }
  foreach ($f in $favs) {
    $i = $cms.Items.Add($f); $i.Tag = $f
    $i.Add_Click({ param($s,$e) Add-Dir ([string]$s.Tag) })
  }
  [void]$cms.Items.Add('-')
  $i = $cms.Items.Add('今の一覧を「よく使う」に登録（上書き）')
  $i.Add_Click({ Save-Favs @($list.Items | ForEach-Object { [string]$_ }) })
  $i = $cms.Items.Add('選んでいるフォルダを「よく使う」に追加')
  $i.Add_Click({ if ($list.SelectedIndex -ge 0) { $cur = @(Load-Favs); $sel = [string]$list.SelectedItem; if ($cur -notcontains $sel) { Save-Favs ($cur + $sel) } } })
  $rm = $cms.Items.Add('登録を解除')
  foreach ($f in $favs) {
    $c = $rm.DropDownItems.Add($f); $c.Tag = $f
    $c.Add_Click({ param($s,$e) $t = [string]$s.Tag; Save-Favs (@(Load-Favs) | Where-Object { $_ -ne $t }) })
  }
  $cms.Show($btnFav,0,$btnFav.Height)
})
# 起動時：登録フォルダを自動で一覧に入れる（初回はOneDriveを自動登録）
if (-not (Test-Path -LiteralPath $favFile)) { try { Save-Favs @(Get-OneDrivePaths) } catch { } }
foreach ($f in @(Load-Favs)) { Add-Dir $f }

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
  $script:A.mode = 'run'; $script:A.x = 20; $script:A.text = ''
  $script:Stat = @{}; $script:Diag = $chkDiag.Checked
  $btnScan.Enabled = $false; $btnStop.Enabled = $true
  $deep = $chkDeep.Checked
  $ocr = $chkOcr.Checked
  if ($ocr) {
    if (-not (Init-Ocr)) {
      [void][System.Windows.Forms.MessageBox]::Show("OCRを初期化できませんでした。画像・PDF・動画の文字検査は行いません。`n（Windows 10/11が必要です）"); $ocr = $false
    } elseif (-not $script:ocrJa) {
      [void][System.Windows.Forms.MessageBox]::Show("日本語OCRが入っていません。英数字のみ読み取れます。`n日本語も読むには「設定 → 時刻と言語 → 言語と地域 → 日本語」を追加してください（オプション機能のOCRも有効に）。")
    }
    if ($ocr -and -not (Find-Ffmpeg)) { $lblPath.Text = '※ffmpegが見つかりません。動画は検査されません（ffmpeg.exeをこのフォルダに置いてください）' }
  }
  $nFiles = 0; $nHit = 0; $nDirs = 0; $nErr = 0
  $stack = New-Object System.Collections.Generic.Stack[string]
  foreach ($r in $list.Items) { $stack.Push([string]$r) }
  $swUi = [Diagnostics.Stopwatch]::StartNew()
  while ($stack.Count -gt 0 -and -not $script:cancel) {
    $dir = $stack.Pop()
    $dl = ($dir.TrimEnd('\') + '\').ToLower()
    $skip = $false; foreach ($s in $SkipDirs) { if ($dl.Contains($s)) { $skip = $true; break } }
    if ($skip) { continue }
    $nDirs++
    # サブフォルダを積む（失敗しても配下ファイルの検査は続ける）
    try {
      foreach ($sd in [System.IO.Directory]::EnumerateDirectories($dir)) {
        try {
          $ai = [int][System.IO.File]::GetAttributes($sd)
          $isReparse = (($ai -band 0x400) -ne 0)
          $isCloud   = (($ai -band 0x400000) -ne 0) -or (($ai -band 0x40000) -ne 0) -or ($sd.ToLower().Contains('onedrive'))
          if (-not $isReparse -or $isCloud) { $stack.Push($sd) }
        } catch { $stack.Push($sd) }
      }
    } catch { $nErr++ }
    try {
      foreach ($f in [System.IO.Directory]::EnumerateFiles($dir)) {
        if ($script:cancel) { break }
        $nFiles++
        $lblPath.Text = '確認中: ' + (Short-Path $f)
        try { $res = Inspect-File $f $deep $ocr } catch { $res = $null }
        if ($res) {
          $nHit++
          [void]$table.Rows.Add($res.Level,$res.Score,$res.Name,$res.Dir,$res.Modified,$res.SizeKB,$res.Reasons,$res.Checked)
        }
        if ($swUi.ElapsedMilliseconds -ge 60) {
          $swUi.Restart()
          $script:A.text = "フォルダ $nDirs / ファイル $nFiles / 要確認 $nHit"
          $status.Text = "検査中… $nDirs フォルダ / $nFiles ファイル / 要確認 $nHit"
          [System.Windows.Forms.Application]::DoEvents()
        }
      }
    } catch { $nErr++ }
    [System.Windows.Forms.Application]::DoEvents()
  }
  $table.DefaultView.Sort = 'スコア DESC'
  if ($script:cancel) { $script:A.mode = 'idle' } else { $script:A.mode = 'done'; $script:A.x = [Math]::Max(40,($animPanel.Width/2)-17) }
  $script:A.text = "フォルダ $nDirs / ファイル $nFiles / 要確認 $nHit"
  $msg = if ($script:cancel) { '中止' } else { '完了' }
  $status.Text = $msg
  $lblPath.Text = "$msg：フォルダ $nDirs 個 / ファイル $nFiles 件確認 / 要確認 $nHit 件 / 読めなかったフォルダ $nErr 個"
  if ($ocr -and $script:Stat.Count -gt 0) {
    $lines = ($script:Stat.GetEnumerator() | Sort-Object Name | ForEach-Object { "{0} : {1} 件" -f $_.Name,$_.Value }) -join "`n"
    [void][System.Windows.Forms.MessageBox]::Show("画像・動画の検査結果の内訳`n`n$lines")
  }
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
