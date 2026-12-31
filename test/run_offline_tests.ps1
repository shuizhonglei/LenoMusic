# run_offline_tests.ps1 — 运行 test/ 下全部离线回归（不联网、不开窗）
#
# 用法（仓库根目录或任意目录均可）：
#   pwsh -NoProfile -File test/run_offline_tests.ps1
#   pwsh -NoProfile -File test/run_offline_tests.ps1 -Leno "D:\path\to\leno.exe"
#
# 编译器查找顺序：-Leno 参数 → 环境变量 LENO_EXE → 仓库 tools\leno\leno.exe / leno.exe
#                 → 仓库上级 ..\LenoLang\ide\leno\leno.exe → PATH 中的 leno
# 判定：退出码为 0、输出不含 FAIL 行、且最终摘要里 failed=0（或没有失败摘要）才算通过。
param(
    [string]$Leno = ""
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

function Resolve-Leno {
    param([string]$Explicit)
    $candidates = @()
    if ($Explicit -ne "") { $candidates += $Explicit }
    if ($env:LENO_EXE) { $candidates += $env:LENO_EXE }
    $candidates += @(
        (Join-Path $root "tools\leno\leno.exe"),
        (Join-Path $root "leno.exe"),
        (Join-Path (Split-Path -Parent $root) "LenoLang\ide\leno\leno.exe")
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path }
    }
    $cmd = Get-Command leno -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ""
}

$lenoPath = Resolve-Leno $Leno
if ($lenoPath -eq "") {
    Write-Host "找不到 LenoLang 编译器（leno.exe）。请用 -Leno <路径> 或环境变量 LENO_EXE 指定。" -ForegroundColor Red
    exit 2
}

Write-Host "LenoLang: $lenoPath"
Write-Host "仓库根目录: $root"
Write-Host ""

# ★ 2026-12-28：测试隔离 —— 收藏 / 历史 / 设置 / MV 缓存 / 背景图缓存都写到临时目录，
#   不再碰真实用户的 %APPDATA%\LenoMusicDl（旧测试中途失败会丢用户真实收藏与历史）
$dataDir = Join-Path ([IO.Path]::GetTempPath()) ("lenomusic_test_data_" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
$oldDataDir = $env:LENOMUSIC_DATA_DIR
$env:LENOMUSIC_DATA_DIR = $dataDir

$tests = Get-ChildItem -LiteralPath (Join-Path $root "test") -Filter "test_*.leno" | Sort-Object Name
if ($tests.Count -eq 0) { Write-Host "test/ 下没有 test_*.leno" -ForegroundColor Red; exit 2 }

$failedTests = New-Object System.Collections.Generic.List[string]
$passed = 0
$swTotal = [System.Diagnostics.Stopwatch]::StartNew()

foreach ($t in $tests) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # ★ 2026-12-28：PS 5.1 下 native 程序的 stderr 在 ErrorActionPreference=Stop 时会终止脚本，
    #   临时切到 Continue 采集输出；失败仍由 $code / FAIL 行判定
    $prevEap = $ErrorActionPreference
    $prevEnc = [Console]::OutputEncoding
    $ErrorActionPreference = "Continue"
    # 编译器输出 UTF-8；PS 5.1 默认按 OEM(GBK) 解码会让失败摘要中文乱码
    try { [Console]::OutputEncoding = (New-Object System.Text.UTF8Encoding($false)) } catch { }
    try {
        $out = & $lenoPath $t.FullName 2>&1 | Out-String
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
        try { [Console]::OutputEncoding = $prevEnc } catch { }
    }
    $sw.Stop()
    $hasFailLine = $out -match '(?m)^\s*FAIL\b'
    $summaryFail = $false
    $m = [regex]::Match($out, '(\d+)\s+failed')
    if ($m.Success -and [int]$m.Groups[1].Value -gt 0) { $summaryFail = $true }
    $ok = ($code -eq 0) -and (-not $hasFailLine) -and (-not $summaryFail)
    if ($ok) {
        $passed += 1
        Write-Host ("  PASS  {0,-36} {1,5} ms" -f $t.Name, $sw.ElapsedMilliseconds) -ForegroundColor Green
    } else {
        $failedTests.Add($t.Name)
        Write-Host ("  FAIL  {0,-36} exit={1} {2} ms" -f $t.Name, $code, $sw.ElapsedMilliseconds) -ForegroundColor Red
        $tail = ($out -split "`r?`n" | Select-Object -Last 16) -join "`n"
        Write-Host $tail
    }
}

$swTotal.Stop()
# ★ 2026-12-28：还原环境变量并清理测试数据临时目录
if ($null -eq $oldDataDir) { Remove-Item Env:LENOMUSIC_DATA_DIR -ErrorAction SilentlyContinue } else { $env:LENOMUSIC_DATA_DIR = $oldDataDir }
Remove-Item -LiteralPath $dataDir -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ""
if ($failedTests.Count -eq 0) {
    Write-Host ("全部离线回归通过：{0}/{1} 个测试文件，耗时 {2:N1}s" -f $passed, $tests.Count, ($swTotal.ElapsedMilliseconds / 1000.0)) -ForegroundColor Green
    exit 0
} else {
    Write-Host ("失败 {0} 个：{1}" -f $failedTests.Count, ($failedTests -join ", ")) -ForegroundColor Red
    exit 1
}