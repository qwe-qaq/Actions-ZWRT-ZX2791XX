#!/bin/bash
# diy-part2.sh —— 默认值定制：时区 / 固件版本构建者后缀（cwd = ZWRT 源码根，.config 已生成）
#   config_generate 默认值 + uci-defaults 兜底 + zoneinfo-asia；不改 WiFi / 加密
#   LuCI 固件版本显示末尾追加 "by <构建者标识> <构建时间>"（格式与 ImmortalWrt 一致）
#   （ZWRT 的无线栈与内核由 target 决定，三套无线栈统一写死反而破坏默认配置）。

set -uo pipefail

echo "=========================================="
echo "默认值定制：时区 / 时区数据库 (diy-part2.sh)"
echo "=========================================="

FW_AUTHOR="${FW_AUTHOR:-qwe}"
FW_BUILD_TIME="${FW_BUILD_TIME:-}"
FW_DESC_SUFFIX="${FW_DESC_SUFFIX:-}"
[ -z "$FW_BUILD_TIME" ] && FW_BUILD_TIME="$(TZ="${TZ:-Asia/Shanghai}" date '+%Y-%m-%d %H:%M')"
[ -z "$FW_DESC_SUFFIX" ] && FW_DESC_SUFFIX="by ${FW_AUTHOR} ${FW_BUILD_TIME}"
echo "构建者标识: ${FW_DESC_SUFFIX}（追加到 LuCI 固件版本显示末尾）"

# 1. config_generate 默认值（首次开机生成的 /etc/config/system）
CFG="package/base-files/files/bin/config_generate"
if [ -f "$CFG" ]; then
  # 兼容两种写法：option timezone 行与 uci set 调用
  sed -i "s/option timezone .*/option timezone 'CST-8'/" "$CFG"
  sed -i "s/option zonename .*/option zonename 'Asia\/Shanghai'/" "$CFG"
  sed -i "s|set system@system\[-1\].timezone='GMT0'|set system.@system[-1].timezone='CST-8'|" "$CFG"
  if grep -q "CST-8" "$CFG"; then
    echo "✅ config_generate 默认时区 -> CST-8 / Asia/Shanghai"
  else
    echo "::warning::config_generate 未匹配到时区行，跳过默认值修改（运行期仍由 uci-defaults 兜底）"
  fi
else
  echo "::warning::未找到 $CFG，跳过默认值修改"
fi

# 2. uci-defaults：保留旧配置升级时也强制刷成中国时区
mkdir -p files/etc/uci-defaults
cat > files/etc/uci-defaults/99-timezone-cn <<'EOF'
#!/bin/sh
uci -q batch <<'UCI'
set system.@system[0].zonename='Asia/Shanghai'
set system.@system[0].timezone='CST-8'
commit system
UCI
exit 0
EOF
chmod +x files/etc/uci-defaults/99-timezone-cn
echo "✅ uci-defaults 时区脚本已写入"

# 3. 亚洲时区数据库（LuCI 显示与切换时区需要）
if [ -f .config ]; then
  sed -i '/^CONFIG_PACKAGE_zoneinfo-asia=/d; /^# CONFIG_PACKAGE_zoneinfo-asia is not set/d' .config
  echo "CONFIG_PACKAGE_zoneinfo-asia=y" >> .config
  echo "✅ zoneinfo-asia 已加入 .config"
fi

# 4. 固件版本显示：在 LuCI「固件版本」行末尾追加 by <作者> <时间>
#    该行渲染为 "<DISTRIB_DESCRIPTION> / <LuCI 版本> <分支>"，改成在其末尾追加后缀，
#    效果类似：ZWRT 25.12-SNAPSHOT r... / LuCI (HEAD detached at ...) branch ... by qwe 2026-12-31 12:00
STATUS_JS="$(find feeds package -path '*luci-mod-status*view/status/include/10_system.js' 2>/dev/null | head -1 || true)"
if [ -n "$STATUS_JS" ] && [ -f "$STATUS_JS" ]; then
  FW_DESC_SUFFIX="$FW_DESC_SUFFIX" python3 - "$STATUS_JS" <<'PY' || echo "::warning::LuCI 固件版本后缀未写入，构建继续"
import os, re, sys

path = sys.argv[1]
src = open(path, encoding='utf-8').read()
suffix = os.environ.get('FW_DESC_SUFFIX', '')
if not suffix:
    sys.exit(0)
if suffix in src:
    print('ℹ LuCI 固件版本后缀已存在，跳过')
    sys.exit(0)

# 兼容两种 LuCI 概览页写法：
#   旧版: _('Firmware Version'), (L.isObject(boardinfo.release) ? ...) + (luciversion || ''),
#   25.12: _('Firmware Version'), [firmware, luciversion.branch].filter(Boolean).join(' / '),
# 统一在「Firmware Version」那一行的表达式末尾追加 ' by <作者> <时间>'，括号包起原表达式避免优先级问题
pat = re.compile(r"^(\s*_\((['\"])Firmware Version\2\)\s*,\s*)(.+?)(,?)\s*$")
esc = suffix.replace('\\', '\\\\').replace("'", "\\'")
lines = src.splitlines(keepends=True)
patched = False
for i, line in enumerate(lines):
    body = line.rstrip('\r\n')
    nl = line[len(body):]
    m = pat.match(body)
    if not m:
        continue
    expr = m.group(3).strip()
    lines[i] = "%s(%s) + ' %s'%s%s" % (m.group(1), expr, esc, m.group(4), nl)
    patched = True
    break

if not patched:
    print('::warning::未匹配到 LuCI 固件版本渲染行，跳过后缀追加', file=sys.stderr)
    sys.exit(2)
open(path, 'w', encoding='utf-8').write(''.join(lines))
print('✅ LuCI 固件版本后缀已写入:', suffix)
PY
else
  echo "::warning::未找到 luci-mod-status 的 10_system.js，跳过后缀追加"
fi

echo "✅ diy-part2.sh 完成"
exit 0
