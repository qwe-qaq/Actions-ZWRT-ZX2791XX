# Actions-ZWRT-ZX27913X

基于 [Actions-PonWrt-AN758X](https://github.com/qwe-qaq/Actions-PonWrt-AN758X) 移植的 **ZWRT** GitHub Actions 编译流程。
适用 ZTE ZX279133 / ZX279132（subtarget 按上游 `SUBTARGETS` 自动解析：`master` 主线已拆分为 `zx279133` + `zx279132`），源码取自 [fxfall/ZWRT](https://github.com/fxfall/ZWRT)（upstream，现主分支为 `master`）或（fork）。

## 工作流

| 文件 | 用途 | 触发 |
| --- | --- | --- |
| `build-zwrt.yml` | 单机型编译 + 发布 | 手动 / dispatch |
| `Build-ZWRT-all.yml` | 多机型矩阵编译，聚合到一个 Release | 手动 / dispatch |
| `warm-cache.yml` | 预热 / 刷新编译缓存 | 手动 · 每周一 03:17 |
| `cache-keepalive.yml` | 每 3 天真恢复一次缓存，防过期 | 每 3 天 00:00 |
| `cache-clean.yml` | 清理缓存 / 旧运行记录 | 手动 · 每周一 04:20 |

## 快速开始

1. **预热缓存**（首次、换源码 / 分支时）：运行 `Warm Build Cache (ZWRT)`，`prebuilt_host` 选「预编译」。
2. **单机验证**：运行 `Build ZWRT (ZTE ZX279133)`，默认 `fxfall/ZWRT` + `master` + `zte_g7615av5`。
3. **批量编译**：运行 `Actions Build ZWRT ALL (ZTE ZX279133)`，`profiles=all` 编全部 37 个，也可填 `zte_g7615v2,zte_f7615tv3`。
4. **取固件**：单机型 tag `zwrt-<subtarget>-<profile>-<host_mode>-<分支>`；批量 tag `zwrt-batch-<分支>`。

> `warm-cache`、`build-zwrt`、`Build-ZWRT-all` 三处的 `source` / `branch` / `prebuilt_host` 必须一致，否则缓存前缀对不上。

## subtarget 自动解析（master 主线）

上游 `fxfall/ZWRT` 已将原 `nnp` 分支并入 `master` 主线（Native NPU Programmable Microcode Offload）：主线的 `SUBTARGETS` 拆成 `zx279133` + `zx279132`，`zte_g7615` 等 132 机型的符号变成 `CONFIG_TARGET_zte_zx279132_DEVICE_<profile>`，驱动也由 `kmod-zte-npu` / `kmod-zte-fnoffload` 换成单体 `kmod-nnp`。`fxfall/ZWRT` 目前只保留 `master` 分支；fork（`qwe-qaq/ZWRT`）另有 `next` 等分支（`next` 仍是单一 `zx279133`）。

本仓库在 `Clone source code` 之后统一调用 `scripts/resolve-subtarget.sh`：读上游 `target/linux/zte/Makefile` 的 `SUBTARGETS`，结合 `configs/chip-map.txt` 里的芯片推导 subtarget，并覆写 `SUBTARGET` 与 `DEVICE_NAME`。缓存前缀、`.config` 三行、产物目录、`validate-config.sh` 的机型符号与关键包校验都会跟着走。

操作：

1. `Warm Build Cache (ZWRT)`：默认 `branch=master`，其余参数与要编的构建一致（预热的是 `SUBTARGETS` 第一项 `zx279133`）。
2. 单机型：`Build ZWRT (ZTE ZX279133)` 默认 `branch=master`；133 机型直接可编，132 机型（如 `zte_g7615`、`zte_g7615a`、`zte_g100`）会自动切到 `zx279132`，产物在 `bin/targets/zte/zx279132/`，tag 前缀也变成 `zwrt-zx279132-...`。
3. 批量：`Actions Build ZWRT ALL` 默认 `branch=master`，矩阵里每个 job 各自解析；不存在的机型由 `validate-config.sh` 报出可用 `Target-Profile` 清单，按需从 `profiles` 输入里剔除。
4. 想单独预热 132 的缓存，用单机型 `scope=toolchain-only` 跑一次 132 机型即可；批量构建里 `Save build cache` 每个 job 都会存，只有 ccache 滚动缓存 / Release 备份仍由 `matrix.first` 那个 job 负责。

> 上游 `fxfall/ZWRT` 已无 `next` / `nnp` 分支，`branch` 留空或默认都按 `master` 走；若手动指定旧分支须自行确认源码存在。

## 输入参数

| 输入 | 默认 | 说明 |
| --- | --- | --- |
| `source` | `fxfall/ZWRT` | 取 `fork` 时用 qwe-qaq/ZWRT |
| `branch` | `master` | 上游主线；fork 的 `next` 等分支直接手填 |
| `profile` / `profiles` | `zte_g7615av5` / `all` | 见[机型](#机型)；`chip` 默认 `auto` |
| `auto_extra_config` | `auto` | 按分组套用 `configs/extra-*.config`；`off` 仅保留最小配置（带 WiFi 机型仍强制 `WIFI_FORCE`） |
| `package_config` | `configs/optional-packages.config` | 可选包 diffconfig，`none` 不追加 |
| `optional_packages` | 空 | `pkg` 开启、`-pkg` 关闭，白名单见 `configs/optional-packages.txt` |
| `extra_config` | 空 | 自定义 diffconfig，优先于自动套用 |
| `theme` | `argon` | `argon` / `design` / `aerowrt` / `bootstrap` / `none` |
| `scope` | `firmware` | `toolchain-only` 只编工具链并写缓存 |
| `prebuilt_host` | `true` | Go / Rust / LLVM 用预编译，失败自动退回源码编译 |
| `fw_ts_name` | `true` | sysupgrade 名加 `_YYYY-MM-DD_HHMMSS`，同步 `profiles.json` / `sha256sums` |
| `upload_release` / `prune_release` | `true` / `true` | 发布到 Release；清理非白名单历史资产 |
| `fw_author` | `qwe` | 构建者标识，随构建时间以 `by <标识> <时间>` 追加到 LuCI 固件版本显示末尾；同时写入 Release 说明 |
| `ignore_cache` / `release_backup` / `ssh` | `false` / `true` / `false` | 强制重编 / Release 备份通道 / tmate |
| `max_parallel`（批量） | `3` | 矩阵并发数 |

`warm-cache.yml` 用 `force` 强制重编；`cache-clean.yml` 用 `mode`（`rollover` / `backup` / `prefix` / `all` / `runs`）选清理方式。

## 配置与产物

- `.config` 只写 3 行最小配置：`CONFIG_TARGET_zte=y`、`CONFIG_TARGET_zte_<subtarget>=y`、`CONFIG_TARGET_zte_<subtarget>_DEVICE_<profile>=y`；`extra-*.config`、`optional-packages.config`、`theme`、`optional_packages` 随后补齐，`make defconfig` 只展开一次。
- `diy-part1.sh` 把 `packages/<包名>/` 注入 `package/zwrt-custom/`，从 [xxxpush/xxmesh](https://github.com/xxxpush/xxmesh)（`zmesh`、`luci-app-zmesh`）与 [xxxpush/xxmesh-agent](https://github.com/xxxpush/xxmesh-agent)（`zmesh-agent`）注入 zmesh 相关包（同时移除源码内建 `package/fxfall/zmesh*` 避免同名冲突，`ADD_ZMESH=false` 可跳过），并从 [qwe-qaq/luci-app](https://github.com/qwe-qaq/luci-app) 只取 `luci-app-natmode/` 子目录（`ADD_NATMODE=false` 可跳过），随后重建包索引；`diy-part2.sh` 将默认时区改为 `CST-8` / `Asia/Shanghai`。
- `validate-config.sh` 在 defconfig 后硬校验：机型符号与 `tmp/.targetinfo`、ZTE 关键包、`DEVICE_PACKAGES` 闭环、WiFi 分组、主题、可选包。
- 构建缓存前缀 `zwrt-<源>-<分支>-<subtarget>-<prebuilt|source>`，同源同分支同 subtarget 的机型共用；key 结尾是 40 位工具链指纹（`tools/`、`toolchain/`、`include/`、`scripts/`、`rules.mk`、`Makefile`、`feeds.conf.default` 的 git 树哈希），与上游提交解耦——上游只改 `target/`、`package/` 时不换 key，直接复用工具链缓存；工具链编完先存 `-early`；只缓存 `staging_dir/host*` + `staging_dir/tool*`，`dl` 源码包按周单独缓存。
- ccache 默认开启（`USE_CCACHE=true`，上限 `CCACHE_MAXSIZE=2G`）：对象缓存在独立的滚动缓存 `zwrt-ccache-<源>-<分支>-<subtarget>-<prebuilt|source>-<run_id>-<attempt>` 里，每轮编译成功存新一份（批量只由 `matrix.first` 的 job 存），恢复时按前缀取最新；随编译逐轮累计增长（压缩后可达 ~1 GB），`rollover` 只保留最新一份。
- Release `cache-backup` 下的 `.tzst`（≤ 2 GiB，只含 `staging_dir/host*` + `tool*`，不含 `.ccache`）兜底，`actions/cache` 过期后仍可恢复。
- 产物在 `bin/targets/zte/<subtarget>/`：`*-initramfs.itb`、部分机型 `*-squashfs-sysupgrade.bin`、`profiles.json`、`sha256sums` 等；仅出 initramfs 的机型（`IMAGES :=` 为空）只进批量 ZIP，不平铺。

## 注意事项

- `master` 主线的机型集合比表内 37 个更大（多了 `-nowifi` 变体，以及 `zte_g301`、`zte_g100l-17n5`、`zte_g100l-cu`、`zte_g7615tv2`、`zte_g7716v6` 等）；静态机型表只登记这 37 个常用 profile，新增机型需在 `configs/chip-map.txt`、`configs/profiles*.txt` 与 `build-zwrt.yml` 的 `profile` 选项登记。`validate-config.sh` 会对 `tmp/.targetinfo` 硬校验并列出可用机型。
- `zte_zxslc-sr7420` 需外部 `SR7420_UBOOT_BIN` / `SR7420_HEADER_BIN` 才出 sysupgrade，CI 通常只有 initramfs（预期）。
- 不要往 `.config` 写 `CONFIG_TARGET_DEVICE_*`，会覆盖机型自带的 `DEVICE_PACKAGES`。
- `configs/optional-packages.config` 默认启用 `luci-app-zmesh` 与 `zmesh-agent`（均取自 xxxpush 仓库的 `main` 分支），以及 `luci-app-natmode`（取自 `qwe-qaq/luci-app` 的 `main` 分支，配合 `kmod-nft-fullcone` 实现全锥形 NAT）。xxmesh 是通用上游版，不含 ZWRT 源码内建版的 ZTE RoomPON（原厂 G1615 FTTR 从机纳管）、`zmesh-sched`、`zmesh-backhaul` 初始化与 `ucode-mod-nl80211` 依赖；需要这些时把 `ADD_ZMESH` 设为 `false` 并改用内建包即可。

## 机型

<details>
<summary>37 个机型：zx279133 × 32 / zx279132 × 5；wifi6 18 / wifi7 4 / nowifi 15（单一数据源 <code>configs/chip-map.txt</code>）</summary>

| profile | chip | wifi_stack | 分组 |
| --- | --- | --- | --- |
| `cmcc_fxm6000` | zx279133 | mt76 | wifi6 |
| `cmdc_dcmg150` | zx279133 | mt76 | wifi6 |
| `cmdc_hx5-9salite` | zx279133 | none | nowifi |
| `cmdc_hx5-fm1pro` | zx279132 | mt76 | wifi6 |
| `skyworth_sk-d840l` | zx279133 | none | nowifi |
| `skyworth_sk-d840n` | zx279133 | none | nowifi |
| `skyworth_sk-d841n` | zx279133 | none | nowifi |
| `skyworth_sk-d847n` | zx279133 | mt76 | wifi6 |
| `skyworth_sk-d849l` | zx279133 | mt76 | wifi6 |
| `skyworth_sk-d849n-cu` | zx279133 | none | nowifi |
| `star_sg350h` | zx279133 | none | nowifi |
| `star_sg651h` | zx279133 | none | nowifi |
| `star_sg659hz` | zx279133 | mt76 | wifi6 |
| `zte_f7005mv3` | zx279133 | none | nowifi |
| `zte_f7005tv3` | zx279133 | none | nowifi |
| `zte_f7015mv3` | zx279133 | none | nowifi |
| `zte_f7015tv3` | zx279133 | none | nowifi |
| `zte_f7015uv3b` | zx279133 | none | nowifi |
| `zte_f7615mv3` | zx279133 | mt76 | wifi6 |
| `zte_f7615mv30` | zx279133 | mt76 | wifi6 |
| `zte_f7615tv3` | zx279133 | mt76 | wifi6 |
| `zte_f7615uv3b` | zx279133 | mt76 | wifi6 |
| `zte_g100` | zx279132 | none | nowifi |
| `zte_g100p-17n3-256m` | zx279133 | mt7996e | wifi7 |
| `zte_g100s-17n3` | zx279133 | mt7996e | wifi7 |
| `zte_g1615-cmcc` | zx279133 | mt76 | wifi6 |
| `zte_g7606v6` | zx279133 | mt76 | wifi6 |
| `zte_g7611v2` | zx279133 | mt76 | wifi6 |
| `zte_g7615` | zx279132 | mt76 | wifi6 |
| `zte_g7615a` | zx279132 | mt76 | wifi6 |
| `zte_g7615av5` | zx279133 | mt76 | wifi6 |
| `zte_g7615v2` | zx279133 | mt76 | wifi6 |
| `zte_g7715v5` | zx279133 | ath12k | wifi7 |
| `zte_hx5_fm1pro` | zx279132 | mt76 | wifi6 |
| `zte_zxslc-sr1010` | zx279133 | none | nowifi |
| `zte_zxslc-sr1010-max` | zx279133 | none | nowifi |
| `zte_zxslc-sr7420` | zx279133 | ath12k | wifi7 |

</details>

## 致谢

- [fxfall/ZWRT](https://github.com/fxfall/ZWRT) — ZWRT 源码与板级支持（`target/linux/zte`、`package/zte` 等）。
- [qwe-qaq/ZWRT](https://github.com/qwe-qaq/ZWRT) — fork 源码（保留 `next` 等分支）。
- [qwe-qaq/Actions-PonWrt-AN758X](https://github.com/qwe-qaq/Actions-PonWrt-AN758X)、[pbs05/ponwrt](https://github.com/pbs05/ponwrt) — 本流程的蓝本（缓存编排、构建步骤、产物规则）。
- [xxxpush/xxmesh](https://github.com/xxxpush/xxmesh)、[xxxpush/xxmesh-agent](https://github.com/xxxpush/xxmesh-agent) — ZMesh 控制端 / LuCI 与受控端微代理（`diy-part1.sh` 注入）。
- [qwe-qaq/luci-app](https://github.com/qwe-qaq/luci-app) — `luci-app-natmode` 插件（`diy-part1.sh` 注入）。
- [OpenWrt](https://github.com/openwrt/openwrt)、[ImmortalWrt](https://github.com/immortalwrt/immortalwrt) — 构建系统与 feeds。
- [VIKINGYFY/OpenWRT-CI](https://github.com/VIKINGYFY/OpenWRT-CI) — 缓存脚本的原始思路。
- ZWRT 社区与板级调试贡献者（LED、USB、Wi-Fi 等实机验证与 issue 反馈）。
- 第三方 Actions：[actions/checkout](https://github.com/actions/checkout)、[actions/cache](https://github.com/actions/cache)、[actions/upload-artifact](https://github.com/actions/upload-artifact)、[actions/download-artifact](https://github.com/actions/download-artifact)、[softprops/action-gh-release](https://github.com/softprops/action-gh-release)、[mxschmitt/action-tmate](https://github.com/mxschmitt/action-tmate)、[Mattraks/delete-workflow-runs](https://github.com/Mattraks/delete-workflow-runs)、[dev-drprasad/delete-older-releases](https://github.com/dev-drprasad/delete-older-releases)。
