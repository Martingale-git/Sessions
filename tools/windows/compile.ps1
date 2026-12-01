$ProjectRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$LogDir = Join-Path $ProjectRoot "logs"
$Source = Join-Path $ProjectRoot "Sessions.mq5"
$MetaEditor = "C:\Program Files\MetaTrader 5\metaeditor64.exe"
$Mql5Root = "C:\Users\cngam\AppData\Roaming\MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075\MQL5"
$RawLog = Join-Path $LogDir "compile_raw.log"

New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
Remove-Item $RawLog -ErrorAction SilentlyContinue

$process = Start-Process $MetaEditor -ArgumentList "/compile:`"$Source`"", "/include:`"$Mql5Root`"", "/log:`"$RawLog`"" -PassThru -Wait
if (-not (Test-Path $RawLog)) {
    Write-Host "Compile log not found. MetaEditor exit code: $($process.ExitCode)"
    exit 1
}

$raw = [System.IO.File]::ReadAllBytes($RawLog)
if ($raw.Length -ge 2 -and $raw[0] -eq 0xFF -and $raw[1] -eq 0xFE) {
    $clean = [System.Text.Encoding]::Unicode.GetString($raw, 2, $raw.Length - 2)
} else {
    $clean = [System.Text.Encoding]::UTF8.GetString($raw)
}
$clean = $clean.Trim()
Set-Content -Path (Join-Path $LogDir "compile_latest.log") -Value $clean -Encoding UTF8
Write-Host $clean
