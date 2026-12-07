#!/bin/bash
# 把 xcodebuild 的 xcarchive 打包成可侧载的 LiveContainer.ipa
# 用法: bash ci/make-ipa.sh <xcarchive 路径> <输出 ipa 绝对路径>
set -euo pipefail

ARCHIVE="${1:-build/LiveContainer.xcarchive}"
OUT="${2:-$PWD/LiveContainer.ipa}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ARCHIVE/Products/Applications/LiveContainer.app"

if [ ! -d "$APP" ]; then
  echo "找不到 $APP，Products 目录内容："
  ls -R "$ARCHIVE/Products" 2>/dev/null | head -40
  exit 1
fi

WORK="$ROOT/build/ipa"
rm -rf "$WORK"
mkdir -p "$WORK/Payload"
cp -R "$APP" "$WORK/Payload/LiveContainer.app"

cd "$WORK"

# Xcode 构建时用 $(...) 变量填充 entitlement，这里替换成固定值。
# 侧载时 SideStore/AltStore 会用自己证书重新签名，值不重要，键集合才重要。
ENT_OUT="$WORK/entitlements.plist"
sed -e 's|\$(DEVELOPMENT_TEAM)|TEAMID0000|g' \
    -e 's|\$(APP_GROUP_SIDESTORE)|group.com.SideStore.SideStore|g' \
    -e 's|\$(APP_GROUP_ALTSTORE)|group.com.rileytestut.AltStore|g' \
    -e 's|\$(PRODUCT_BUNDLE_IDENTIFIER)|com.kdt.livecontainer|g' \
    -e 's|\$(AppIdentifierPrefix)|TEAMID0000.|g' \
    "$ROOT/entitlements.xml" > "$ENT_OUT"

sign_file() {
  # $1 = 待签名文件, $2 = entitlements（可空）
  local f="$1"
  local ent="${2:-}"
  if [ -n "$ent" ] && [ -f "$ent" ]; then
    codesign --force --sign - --timestamp=none --entitlements "$ent" "$f" >/dev/null 2>&1 && return 0
  fi
  codesign --force --sign - --timestamp=none "$f" >/dev/null 2>&1 && return 0
  echo "  ! 签名失败（忽略）: $f"
  return 0
}

echo "== 签名嵌套动态库 / 框架 =="
find Payload -type f \( -name "*.dylib" -o -path "*.framework/*" \) | while read -r f; do
  if file "$f" | grep -q "Mach-O"; then
    sign_file "$f"
  fi
done

echo "== 签名扩展 =="
for appex in Payload/LiveContainer.app/PlugIns/*.appex; do
  [ -d "$appex" ] || continue
  name="$(basename "$appex" .appex)"
  ent=""
  case "$name" in
    ShareExtension|JITHelper) ent="$ROOT/ShareExtension/ShareExtension.entitlements" ;;
    LiveProcess) ent="$ROOT/LiveProcess/LiveProcess.entitlements" ;;
    LaunchAppExtension) ent="$ROOT/LaunchAppExtension/LaunchAppExtension.entitlements" ;;
  esac
  echo "  - $name"
  sign_file "$appex" "$ent"
done

echo "== 签名主程序（带内存扩展 / JIT entitlements）=="
sign_file "Payload/LiveContainer.app" "$ENT_OUT"

if codesign -d --entitlements :- "Payload/LiveContainer.app" > /dev/null 2>&1; then
  echo "  主程序已签名，entitlements 已嵌入"
else
  echo "  ! 主程序签名未生效，继续打包（SideStore 安装时会重新签名）"
fi

echo "== 压缩 =="
rm -f "$OUT"
zip -qry "$OUT" Payload -x "*/__MACOSX/*" -x "*.DS_Store" -x "._*"
echo "完成: $OUT ($(du -h "$OUT" | cut -f1))"
