param(
    [string]$Symbol = "BTCUSD",
    [string]$Period = "M1",
    [string]$From = "",
    [string]$To = "",
    [int]$Model = 4,
    [int]$Deposit = 50000,
    [int]$TimeoutMinutes = 30,
    [string]$Set = "",
    [switch]$Optimize
)

$ProjectRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$LogDir = Join-Path $ProjectRoot "logs"
$Terminal = "C:\MT5_Tester\terminal64.exe"
$TesterDir = "C:\MT5_Tester\Tester"
$Ini = Join-Path $LogDir "tester.ini"
if ($Set -eq "") {
    $Set = Join-Path $ProjectRoot "tools\tester\Sessions.set"
} elseif (-not [System.IO.Path]::IsPathRooted($Set)) {
    $Set = Join-Path $ProjectRoot $Set
}
$ReportName = "sessions_tester_report"
$ExpertLink = "C:\MT5_Tester\MQL5\Experts\Sessions"

New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
if ($From -eq "" -or $To -eq "") {
    $thisMonth = Get-Date -Day 1
    $From = $thisMonth.AddMonths(-1).ToString("yyyy.MM.dd")
    $To = $thisMonth.AddDays(-1).ToString("yyyy.MM.dd")
}

Write-Host "Compiling..."
$compileOutput = & (Join-Path $PSScriptRoot "compile.ps1") *>&1 | Out-String
if ($compileOutput -notmatch "Result: 0 errors") {
    Write-Host $compileOutput
    Write-Host "Compile failed - tester not started."
    exit 1
}

if (Get-Process terminal64 -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -eq $Terminal }) {
    Write-Host "The tester terminal is already running - close it first."
    exit 1
}

if (-not (Test-Path $ExpertLink)) {
    New-Item -ItemType Junction -Path $ExpertLink -Target $ProjectRoot | Out-Null
} elseif (-not ((Get-Item $ExpertLink).Target -contains $ProjectRoot)) {
    Write-Host "Tester Sessions link points elsewhere: $ExpertLink"
    exit 1
}

Get-ChildItem $TesterDir -Directory -Filter "Agent-*" -ErrorAction SilentlyContinue |
    ForEach-Object {
        Remove-Item (Join-Path $_.FullName "logs\*.log") -ErrorAction SilentlyContinue
    }
Remove-Item "C:\MT5_Tester\$ReportName*" -ErrorAction SilentlyContinue

$profileDirectory = "C:\MT5_Tester\MQL5\Profiles\Tester"
New-Item -ItemType Directory -Path $profileDirectory -Force | Out-Null
Copy-Item $Set (Join-Path $profileDirectory "Sessions.set") -Force

@"
[Tester]
Expert=Sessions\Sessions.ex5
ExpertParameters=Sessions.set
Symbol=$Symbol
Period=$Period
Model=$Model
Optimization=$([int][bool]$Optimize * 2)
OptimizationCriterion=0
FromDate=$From
ToDate=$To
ForwardMode=0
Deposit=$Deposit
Currency=USD
Leverage=100
Visual=0
Report=$ReportName
ReplaceReport=1
ShutdownTerminal=1
"@ | Set-Content -Path $Ini -Encoding ASCII

Write-Host "Running tester: $Symbol $Period $From -> $To (model $Model)..."
$process = Start-Process $Terminal -ArgumentList "/portable", "/config:`"$Ini`"" -PassThru
if (-not $process.WaitForExit($TimeoutMinutes * 60 * 1000)) {
    Stop-Process -Id $process.Id -Force
    Write-Host "Tester timed out after $TimeoutMinutes minutes and was stopped."
    exit 1
}

$logFiles = Get-ChildItem $TesterDir -Directory -Filter "Agent-*" -ErrorAction SilentlyContinue |
    ForEach-Object {
        Get-ChildItem (Join-Path $_.FullName "logs") -Filter "*.log" -ErrorAction SilentlyContinue
    }
if (-not $logFiles) {
    Write-Host "No tester logs found under $TesterDir."
    exit 1
}

$text = ($logFiles | Sort-Object LastWriteTime | ForEach-Object {
    $raw = [System.IO.File]::ReadAllBytes($_.FullName)
    if ($raw.Length -ge 2 -and $raw[0] -eq 0xFF -and $raw[1] -eq 0xFE) {
        [System.Text.Encoding]::Unicode.GetString($raw, 2, $raw.Length - 2)
    } else {
        [System.Text.Encoding]::UTF8.GetString($raw)
    }
}) -join "`r`n"

$latest = Join-Path $LogDir "tester_latest.log"
$previous = Join-Path $LogDir "tester_prev.log"
if (Test-Path $latest) { Copy-Item $latest $previous -Force }
Set-Content -Path $latest -Value $text -Encoding UTF8

Start-Sleep -Seconds 5
Remove-Item (Join-Path $LogDir "$ReportName*") -ErrorAction SilentlyContinue
Get-ChildItem "C:\MT5_Tester" -Filter "$ReportName*" -File -ErrorAction SilentlyContinue |
    ForEach-Object {
        Copy-Item $_.FullName $LogDir -Force
        Remove-Item $_.FullName -ErrorAction SilentlyContinue
    }

$lines = $text -split "`r?`n"
$report = Get-ChildItem $LogDir -Filter "$ReportName.htm" -ErrorAction SilentlyContinue |
    Select-Object -First 1

if ($Optimize) {
    $xmlFile = Join-Path $LogDir "$ReportName.xml"
    if (-not (Test-Path $xmlFile)) {
        Write-Host "No optimization results found."
        exit 1
    }
    [xml]$optimization = Get-Content $xmlFile -Raw
    $rows = @($optimization.Workbook.Worksheet.Table.Row)
    $headers = @($rows[0].Cell | ForEach-Object { $_.Data.'#text' })
    $results = foreach ($row in $rows | Select-Object -Skip 1) {
        $result = [ordered]@{}
        for ($index = 0; $index -lt $headers.Count; $index++) {
            $result[$headers[$index]] = $row.Cell[$index].Data.'#text'
        }
        [pscustomobject]$result
    }
    $csvFile = Join-Path $LogDir "optimization_latest.csv"
    $results | Export-Csv $csvFile -NoTypeInformation
    Write-Host ""
    Write-Host "=== Optimization: $(@($results).Count) passes, best first ==="
    $results | Select-Object -First 10 |
        Format-Table -AutoSize |
        Out-String -Width 260 |
        Write-Host
    Write-Host "Results: logs\optimization_latest.csv"
    exit 0
}

Write-Host ""
Write-Host "=== Tester summary ==="
Write-Host ("Log lines: {0} | ENTRY: {1} | EXIT: {2} | BLOCK: {3} | ERROR: {4}" -f
    $lines.Count,
    ($lines | Where-Object { $_ -match "\[ENTRY\]" }).Count,
    ($lines | Where-Object { $_ -match "\[EXIT\]" }).Count,
    ($lines | Where-Object { $_ -match "\[BLOCK\]" }).Count,
    ($lines | Where-Object { $_ -match "\[ERROR\]" }).Count)
$lines | Where-Object {
    $_ -match "final balance|test finished|total trades|\[ORDER-ERROR\]|\[EXIT-ERROR\]|\[ERROR\]"
} | Select-Object -Last 20 | ForEach-Object { Write-Host $_ }
Write-Host "Log: logs\tester_latest.log"
if ($report) { Write-Host "Report: logs\$($report.Name)" }
