#!/bin/bash
# self-update.sh check              -> "uptodate<TAB><ver>" | "available<TAB><ver><TAB><url><TAB><notes>" | "unconfigured<TAB><ver>"
# self-update.sh apply [url]        -> "updated<TAB><ver>"
# self-update.sh set-repo <o/r>     -> 配信先 GitHub リポジトリ (owner/repo) を記録
set -o pipefail
export LANG="${LANG:-ja_JP.UTF-8}" LC_CTYPE="${LC_CTYPE:-UTF-8}"
ROOT="$HOME/PortDeck"
mkdir -p "$ROOT/logs" "$ROOT/src" "$ROOT/bin"
LOG="$ROOT/logs/update.log"
if [ -f "$LOG" ] && [ "$(stat -f %z "$LOG" 2>/dev/null || echo 0)" -gt 1048576 ]; then
  mv -f "$LOG" "$LOG.old"
fi
exec 3>&1 1>>"$LOG" 2>&1
die(){ echo "ERROR: $*"; echo "$*" >&3; exit 1; }
cmd="$1"; arg="$2"
echo "--- $(date '+%F %T') self-update $cmd $arg"

local_version(){
  local v="1.0.0"
  if [ -f "$ROOT/VERSION" ]; then IFS= read -r v < "$ROOT/VERSION" || true
  elif [ -f "$ROOT/src/VERSION" ]; then IFS= read -r v < "$ROOT/src/VERSION" || true; fi
  v="${v#v}"; printf '%s' "${v:-1.0.0}"
}

configured_repo(){
  local r=""
  for f in "$ROOT/meta/update_repo" "$ROOT/src/update_repo" "$ROOT/bin/update_repo"; do
    if [ -f "$f" ]; then
      IFS= read -r r < "$f" || true
      r="${r#"${r%%[![:space:]]*}"}"; r="${r%"${r##*[![:space:]]}"}"
      [ -n "$r" ] && break
    fi
  done
  printf '%s' "$r"
}

# SemVer 比較: $1 > $2 なら 0 (true) を返す
version_gt(){
  perl -e '
    sub norm {
      my ($v) = @_;
      $v =~ s/^v//i;
      $v =~ s/[-+].*$//;
      my @p = map { int($_ || 0) } split(/\./, $v);
      push @p, 0 while @p < 3;
      return \@p;
    }
    my $a = norm($ARGV[0]);
    my $b = norm($ARGV[1]);
    for my $i (0..2) {
      exit 0 if $a->[$i] > $b->[$i];
      exit 1 if $a->[$i] < $b->[$i];
    }
    exit 1;
  ' "$1" "$2"
}

# GitHub Releases から最新タグ・アセットURL・リリースノート1行要約を取得（API制限時はWebページへフォールバック）
fetch_latest_info(){ # owner/repo -> "<ver>\t<url>\t<notes>"
  local repo="$1" json parsed eff tag html url
  if json=$(curl -fsSL --retry 2 --connect-timeout 12 -H "Accept: application/vnd.github+json" "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null); then
    parsed=$(printf '%s' "$json" | perl -MJSON::PP -e '
      local $/;
      my $d = eval { decode_json(<STDIN>) };
      exit 1 unless $d && $d->{tag_name};
      (my $ver = $d->{tag_name}) =~ s/^v//i;
      my $url = "";
      for my $a (@{$d->{assets} || []}) {
        if (($a->{name} || "") eq "PortDeck-update.tar.gz") {
          $url = $a->{browser_download_url} || "";
          last;
        }
      }
      if (!$url) {
        for my $a (@{$d->{assets} || []}) {
          if (($a->{name} || "") =~ /\.tar\.(?:gz|xz)$/i) {
            $url = $a->{browser_download_url} || "";
            last;
          }
        }
      }
      exit 1 unless $url;
      my $body = $d->{body} || "";
      $body =~ s/\r?\n/ /g;
      $body =~ s/\s+/ /g;
      $body =~ s/^\s+|\s+$//g;
      $body = substr($body, 0, 120);
      printf "%s\t%s\t%s\n", $ver, $url, $body;
    ' 2>/dev/null)
    if [ -n "$parsed" ]; then
      printf '%s\n' "$parsed"
      return 0
    fi
  fi
  echo "Falling back to web release page for $repo"
  eff=$(curl -fsSLI --retry 2 --connect-timeout 12 -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") || return 1
  case "$eff" in
    */releases/tag/*) tag="${eff##*/releases/tag/}"; tag="${tag%%\?*}" ;;
    *) return 1 ;;
  esac
  html=$(curl -fsSL --retry 2 --connect-timeout 12 "https://github.com/$repo/releases/expanded_assets/$tag") || return 1
  url=$(printf '%s' "$html" | grep -oE "/$repo/releases/download/[^\"<> ]*PortDeck-update\.tar\.gz" | head -1)
  [ -n "$url" ] || return 1
  printf '%s\thttps://github.com%s\t\n' "${tag#v}" "$url"
}

build_or_install_app(){ # src_dir version -> installs ~/Applications/PortDeck.app
  local sdir="$1" ver="$2" arch
  arch="$(uname -m)"
  local B="$ROOT/.appbuild-$$/PortDeck.app"
  rm -rf "$ROOT/.appbuild-$$"
  local built=0
  if xcrun --find swiftc >/dev/null 2>&1 && [ -f "$sdir/PortDeck.swift" ]; then
    mkdir -p "$B/Contents/MacOS" "$B/Contents/Resources"
    if xcrun swiftc -O -parse-as-library -target "arm64-apple-macos14.0" -o "$ROOT/.appbuild-$$/pd-arm64" "$sdir/PortDeck.swift" 2>/dev/null &&
       xcrun swiftc -O -parse-as-library -target "x86_64-apple-macos14.0" -o "$ROOT/.appbuild-$$/pd-x86_64" "$sdir/PortDeck.swift" 2>/dev/null &&
       lipo -create -output "$B/Contents/MacOS/PortDeck" "$ROOT/.appbuild-$$/pd-arm64" "$ROOT/.appbuild-$$/pd-x86_64" 2>/dev/null; then
      built=1
    elif xcrun swiftc -O -parse-as-library -target "${arch}-apple-macos14.0" -o "$B/Contents/MacOS/PortDeck" "$sdir/PortDeck.swift" 2>/dev/null; then
      built=1
    else
      rm -rf "$B"
    fi
    if [ "$built" = 1 ]; then
      cat > "$B/Contents/Info.plist" <<PLIST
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
    fi
  fi
  if [ "$built" = 0 ]; then
    if [ -d "$sdir/PortDeck.app" ]; then
      mkdir -p "$ROOT/.appbuild-$$"
      ditto "$sdir/PortDeck.app" "$B"
    else
      rm -rf "$ROOT/.appbuild-$$"
      return 1
    fi
  fi
  find "$B" -name .DS_Store -delete 2>/dev/null
  chmod +x "$B/Contents/MacOS/PortDeck" 2>/dev/null
  xattr -cr "$B" 2>/dev/null
  codesign --force --sign - "$B" 2>/dev/null
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/PortDeck.app"
  mv "$B" "$HOME/Applications/PortDeck.app"
  rm -rf "$ROOT/.appbuild-$$"
  xattr -cr "$HOME/Applications/PortDeck.app" 2>/dev/null
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$HOME/Applications/PortDeck.app" 2>/dev/null
  return 0
}

case "$cmd" in
set-repo)
  case "$arg" in
    [A-Za-z0-9_.-]*/[A-Za-z0-9_.-]*) ;;
    *) die "owner/repo の形式で指定してください（例: yourname/portdeck-releases）" ;;
  esac
  mkdir -p "$ROOT/src" "$ROOT/bin" "$ROOT/meta"
  printf '%s\n' "$arg" > "$ROOT/src/update_repo"
  printf '%s\n' "$arg" > "$ROOT/bin/update_repo"
  printf '%s\n' "$arg" > "$ROOT/meta/update_repo"
  printf 'configured\t%s\n' "$arg" >&3 ;;
check)
  cur=$(local_version)
  repo=$(configured_repo)
  if [ -z "$repo" ]; then
    printf 'unconfigured\t%s\n' "$cur" >&3
    exit 0
  fi
  info=$(fetch_latest_info "$repo") || die "アップデート情報を取得できませんでした ($repo)"
  rver=$(printf '%s' "$info" | cut -f1)
  rurl=$(printf '%s' "$info" | cut -f2)
  rnotes=$(printf '%s' "$info" | cut -f3-)
  if version_gt "$rver" "$cur"; then
    printf 'available\t%s\t%s\t%s\n' "$rver" "$rurl" "$rnotes" >&3
  else
    printf 'uptodate\t%s\n' "$cur" >&3
  fi ;;
apply)
  url="$arg"
  rver=""
  if [ -z "$url" ]; then
    repo=$(configured_repo)
    [ -n "$repo" ] || die "配信リポジトリが設定されていません"
    info=$(fetch_latest_info "$repo") || die "アップデート情報を取得できませんでした"
    rver=$(printf '%s' "$info" | cut -f1)
    url=$(printf '%s' "$info" | cut -f2)
  fi
  [ -n "$url" ] || die "更新パッケージの URL が見つかりません"
  stage="$ROOT/.update-$$"
  rm -rf "$stage"; mkdir -p "$stage/x"
  trap '[ -n "$stage" ] && rm -rf "$stage"' EXIT INT TERM
  if [ -f "$url" ]; then
    cp -p "$url" "$stage/pkg.tar.gz" || die "更新パッケージのコピーに失敗しました"
  else
    curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$stage/pkg.tar.gz" "$url" || die "更新パッケージのダウンロードに失敗しました"
  fi
  tar -xzf "$stage/pkg.tar.gz" -C "$stage/x" || die "更新パッケージの展開に失敗しました"

  pkg_root="$stage/x"
  [ -d "$pkg_root/src" ] || pkg_root=$(find "$stage/x" -maxdepth 2 -type d -name src | head -1 | xargs dirname 2>/dev/null)
  [ -n "$pkg_root" ] && [ -f "$pkg_root/src/PortDeck.swift" ] && [ -f "$pkg_root/src/launch.sh" ] && [ -f "$pkg_root/src/add-game.sh" ] || \
    die "更新パッケージの構成が不正です"

  if [ -f "$pkg_root/VERSION" ]; then IFS= read -r new_ver < "$pkg_root/VERSION" || true
  elif [ -f "$pkg_root/src/VERSION" ]; then IFS= read -r new_ver < "$pkg_root/src/VERSION" || true
  else new_ver="${rver:-$(local_version)}"; fi
  new_ver="${new_ver#v}"

  # 既存の update_repo 設定を維持（パッケージ側が空の場合でも上書きで消さない）
  prev_repo=$(configured_repo)

  for sf in "$pkg_root/src/"*; do
    [ -f "$sf" ] && cp -p "$sf" "$ROOT/src/"
  done
  if [ -d "$pkg_root/src/PortDeck.app" ]; then
    rm -rf "$ROOT/src/PortDeck.app"
    ditto "$pkg_root/src/PortDeck.app" "$ROOT/src/PortDeck.app"
  fi
  printf '%s\n' "$new_ver" > "$ROOT/VERSION"
  printf '%s\n' "$new_ver" > "$ROOT/src/VERSION"
  if [ -n "$prev_repo" ] && [ ! -s "$ROOT/src/update_repo" ]; then
    printf '%s\n' "$prev_repo" > "$ROOT/src/update_repo"
  fi

  TOOLS="portdeck install.sh add-game.sh launch.sh exeicon.pl runtime.sh kiosk.sh export.sh self-update.sh release.sh steamwebhelper-wrapper.exe"
  for f in $TOOLS; do
    [ -f "$ROOT/src/$f" ] && cp -p "$ROOT/src/$f" "$ROOT/bin/$f"
  done
  [ -f "$ROOT/src/update_repo" ] && cp -p "$ROOT/src/update_repo" "$ROOT/bin/update_repo"
  chmod 755 "$ROOT/bin/portdeck" "$ROOT/bin/"*.sh "$ROOT/bin/"*.exe 2>/dev/null
  chmod 644 "$ROOT/bin/exeicon.pl" 2>/dev/null
  if [ -x "$ROOT/bin/portdeck" ] && mkdir -p "$HOME/.local/bin" 2>/dev/null && [ -w "$HOME/.local/bin" ]; then
    ln -sf "$ROOT/bin/portdeck" "$HOME/.local/bin/portdeck"
  fi

  build_or_install_app "$ROOT/src" "$new_ver" || die "PortDeck.app の更新に失敗しました"
  /bin/bash "$ROOT/bin/runtime.sh" migrate >/dev/null 2>&1 3>&- || true

  rm -rf "$stage"; stage=""
  printf 'updated\t%s\n' "$new_ver" >&3 ;;
*) die "unknown command: $cmd" ;;
esac
