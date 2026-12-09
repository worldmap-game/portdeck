#!/bin/bash
# runtime.sh update | install-wine | install-dxmt <base> | template <rt> | dxvk-install <prefix> | migrate
set -o pipefail
export LANG="${LANG:-ja_JP.UTF-8}" LC_CTYPE="${LC_CTYPE:-UTF-8}"
ROOT="$HOME/PortDeck"; RT="$ROOT/runtimes"
mkdir -p "$RT" "$ROOT/logs"
LOG="$ROOT/logs/runtime.log"
if [ -f "$LOG" ] && [ "$(stat -f %z "$LOG" 2>/dev/null || echo 0)" -gt 2097152 ]; then
  mv -f "$LOG" "$LOG.old"
fi
exec 3>&1 1>>"$LOG" 2>&1
die(){ echo "ERROR: $*"; echo "$*" >&3; exit 1; }
echo "--- $(date '+%F %T') $*"

wine_of(){ [ -f "$RT/$1/wine_path" ] && cat "$RT/$1/wine_path"; }
default_rt(){ [ -f "$RT/default" ] && cat "$RT/default"; }
http_json(){ curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 -H "Accept: application/vnd.github+json" "$1"; }
http_download(){ curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$2" "$1"; }

# GitHub API (60回/時 制限) が共用Wi-Fi等で403になっても、通常のリリースページ経由にフォールバックして tag と URL 一覧を取得する
gh_release(){ # owner/repo -> 1行目: tag, 2行目以降: download URLs
  local repo="$1" json tag urls eff html
  if json=$(http_json "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null); then
    tag=$(printf '%s' "$json" | grep -o '"tag_name": *"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    urls=$(printf '%s' "$json" | grep -o '"browser_download_url": *"[^"]*"' | sed 's/.*"\(http[^"]*\)"/\1/')
    if [ -n "$tag" ] && [ -n "$urls" ]; then
      printf '%s\n%s\n' "$tag" "$urls"
      return 0
    fi
  fi
  echo "GitHub API unavailable or rate-limited; falling back to web release page for $repo"
  eff=$(curl -fsSLI --retry 3 --connect-timeout 15 -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") || return 1
  case "$eff" in
    */releases/tag/*) tag="${eff##*/releases/tag/}"; tag="${tag%%\?*}" ;;
    *) return 1 ;;
  esac
  html=$(curl -fsSL --retry 3 --connect-timeout 15 "https://github.com/$repo/releases/expanded_assets/$tag") || return 1
  urls=$(printf '%s' "$html" | grep -oE "/$repo/releases/download/[^\"<> ]+" | awk '!seen[$0]++ {print "https://github.com" $0}')
  [ -n "$tag" ] && [ -n "$urls" ] || return 1
  printf '%s\n%s\n' "$tag" "$urls"
}

fonts_reg(){
  local f="$RT/fonts-ja.reg"
  if [ ! -f "$f" ]; then
    {
      printf 'Windows Registry Editor Version 5.00\r\n\r\n[HKEY_CURRENT_USER\\Software\\Wine\\Fonts\\Replacements]\r\n'
      for n in "MS Gothic" "MS PGothic" "MS UI Gothic" "ＭＳ ゴシック" "ＭＳ Ｐゴシック" "Meiryo" "Meiryo UI" "メイリオ" "Yu Gothic" "Yu Gothic UI" "游ゴシック" "BIZ UDGothic" "BIZ UDPGothic"; do
        printf '"%s"="Hiragino Sans"\r\n' "$n"
      done
      for n in "MS Mincho" "MS PMincho" "ＭＳ 明朝" "ＭＳ Ｐ明朝" "Yu Mincho" "游明朝" "BIZ UDMincho"; do
        printf '"%s"="Hiragino Mincho ProN"\r\n' "$n"
      done
    } | iconv -f UTF-8 -t UTF-16LE > "$f.body" || return 1
    { printf '\xff\xfe'; cat "$f.body"; } > "$f"; rm -f "$f.body"
  fi
  echo "$f"
}

apply_fonts(){ # prefix rt (旧 .macwine-fonts マーカーとも互換維持)
  local p="$1" w f
  [ -f "$p/.portdeck-fonts" ] || [ -f "$p/.macwine-fonts" ] && return 0
  w=$(wine_of "$2") || return 1
  f=$(fonts_reg) || return 1
  ( exec 3>&-; export WINEPREFIX="$p" WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe="
    "$w" regedit /S "Z:${f//\//\\}" && "$(dirname "$w")/wineserver" -w ) && touch "$p/.portdeck-fonts"
}

case "$1" in
update)
  rel=$(gh_release "Gcenx/game-porting-toolkit") || die "GitHub に接続できませんでした"
  tag=$(printf '%s\n' "$rel" | head -n 1)
  url=$(printf '%s\n' "$rel" | tail -n +2 | grep -E '\.tar\.(xz|gz|zst)$' | head -1)
  [ -n "$tag" ] && [ -n "$url" ] || die "リリース情報を読めませんでした"
  v="${tag#Game-Porting-Toolkit-}"; rt="gptk-$v"
  if [ -f "$RT/$rt/wine_path" ]; then echo "uptodate $rt" >&3; exit 0; fi
  rm -rf "$RT/.dl" "$RT/$rt"; mkdir -p "$RT/.dl" "$RT/$rt"
  http_download "$url" "$RT/.dl/gptk.tar" || { rm -rf "$RT/.dl" "$RT/$rt"; die "ダウンロードに失敗しました"; }
  tar -xf "$RT/.dl/gptk.tar" -C "$RT/$rt" || { rm -rf "$RT/.dl" "$RT/$rt"; die "展開に失敗しました"; }
  rm -rf "$RT/.dl"
  w=$(find "$RT/$rt" -type f -path '*/bin/wine64' -perm -u+x | head -1)
  [ -z "$w" ] && w=$(find "$RT/$rt" -type f -path '*/bin/wine' -perm -u+x | head -1)
  [ -n "$w" ] || { rm -rf "$RT/$rt"; die "wine が見つかりません"; }
  xattr -dr com.apple.quarantine "$RT/$rt" 2>/dev/null
  echo "$w" > "$RT/$rt/wine_path"; echo "GPTK $v" > "$RT/$rt/label"; echo "$rt" > "$RT/default"
  echo "installed $rt" >&3 ;;
install-wine)
  rel=$(gh_release "Gcenx/macOS_Wine_builds") || die "GitHub に接続できませんでした"
  tag=$(printf '%s\n' "$rel" | head -n 1)
  urls=$(printf '%s\n' "$rel" | tail -n +2)
  url=$(printf '%s\n' "$urls" | grep -iE 'wine-devel.*\.tar\.(xz|gz)$' | head -1)
  [ -n "$url" ] || url=$(printf '%s\n' "$urls" | grep -iE 'wine-staging.*\.tar\.(xz|gz)$' | head -1)
  [ -n "$tag" ] && [ -n "$url" ] || die "Wine のリリース情報を読めませんでした"
  rt="wine-$tag"
  if [ -f "$RT/$rt/wine_path" ]; then echo "uptodate $rt" >&3; exit 0; fi
  rm -rf "$RT/.dl" "$RT/$rt"; mkdir -p "$RT/.dl" "$RT/$rt"
  http_download "$url" "$RT/.dl/wine.tar" && tar -xf "$RT/.dl/wine.tar" -C "$RT/$rt" || { rm -rf "$RT/.dl" "$RT/$rt"; die "Wine の取得に失敗しました"; }
  rm -rf "$RT/.dl"
  w=$(find "$RT/$rt" -path '*/bin/wine64' \( -type f -o -type l \) | head -1)
  [ -z "$w" ] && w=$(find "$RT/$rt" -path '*/bin/wine' \( -type f -o -type l \) | head -1)
  [ -n "$w" ] || { rm -rf "$RT/$rt"; die "wine が見つかりません"; }
  xattr -dr com.apple.quarantine "$RT/$rt" 2>/dev/null
  echo "$w" > "$RT/$rt/wine_path"; echo "Wine $tag" > "$RT/$rt/label"
  echo "installed $rt" >&3 ;;
install-dxmt)
  base="$2"; [ -f "$RT/$base/wine_path" ] || die "エンジン $base がありません"
  dst="$base-dxmt"
  if [ -f "$RT/$dst/wine_path" ]; then echo "uptodate $dst" >&3; exit 0; fi
  rel=$(gh_release "3Shain/dxmt") || die "GitHub に接続できませんでした"
  url=$(printf '%s\n' "$rel" | tail -n +2 | grep -E '\.(tar\.gz|tar\.xz|zip)$' | head -1)
  [ -n "$url" ] || die "DXMT が見つかりません"
  echo "dxmt: $url"
  rm -rf "$RT/.dxmt" "$RT/$dst"; mkdir -p "$RT/.dxmt"
  http_download "$url" "$RT/.dxmt/dxmt.pkg" || { rm -rf "$RT/.dxmt"; die "DXMT の取得に失敗しました"; }
  case "$url" in
    *.zip) ditto -x -k "$RT/.dxmt/dxmt.pkg" "$RT/.dxmt/x" ;;
    *)     mkdir -p "$RT/.dxmt/x"; tar -xf "$RT/.dxmt/dxmt.pkg" -C "$RT/.dxmt/x" ;;
  esac || { rm -rf "$RT/.dxmt"; die "DXMT の展開に失敗しました"; }
  cp -cR "$RT/$base" "$RT/$dst" 2>/dev/null || cp -R "$RT/$base" "$RT/$dst"
  rm -rf "$RT/$dst/template"
  win64=$(find "$RT/$dst" -type d -path '*/lib/wine/x86_64-windows' | head -1)
  unix64=$(find "$RT/$dst" -type d -path '*/lib/wine/x86_64-unix' | head -1)
  win32=$(find "$RT/$dst" -type d -path '*/lib/wine/i386-windows' | head -1)
  [ -n "$win64" ] && [ -n "$unix64" ] || { rm -rf "$RT/$dst" "$RT/.dxmt"; die "Wine の構成が想定と違います"; }
  n=0
  while IFS= read -r f; do
    case "$f" in
      *aarch64*|*arm64*) continue ;;
      *x86_64-unix*) cp "$f" "$unix64/" && n=$((n+1)) ;;
      *i386-windows*|*/x32/*|*/i386/*) [ -n "$win32" ] && cp "$f" "$win32/" ;;
      *x86_64-windows*|*/x64/*) cp "$f" "$win64/" && n=$((n+1)) ;;
      */winemetal.so) cp "$f" "$unix64/" && n=$((n+1)) ;;
      *.dll) cp "$f" "$win64/" && n=$((n+1)) ;;
    esac
  done < <(find "$RT/.dxmt/x" -type f \( -name '*.dll' -o -name '*.so' \))
  rm -rf "$RT/.dxmt"
  [ "$n" -gt 0 ] || { rm -rf "$RT/$dst"; die "DXMT のファイルが見つかりません"; }
  xattr -dr com.apple.quarantine "$RT/$dst" 2>/dev/null
  base_w=$(< "$RT/$base/wine_path")
  printf '%s\n' "$RT/$dst/${base_w#"$RT/$base/"}" > "$RT/$dst/wine_path"
  echo "$(< "$RT/$base/label") + DXMT" > "$RT/$dst/label"
  echo "dxmt files: $n"
  echo "installed $dst" >&3 ;;
template)
  rt="$2"; t="$RT/$rt/template"; w=$(wine_of "$rt") || die "エンジン $rt がありません"
  if [ ! -f "$t/.portdeck-fonts" ] && [ ! -f "$t/.macwine-fonts" ]; then
    rm -rf "$t"
    ( exec 3>&-; export WINEPREFIX="$t" WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=" WINEDEBUG=-all
      "$w" wineboot --init && "$(dirname "$w")/wineserver" -w ) || die "Windows 環境を作れませんでした"
    apply_fonts "$t" "$rt" || die "日本語フォントの設定に失敗しました"
  fi
  echo "$t" >&3 ;;
dxvk-install)
  p="$2"
  [ -f "$p/.portdeck-dxvk" ] || [ -f "$p/.macwine-dxvk" ] && exit 0
  D="$ROOT/dxvk"
  if [ ! -d "$D/x64" ]; then
    rel=$(gh_release "Gcenx/DXVK-macOS") || die "GitHub に接続できませんでした"
    url=$(printf '%s\n' "$rel" | tail -n +2 | grep -E '\.tar\.(gz|xz)$' | grep -v builtin | head -1)
    [ -n "$url" ] || die "DXVK が見つかりません"
    rm -rf "$D"; mkdir -p "$D/.dl"
    http_download "$url" "$D/.dl/dxvk.tar" && tar -xf "$D/.dl/dxvk.tar" -C "$D/.dl" || { rm -rf "$D"; die "DXVK の取得に失敗しました"; }
    x64=$(find "$D/.dl" -type d -name x64 | head -1); x32=$(find "$D/.dl" -type d -name x32 | head -1)
    [ -n "$x64" ] || { rm -rf "$D"; die "DXVK の中身が想定と違います"; }
    mkdir -p "$D/x64" "$D/x32"; cp "$x64"/*.dll "$D/x64/"; [ -n "$x32" ] && cp "$x32"/*.dll "$D/x32/"
    rm -rf "$D/.dl"
  fi
  cp "$D/x64"/*.dll "$p/drive_c/windows/system32/" || die "DXVK を入れられませんでした"
  [ -d "$p/drive_c/windows/syswow64" ] && cp "$D/x32"/*.dll "$p/drive_c/windows/syswow64/" 2>/dev/null
  touch "$p/.portdeck-dxvk" ;;
migrate)
  if [ ! -f "$RT/default" ] && [ -f "$ROOT/engine/wine_path" ]; then
    v=$(grep -o 'Game-Porting-Toolkit-[0-9][0-9.-]*[0-9]' "$ROOT/logs/setup.log" 2>/dev/null | head -1); v="${v#Game-Porting-Toolkit-}"; [ -n "$v" ] || v="legacy"
    rt="gptk-$v"; mkdir -p "$RT/$rt"
    old=$(< "$ROOT/engine/wine_path")
    for f in "$ROOT/engine"/*; do [ "$(basename "$f")" = wine_path ] || mv "$f" "$RT/$rt/"; done
    echo "$RT/$rt/${old#"$ROOT/engine/"}" > "$RT/$rt/wine_path"; echo "GPTK $v" > "$RT/$rt/label"; echo "$rt" > "$RT/default"
    rm -rf "$ROOT/engine"; echo "engine -> $rt"
  fi
  # 既存の *-dxmt ランタイムに誤って arm64 版の winemetal.so が混入していたら再構築できるよう壊れたランタイムを検知・修復する
  for dx in "$RT"/*-dxmt; do
    [ -d "$dx" ] || continue
    wm=$(find "$dx" -path '*/lib/wine/x86_64-unix/winemetal.so' -type f 2>/dev/null | head -1)
    if [ -n "$wm" ] && file "$wm" 2>/dev/null | grep -q 'arm64'; then
      base_rt="$(basename "$dx")"; base_rt="${base_rt%-dxmt}"
      echo "repairing arm64-corrupted dxmt runtime: $(basename "$dx")"
      rm -rf "$dx"
      if [ -f "$RT/$base_rt/wine_path" ]; then
        /bin/bash "$ROOT/bin/runtime.sh" install-dxmt "$base_rt" >/dev/null 3>&- || true
      fi
    fi
  done
  d=$(default_rt); [ -n "$d" ] || exit 0
  for m in "$ROOT/meta"/*; do [ -d "$m" ] && [ ! -f "$m/runtime" ] && echo "$d" > "$m/runtime"; done
  for p in "$ROOT/prefixes"/*; do
    [ -d "$p/drive_c" ] || continue; id=$(basename "$p")
    r=""; [ -f "$ROOT/meta/$id/runtime" ] && r=$(< "$ROOT/meta/$id/runtime")
    [ -n "$r" ] && [ -f "$RT/$r/wine_path" ] || r="$d"
    apply_fonts "$p" "$r" && echo "fonts -> $id"
  done ;;
*) die "unknown command" ;;
esac
