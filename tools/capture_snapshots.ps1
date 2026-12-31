# capture_snapshots.ps1 — 联网抓取真实接口响应，刷新 test/fixtures/ 下的离线快照
#
# 用法（仓库根目录，PowerShell 7）：
#   pwsh -NoProfile -File tools/capture_snapshots.ps1
#   pwsh -NoProfile -File tools/capture_snapshots.ps1 -OutDir test/fixtures
#
# 说明：
#   · 仅在需要更新快照时手动运行（需要网络）；离线测试 test/test_snapshots.leno 不联网。
#   · 快照为接口**原始响应字节**，除必要请求头外不做任何改写。
#   · 部分直链带时效签名（migu/netease/kugou/bili/toutiao），快照只用于锁定解析结构，
#     不要把其中的链接当成长期可用资源。
#   · 抓取失败立刻抛错退出，不写半截文件；manifest.json 记录抓取时间与关键 ID。
param(
    [string]$OutDir = "test/fixtures"
)

$ErrorActionPreference = "Stop"
$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function Get-Remote {
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$OutFile,
        [string[]]$Headers = @(),
        [string]$CookieJar = ""
    )
    $tmp = "$OutFile.part"
    $curlArgs = @("-sS", "-L", "--max-time", "35", "-A", $UA, "-o", $tmp, "-w", "%{http_code}")
    foreach ($h in $Headers) { $curlArgs += @("-H", $h) }
    if ($CookieJar -ne "") { $curlArgs += @("-b", $CookieJar, "-c", $CookieJar) }
    $curlArgs += $Url
    # ★ 2026-12-28：PS 5.1 在 ErrorActionPreference=Stop 且 stderr 被重定向时，
    #   会把 curl 每行 stderr 包成 NativeCommandError 终止脚本，导致下面的报错与清理执行不到。
    #   改用 Process 直接读 stdout/stderr，完全绕开 PowerShell 错误流，
    #   stderr 原文也不会混入 -w 输出的状态码。
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "curl.exe"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $psi.Arguments = (($curlArgs | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' ')
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $stdoutTask = $p.StandardOutput.ReadToEndAsync()
    $stderrTask = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    $code = $stdoutTask.GetAwaiter().GetResult()
    $errText = $stderrTask.GetAwaiter().GetResult().Trim()
    $curlExit = $p.ExitCode
    $p.Dispose()
    if ($curlExit -ne 0) {
        Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
        $msg = "curl 失败 ($curlExit): $Url"
        if ($errText) { $msg += " | " + $errText }
        throw $msg
    }
    if ("$code".Trim() -ne "200") {
        Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
        throw "HTTP $code : $Url"
    }
    Move-Item -LiteralPath $tmp -Destination $OutFile -Force
    Write-Host ("  OK  {0}  ({1} bytes)" -f $OutFile, (Get-Item -LiteralPath $OutFile).Length)
}

function Read-JsonFile([string]$Path) {
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

$manifest = [ordered]@{
    captured_at_utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    query = "晴天"
    files = [ordered]@{}
}

# 1) 咪咕搜索 + 免费曲 listen（取搜索结果里第一首 data.url 非空的完整曲）
Write-Host "[1/7] migu"
$switch = '{"song":1,"album":0,"singer":0,"tagSong":0,"mvSong":0,"bestShow":1,"songlist":0}'
$miguSearchUrl = "https://c.musicapp.migu.cn/MIGUM2.0/v1.0/content/search_all.do?text=$([uri]::EscapeDataString('晴天'))&pageNo=1&pageSize=5&searchSwitch=$([uri]::EscapeDataString($switch))"
$miguHeaders = @("Referer: https://music.migu.cn/v5/", "Origin: https://music.migu.cn")
Get-Remote -Url $miguSearchUrl -OutFile (Join-Path $OutDir "migu_search.json") -Headers $miguHeaders
$manifest.files["migu_search.json"] = $miguSearchUrl
$migu = Read-JsonFile (Join-Path $OutDir "migu_search.json")
if ($migu.code -ne "000000" -or -not $migu.songResultData.result) { throw "migu 搜索响应不符合预期" }
$picked = $null
foreach ($song in $migu.songResultData.result) {
    $listenUrl = "https://app.u.nf.migu.cn/pc/strategy/pc/listen/v2.0?contentId=$($song.contentId)&copyrightId=$($song.copyrightId)&resourceType=2&netType=01&toneFlag=PQ&scene="
    $listenPath = Join-Path $OutDir "migu_listen.json"
    try {
        Get-Remote -Url $listenUrl -OutFile $listenPath -Headers ($miguHeaders + "channel: 0140210")
    } catch {
        continue
    }
    try { $lj = Read-JsonFile $listenPath } catch { continue }
    if ($lj.code -eq "000000" -and $lj.data.url) {
        $picked = [ordered]@{
            content_id = "$($song.contentId)"
            copyright_id = "$($song.copyrightId)"
            name = "$($song.name)"
            duration = "$($lj.data.song.duration)"
        }
        $manifest.files["migu_listen.json"] = $listenUrl
        break
    }
}
if ($null -eq $picked) { throw "migu 搜索结果里没有找到可拿完整直链的免费曲" }
$manifest.migu_listen_pick = $picked
Write-Host ("      免费曲: {0} ({1}s)" -f $picked.name, $picked.duration)

# 2) 网易云 MV 搜索 + 详情
Write-Host "[2/7] netease mv"
$neSearchUrl = "https://music.163.com/api/cloudsearch/pc?csrf_token=&s=$([uri]::EscapeDataString('晴天'))&type=1004&offset=0&limit=5"
$neHeaders = @("Referer: https://music.163.com/")
Get-Remote -Url $neSearchUrl -OutFile (Join-Path $OutDir "mv_netease_search.json") -Headers $neHeaders
$manifest.files["mv_netease_search.json"] = $neSearchUrl
$ne = Read-JsonFile (Join-Path $OutDir "mv_netease_search.json")
if (-not $ne.result.mvs -or $ne.result.mvs.Count -lt 1) { throw "网易云 MV 搜索无结果" }
$neId = "$($ne.result.mvs[0].id)"
$neDetailUrl = "https://music.163.com/api/mv/detail?id=$([uri]::EscapeDataString($neId))"
Get-Remote -Url $neDetailUrl -OutFile (Join-Path $OutDir "mv_netease_detail.json") -Headers $neHeaders
$manifest.files["mv_netease_detail.json"] = $neDetailUrl
$manifest.netease_mv_id = $neId

# 3) 酷狗 MV 搜索 + 详情
Write-Host "[3/7] kugou mv"
$kgSearchUrl = "http://mobilecdn.kugou.com/api/v3/search/mv?keyword=$([uri]::EscapeDataString('晴天'))&page=1&pagesize=5"
$kgHeaders = @("Referer: http://m.kugou.com/")
Get-Remote -Url $kgSearchUrl -OutFile (Join-Path $OutDir "mv_kugou_search.json") -Headers $kgHeaders
$manifest.files["mv_kugou_search.json"] = $kgSearchUrl
$kg = Read-JsonFile (Join-Path $OutDir "mv_kugou_search.json")
if (-not $kg.data.info -or $kg.data.info.Count -lt 1) { throw "酷狗 MV 搜索无结果" }
$kgHash = "$($kg.data.info[0].hash)"
$kgDetailUrl = "http://m.kugou.com/app/i/mv.php?cmd=100&ismp3=0&hash=$([uri]::EscapeDataString($kgHash))"
Get-Remote -Url $kgDetailUrl -OutFile (Join-Path $OutDir "mv_kugou_detail.json") -Headers $kgHeaders
$manifest.files["mv_kugou_detail.json"] = $kgDetailUrl
$manifest.kugou_mv_hash = $kgHash

# 4) 哔哩哔哩：先取 SPI 指纹（b_3/b_4 ⇒ Cookie buvid3/buvid4），再搜索 → view → playurl
#    实测：不携带这对 Cookie 时搜索接口返回 HTTP 412。
Write-Host "[4/7] bilibili"
$spiPath = Join-Path $OutDir "mv_bili_spi.json"
Get-Remote -Url "https://api.bilibili.com/x/frontend/finger/spi" -OutFile $spiPath
$spi = Read-JsonFile $spiPath
$biliCookie = "Cookie: buvid3=$($spi.data.b_3); buvid4=$($spi.data.b_4)"
Remove-Item -LiteralPath $spiPath -ErrorAction SilentlyContinue
$biliHeaders = @("Referer: https://search.bilibili.com/", $biliCookie)
$biliSearchUrl = "https://api.bilibili.com/x/web-interface/search/type?search_type=video&keyword=$([uri]::EscapeDataString('晴天'))&page=1"
Get-Remote -Url $biliSearchUrl -OutFile (Join-Path $OutDir "mv_bili_search.json") -Headers $biliHeaders
$manifest.files["mv_bili_search.json"] = $biliSearchUrl
$bs = Read-JsonFile (Join-Path $OutDir "mv_bili_search.json")
if ($bs.code -ne 0 -or -not $bs.data.result -or $bs.data.result.Count -lt 1) { throw "B 站搜索无结果" }
$bv = "$($bs.data.result[0].bvid)"
$biliHeaders = @("Referer: https://www.bilibili.com/", $biliCookie)
$biliViewUrl = "https://api.bilibili.com/x/web-interface/view?bvid=$([uri]::EscapeDataString($bv))"
Get-Remote -Url $biliViewUrl -OutFile (Join-Path $OutDir "mv_bili_view.json") -Headers $biliHeaders
$manifest.files["mv_bili_view.json"] = $biliViewUrl
$bvj = Read-JsonFile (Join-Path $OutDir "mv_bili_view.json")
if ($bvj.code -ne 0 -or -not $bvj.data.cid) { throw "B 站 view 无 cid" }
$cid = "$($bvj.data.cid)"
$biliPlayUrl = "https://api.bilibili.com/x/player/playurl?bvid=$([uri]::EscapeDataString($bv))&cid=$([uri]::EscapeDataString($cid))&qn=64&fnval=1&platform=html5&high_quality=1"
Get-Remote -Url $biliPlayUrl -OutFile (Join-Path $OutDir "mv_bili_playurl.json") -Headers $biliHeaders
$manifest.files["mv_bili_playurl.json"] = $biliPlayUrl
$manifest.bilibili_bvid = $bv
$manifest.bilibili_cid = $cid

# 5) 头条视频：搜索页 → 详情 token → vod playinfo
Write-Host "[5/7] toutiao"
$ttSearchUrl = "https://so.toutiao.com/search?keyword=$([uri]::EscapeDataString('晴天'))&pd=video"
$ttHeaders = @("Referer: https://so.toutiao.com/")
Get-Remote -Url $ttSearchUrl -OutFile (Join-Path $OutDir "mv_toutiao_search.html") -Headers $ttHeaders
$manifest.files["mv_toutiao_search.html"] = $ttSearchUrl
$ttHtml = Get-Content -LiteralPath (Join-Path $OutDir "mv_toutiao_search.html") -Raw -Encoding UTF8
$m = [regex]::Match($ttHtml, 'video_gid_list_in_search_result"\s*:\s*"\d+:(\d+)')
if (-not $m.Success) { throw "头条搜索页未找到 video_gid_list" }
$gid = $m.Groups[1].Value
$ttDetailUrl = "https://m.toutiao.com/i$gid/info/"
Get-Remote -Url $ttDetailUrl -OutFile (Join-Path $OutDir "mv_toutiao_detail.json") -Headers @("Referer: https://www.toutiao.com/")
$manifest.files["mv_toutiao_detail.json"] = $ttDetailUrl
$ttd = Read-JsonFile (Join-Path $OutDir "mv_toutiao_detail.json")
$b64 = "$($ttd.data.play_auth_token_v2)"
if ($b64 -eq "") { throw "头条详情无 play_auth_token_v2" }
$dec = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
$tok = ($dec | ConvertFrom-Json).GetPlayInfoToken
if (-not $tok) { throw "头条 token 解码失败" }
$ttPlayUrl = "https://vod.bytedanceapi.com/?$tok"
Get-Remote -Url $ttPlayUrl -OutFile (Join-Path $OutDir "mv_toutiao_play.json") -Headers @("Referer: https://www.toutiao.com/")
$manifest.files["mv_toutiao_play.json"] = "https://vod.bytedanceapi.com/?<GetPlayInfoToken>"
$manifest.toutiao_gid = $gid

# 6) 全屏背景：网易云歌手 / 专辑封面（cloudsearch）
Write-Host "[6/7] fs_bg netease"
$neHeaders2 = @("Referer: https://music.163.com/")
$artistUrl = "https://music.163.com/api/search/get/web?s=$([uri]::EscapeDataString('周杰伦'))&type=100&limit=5&offset=0"
Get-Remote -Url $artistUrl -OutFile (Join-Path $OutDir "fsbg_ne_artist.json") -Headers $neHeaders2
$manifest.files["fsbg_ne_artist.json"] = $artistUrl
$coverUrl = "https://music.163.com/api/cloudsearch/pc?csrf_token=&s=$([uri]::EscapeDataString('晴天 周杰伦'))&type=1&offset=0&limit=5"
Get-Remote -Url $coverUrl -OutFile (Join-Path $OutDir "fsbg_ne_cover.json") -Headers $neHeaders2
$manifest.files["fsbg_ne_cover.json"] = $coverUrl

# 7) 全屏背景兜底：必应图片
Write-Host "[7/7] fs_bg bing"
$bingUrl = "https://www.bing.com/images/search?q=$([uri]::EscapeDataString('晴天 周杰伦 歌曲 意境 壁纸'))&form=HDRSC2&first=1&qft=$([uri]::EscapeDataString('+filterui:imagesize-wallpaper'))"
Get-Remote -Url $bingUrl -OutFile (Join-Path $OutDir "fsbg_bing.html") -Headers @("Referer: https://www.bing.com/")
$manifest.files["fsbg_bing.html"] = $bingUrl

$manifestPath = Join-Path $OutDir "manifest.json"
$manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $manifestPath -Encoding UTF8
Write-Host ""
Write-Host "快照已刷新：$OutDir（manifest.json 已写入）"