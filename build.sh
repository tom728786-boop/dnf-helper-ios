#!/bin/bash
# 构建 TrollStore 可直接安装的 IPA
set -euo pipefail

cd "$(dirname "$0")"

echo "==> 1/6 环境检查"
command -v xcodegen  >/dev/null 2>&1 || { echo "缺 xcodegen：brew install xcodegen"; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "缺 xcodebuild：装 Xcode"; exit 1; }

if command -v ldid >/dev/null 2>&1; then
  HAVE_LDID=1
else
  HAVE_LDID=0
  echo "    警告：未安装 ldid（brew install ldid），将跳过 entitlement 注入"
fi

echo "==> 2/6 生成工程"
xcodegen generate --spec project.yml

echo "==> 3/6 编译"
rm -rf build
xcodebuild \
  -project DnfHelper.xcodeproj \
  -scheme DnfHelper \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  ONLY_ACTIVE_ARCH=NO \
  ARCHS=arm64 \
  build

APP="build/Build/Products/Release-iphoneos/DnfHelper.app"
[ -d "$APP" ] || { echo "编译产物不存在：$APP"; exit 1; }

echo "==> 4/6 注入 entitlements"
if [ "$HAVE_LDID" = "1" ]; then
  ldid -SDnfHelper.entitlements "$APP/DnfHelper"
  echo "    完成"
else
  echo "    跳过（TrollStore 安装时仍会用自己的证书重签）"
fi

echo "==> 5/6 打包 IPA"
rm -rf Payload DnfHelper.ipa
mkdir -p Payload
cp -R "$APP" Payload/
zip -qry DnfHelper.ipa Payload
rm -rf Payload

echo "==> 6/6 完成"
ls -lh DnfHelper.ipa
