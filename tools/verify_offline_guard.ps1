# verify_offline_guard.ps1 — 离线 CI 静态守卫（无需 LenoLang 编译器也能跑）
#
# 检查项：
#   1. test/fixtures/manifest.json 存在且登记的每个快照文件非空
#   2. 全仓 .leno 代码行不再出现 `Array[Array[string]]`（建议 2 完成态；注释除外）
#   3. 全仓发布源码/构建脚本不包含开发机绝对路径（D:\豆包 / C:\Users\Administrator）
#   4. debug_flags.leno 默认关闭调试钩子（发布构建基线）
#
# 用法（仓库根目录）：pwsh -NoProfile -File tools/verify_offline_guard.ps1
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$errors = New-Object System.Collections.Generic.List[string]

# 1) 快照与 manifest
$manifestPath = Join-Path $root "test/fixtures/manifest.json"
if (-not (Test-Path -LiteralPath $manifestPath)) {
    $errors.Add("缺少 test/fixtures/manifest.json（先运行 tools/capture_snapshots.ps1）")
} else {
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $names = $manifest.files.PSObject.Properties.Name
    if ($names.Count -lt 10) { $errors.Add("manifest.json 登记的快照文件过少：$($names.Count)") }
    foreach ($n in $names) {
        $p = Join-Path $root "test/fixtures/$n"
        if (-not (Test-Path -LiteralPath $p)) {
            $errors.Add("缺少快照文件：test/fixtures/$n")
        } elseif ((Get-Item -LiteralPath $p).Length -le 0) {
            $errors.Add("快照文件为空：test/fixtures/$n")
        }
    }
}

# 2) 无 Array[Array[string]] 代码声明（注释不算）
$codeFiles = Get-ChildItem -LiteralPath $root -Recurse -Filter "*.leno" -File |
    Where-Object { $_.FullName -notmatch '\.bak' -and $_.FullName -notmatch '\\.lenocache\\' }
foreach ($f in $codeFiles) {
    $ln = 0
    foreach ($line in Get-Content -LiteralPath $f.FullName -Encoding UTF8) {
        $ln += 1
        $trim = $line.Trim()
        if ($trim.StartsWith("//")) { continue }
        if ($trim -match 'Array\[Array\[string\]\]') {
            $errors.Add("残留二维字符串行声明：$($f.FullName):$ln")
        }
    }
}

# 3) 发布源码/脚本无开发机绝对路径（测试快照与文档除外）
$pathPattern = 'D:\\豆包|D:/豆包|C:\\Users\\Administrator|C:/Users/Administrator'
$scanFiles = @()
$scanFiles += Get-ChildItem -LiteralPath $root -Filter "*.leno" -File
$scanFiles += Get-ChildItem -LiteralPath $root -Filter "*.ps1" -File
$scanFiles += Get-ChildItem -LiteralPath (Join-Path $root "build") -Filter "*" -File -ErrorAction SilentlyContinue
$scanFiles += Get-ChildItem -LiteralPath (Join-Path $root "tools") -Filter "*.ps1" -File -ErrorAction SilentlyContinue
$scanFiles += Get-ChildItem -LiteralPath (Join-Path $root "test") -Filter "*.ps1" -File -ErrorAction SilentlyContinue   # ★ 2026-12-28：test/ 也纳入扫描（此前只扫 build/tools，残留开发机路径漏检）
foreach ($f in $scanFiles) {
    if ($f.Name -match '\.bak') { continue }
    if ($f.FullName -eq $PSCommandPath) { continue }   # 扫描器自身的匹配模式字面量不算泄漏
    $text = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8
    if ($text -match $pathPattern) {
        $errors.Add("源码/脚本含开发机绝对路径：$($f.FullName)")
    }
}

# 4) 发布基线：调试钩子默认关闭
$flagsPath = Join-Path $root "debug_flags.leno"
if (-not (Test-Path -LiteralPath $flagsPath)) {
    $errors.Add("缺少 debug_flags.leno")
} else {
    $flags = Get-Content -LiteralPath $flagsPath -Raw -Encoding UTF8
    if ($flags -notmatch 'ENABLE_DEBUG_HOOKS\s*=\s*false') {
        $errors.Add("debug_flags.leno 的 ENABLE_DEBUG_HOOKS 不是 false（发布基线要求 false）")
    }
}

if ($errors.Count -gt 0) {
    Write-Host "静态守卫失败：" -ForegroundColor Red
    foreach ($e in $errors) { Write-Host "  - $e" -ForegroundColor Red }
    exit 1
}
Write-Host ("静态守卫通过：快照文件齐全、无二维行数组、无开发机路径、发布开关默认关闭（共扫描 {0} 个 .leno）" -f $codeFiles.Count) -ForegroundColor Green
# ★ 2026-12-29：显式归零退出码，避免继承上一条 native 命令的 $LASTEXITCODE 造成误判
exit 0