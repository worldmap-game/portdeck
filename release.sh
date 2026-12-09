#!/bin/bash
# release.sh --init <owner/repo>          -> 配布用の公開 GitHub リポジトリを設定（未作成なら gh で作成し README/install.sh のURLも自動反映）
# release.sh <version> [release_notes]    -> Universal ビルド＋コードPush＋GitHub Releases へ公開（LLM・手動両対応）
# release.sh --pack-only <version>        -> ローカルに更新パッケージとインストーラ zip のみ生成（テスト用）
set -eo pipefail
export LANG="${LANG:-ja_JP.UTF-8}" LC_CTYPE="${LC_CTYPE:-UTF-8}"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SCRIPT_DIR/PortDeck.swift" ]; then
  SRC_DIR="$SCRIPT_DIR"
elif [ -f "$HOME/PortDeck/src/PortDeck.swift" ]; then
  SRC_DIR="$HOME/PortDeck/src"
else
  echo "ERROR: PortDeck.swift が見つかりません" >&2; exit 1
fi
ROOT="$HOME/PortDeck"

# 絶対に外部に出してはいけないデータを含めないための厳格なホワイトリスト
WHITELIST=(
  PortDeck.swift
  VERSION
  update_repo
  portdeck
  install.sh
  README.md
  llms.txt
  add-game.sh
  launch.sh
  runtime.sh
  kiosk.sh
  export.sh
  self-update.sh
  release.sh
  setup.command
  exeicon.pl
  steamwebhelper-wrapper.exe
  steamwebhelper_wrapper.c
)

apply_repo_urls(){ # dir owner/repo
  local d="$1" r="$2"
  [ -n "$r" ] || return 0
  if [ -f "$d/install.sh" ]; then
    REPO_VAL="$r" perl -pi -e 's/^DEFAULT_REPO="[^"]*"/DEFAULT_REPO="$ENV{REPO_VAL}"/' "$d/install.sh"
  fi
  for doc in "$d/README.md" "$d/llms.txt"; do
    [ -f "$doc" ] || continue
    REPO_VAL="$r" perl -pi -e '
      s{https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+}{https://github.com/$ENV{REPO_VAL}}g;
      s{https://raw\.githubusercontent\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/main/install\.sh}{https://raw.githubusercontent.com/$ENV{REPO_VAL}/main/install.sh}g;
      s{--repo [A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+}{--repo $ENV{REPO_VAL}}g;
    ' "$doc"
  done
}

if [ "$1" = "--init" ]; then
  repo="$2"
  case "$repo" in
    [A-Za-z0-9_.-]*/[A-Za-z0-9_.-]*) ;;
    *) echo "使い方: bash release.sh --init <GitHubユーザー名>/<リポジトリ名>" >&2; exit 1 ;;
  esac
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    if ! gh repo view "$repo" >/dev/null 2>&1; then
      echo "GitHub に配布用公開リポジトリ $repo を作成します…"
      gh repo create "$repo" --public --description "PortDeck - macOS launcher & version manager for Windows game builds"
    else
      echo "既存のリポジトリ $repo を使用します"
    fi
  else
    echo "注意: gh にログインしていないためリポジトリ自動作成はスキップし、設定のみ保存します"
  fi
  printf '%s\n' "$repo" > "$SRC_DIR/update_repo"
  apply_repo_urls "$SRC_DIR" "$repo"
  if [ -d "$SRC_DIR/.git" ]; then
    if git -C "$SRC_DIR" remote get-url origin >/dev/null 2>&1; then
      git -C "$SRC_DIR" remote set-url origin "https://github.com/$repo.git"
    else
      git -C "$SRC_DIR" remote add origin "https://github.com/$repo.git"
    fi
  fi
  if [ -d "$ROOT" ] && [ ! "$ROOT" -ef "$SRC_DIR" ]; then
    mkdir -p "$ROOT/src" "$ROOT/bin" "$ROOT/meta"
    printf '%s\n' "$repo" > "$ROOT/src/update_repo"
    printf '%s\n' "$repo" > "$ROOT/bin/update_repo"
    printf '%s\n' "$repo" > "$ROOT/meta/update_repo"
    apply_repo_urls "$ROOT/src" "$repo"
  fi
  echo "配信先リポジトリを設定しました: $repo"
  echo "次に初回リリースを公開するには: bash release.sh 1.0.0 \"初回リリース\""
  exit 0
fi

pack_only=0
if [ "$1" = "--pack-only" ]; then
  pack_only=1; shift
fi

ver="${1#v}"
notes="${2:-PortDeck v$ver}"
case "$ver" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "使い方: bash release.sh <バージョン(例: 1.0.1)> [リリースノート]" >&2; exit 1 ;;
esac

repo=""
[ -f "$SRC_DIR/update_repo" ] && IFS= read -r repo < "$SRC_DIR/update_repo" || true
repo="${repo#"${repo%%[![:space:]]*}"}"; repo="${repo%"${repo##*[![:space:]]}"}"
if [ "$pack_only" = 0 ]; then
  [ -n "$repo" ] || { echo "ERROR: 先に配信先リポジトリを設定してください: bash release.sh --init <owner/repo>" >&2; exit 1; }
  command -v gh >/dev/null 2>&1 || { echo "ERROR: gh (GitHub CLI) が見つかりません" >&2; exit 1; }
fi

xcrun --find swiftc >/dev/null 2>&1 || { echo "ERROR: swiftc (Xcode / Command Line Tools) が必要です" >&2; exit 1; }

WORK=$(mktemp -d /tmp/portdeck-release.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

printf '%s\n' "$ver" > "$SRC_DIR/VERSION"
[ -n "$repo" ] && apply_repo_urls "$SRC_DIR" "$repo"
if [ -d "$ROOT" ] && [ ! "$ROOT" -ef "$SRC_DIR" ]; then
  [ -d "$ROOT/src" ] && cp -p "$SRC_DIR/VERSION" "$ROOT/src/VERSION"
  printf '%s\n' "$ver" > "$ROOT/VERSION"
fi

echo "[1/5] Universal バイナリ (arm64 + x86_64) をビルド中…"
APP="$WORK/PortDeck.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -O -parse-as-library -target arm64-apple-macos14.0 -o "$WORK/pd-arm64" "$SRC_DIR/PortDeck.swift"
xcrun swiftc -O -parse-as-library -target x86_64-apple-macos14.0 -o "$WORK/pd-x86_64" "$SRC_DIR/PortDeck.swift"
lipo -create -output "$APP/Contents/MacOS/PortDeck" "$WORK/pd-arm64" "$WORK/pd-x86_64"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PortDeck</string>
<key>CFBundleIdentifier</key><string>local.portdeck.launcher</string>
<key>CFBundleName</key><string>PortDeck</string>
<key>CFBundleDisplayName</key><string>PortDeck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$ver</string>
<key>CFBundleVersion</key><string>$ver</string>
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
chmod +x "$APP/Contents/MacOS/PortDeck"
xattr -cr "$APP" 2>/dev/null
codesign --force --sign - "$APP"

echo "[2/5] 配布パッケージ（ホワイトリスト検証済み）を作成中…"
PKG="$WORK/PortDeck Installer"
mkdir -p "$PKG/src"
printf '%s\n' "$ver" > "$PKG/VERSION"
for f in "${WHITELIST[@]}"; do
  [ -f "$SRC_DIR/$f" ] || { echo "ERROR: 必須ファイルがありません: $SRC_DIR/$f" >&2; exit 1; }
  cp -p "$SRC_DIR/$f" "$PKG/src/$f"
done
chmod 644 "$PKG/src/"* 2>/dev/null
chmod 755 "$PKG/src/portdeck" "$PKG/src/"*.sh "$PKG/src/setup.command" "$PKG/src/"*.exe 2>/dev/null
ditto "$APP" "$PKG/src/PortDeck.app"
cp -p "$SRC_DIR/setup.command" "$PKG/PortDeckセットアップ.command"
chmod 755 "$PKG/PortDeckセットアップ.command"
find "$PKG" -name .DS_Store -delete 2>/dev/null
xattr -cr "$PKG" 2>/dev/null

OUTDIR="$WORK/dist"
mkdir -p "$OUTDIR"
COPYFILE_DISABLE=1 tar -czf "$OUTDIR/PortDeck-update.tar.gz" -C "$PKG" VERSION src
ditto -c -k --sequesterRsrc --keepParent "$PKG" "$OUTDIR/PortDeck-Installer.zip"
cp -p "$PKG/src/install.sh" "$OUTDIR/install.sh"

echo "[3/5] パッケージ内容の安全性チェック…"
if tar -tzf "$OUTDIR/PortDeck-update.tar.gz" | grep -E '(^|/)(prefixes|logs|games|captures)(/|$)'; then
  echo "ERROR: 除外すべき個人データフォルダが含まれています！" >&2; exit 1
fi

if [ "$pack_only" = 1 ]; then
  DEST="$HOME/Desktop/PortDeck-Release-v$ver"
  rm -rf "$DEST"; mkdir -p "$DEST"
  cp -p "$OUTDIR/PortDeck-update.tar.gz" "$OUTDIR/PortDeck-Installer.zip" "$OUTDIR/install.sh" "$DEST/"
  echo "[4/5] パッケージを書き出しました: $DEST"
  exit 0
fi

# LLM がリポジトリトップ (README.md / llms.txt / install.sh) を読めるようクリーンなホワイトリストブランチを main に同期
echo "[4/5] GitHub リポジトリ ($repo) の README / install.sh を更新中…"
GIT_STAGE="$WORK/git-pub"
mkdir -p "$GIT_STAGE"
cp -p "$SRC_DIR/.gitignore" "$GIT_STAGE/.gitignore" 2>/dev/null || true
for f in "${WHITELIST[@]}"; do
  cp -p "$SRC_DIR/$f" "$GIT_STAGE/$f"
done
chmod 755 "$GIT_STAGE/portdeck" "$GIT_STAGE/"*.sh "$GIT_STAGE/setup.command" 2>/dev/null || true
(
  cd "$GIT_STAGE"
  git init -q -b main
  git add -A
  git commit -qm "PortDeck v$ver"
  git -c credential.helper='!gh auth git-credential' push -f "https://github.com/$repo.git" main:main
)

echo "[5/5] GitHub Releases ($repo v$ver) へ公開中…"
if gh release view "v$ver" --repo "$repo" >/dev/null 2>&1; then
  gh release upload "v$ver" "$OUTDIR/PortDeck-update.tar.gz" "$OUTDIR/PortDeck-Installer.zip" "$OUTDIR/install.sh" --clobber --repo "$repo"
  gh release edit "v$ver" --notes "$notes" --repo "$repo"
else
  gh release create "v$ver" "$OUTDIR/PortDeck-update.tar.gz" "$OUTDIR/PortDeck-Installer.zip" "$OUTDIR/install.sh" \
    --title "PortDeck v$ver" --notes "$notes" --repo "$repo"
fi
echo "公開完了!"
echo "  リポジトリ (LLMに貼るURL): https://github.com/$repo"
echo "  リリースページ:            https://github.com/$repo/releases/tag/v$ver"
