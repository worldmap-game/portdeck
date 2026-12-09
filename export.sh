#!/bin/bash
# export.sh <id|->  -> 書き出したフォルダのパス
export LANG="${LANG:-ja_JP.UTF-8}" LC_CTYPE="${LC_CTYPE:-UTF-8}"
ROOT="$HOME/PortDeck"; id="$1"
OUT="$HOME/Desktop/PortDeck Installer"; [ -e "$OUT" ] && OUT="$OUT $(date +%H%M%S)"
mkdir -p "$OUT/src" || exit 1
for f in PortDeck.swift VERSION update_repo portdeck install.sh README.md llms.txt add-game.sh launch.sh exeicon.pl runtime.sh kiosk.sh export.sh self-update.sh release.sh setup.command steamwebhelper-wrapper.exe steamwebhelper_wrapper.c; do
  [ -f "$ROOT/src/$f" ] && cp -p "$ROOT/src/$f" "$OUT/src/"
done
[ -f "$ROOT/VERSION" ] && cp -p "$ROOT/VERSION" "$OUT/VERSION"
[ -f "$ROOT/meta/update_repo" ] && [ ! -s "$OUT/src/update_repo" ] && cp -p "$ROOT/meta/update_repo" "$OUT/src/update_repo"
chmod 644 "$OUT/src/"* 2>/dev/null
chmod 755 "$OUT/src/portdeck" "$OUT/src/"*.sh "$OUT/src/setup.command" "$OUT/src/"*.exe 2>/dev/null
cp -p "$ROOT/src/setup.command" "$OUT/PortDeckセットアップ.command" && chmod 755 "$OUT/PortDeckセットアップ.command"
# セットアップ前に誤って直接起動されないよう、同梱バイナリは src/ 内に配置する
[ -d "$HOME/Applications/PortDeck.app" ] && ditto "$HOME/Applications/PortDeck.app" "$OUT/src/PortDeck.app"
if [ -n "$id" ] && [ "$id" != "-" ] && [ "$id" != "Steam" ] &&
   [ "$(cat "$ROOT/meta/$id/engine" 2>/dev/null)" != "steam" ] && [ -d "$ROOT/meta/$id/versions" ]; then
  ver=$(ls -1 "$ROOT/meta/$id/versions" | sort | tail -1)
  name=$(< "$ROOT/meta/$id/name")
  if [ -n "$ver" ] && [ -d "$ROOT/games/$id/$ver" ]; then
    mkdir -p "$OUT/games"
    ditto "$ROOT/games/$id/$ver" "$OUT/games/$name"
    chmod -R a+rX "$OUT/games/$name" 2>/dev/null
  fi
fi
find "$OUT" -name .DS_Store -delete 2>/dev/null
xattr -cr "$OUT" 2>/dev/null
echo "$OUT"
