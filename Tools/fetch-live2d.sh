#!/usr/bin/env bash
# Fetch the Live2D runtime and sample characters onto this machine.
#
# None of it lives in the repository, for two separate reasons. Cubism Core is proprietary —
# Live2D's own repositories do not carry it either, they tell you to download it — and the sample
# characters are Live2D's artwork, not ours to redistribute. What the repo does carry is the page
# that drives them, which is the only part we wrote.
#
# Run once:  ./Tools/fetch-live2d.sh
# Then:      pick a Live2D character in Settings, or right-click the pet.
#
# Licence, since it is the first question: individuals and businesses under ¥10M annual revenue are
# exempt from the Cubism publication licence, and the licence is only triggered by publishing at
# all. Building and running it locally costs nothing and signs nothing.
set -euo pipefail

SDK_URL="https://cubism.live2d.com/sdk-web/bin/CubismSdkForWeb-5-r.4.zip"
PIXI_URL="https://cdn.jsdelivr.net/npm/pixi.js@6.5.10/dist/browser/pixi.min.js"
BRIDGE_BASE="https://cdn.jsdelivr.net/npm/pixi-live2d-display@0.4.0/dist"

ROOT="$HOME/Library/Application Support/Hearo/Live2D"
LIB="$ROOT/lib"
MODELS="$ROOT/model"

if [[ -f "$LIB/live2dcubismcore.min.js" && -f "$LIB/cubism4.min.js" && -d "$MODELS" ]]; then
  echo "已经装好了：$ROOT"
  echo "角色：$(ls "$MODELS" 2>/dev/null | tr '\n' ' ')"
  echo "要重新下载就先删掉那个目录。"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$LIB" "$MODELS"

echo "下载 Cubism SDK for Web（约 19MB）…"
curl -fL --progress-bar -o "$WORK/sdk.zip" "$SDK_URL"
unzip -q "$WORK/sdk.zip" -d "$WORK/sdk"
SDK_DIR="$(find "$WORK/sdk" -maxdepth 1 -type d -name 'CubismSdkForWeb-*' | head -1)"
if [[ -z "$SDK_DIR" ]]; then
  echo "SDK 解开之后找不到预期的目录——下载地址可能变了版本号。" >&2
  echo "去 https://www.live2d.com/download/cubism-sdk/download-web/ 看当前版本。" >&2
  exit 1
fi

cp "$SDK_DIR/Core/live2dcubismcore.min.js" "$LIB/"
# Every sample character, not a chosen one: which of them looks right on someone's desk is not a
# decision this script gets to make.
for dir in "$SDK_DIR"/Samples/Resources/*/; do
  name="$(basename "$dir")"
  [[ -f "$dir/$name.model3.json" ]] || continue
  # ${dir%/} strips the trailing slash. With it, cp -R copies the *contents* rather than the
  # directory, and seven characters land flattened on top of each other in one folder.
  cp -R "${dir%/}" "$MODELS/"
done

echo "下载渲染层（PIXI + pixi-live2d-display，都是 MIT）…"
curl -fsSL -o "$LIB/pixi.min.js" "$PIXI_URL"
# Both builds. Which one the page loads depends on whether you have supplied the Cubism 2 runtime;
# the combined build refuses to start without it, even for modern models.
curl -fsSL -o "$LIB/cubism4.min.js" "$BRIDGE_BASE/cubism4.min.js"
curl -fsSL -o "$LIB/index.min.js" "$BRIDGE_BASE/index.min.js"

echo
echo "好了：$ROOT"
echo "角色：$(ls "$MODELS" | tr '\n' ' ')"
echo "在设置里选一个 Live2D 角色，或者右键点桌宠。"
echo
echo "Cubism 2 的老模型（.moc + x.model.json）也读得了，但需要 live2d.min.js —— Live2D 从"
echo "2019 年起就不再提供它，所以这个脚本不去第三方镜像拿。你自己弄到的话，放进："
echo "  $LIB/live2d.min.js"
