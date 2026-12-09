#!/bin/bash
# PortDeck セットアップ v1 (旧 MacWine からの自動引き継ぎ対応)
export LANG="${LANG:-ja_JP.UTF-8}" LC_CTYPE="${LC_CTYPE:-UTF-8}"
ROOT="$HOME/PortDeck"; OLD_ROOT="$HOME/MacWine"
DIR="$(cd "$(dirname "$0")" && pwd)"
TOOLS="portdeck install.sh add-game.sh launch.sh exeicon.pl runtime.sh kiosk.sh export.sh self-update.sh release.sh steamwebhelper-wrapper.exe"

# 0-a. 旧 ~/MacWine 環境があれば再ダウンロード無しで ~/PortDeck へ自動移行する
migrated_from_macwine=0
if [ -d "$OLD_ROOT" ] && [ ! -L "$OLD_ROOT" ]; then
  osascript -e 'tell application id "local.macwine.launcher" to quit' 2>/dev/null
  # 旧環境で動いている wineserver があれば安全に停止
  for wp in "$OLD_ROOT"/runtimes/*/wine_path; do
    [ -f "$wp" ] || continue
    wbin=$(< "$wp")
    for pf in "$OLD_ROOT"/prefixes/*; do
      [ -d "$pf" ] && WINEPREFIX="$pf" "${wbin%/*}/wineserver" -k 2>/dev/null
    done
  done
  if [ ! -e "$ROOT" ]; then
    mv "$OLD_ROOT" "$ROOT"
  else
    mkdir -p "$ROOT"
    for sub in games prefixes meta runtimes captures dxvk cache logs; do
      if [ -d "$OLD_ROOT/$sub" ] && [ ! -d "$ROOT/$sub" ]; then
        mv "$OLD_ROOT/$sub" "$ROOT/$sub"
      fi
    done
    mkdir -p "$ROOT/_old"
    mv "$OLD_ROOT" "$ROOT/_old/MacWine-legacy-$$"
  fi
  case "$DIR" in
    "$OLD_ROOT"*) DIR="$ROOT${DIR#"$OLD_ROOT"}" ;;
  esac
  # 保存済み絶対パス (wine_path / steam_dir / wrapper) を ~/PortDeck に書き換え
  for pf in "$ROOT"/runtimes/*/wine_path "$ROOT"/meta/*/steam_dir "$ROOT"/meta/*/wrapper; do
    [ -f "$pf" ] || continue
    OLD_R="$OLD_ROOT" NEW_R="$ROOT" perl -pi -e 's{\Q$ENV{OLD_R}\E/}{$ENV{NEW_R}/}g; s{/Applications/MacWine Games/}{/Applications/PortDeck Games/}g' "$pf"
  done
  rm -rf "$HOME/Applications/MacWine.app" "$HOME/Applications/MacWine Games" "$ROOT/src/MacWine.swift" "$ROOT/src/MacWine.v3.swift.bak" 2>/dev/null
  OLD_AGENT="$HOME/Library/LaunchAgents/local.macwine.kiosk.plist"
  NEW_AGENT="$HOME/Library/LaunchAgents/local.portdeck.kiosk.plist"
  if [ -f "$OLD_AGENT" ]; then
    OLD_R="$OLD_ROOT" NEW_R="$ROOT" perl -pe 's{local\.macwine\.kiosk}{local.portdeck.kiosk}g; s{\Q$ENV{OLD_R}\E/}{$ENV{NEW_R}/}g' "$OLD_AGENT" > "$NEW_AGENT"
    rm -f "$OLD_AGENT"
  fi
  migrated_from_macwine=1
fi

mkdir -p "$ROOT"/{games,prefixes,meta,logs,bin,src,runtimes} "$HOME/Applications/PortDeck Games"
SETUP_LOG="$ROOT/logs/setup.log"
if [ -f "$SETUP_LOG" ] && [ "$(stat -f %z "$SETUP_LOG" 2>/dev/null || echo 0)" -gt 1048576 ]; then
  mv -f "$SETUP_LOG" "$SETUP_LOG.old"
fi
exec > >(tee -a "$SETUP_LOG") 2>&1
ARCH="$(uname -m)"
echo "=== PortDeck setup $(date) / macOS $(sw_vers -productVersion) $ARCH ==="
[ "$migrated_from_macwine" = 1 ] && echo "      旧 MacWine のデータを PortDeck に引き継ぎました"

# 0-b. インストーラーまたはソースリポジトリから実行された場合は同梱のソースを使う
SRC_BUNDLE=""
if [ -d "$DIR/src" ] && [ "$DIR/src" != "$ROOT/src" ]; then
  SRC_BUNDLE="$DIR/src"
elif [ -f "$DIR/PortDeck.swift" ] && [ "$DIR" != "$ROOT/src" ]; then
  SRC_BUNDLE="$DIR"
fi
if [ -n "$SRC_BUNDLE" ]; then
  xattr -dr com.apple.quarantine "$DIR" 2>/dev/null
  prev_repo=""
  [ -f "$ROOT/src/update_repo" ] && IFS= read -r prev_repo < "$ROOT/src/update_repo" || true
  for sf in "$SRC_BUNDLE/"*; do
    [ -f "$sf" ] && cp -p "$sf" "$ROOT/src/"
  done
  if [ -d "$SRC_BUNDLE/PortDeck.app" ]; then
    rm -rf "$ROOT/src/PortDeck.app"
    ditto "$SRC_BUNDLE/PortDeck.app" "$ROOT/src/PortDeck.app"
  fi
  [ -n "$prev_repo" ] && [ ! -s "$ROOT/src/update_repo" ] && printf '%s\n' "$prev_repo" > "$ROOT/src/update_repo"
  chmod -R u+rwX "$ROOT/src" 2>/dev/null
fi
[ -f "$DIR/VERSION" ] && [ ! "$DIR/VERSION" -ef "$ROOT/VERSION" ] && cp -p "$DIR/VERSION" "$ROOT/VERSION"
[ ! -f "$ROOT/VERSION" ] && [ -f "$ROOT/src/VERSION" ] && cp -p "$ROOT/src/VERSION" "$ROOT/VERSION"
[ -f "$ROOT/VERSION" ] || echo "1.0.0" > "$ROOT/VERSION"
[ "$0" -ef "$ROOT/src/setup.command" ] || cp -p "$0" "$ROOT/src/setup.command"

# 1. Rosetta (Apple Silicon のみ・まず sudo なしで試行し、必要な場合のみ sudo を使う)
if [ "$ARCH" != "arm64" ] || /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
  echo "[1/6] Rosetta OK"
else
  echo "[1/6] Rosetta をインストールします"
  if ! /usr/sbin/softwareupdate --install-rosetta --agree-to-license 2>/dev/null; then
    echo "      Macのパスワードを入力してください"
    sudo /usr/sbin/softwareupdate --install-rosetta --agree-to-license || { echo "Rosetta 失敗"; exit 1; }
  fi
fi

# 2. ツール
echo "[2/6] ツールを配置"
for f in $TOOLS; do
  if [ ! -f "$ROOT/src/$f" ]; then
    case "$f" in portdeck|install.sh) continue ;; esac
    echo "$ROOT/src/$f がありません"; exit 1
  fi
  cp -p "$ROOT/src/$f" "$ROOT/bin/$f"
done
[ -f "$ROOT/src/update_repo" ] && cp -p "$ROOT/src/update_repo" "$ROOT/bin/update_repo"
chmod 755 "$ROOT/bin/portdeck" "$ROOT/bin/"*.sh "$ROOT/bin/"*.exe 2>/dev/null
chmod 644 "$ROOT/bin/exeicon.pl" 2>/dev/null
rm -f "$ROOT/bin/droplet.applescript"
if [ -x "$ROOT/bin/portdeck" ] && mkdir -p "$HOME/.local/bin" 2>/dev/null && [ -w "$HOME/.local/bin" ]; then
  ln -sf "$ROOT/bin/portdeck" "$HOME/.local/bin/portdeck"
fi

# 3. エンジン
echo "[3/6] エンジン"
/bin/bash "$ROOT/bin/runtime.sh" migrate
if [ "${PORTDECK_SKIP_ENGINE:-0}" = "1" ] && [ ! -f "$ROOT/runtimes/default" ]; then
  echo "      スキップ（後で portdeck engine またはアプリ内から取得します）"
else
  if [ ! -f "$ROOT/runtimes/default" ]; then
    echo "      ダウンロード中（数分かかります）…"
    /bin/bash "$ROOT/bin/runtime.sh" update || { echo "エンジンの取得に失敗"; tail -5 "$ROOT/logs/runtime.log"; exit 1; }
  fi
  echo "      $(< "$ROOT/runtimes/$(< "$ROOT/runtimes/default")/label")"
  if [ -d "$ROOT/meta/Steam" ] && [ ! -f "$ROOT/runtimes/steam_default" ]; then
    sd_cur=$(cat "$ROOT/meta/Steam/steam_dir" 2>/dev/null)
    rt_cur=$(cat "$ROOT/meta/Steam/runtime" 2>/dev/null)
    # 既にログイン済みかつ有効なエンジンが設定されていれば、移行時に不要な再ダウンロードを行わない
    if [ ! -f "$sd_cur/config/loginusers.vdf" ] || [ ! -f "$ROOT/runtimes/$rt_cur/wine_path" ]; then
      echo "      Steam 用 Wine + DXMT を追加中（数分かかります）…"
      r=$(/bin/bash "$ROOT/bin/runtime.sh" install-wine) && w="${r#* }" &&
      r2=$(/bin/bash "$ROOT/bin/runtime.sh" install-dxmt "$w") && d="${r2#* }" && echo "$d" > "$ROOT/runtimes/steam_default" \
        && echo "      $(< "$ROOT/runtimes/$d/label")" || { echo "      追加に失敗: $r $r2"; tail -8 "$ROOT/logs/runtime.log"; }
    fi
  fi
fi

# 4. 既存データ・ショートカットアプリを確認
echo "[4/6] データを確認"
/bin/bash "$ROOT/bin/add-game.sh" migrate | while IFS= read -r id; do
  [ -n "$id" ] && /bin/bash "$ROOT/bin/add-game.sh" app "$id" >/dev/null && echo "      $id"
done
for m in "$ROOT/meta"/*; do
  [ -d "$m/versions" ] || continue
  gid=$(basename "$m")
  wpath=""
  [ -f "$m/wrapper" ] && IFS= read -r wpath < "$m/wrapper" || true
  if [ "$migrated_from_macwine" = 1 ] || [ -z "$wpath" ] || [ ! -d "$wpath" ]; then
    /bin/bash "$ROOT/bin/add-game.sh" app "$gid" >/dev/null 2>&1 && echo "      shortcut: $gid"
  fi
done
/bin/bash "$ROOT/bin/runtime.sh" migrate

# Steam：まだログインしていなければ新しいエンジンへ載せ替え
if [ -d "$ROOT/meta/Steam" ] && [ -f "$ROOT/runtimes/steam_default" ]; then
  sd=$(cat "$ROOT/meta/Steam/steam_dir" 2>/dev/null)
  if [ "$(cat "$ROOT/meta/Steam/runtime" 2>/dev/null)" != "$(< "$ROOT/runtimes/steam_default")" ] && [ ! -f "$sd/config/loginusers.vdf" ]; then
    echo "      Steam を新しいエンジンへ入れ直し中…"
    /bin/bash "$ROOT/bin/add-game.sh" steam-install >/dev/null && /bin/bash "$ROOT/bin/add-game.sh" app Steam >/dev/null && echo "      Steam: $(< "$ROOT/runtimes/$(< "$ROOT/meta/Steam/runtime")/label")"
  fi
fi

# 5. ランチャー (xcrun swiftc が使えれば Universal ビルド、失敗または未導入なら同梱 PortDeck.app にフォールバック)
echo "[5/6] PortDeck.app"
osascript -e 'tell application id "local.portdeck.launcher" to quit' 2>/dev/null
VER=$(< "$ROOT/VERSION"); VER="${VER:-1.0.0}"
B="$ROOT/build/PortDeck.app"; rm -rf "$ROOT/build"
built_app=0
if xcrun --find swiftc >/dev/null 2>&1; then
  mkdir -p "$B/Contents/MacOS" "$B/Contents/Resources"
  if xcrun swiftc -O -parse-as-library -target "arm64-apple-macos14.0" -o "$ROOT/build/PortDeck-arm64" "$ROOT/src/PortDeck.swift" 2>/dev/null &&
     xcrun swiftc -O -parse-as-library -target "x86_64-apple-macos14.0" -o "$ROOT/build/PortDeck-x86_64" "$ROOT/src/PortDeck.swift" 2>/dev/null &&
     lipo -create -output "$B/Contents/MacOS/PortDeck" "$ROOT/build/PortDeck-arm64" "$ROOT/build/PortDeck-x86_64" 2>/dev/null; then
    rm -f "$ROOT/build/PortDeck-arm64" "$ROOT/build/PortDeck-x86_64"
    built_app=1
  elif xcrun swiftc -O -parse-as-library -target "${ARCH}-apple-macos14.0" -o "$B/Contents/MacOS/PortDeck" "$ROOT/src/PortDeck.swift" 2>/dev/null; then
    built_app=1
  else
    rm -rf "$B"
  fi
  if [ "$built_app" = 1 ]; then
    cat > "$B/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PortDeck</string>
<key>CFBundleIdentifier</key><string>local.portdeck.launcher</string>
<key>CFBundleName</key><string>PortDeck</string>
<key>CFBundleDisplayName</key><string>PortDeck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VER</string>
<key>CFBundleVersion</key><string>$VER</string>
<key>CFBundleDevelopmentRegion</key><string>ja</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key>
<array><dict>
  <key>CFBundleTypeName</key><string>Windows Game</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key>
  <array><string>public.zip-archive</string><string>public.folder</string><string>com.microsoft.windows-executable</string></array>
</dict></array>
</dict></plist>
PLIST
  fi
fi
if [ "$built_app" = 0 ]; then
  bundled_app=""
  for cand in "$DIR/src/PortDeck.app" "$DIR/PortDeck.app" "$ROOT/src/PortDeck.app"; do
    if [ -d "$cand" ]; then bundled_app="$cand"; break; fi
  done
  if [ -n "$bundled_app" ]; then
    echo "      同梱のアプリを使います"
    mkdir -p "$ROOT/build"
    ditto "$bundled_app" "$B"
  else
    echo "開発ツール（Command Line Tools）が必要です。ダイアログからインストールして、終わったらもう一度このファイルを開いてください。"
    xcode-select --install; exit 1
  fi
fi
find "$B" -name .DS_Store -delete 2>/dev/null
chmod +x "$B/Contents/MacOS/PortDeck" 2>/dev/null
xattr -cr "$B" 2>/dev/null
codesign --force --sign - "$B" 2>/dev/null

rm -rf "$HOME/Applications/PortDeck.app"; mv "$B" "$HOME/Applications/PortDeck.app"; rm -rf "$ROOT/build"
xattr -cr "$HOME/Applications/PortDeck.app" 2>/dev/null
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$HOME/Applications/PortDeck.app" 2>/dev/null

# 6. 同梱ゲームの取り込み
if [ -d "$DIR/games" ]; then
  echo "[6/6] 同梱ゲームを取り込み"
  for g in "$DIR/games"/*; do
    [ -e "$g" ] || continue
    case "$(basename "$g")" in .*) continue ;; esac
    if [ ! -d "$g" ]; then
      case "$g" in *.zip|*.ZIP|*.exe|*.EXE) ;; *) continue ;; esac
    fi
    r=$(/bin/bash "$ROOT/bin/add-game.sh" import "$g") || { echo "      失敗: $r"; continue; }
    id="${r%%	*}"; /bin/bash "$ROOT/bin/add-game.sh" prefix "$id" && /bin/bash "$ROOT/bin/add-game.sh" app "$id" >/dev/null && echo "      $id"
  done
else
  echo "[6/6] 起動"
fi
if [ "${PORTDECK_NO_OPEN:-0}" != "1" ]; then
  open "$HOME/Applications/PortDeck.app"
fi
echo "=== 完了 (PortDeck v$VER) ==="
