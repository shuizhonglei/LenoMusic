# 构建与发布（★ v30 建议 4）

本目录提供 LenoMusic 的双构建目标与产物审计，所有脚本均从**仓库根目录**运行，不再依赖旧的开发机相对路径（旧 `tools/release.ps1` 已被本目录脚本取代并删除）。

## 编译器定位

两个构建脚本按以下顺序查找 `leno.exe`：

1. 参数 `-Leno <路径>`
2. 环境变量 `LENO_EXE`
3. `tools/leno/leno.exe`
4. 仓库上级目录的 `../LenoLang/ide/leno/leno.exe`（即与源码目录同级的 `LenoLang` 发行目录）
5. `PATH` 中的 `leno`

## 双构建目标

| 目标 | 脚本 | 调试开关 | 默认产物 | 审计要求 |
| --- | --- | --- | --- | --- |
| 发布版 | `build/build_release.ps1` | `ENABLE_DEBUG_HOOKS = false`（校验源码必须为 false） | `build/out/release/LenoMusic.exe` | 资源段完整/相对路径/无开发机路径/明文扫描无调试钩子标记 |
| 测试版 | `build/build_test.ps1` | 仅临时副本改为 `true`，**不改仓库源码** | `build/out/test/LenoMusic-test.exe` | 资源段完整/相对路径/无开发机路径/**代码段大于发布版**（证明 `ENABLE_DEBUG_HOOKS=true` 生效） |

### 发布版

```powershell
pwsh -NoProfile -File build/build_release.ps1
# 可选：-Leno "D:\path\to\leno.exe"  -OutDir build/out/release  -Name LenoMusic.exe  -SkipCheck
```

流程：校验 `debug_flags.leno` → `leno.exe --check musicdl_gui.leno` → 在独立临时目录 `-p --onefile` 打包（不污染源码根 `dist/`，结束清理临时目录与本次生成的 `musicdl_gui.lenb`）→ 复制产物 → 调用 `audit_pack.ps1 -ForbidDebugStrings`。

发布版常量折叠会剪掉所有 `if dbg.ENABLE_DEBUG_HOOKS { ... }` 分支及其引用字符串；`audit_pack.ps1` 会对整份 exe（UTF-8/UTF-16 明文）做 `DSHOT`/`DAUTO`/`DCTX`/`DTHEME_SYS`/`[dplay]`/`[dseek]` 明文扫描。由于 LenoLang 0.5.1 的 `.lenb` 字符串字面量并非明文存储，明文扫描只作为补充；发布/测试开关是否真实生效，以 `build_test.ps1` 的**代码段大小对比**为准（测试版需大于发布版，若开关未生效两份 exe 的代码段长度会一致）。

### 测试版（需要跑 `DSHOT`/`DAUTO`/`DDLOPEN` 等无头自检时）

```powershell
pwsh -NoProfile -File build/build_release.ps1   # 先生成发布版，供测试版做代码段对比
pwsh -NoProfile -File build/build_test.ps1
# 可选：-Leno ...  -OutDir build/out/test  -Name LenoMusic-test.exe  -ReleaseExe build/out/release/LenoMusic.exe
```

脚本会把根目录 `.leno`（排除 `*.bak*`）与 `leno.toml`/`resource.toml`/`app.ico`/`images/` 复制到系统临时目录，只在副本中把 `ENABLE_DEBUG_HOOKS` 设为 `true` 再打包；仓库源码始终保持发布基线 `false`。

## 资源/路径审计：`build/audit_pack.ps1`

```powershell
pwsh -NoProfile -File build/audit_pack.ps1 -Exe build/out/release/LenoMusic.exe -ForbidDebugStrings
pwsh -NoProfile -File build/audit_pack.ps1 -Exe build/out/test/LenoMusic-test.exe -RequireDebugBuild -ReleaseExe build/out/release/LenoMusic.exe
```

按 LenoLang 单文件打包格式（`docs/单文件打包使用指南.md` §9）解析 exe 尾部：

```text
[原始 exe][LENOPACK 资源段][资源段大小:u32][LENRBNEL][lenb...]
LENOPACK: version(=2) | payload_hash(u64) | entry_count(u32) | 索引... | 内容...
```

校验项：

- 资源段定位、版本(=2)、索引与条目边界、条目大小之和与资源段长度一致、`payload_hash` 非 0
  （说明：实测 v2 打包器写入的 `payload_hash` 无法用打包文档所述 FNV-1a 64 复算，v29/v30 产物均如此，
  因此脚本不做哈希复算门禁，只记录字段并校验结构与边界）
- 所有条目路径必须为纯相对路径（禁止盘符、反斜杠、`..`、前导 `/`、开发机路径片段）
- 整份 exe 的 UTF-8 / UTF-16 文本不包含开发机目录片段（`Administrator`、仓库名、`豆包` 等）
- `-ForbidDebugStrings`：发布版明文扫描不得含调试钩子标记（补充检查；`.lenb` 字符串非明文，不能只靠它）
- `-RequireDebugBuild -ReleaseExe <发布版 exe>`：测试版代码段（`LENRBNEL` 之后的 `.lenb` 长度）必须大于发布版，证明 `ENABLE_DEBUG_HOOKS=true` 真实生效（旧 `-RequireDebugStrings` 因 `.lenb` 字符串非明文已不适用）

> 说明：原生 DLL 自带的 `C:\temp\SDL3-...`、`C:\buildroot\...` 属于第三方库的编译调试信息（PDB 路径），不属于本项目开发机路径，审计会忽略这两类前缀。

## 与离线测试/CI 的配合

- 提交前：`pwsh -NoProfile -File test/run_offline_tests.ps1`（30 个离线测试，含真实接口快照）
- 静态守卫：`pwsh -NoProfile -File tools/verify_offline_guard.ps1`
- GitHub Actions：`.github/workflows/offline-tests.yml`；配置仓库变量 `LENO_EXE` 或 `LENO_URL` 后自动跑全套离线测试