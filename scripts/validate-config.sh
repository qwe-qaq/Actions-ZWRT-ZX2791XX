#!/usr/bin/env bash
# validate-config.sh —— defconfig 之后的配置闭环校验
#   硬失败（exit 1）：机型符号或 .targetinfo 缺 profile、关键包被剔除、DEVICE_PACKAGES 有包未选中；
#   其余（WiFi 分组 / 主题 / 可选包）只 warning。
#   用法: bash scripts/validate-config.sh <ow> <profile> <chip> <wifi_group> <theme> <wifi_stack> [package_config]

set -uo pipefail

OW="${1:-$PWD}"
PROFILE="${2:-}"
CHIP="${3:-auto}"
WIFI_GROUP="${4:-}"
THEME="${5:-argon}"
WIFI_STACK="${6:-}"
PACKAGE_CONFIG_FILE="${7:-${PACKAGE_CONFIG_FILE:-}}"

cd "$OW" || { echo "::error::无法进入 $OW"; exit 1; }

has_sym() { grep -qE "^${1}=${2}([[:space:]]|$)" .config; }
has_pkg() { has_sym "CONFIG_PACKAGE_${1}" "$2"; }

FAIL=0

if [ -z "$PROFILE" ]; then
  echo "::error::缺 profile 参数"
  exit 1
fi
if [ ! -f .config ]; then
  echo "::error::缺 .config —— defconfig 没跑成功，后续校验不可信"
  exit 1
fi

# subtarget 以 defconfig 后的 .config 为准（master 主线：zx279133 + zx279132）
CFG_SUBTARGET="$(sed -n 's/^CONFIG_TARGET_SUBTARGET="\(.*\)"$/\1/p' .config 2>/dev/null | head -1)"
SUBTARGET="${CFG_SUBTARGET:-${SUBTARGET:-zx279133}}"
echo "subtarget=${SUBTARGET}（chip=${CHIP}）"

# 1) 机型符号 + .targetinfo 双重校验
echo "===== 机型校验 ====="
if ! has_sym "CONFIG_TARGET_zte_${SUBTARGET}_DEVICE_${PROFILE}" y; then
  echo "::error::机型 ${PROFILE} 的符号在 defconfig 后被剔除 —— 检查 profile 名称、分支与 subtarget 是否匹配"
  grep -E "^CONFIG_TARGET_zte_${SUBTARGET}_DEVICE_" .config | head -10 || true
  exit 1
fi
if ! has_sym 'CONFIG_TARGET_zte' y || ! has_sym "CONFIG_TARGET_zte_${SUBTARGET}" y; then
  echo "::error::目标平台不是 ZTE SoCs / ${SUBTARGET} based boards"
  exit 1
fi

TI=tmp/.targetinfo
if [ ! -f "$TI" ]; then
  echo "::error::缺 $TI —— defconfig 没跑成功，后续校验不可信"
  exit 1
fi
if ! grep -qx "Target-Profile: DEVICE_${PROFILE}" "$TI"; then
  echo "::error::$TI 里没有 DEVICE_${PROFILE}，机型名或分支不对"
  echo "--- 可用的 Target-Profile（前 30 条）---"
  grep '^Target-Profile: ' "$TI" | head -30 || true
  exit 1
fi
echo "✅ 机型符号与 .targetinfo 均存在: ${PROFILE}（chip=${CHIP}）"

# 2) 关键包（target.mk DEFAULT_PACKAGES + image/Config.in select）
echo "===== 关键包校验 ====="
# master 主线用单体 kmod-nnp 取代 zte-npu / zte-fnoffload，且内核包集合有差异：
# 必备只放源码里确定存在的包，其余降级为 warning，避免跨分支误杀。
if [ -f package/kernel/nnp/Makefile ]; then
  echo "ℹ 检测到 NNP 微码栈（package/kernel/nnp）"
  MUST="kmod-nnp zte-core zx-sec-ctl"
  SHOULD="kmod-npu-tun kmod-nf-flow kmod-nft-offload kmod-tls libopenssl-devcrypto autocore luci-app-cpufreq"
else
  MUST="kmod-zte-npu kmod-zte-fnoffload zte-core zx-sec-ctl kmod-npu-tun kmod-nf-flow kmod-nft-offload"
  SHOULD="kmod-tls libopenssl-devcrypto autocore luci-app-cpufreq"
fi
MISSING=""
for p in $MUST; do
  if ! has_pkg "$p" y; then
    MISSING="$MISSING $p"
    echo "::error::关键包 ${p} 未启用"
    echo "  1) 元数据记录: $(grep -c "^Package: ${p}\$" tmp/.packageinfo 2>/dev/null || echo 0) 条"
    echo "  2) .config 里: $(grep -E "^(# )?CONFIG_PACKAGE_${p}[= ]" .config 2>/dev/null | head -1 || echo 无)"
  fi
done
if [ -n "$MISSING" ]; then
  echo "::error::缺失:$MISSING —— 多半是 feeds 没装全或 tmp/ 元数据陈旧（rm -rf tmp/ 后重跑 defconfig）"
  FAIL=1
else
  echo "✅ 必备包全部在 .config（${MUST// /, }）"
fi

for p in $SHOULD; do
  has_pkg "$p" y || echo "::warning::${p} 未启用（可选，界面/调优功能可能缺失）"
done

# 3) DEVICE_PACKAGES 闭环（减项 -pkg / pkg:variant / ~pkg）
echo "===== DEVICE_PACKAGES 闭环 ====="
DEVPKGS=$(awk -v p="DEVICE_${PROFILE}" '
  $0 == "Target-Profile: " p { f = 1; next }
  f && /^Target-Profile:/ { f = 0 }
  f && /^Target-Profile-Packages:/ { sub(/^Target-Profile-Packages:[ \t]*/, ""); print; exit }
' "$TI")

if [ -z "$DEVPKGS" ]; then
  echo "::warning::$TI 里找不到 DEVICE_${PROFILE} 的 Target-Profile-Packages（可能是仅内存版/纯 initramfs 机型）"
else
  REMOVED=" "
  for p in $DEVPKGS; do
    case "$p" in
      -*) rp="${p#-}"; rp="${rp%%:*}"; REMOVED="$REMOVED $rp " ;;
    esac
  done

  MISS_DEV=""; MOD_ONLY=""; SKIP_REMOVED=""; SKIP_DISABLED=""; CHK=0
  for p in $DEVPKGS; do
    case "$p" in -*) continue ;; esac
    p=${p%%:*}
    case "$p" in "~"*) p="${p#\~}" ;; esac
    # 被 theme / package_config / optional_packages 显式写成 is not set 的包是有意关闭，不算缺失
    if grep -qE "^# CONFIG_PACKAGE_${p} is not set" .config; then
      SKIP_DISABLED="$SKIP_DISABLED $p"
      continue
    fi
    case "$REMOVED" in
      *" $p "*)
        SKIP_REMOVED="$SKIP_REMOVED $p"
        continue
        ;;
    esac
    CHK=$(( CHK + 1 ))
    if has_pkg "$p" y; then
      continue
    elif has_pkg "$p" m; then
      MOD_ONLY="$MOD_ONLY $p"
    else
      MISS_DEV="$MISS_DEV $p"
    fi
  done

  [ -n "$SKIP_REMOVED" ] && echo "ℹ 被 -pkg 减掉、不计入闭环:$SKIP_REMOVED"
  [ -n "$SKIP_DISABLED" ] && echo "ℹ 显式关闭（is not set）、不计入闭环:$SKIP_DISABLED"
  [ -n "$MOD_ONLY" ] && echo "::warning::以下是 =m（只编包不默认安装）:$MOD_ONLY"
  if [ -n "$MISS_DEV" ]; then
    echo "::error::机型 ${PROFILE} 的 DEVICE_PACKAGES 有包没被选中:$MISS_DEV"
    for p in $MISS_DEV; do
      echo "▸ ${p}: 元数据 $(grep -c "^Package: ${p}\$" tmp/.packageinfo 2>/dev/null || true) 条 / 配置符号 $(grep -c "^config PACKAGE_${p}\$" tmp/.config-package.in 2>/dev/null || true) 条"
    done
    echo "::error::根治: rm -rf tmp/ 后重跑 defconfig；临时解: 用 optional_packages 输入补 CONFIG_PACKAGE_<包>=y"
    FAIL=1
  else
    echo "✅ 设备包校验通过（${CHK} 个 DEVICE_PACKAGES 全部能被编出来）"
  fi
fi

# 4) WiFi 分组一致性（只 warning，不硬失败）
if [ -n "$WIFI_GROUP" ]; then
  echo "===== WiFi 分组一致性（${WIFI_GROUP} / stack=${WIFI_STACK:-unknown}）====="
  MT76="kmod-mt7915e kmod-mt7916-firmware"
  ATH12K="kmod-ath12k ath12k-firmware-qcn9274"
  MT7996="kmod-mt7996e kmod-mt7990-firmware"
  COMMON="wpad-openssl zte-wlan-caldata kmod-mac80211 kmod-cfg80211 iw iwinfo"

  count_hit() {
    local n=0 q
    for q in $1; do has_pkg "$q" y && n=$((n + 1)); done
    echo "$n"
  }
  list_hit() {
    local out="" q
    for q in $1; do has_pkg "$q" y && out="$out $q"; done
    echo "$out"
  }
  cross_check() {   # $1=不该出现的符号串  $2=该栈名字
    local n; n="$(count_hit "$1")"
    if [ "$n" -gt 0 ]; then
      echo "::warning::${WIFI_GROUP} 组的 .config 里出现了 ${2} 栈符号（${n} 个），两套无线栈不应混用"
      echo "::warning:: · 多半是用错了 extra-*.config 或误勾选；可核对 extra_config 与 defconfig 的 WARNING: 汇总"
    else
      echo "✅ ${WIFI_GROUP} 组未混入 ${2} 栈符号"
    fi
  }
  core_check() {    # $1=本组核心符号串  $2=栈名字
    local n; n="$(count_hit "$1")"
    if [ "$n" -eq 0 ]; then
      echo "::warning::defconfig 后未检出 ${2} 核心驱动符号"
      echo "::warning:: · CI 侧已按组强制写入 WIFI_FORCE 符号，被剔除属上游机型/源码行为，不做机型特判"
      echo "::warning:: · 可核对 tmp/.targetinfo 的 Target-Profile-Packages 与 defconfig 的 WARNING: 汇总"
    else
      echo "✅ ${WIFI_GROUP} 组无线栈已装配（命中 ${n} 个核心符号）"
    fi
  }

  case "$WIFI_GROUP" in
    nowifi)
      HIT="$(list_hit "$MT76 $ATH12K $MT7996 $COMMON")"
      if [ -n "$HIT" ]; then
        echo "::warning::不带 WiFi 机型的 .config 里出现了无线包:$HIT"
        echo "::warning::多半是用错了 extra-wifi6 / extra-wifi7-*.config 或误勾选；这些包会被 defconfig 剔除或徒增镜像体积"
      else
        echo "✅ 不带 WiFi 机型未引入无线包"
      fi
      ;;
    wifi6)
      cross_check "$ATH12K $MT7996" "ath12k/mt7996e"
      core_check "kmod-mt7915e wpad-openssl" "mt76"
      ;;
    wifi7)
      cross_check "$MT76" "mt76"
      if [ "$WIFI_STACK" = "mt7996e" ]; then
        core_check "kmod-mt7996e wpad-openssl" "mt7996e"
      else
        core_check "kmod-ath12k wpad-openssl" "ath12k"
      fi
      ;;
    *)
      echo "::warning::未知的 WiFi 分组 '$WIFI_GROUP'，跳过一致性检查"
      ;;
  esac
fi

# 5) 主题一致性（被上游 select 拉回给 warning）
echo "===== 主题一致性（${THEME}）====="
case "$THEME" in
  argon|design|aerowrt|bootstrap|none) ;;
  *) echo "::warning::未知 theme='${THEME}'，按 argon 校验"; THEME=argon ;;
esac
for t in argon design aerowrt; do
  want=n
  [ "$THEME" = "$t" ] && want=y
  if [ "$want" = 'y' ]; then
    if has_pkg "luci-theme-${t}" y; then echo "✅ luci-theme-${t}=y（已选中）"
    else echo "::warning::theme=${t} 但 defconfig 后 luci-theme-${t} 未启用，检查 feeds 是否完整"; fi
  else
    if has_pkg "luci-theme-${t}" y; then
      echo "::warning::luci-theme-${t} 仍为 =y（期望关闭），可能由上游 DEVICE_PACKAGES/select 拉回"
    else
      echo "✅ luci-theme-${t} 已关闭"
    fi
  fi
done
if [ "$THEME" = 'bootstrap' ] && ! has_pkg luci-theme-bootstrap y; then
  echo "::warning::theme=bootstrap 但 luci-theme-bootstrap 未启用"
fi

# 6) 可选包 diffconfig 复核：逐个点名被 defconfig 剔除的 =y 符号
if [ -n "$PACKAGE_CONFIG_FILE" ] && [ "$PACKAGE_CONFIG_FILE" != 'none' ]; then
  PCFG="${GITHUB_WORKSPACE:-}/$PACKAGE_CONFIG_FILE"
  [ -f "$PCFG" ] || PCFG="$PACKAGE_CONFIG_FILE"
  if [ -f "$PCFG" ]; then
    echo "===== 可选包 diffconfig 展开复核（${PACKAGE_CONFIG_FILE}）====="
    HIT=0; MISS=0
    while IFS= read -r sym; do
      [ -n "$sym" ] || continue
      if has_sym "$sym" y; then
        HIT=$((HIT + 1))
      else
        echo "::warning::${PACKAGE_CONFIG_FILE} 里 ${sym}=y 在 defconfig 后未存活：上游缺此包、依赖不满足或当前机型不适用，见 defconfig 的 WARNING 汇总"
        MISS=$((MISS + 1))
      fi
    done < <(grep -E '^CONFIG_[A-Za-z0-9_-]+=y' "$PCFG" | sed -E 's/=y.*//')
    echo "✅ 可选包: ${HIT} 个 =y 已生效，${MISS} 个被剔除"
    [ "$HIT" -gt 0 ] && echo "::notice::可选包 diffconfig 生效 ${HIT} 项（${PACKAGE_CONFIG_FILE}）"
  else
    echo "::warning::找不到可选包 diffconfig: $PCFG，跳过展开复核"
  fi
else
  echo "ℹ package_config=none，跳过可选包展开复核"
fi

# 7) 自检链路提示（CI 只能静态检查，实机命令写进 Summary）
{
  echo "===== ZFP V4.0 自检链路 ====="
  if grep -qE '^CONFIG_PACKAGE_(zte-core|zwrt-ppu-selftest)=y' .config; then
    echo "✅ zte-core / zwrt-ppu-selftest 链路在 .config 里"
  else
    echo "::warning::未检出自检相关包符号，刷机后请确认 /usr/sbin/zwrt-ppu-selftest 是否存在"
  fi
  {
    echo ""
    echo "### 实机自检（刷机后执行，CI 无法替代）"
    echo ""
    echo '```bash'
    echo 'zwrt-ppu-selftest --all'
    echo 'zwrt-ppu-selftest --all --json'
    echo '```'
    echo ""
    echo "> 提 Issue 前请自行脱敏（SN / LOID / PPPoE / 公网 IP / MAC 后三段）。"
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}" 2>/dev/null || true
}

echo "CONFIG_TARGET_BOARD=$(grep '^CONFIG_TARGET_BOARD=' .config | cut -d'"' -f2)"
echo "CONFIG_TARGET_SUBTARGET=$(grep '^CONFIG_TARGET_SUBTARGET=' .config | cut -d'"' -f2)"

if [ "$FAIL" -ne 0 ]; then
  echo "::error::配置校验未通过，终止构建（避免几小时后报不相干的错）"
  exit 1
fi
echo "✅ 配置校验全部通过"
exit 0
