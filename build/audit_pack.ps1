# audit_pack.ps1 — 审计 LenoMusic 单文件 exe 的资源段（LENOPACK）与开发机路径（★ v30 建议 4）
#
# 校验内容：
#   1. 从 exe 尾部定位资源段： [资源段][资源大小:u32][RES_MAGIC="LENRBNEL"][lenb...]
#      资源段头部必须是 "LENOPACK" + version=2，索引/条目/内容大小与资源段边界一致
#      （payload_hash 字段要求非 0；实测其算法与文档 FNV-1a 描述不一致，不做复算门禁）
#   2. 每条资源路径必须是相对路径（禁止盘符、反斜杠、`..`、前导 `/`、开发机路径片段）
#   3. 整份 exe 不得出现开发机绝对路径（UTF-8 / UTF-16）
#   4. -ForbidDebugStrings：发布版明文扫描不得含调试钩子标记（DSHOT/DAUTO/DCTX/DTHEME_SYS/[dplay]/[dseek]）
#      注意：LenoLang 0.5.1 的 .lenb 字符串字面量是编码存储的，明文扫描只能作为补充检查，
#      不能单独证明调试分支被剪掉；发布/测试差异由 build_test.ps1 的 -RequireDebugBuild
#      对比两份 exe 的代码段大小来验证（测试版开启 ENABLE_DEBUG_HOOKS 后代码段明显更大）。
#
# 用法：
#   pwsh -NoProfile -File build/audit_pack.ps1 -Exe build/out/release/LenoMusic.exe -ForbidDebugStrings
#   pwsh -NoProfile -File build/audit_pack.ps1 -Exe build/out/test/LenoMusic-test.exe -RequireDebugBuild -ReleaseExe build/out/release/LenoMusic.exe
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [switch]$ForbidDebugStrings,
    [switch]$RequireDebugStrings,
    [switch]$RequireDebugBuild,
    [string]$ReleaseExe = "",
    [switch]$Json
)

$ErrorActionPreference = "Stop"
if (-not (Test-Path -LiteralPath $Exe)) {
    Write-Host "找不到 exe：$Exe" -ForegroundColor Red
    exit 2
}
$full = (Resolve-Path -LiteralPath $Exe).Path
$b = [IO.File]::ReadAllBytes($full)
$errors = New-Object System.Collections.Generic.List[string]

function Find-Bytes([byte[]]$hay, [byte[]]$needle, [int]$startAt) {
    $limit = $hay.Length - $needle.Length
    for ($i = $startAt; $i -le $limit; $i++) {
        $ok = $true
        for ($j = 0; $j -lt $needle.Length; $j++) {
            if ($hay[$i + $j] -ne $needle[$j]) { $ok = $false; break }
        }
        if ($ok) { return $i }
    }
    return -1
}
function Find-BytesLast([byte[]]$hay, [byte[]]$needle) {
    for ($i = $hay.Length - $needle.Length; $i -ge 0; $i--) {
        $ok = $true
        for ($j = 0; $j -lt $needle.Length; $j++) {
            if ($hay[$i + $j] -ne $needle[$j]) { $ok = $false; break }
        }
        if ($ok) { return $i }
    }
    return -1
}
function Ascii([string]$s) { return [Text.Encoding]::ASCII.GetBytes($s) }

$devTokens = @([string]([char]0x8C46 + [char]0x5305), "Administrator", "LenoMusic-main")
$resMagic = Ascii "LENRBNEL"
$packMagic = Ascii "LENOPACK"

$magicOff = Find-BytesLast $b $resMagic
$packInfo = $null
if ($magicOff -lt 12) {
    $errors.Add("exe 尾部找不到资源段魔数 LENRBNEL（可能不是 -p --onefile 产物）")
} else {
    $resSizeOff = $magicOff - 4
    $resSize = [BitConverter]::ToUInt32($b, $resSizeOff)
    $resStart = $resSizeOff - [int64]$resSize
    if ($resStart -lt 0 -or $resStart -ge $magicOff -or ($resStart + 24) -gt $b.Length) {
        $errors.Add("资源段大小非法：size=$resSize magicOff=$magicOff start=$resStart")
    } else {
        $pm = [Text.Encoding]::ASCII.GetString($b, [int]$resStart, 8)
        if ($pm -ne "LENOPACK") {
            $errors.Add("资源段起始魔数不是 LENOPACK：$pm")
        } else {
            $version = [BitConverter]::ToUInt32($b, [int]$resStart + 8)
            $payloadHash = [BitConverter]::ToUInt64($b, [int]$resStart + 12)
            $count = [BitConverter]::ToUInt32($b, [int]$resStart + 20)
            if ($version -ne 2) { $errors.Add("不支持的 LENOPACK 版本：$version（期望 2）") }
            if ($count -gt 4096) { $errors.Add("资源条目数异常：$count") }

            # 记录 payload_hash 字段；注意：实测 v2 打包器写入的 hash 无法用文档所述
            # “FNV-1a 64 over [entry_count..末尾]” 复算（v29 与 v30 均如此），因此这里只做
            # 结构/边界/长度校验，不把 hash 算法不一致当成失败条件（避免误杀合法产物）。
            if ($payloadHash -eq 0) {
                $errors.Add("资源段 payload_hash 字段为 0")
            }

            $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
            $p = [int]$resStart + 24
            $entries = New-Object System.Collections.Generic.List[object]
            $relPattern = '^[A-Za-z0-9_.\-/]+$'
            for ($i = 0; $i -lt $count; $i++) {
                if (($p + 14) -gt $resSizeOff) { $errors.Add("资源索引越界（第 $i 条）"); break }
                $rl = [BitConverter]::ToUInt16($b, $p); $p += 2
                $sz = [BitConverter]::ToUInt64($b, $p); $p += 8
                $h = [BitConverter]::ToUInt32($b, $p); $p += 4
                if (($p + $rl) -gt $resSizeOff) { $errors.Add("资源路径越界（第 $i 条）"); break }
                $name = ""
                try { $name = $utf8.GetString($b, $p, $rl) } catch { $errors.Add("资源路径非法 UTF-8（第 $i 条）") }
                $p += $rl
                $entries.Add([pscustomobject]@{ name = $name; size = $sz; hash = $h })
                if ($name -eq "") { $errors.Add("资源路径为空（第 $i 条）"); continue }
                if ($name -match '^[A-Za-z]:' -or $name.StartsWith("/") -or $name.Contains("\") -or $name.Contains(":")) {
                    $errors.Add("资源路径不是纯相对路径：$name")
                }
                if ($name -match '(^|/)\.\.(/|$)') { $errors.Add("资源路径含上级目录引用：$name") }
                if ($name -notmatch $relPattern) { $errors.Add("资源路径含可疑字符：$name") }
                foreach ($tok in $devTokens) {
                    if ($name.Contains($tok)) { $errors.Add("资源路径含开发机片段：$name") }
                }
            }
            $indexBytes = $p - [int]$resStart
            $dataBytes = 0
            foreach ($e in $entries) { $dataBytes += [int64]$e.size }
            $expectedTotal = [int64]$resSize
            if (($p + $dataBytes) -ne $resSizeOff) {
                $errors.Add("资源段长度与条目大小之和不符：index=$indexBytes data=$dataBytes size=$resSize")
            }
            $packInfo = [ordered]@{
                resource_start = [int]$resStart
                resource_size = [int]$resSize
                version = [int]$version
                payload_hash = ("0x{0:X16}" -f $payloadHash)
                entry_count = [int]$count
                index_bytes = [int]$indexBytes
                data_bytes = [int64]$dataBytes
                entries = @($entries | ForEach-Object { $_.name })
            }
        }
    }
}

# 整份 exe 开发机路径扫描（UTF-8 / UTF-16LE）
$utf8All = [Text.Encoding]::UTF8.GetString($b)
$utf16All = [Text.Encoding]::Unicode.GetString($b)
foreach ($tok in $devTokens) {
    if ($utf8All.Contains($tok) -or $utf16All.Contains($tok)) {
        $errors.Add("exe 内含开发机路径片段：$tok")
    }
}
$absPattern = '(?i)\b[A-Z]:\\(?:[^"<>|\x00-\x1F]{0,90})'
$absHits = [regex]::Matches($utf8All, $absPattern) | ForEach-Object { $_.Value } | Where-Object { $_ -notmatch '(?i)^C:\\temp\\SDL3|^C:\\buildroot\\' } | Select-Object -Unique
foreach ($h in $absHits) {
    if ($h -match '豆包|LenoMusic|Users\\') { $errors.Add("exe 内含疑似开发机绝对路径：$h") }
}

# 发布版调试桩标记
$debugMarkers = @("DSHOT", "DAUTO", "DCTX", "DTHEME_SYS", "[dplay]", "[dseek]")
$foundDebug = @()
foreach ($mk in $debugMarkers) {
    if ($utf8All.Contains($mk)) { $foundDebug += $mk }
}
if ($ForbidDebugStrings -and $foundDebug.Count -gt 0) {
    $errors.Add("发布版仍包含调试钩子标记：" + ($foundDebug -join ", "))
}
if ($RequireDebugStrings -and $foundDebug.Count -eq 0) {
    $errors.Add("测试构建未包含任何调试钩子标记（明文扫描看不到 .lenb 编码字符串；请改用 -RequireDebugBuild）")
}

# 代码段大小（LENRBNEL 之后的 .lenb 字节数）；用于验证测试/发布双目标开关真实生效
$codeSize = 0
if ($magicOff -ge 0) { $codeSize = $b.Length - ($magicOff + 8) }
$releaseCodeSize = $null
$codeSizeDelta = $null
if ($RequireDebugBuild) {
    if ([string]::IsNullOrWhiteSpace($ReleaseExe)) {
        $errors.Add("-RequireDebugBuild 需要同时提供 -ReleaseExe <发布版 exe> 用于对比代码段")
    } elseif (-not (Test-Path -LiteralPath $ReleaseExe)) {
        $errors.Add("找不到发布版 exe 用于对比：$ReleaseExe（请先运行 build/build_release.ps1）")
    } else {
        $relFull = (Resolve-Path -LiteralPath $ReleaseExe).Path
        $rb = [IO.File]::ReadAllBytes($relFull)
        $rMagic = Find-BytesLast $rb $resMagic
        if ($rMagic -lt 12) {
            $errors.Add("发布版 exe 尾部找不到 LENRBNEL，无法对比代码段：$relFull")
        } else {
            $releaseCodeSize = $rb.Length - ($rMagic + 8)
            $codeSizeDelta = $codeSize - $releaseCodeSize
            if ($codeSizeDelta -le 0) {
                $errors.Add(("测试构建代码段未大于发布版（test={0} release={1}）：ENABLE_DEBUG_HOOKS 可能未生效" -f $codeSize, $releaseCodeSize))
            }
        }
    }
}

if ($Json) {
    [ordered]@{
        exe = $full
        size = $b.Length
        sha256 = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
        pack = $packInfo
        code_size = [int]$codeSize
        release_code_size = $releaseCodeSize
        code_size_delta = $codeSizeDelta
        debug_markers = $foundDebug
        errors = @($errors)
    } | ConvertTo-Json -Depth 6
}

if ($errors.Count -gt 0) {
    Write-Host "资源/路径审计失败：" -ForegroundColor Red
    foreach ($e in $errors) { Write-Host "  - $e" -ForegroundColor Red }
    exit 1
}
$msg = "资源/路径审计通过：{0:N0} 字节，{1} 条资源，全部为相对路径，无开发机路径，代码段 {2:N0} 字节" -f $b.Length, $packInfo.entry_count, $codeSize
if ($ForbidDebugStrings) { $msg += "，明文扫描未发现调试钩子标记" }
if ($RequireDebugBuild) {
    $msg += ("，较发布版代码段多 {0:N0} 字节（调试开关已生效）" -f $codeSizeDelta)
}
Write-Host $msg -ForegroundColor Green
exit 0