# test/fixtures — 真实接口响应快照（★ v30 建议 3）

本目录保存 `tools/capture_snapshots.ps1` 从公开接口抓取的**原始响应字节**，供 `test/test_snapshots.leno`
在**完全离线**条件下锁定解析结构。抓取元数据（UTC 时间、请求 URL、关键 ID）见 `manifest.json`。

## 当前快照（2026-12-28 抓取，查询词「晴天」）

| 文件 | 接口 | 用途 / 关键 ID |
| --- | --- | --- |
| `migu_search.json` | 咪咕 `search_all.do` | 搜索结果 20 条；首行 `晴天 / 周杰伦 / 叶惠美`，复合 id `600902000006889366#60054701923` |
| `migu_listen.json` | 咪咕 `listen/v2.0` | 免费曲 `晴天 (Live)`（contentId `600913000007163534` / copyrightId `60054704101`），完整 mp3 直链 + 249s + lrcUrl |
| `mv_netease_search.json` | 网易云 `cloudsearch/pc type=1004` | MV 搜索 5 条；首条 id `14514682` |
| `mv_netease_detail.json` | 网易云 `mv/detail` | id `14514682` 的 brs：240/480/720/1080 |
| `mv_kugou_search.json` | 酷狗 `search/mv` | MV 搜索 5 条；首条 hash `3b1f32c55f9774501794213c09168a18` |
| `mv_kugou_detail.json` | 酷狗 `app/i/mv.php` | hash 对应 mvdata.hd.downurl（mkv） |
| `mv_bili_search.json` | B 站 `search/type` | 带 SPI 指纹 Cookie 抓取；首条 `BV1BZbSzZEGT / 4:30` |
| `mv_bili_view.json` | B 站 `web-interface/view` | 上述 bvid 的 cid `31268997329` |
| `mv_bili_playurl.json` | B 站 `player/playurl` | qn=64 html5 直链，quality=720 |
| `mv_toutiao_search.html` | 头条搜索 `so.toutiao.com` | `call(T,{ data: ...})` 卡片 HTML；解析出 2 条视频，首条 gid `7723220083761332746` |
| `mv_toutiao_detail.json` | 头条 `m.toutiao.com/i<gid>/info/` | 含 `play_auth_token_v2`（base64 JSON → GetPlayInfoToken） |
| `mv_toutiao_play.json` | 头条 `vod.bytedanceapi.com` | PlayInfoList：480P/720P，解析选 720P |
| `fsbg_ne_artist.json` | 网易云 `search/get/web type=100` | 歌手「周杰伦」精确匹配 picUrl |
| `fsbg_ne_cover.json` | 网易云 `cloudsearch/pc type=1` | 歌曲「晴天 周杰伦」结果（含 `ar`/`al.picUrl`） |
| `fsbg_bing.html` | 必应图片搜索 | 壁纸档 HTML，解析 ≥5 张直链图片 |

## 说明与限制

- **不联网**：`test/test_snapshots.leno` 只读这些文件；联网抓取仅在手动运行 `tools/capture_snapshots.ps1` 时发生。
- **时效性**：部分直链含签名/过期时间（如 `wsSecret`/`wsTime`、`deadline`、咪咕 `Tim/Key`、头条 token），
  测试只断言域名/结构/画质，不拿快照链接发起播放或下载；它们不能当作长期可用资源。
- **CDN 轮换**：网易云图片域名 `p1/p2` 会随请求轮换，测试锁域名后缀 + 稳定图片路径，不锁具体节点。
- **刷新方式**：接口改版时运行 `pwsh -NoProfile -File tools/capture_snapshots.ps1`，再按实际响应更新
  `test/test_snapshots.leno` 期望值；`manifest.json` 会记录新的抓取时间与关键 ID。
- **未覆盖**：抖音分享页 `parse_douyin_share` 需具体分享短链且易触发风控，未纳入真实快照；其解析边界仍由
  `test/test_mv_v21.leno` / `test/test_parser_golden.leno` 的手写样本覆盖。抖音链接抓取失败时程序按既有策略回退到其他源。