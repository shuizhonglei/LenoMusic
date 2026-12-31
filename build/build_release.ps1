# build_release.ps1 — 发布构建（★ v30 建议 4：ENABLE_DEBUG_HOOKS=false 单目标）
#
# 产物默认：build/out/release/LenoMusic.exe
# 流程：
#   1. 校验 debug_flags.leno 的 ENABLE_DEBUG_HOOKS == false（发布版必须剥离全部调试钩子）
#   2. 运行 leno.exe --check musicdl_gui.leno（全模块类型检查）
#   3. 在独立临时目录执行 `-p --onefile` 打包（不污染源码根 dist/，结束后清理临时目录与本次生成的 .lenb）
#   4. 复制产物到 OutDir/Name，并运行 build/audit_pack.ps1 -ForbidDebugStrings：
#      · 解析 LENOPACK 资源段并校验 FNV-1a 64
#      · 校验资源条目全部为相对路径、exe 内无开发机路径
#      · 校验发布包不含 DSHOT/DAUTO/DCTX/DTHEME_SYS/[dplay]/[dseek]
#
# 用法（仓库根目录）：
#   pwsh -NoProfile -File build/build_release.ps1
#   pwsh -NoProfile -File build/build_release.ps1 -Leno "D:\path\to\leno.exe" -OutDir build/out/release
param(
    [string]$Leno = "",
    [string]$OutDir = "build/out/release",
    [string]$Name = "LenoMusic.exe",
    [switch]$SkipCheck
)

. (Join-Path $PSScriptRoot "build_common.ps1")

$repo = Get-RepoRoot
$lenoExe = Resolve-LenoExe $Leno
$outDirFull = Resolve-RepoPath $OutDir
$outFull = Join-Path $outDirFull $Name
$flagsPath = Join-Path $repo "debug_flags.leno"
$scriptName = "musicdl_gui.leno"
$scriptPath = Join-Path $repo $scriptName

Write-Step ("LenoLang: " + $lenoExe)
Write-Step ("仓库根目录: " + $repo)

# 1) 发布基线：调试开关必须为 false
$flags = Get-Content -LiteralPath $flagsPath -Raw -Encoding UTF8
if ($flags -notmatch 'export\s+const\s+bool\s+ENABLE_DEBUG_HOOKS\s*=\s*false') {
    throw "发布构建要求 debug_flags.leno 中 ENABLE_DEBUG_HOOKS = false；当前源码不满足（测试构建请用 build/build_test.ps1）。"
}
Write-Step "调试开关校验：ENABLE_DEBUG_HOOKS = false"

# 2) 全模块类型检查
if (-not $SkipCheck) {
    Push-Location $repo
    try {
        Write-Step ("类型检查 " + $scriptName)
        # ★ 2026-12-28：走统一助手，PS 5.1 下编译器 stderr（[TIME] 行）不再中断构建
        Invoke-NativeChecked -Exe $lenoExe -Arguments @("--check", $scriptName) -Label ("类型检查 " + $scriptName)
    } finally {
        Pop-Location
    }
}

# 3) 独立临时目录打包，避免污染 dist/；记录源码根 .lenb 是否原本存在
$stamp = [guid]::NewGuid().ToString("N")
$tmpPack = Join-Path ([IO.Path]::GetTempPath()) ("leno_release_pack_" + $stamp)
New-Item -ItemType Directory -Path $tmpPack | Out-Null
$lenbPath = Join-Path $repo "musicdl_gui.lenb"
$lenbExisted = Test-Path -LiteralPath $lenbPath
$tmpArtifact = ""
try {
    $tmpArtifact = Invoke-LenoPack -LenoExe $lenoExe -SrcDir $repo -Script $scriptName -PackDir $tmpPack
    New-Item -ItemType Directory -Force -Path $outDirFull | Out-Null
    Copy-Item -LiteralPath $tmpArtifact -Destination $outFull -Force
} finally {
    Remove-Item -LiteralPath $tmpPack -Recurse -Force -ErrorAction SilentlyContinue
    Remove-IfCreated $lenbPath $lenbExisted
}

# 4) 资源段 / 路径 / 调试桩审计
Write-Step ("审计发布产物 " + $outFull)
# ★ 2026-12-28：优先用 PowerShell 7（pwsh），没装时回落到系统自带的 powershell.exe
$psExe = "powershell.exe"
if (Get-Command pwsh -ErrorAction SilentlyContinue) { $psExe = "pwsh" }
Invoke-NativeChecked -Exe $psExe -Arguments @("-NoProfile", "-File", (Join-Path $PSScriptRoot "audit_pack.ps1"), "-Exe", $outFull, "-ForbidDebugStrings") -Label "发布产物审计"

$fi = Get-Item -LiteralPath $outFull
$sha = (Get-FileHash -LiteralPath $outFull -Algorithm SHA256).Hash
Write-Host ""
Write-Host ("[build] 发布构建完成：{0}" -f $outFull) -ForegroundColor Green
Write-Host ("[build] 大小: {0:N0} 字节" -f $fi.Length)
Write-Host ("[build] SHA256: {0}" -f $sha)