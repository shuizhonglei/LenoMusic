# build_common.ps1 — 构建脚本共用助手（★ v30 建议 4）
$ErrorActionPreference = "Stop"

function Get-RepoRoot {
    return (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
}

function Resolve-LenoExe {
    param([string]$Explicit = "")
    $repo = Get-RepoRoot
    $candidates = @()
    if ($Explicit -ne "") { $candidates += $Explicit }
    if ($env:LENO_EXE) { $candidates += $env:LENO_EXE }
    $candidates += @(
        (Join-Path $repo "tools\leno\leno.exe"),
        (Join-Path (Split-Path -Parent $repo) "LenoLang\ide\leno\leno.exe")
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path }
    }
    $cmd = Get-Command leno -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw "找不到 LenoLang 编译器（leno.exe）。请用 -Leno <路径> 或环境变量 LENO_EXE 指定。"
}

function Resolve-RepoPath {
    param([string]$Path)
    if ([IO.Path]::IsPathRooted($Path)) { return $Path }
    return (Join-Path (Get-RepoRoot) $Path)
}

function Write-Step([string]$Message) {
    Write-Host ("[build] " + $Message) -ForegroundColor Cyan
}

# 统一执行外部程序：自行捕获 stdout/stderr，按退出码判定成败。
# ★ 2026-12-28：PowerShell 5.1 在 ErrorActionPreference=Stop 且 stderr 被重定向
#   （脚本内 2>&1，或调用方 *>&1 | Out-File 采集日志）时，会把 native 进程每行
#   stderr 包装成 NativeCommandError 并终止脚本。leno --check 的 [TIME] 行即触发此问题。
#   做法：执行期间临时把 EAP 降为 Continue、在内部 2>&1 收干错误流，恢复后只认 $LASTEXITCODE。
function Invoke-NativeChecked {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][string]$Label
    )
    $oldEap = $ErrorActionPreference
    $oldEnc = [Console]::OutputEncoding
    $ErrorActionPreference = "Continue"
    # PS 5.1 默认按 OEM(GBK) 解码 native stdout，而编译器输出 UTF-8，日志会乱码
    try { [Console]::OutputEncoding = (New-Object System.Text.UTF8Encoding($false)) } catch { }
    try {
        $captured = & $Exe @Arguments 2>&1
    } finally {
        $ErrorActionPreference = $oldEap
        try { [Console]::OutputEncoding = $oldEnc } catch { }
    }
    $code = $LASTEXITCODE
    foreach ($line in $captured) {
        if ($null -eq $line) { continue }
        if ($line -is [System.Management.Automation.ErrorRecord]) {
            Write-Host $line.ToString()
        } else {
            Write-Host $line
        }
    }
    if ($code -ne 0) { throw ($Label + " 失败（exit=" + $code + "）") }
}

# 运行打包命令：把源码目录 srcDir 的脚本打成单文件 exe 到独立临时目录，返回产物路径
function Invoke-LenoPack {
    param(
        [Parameter(Mandatory)][string]$LenoExe,
        [Parameter(Mandatory)][string]$SrcDir,
        [Parameter(Mandatory)][string]$Script,
        [Parameter(Mandatory)][string]$PackDir
    )
    Push-Location $SrcDir
    try {
        Write-Step ("打包 {0}（单文件，输出到临时目录 {1}）" -f $Script, $PackDir)
        # 通过统一助手执行，规避 PS 5.1 的 NativeCommandError；输出不混入函数返回值
        Invoke-NativeChecked -Exe $LenoExe -Arguments @("-p", "--onefile", "-o", $PackDir, $Script) -Label ("打包 " + $Script)
        $base = [IO.Path]::GetFileNameWithoutExtension($Script)
        $produced = Join-Path $PackDir ($base + ".exe")
        if (-not (Test-Path -LiteralPath $produced)) {
            $any = Get-ChildItem -LiteralPath $PackDir -Filter "*.exe" -File | Select-Object -First 1
            if (-not $any) { throw "打包完成但输出目录里没有 exe：$PackDir" }
            $produced = $any.FullName
        }
        return $produced
    } finally {
        Pop-Location
    }
}

function Remove-IfCreated([string]$Path, [bool]$ExistedBefore) {
    if (-not $ExistedBefore -and (Test-Path -LiteralPath $Path)) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    }
}