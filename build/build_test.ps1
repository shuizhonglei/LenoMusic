# build_test.ps1 — 测试/自检构建（★ v30 建议 4：ENABLE_DEBUG_HOOKS=true 单目标）
#
# 产物默认：build/out/test/LenoMusic-test.exe
# 设计：
#   · **不修改仓库源码**：把根目录 .leno（排除 *.bak*）、leno.toml、resource.toml、app.ico、images/ 复制到临时目录
#   · 只在临时副本里把 debug_flags.leno 的 ENABLE_DEBUG_HOOKS 改为 true（保留 DSHOT/DAUTO/DCTX/DTHEME_SYS/[dplay] 等钩子）
#   · 在临时副本里 `-p --onefile` 打包，复制产物到 OutDir/Name，清理临时目录
#   · 审计：LENOPACK 完整性 + 相对路径 + 无开发机路径 + **必须含调试钩子标记**（证明测试开关生效）
#
# 用法（仓库根目录）：
#   pwsh -NoProfile -File build/build_test.ps1
#   pwsh -NoProfile -File build/build_test.ps1 -Leno "D:\path\to\leno.exe" -OutDir build/out/test
param(
    [string]$Leno = "",
    [string]$OutDir = "build/out/test",
    [string]$Name = "LenoMusic-test.exe",
    [string]$ReleaseExe = "build/out/release/LenoMusic.exe"
)

. (Join-Path $PSScriptRoot "build_common.ps1")

$repo = Get-RepoRoot
$lenoExe = Resolve-LenoExe $Leno
$outDirFull = Resolve-RepoPath $OutDir
$outFull = Join-Path $outDirFull $Name
$scriptName = "musicdl_gui.leno"

Write-Step ("LenoLang: " + $lenoExe)
Write-Step ("仓库根目录: " + $repo)

$stamp = [guid]::NewGuid().ToString("N")
$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ("leno_test_build_" + $stamp)
$srcDir = Join-Path $tmpRoot "src"
$packDir = Join-Path $tmpRoot "pack"
New-Item -ItemType Directory -Force -Path $srcDir, $packDir | Out-Null

try {
    # 1) 复制源码到临时 staging（不复制备份/产物/缓存/测试）
    Write-Step "准备隔离 staging 副本（不修改仓库源码）"
    Get-ChildItem -LiteralPath $repo -Filter "*.leno" -File |
        Where-Object { $_.Name -notmatch '\.bak' } |
        ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $srcDir $_.Name) -Force }
    foreach ($f in @("leno.toml", "resource.toml", "app.ico")) {
        $src = Join-Path $repo $f
        if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination (Join-Path $srcDir $f) -Force }
    }
    $images = Join-Path $repo "images"
    if (Test-Path -LiteralPath $images) {
        Copy-Item -LiteralPath $images -Destination (Join-Path $srcDir "images") -Recurse -Force
    }

    # 2) 在临时副本中打开调试钩子
    $flagsPath = Join-Path $srcDir "debug_flags.leno"
    $flags = Get-Content -LiteralPath $flagsPath -Raw -Encoding UTF8
    if ($flags -notmatch '(?m)^export\s+const\s+bool\s+ENABLE_DEBUG_HOOKS\s*=\s*false') {
        throw "staging 副本的 debug_flags.leno 不是 false，无法生成测试构建"
    }
    # 只改真正的 export const 声明行（文件头注释里也出现过 ENABLE_DEBUG_HOOKS = false 字样）
    $flags = [regex]::Replace($flags, '(?m)^export\s+const\s+bool\s+ENABLE_DEBUG_HOOKS\s*=\s*false', 'export const bool ENABLE_DEBUG_HOOKS = true')
    if ($flags -notmatch '(?m)^export\s+const\s+bool\s+ENABLE_DEBUG_HOOKS\s*=\s*true') {
        throw "无法在 staging 副本中把 ENABLE_DEBUG_HOOKS 改为 true"
    }
    Set-Content -LiteralPath $flagsPath -Value $flags -Encoding UTF8
    Write-Step "测试开关：临时副本 ENABLE_DEBUG_HOOKS = true（仓库源码保持 false）"

    # 3) 打包
    $produced = Invoke-LenoPack -LenoExe $lenoExe -SrcDir $srcDir -Script $scriptName -PackDir $packDir
    New-Item -ItemType Directory -Force -Path $outDirFull | Out-Null
    Copy-Item -LiteralPath $produced -Destination $outFull -Force
} finally {
    Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
}

# 4) 审计：资源路径干净 + 调试钩子确实存在
#    说明：LenoLang 0.5.1 的 .lenb 字符串是编码存储的，明文扫描看不到 DSHOT/DAUTO 等标记，
#    因此通过对比测试版与发布版的代码段大小验证 ENABLE_DEBUG_HOOKS=true 真实生效。
Write-Step ("审计测试产物 " + $outFull)
$releaseFull = if ([IO.Path]::IsPathRooted($ReleaseExe)) { $ReleaseExe } else { Resolve-RepoPath $ReleaseExe }
# ★ 2026-12-28：优先用 PowerShell 7（pwsh），没装时回落到系统自带的 powershell.exe
$psExe = "powershell.exe"
if (Get-Command pwsh -ErrorAction SilentlyContinue) { $psExe = "pwsh" }
Invoke-NativeChecked -Exe $psExe -Arguments @("-NoProfile", "-File", (Join-Path $PSScriptRoot "audit_pack.ps1"), "-Exe", $outFull, "-RequireDebugBuild", "-ReleaseExe", $releaseFull) -Label "测试产物审计（若缺少发布版 exe，请先运行 build/build_release.ps1）"

$fi = Get-Item -LiteralPath $outFull
$sha = (Get-FileHash -LiteralPath $outFull -Algorithm SHA256).Hash
Write-Host ""
Write-Host ("[build] 测试构建完成：{0}" -f $outFull) -ForegroundColor Green
Write-Host ("[build] 大小: {0:N0} 字节" -f $fi.Length)
Write-Host ("[build] SHA256: {0}" -f $sha)