#!/bin/bash
# launch.sh <id> [ver] [extra...]   /   launch.sh --kill <id>
# PORTDECK_KIOSK=1 (または旧 MACWINE_KIOSK=1) で展示モード（フルスクリーン強制）
ROOT="$HOME/PortDeck"

read_var(){ # var_name file [default]
  local _v="${3-}"
  if [ -f "$2" ]; then IFS= read -r _v < "$2" || [ -n "$_v" ]; fi
  printf -v "$1" '%s' "$_v"
}

resolve_rt(){ # out_var game_id
  local _r=""
  read_var _r "$ROOT/meta/$2/runtime" ""
  if [ -z "$_r" ] || [ ! -f "$ROOT/runtimes/$_r/wine_path" ]; then
    read_var _r "$ROOT/runtimes/default" ""
  fi
  printf -v "$1" '%s' "$_r"
}

if [ "$1" = "--kill" ]; then
  resolve_rt RT "$2"
  read_var W "$ROOT/runtimes/$RT/wine_path" ""
  [ -n "$W" ] && WINEPREFIX="$ROOT/prefixes/$2" "${W%/*}/wineserver" -k 2>/dev/null
  exit 0
fi

id="$1"; ver="$2"
if [ $# -ge 2 ]; then shift 2; else shift $#; fi
extra=("$@")
M="$ROOT/meta/$id"
mkdir -p "$ROOT/logs"
LOGF="$ROOT/logs/$id.log"
fail_launch(){ printf '=== %s %s LAUNCH ERROR ===\n%s\n' "$(date '+%F %T')" "$id" "$*" > "$LOGF"; exit 1; }

if [ "$(uname -m)" = "arm64" ] && ! /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
  fail_launch "Rosetta 2 がインストールされていません。PortDeckセットアップ.command を実行してください。"
fi

if [ -z "$ver" ] || [ "$ver" = "latest" ]; then
  ver=""
  LC_COLLATE=C
  for _d in "$M/versions"/*; do
    [ -d "$_d" ] && ver="${_d##*/}"
  done
fi
[ -n "$ver" ] || fail_launch "ビルド情報が見つかりません ($M/versions)"

resolve_rt RTNOW "$id"
read_var WINE "$ROOT/runtimes/$RTNOW/wine_path" ""
[ -n "$WINE" ] && [ -x "$WINE" ] || fail_launch "Wine エンジンが見つかりません ($RTNOW)。メニューの「エンジンを更新」を実行してください。"

export WINEPREFIX="$ROOT/prefixes/$id"
[ -d "$WINEPREFIX/drive_c" ] || /bin/bash "$ROOT/bin/add-game.sh" prefix "$id" >> "$LOGF" 2>&1 || fail_launch "Windows 環境 ($WINEPREFIX) の作成に失敗しました。"

read_var rend "$M/renderer" "auto"
[ -n "$rend" ] || rend="auto"

# エンジン・描画方式を切り替えたときは、動いている旧 wineserver の終了を正確に待ってから起動する
CFGNOW="$RTNOW|$rend"
RT_STATE="$WINEPREFIX/.portdeck-rt"
[ ! -f "$RT_STATE" ] && [ -f "$WINEPREFIX/.macwine-rt" ] && RT_STATE="$WINEPREFIX/.macwine-rt"
read_var CFGLAST "$RT_STATE" ""
RTLAST="${CFGLAST%%|*}"
if [ -n "$CFGLAST" ] && [ "$CFGLAST" != "$CFGNOW" ] && [ -f "$ROOT/runtimes/$RTLAST/wine_path" ]; then
  read_var OLD_WINE "$ROOT/runtimes/$RTLAST/wine_path" ""
  if [ -n "$OLD_WINE" ]; then
    "${OLD_WINE%/*}/wineserver" -k 2>/dev/null
    "${OLD_WINE%/*}/wineserver" -w 2>/dev/null
  fi
fi
[ "$CFGLAST" = "$CFGNOW" ] || printf '%s\n' "$CFGNOW" > "$WINEPREFIX/.portdeck-rt"

# 通常時は Wine の大量の err/fixme ログ出力を止めて数百MB化を防ぐ（調査時は PORTDECK_DEBUG=1 または meta/<id>/winedebug で有効化）
read_var custom_dbg "$M/winedebug" ""
DBG_ENV="${PORTDECK_DEBUG:-$MACWINE_DEBUG}"
if [ -n "$DBG_ENV" ]; then
  export WINEDEBUG="$DBG_ENV"
elif [ -n "$custom_dbg" ]; then
  export WINEDEBUG="$custom_dbg"
else
  export WINEDEBUG=-all
fi
export WINEMSYNC=1

read_var locale "$M/locale" "ja"
case "$locale" in
  en) export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 ;;
  *)  export LANG=ja_JP.UTF-8 LC_ALL=ja_JP.UTF-8 ;;
esac

read_var eng "$M/engine" "other"
read_var exe "$M/versions/$ver/exe" ""
[ -n "$exe" ] || fail_launch "起動する exe の記録が空です ($M/versions/$ver/exe)"

args=()
[ -f "$M/args" ] && read -r -a args < "$M/args"
if [ -n "${PORTDECK_KIOSK:-$MACWINE_KIOSK}" ]; then
  keep=()
  for a in ${args[@]+"${args[@]}"}; do
    case "$a" in
      -screen-*|--windowed|--fullscreen|0|1) ;;
      [0-9]*) ;;
      *) keep+=("$a") ;;
    esac
  done
  args=(${keep[@]+"${keep[@]}"})
  case "$eng" in
    unity) args+=(-screen-fullscreen 1) ;;
    godot) args+=(--fullscreen) ;;
  esac
fi

ov="mscoree,mshtml=;winemenubuilder.exe="
case "$rend" in
  d3d11) [ "$eng" = "unity" ] && args+=(-force-d3d11) ;;
  dxvk)  /bin/bash "$ROOT/bin/runtime.sh" dxvk-install "$WINEPREFIX" >/dev/null && ov="$ov;d3d11,d3d10core=n,b"; export MVK_CONFIG_RESUME_LOST_DEVICE=1 ;;
esac
if [ "$rend" != "dxvk" ] && { [ -f "$WINEPREFIX/.portdeck-dxvk" ] || [ -f "$WINEPREFIX/.macwine-dxvk" ]; }; then
  ov="$ov;d3d11,d3d10core=b"
fi
export WINEDLLOVERRIDES="$ov"

printf '=== %s %s %s rt=%s rend=%s args=%s\n' "$(date '+%F %T')" "$id" "$ver" "$RTNOW" "$rend" "${args[*]}" > "$LOGF"

if [ "$eng" = "steam" ]; then
  read_var SD "$M/steam_dir" ""
  CEF="$SD/bin/cef/cef.win64"; WRAP="$ROOT/bin/steamwebhelper-wrapper.exe"
  CEF_DEFAULT_FLAGS="--no-sandbox --single-process --disable-gpu --disable-gpu-compositing --in-process-gpu"

  # ※ macwine_cef_flags.txt のファイル名はビルド済み steamwebhelper-wrapper.exe バイナリとの互換のため維持
  wrap_steam_cef(){
    mkdir -p "$CEF" 2>/dev/null
    [ -f "$CEF/macwine_cef_flags.txt" ] || cp "$M/cef_flags" "$CEF/macwine_cef_flags.txt" 2>/dev/null || \
      printf '%s\n' "$CEF_DEFAULT_FLAGS" > "$CEF/macwine_cef_flags.txt"
    if [ -f "$WRAP" ] && [ -f "$CEF/steamwebhelper.exe" ] && ! cmp -s "$CEF/steamwebhelper.exe" "$WRAP"; then
      local cur_sz
      cur_sz=$(stat -f %z "$CEF/steamwebhelper.exe" 2>/dev/null || echo 0)
      if [ "$cur_sz" -gt 200000 ] || [ ! -f "$CEF/steamwebhelper_real.exe" ]; then
        mv -f "$CEF/steamwebhelper.exe" "$CEF/steamwebhelper_real.exe" &&
          cp -f "$WRAP" "$CEF/steamwebhelper.exe.tmp" && mv -f "$CEF/steamwebhelper.exe.tmp" "$CEF/steamwebhelper.exe"
        echo "webhelper wrapped (saved real: ${cur_sz}B)" >> "$LOGF"
      else
        cp -f "$WRAP" "$CEF/steamwebhelper.exe.tmp" && mv -f "$CEF/steamwebhelper.exe.tmp" "$CEF/steamwebhelper.exe"
        echo "webhelper wrapper updated in-place" >> "$LOGF"
      fi
    fi
  }

  if [ -f "$SD/steamui.dll" ] && { [ -f "$CEF/steamwebhelper.exe" ] || [ -f "$CEF/steamwebhelper_real.exe" ]; }; then
    wrap_steam_cef
    [ -f "$M/allow_update" ] || printf 'BootStrapperInhibitAll=enable\r\nBootStrapperForceSelfUpdate=disable\r\n' > "$SD/steam.cfg"
  else
    rm -f "$SD/steam.cfg"
    echo "steam first-time bootstrap: allowing client download before locking steam.cfg" >> "$LOGF"
    steam_launcher_pid=$$
    (
      for _i in $(seq 1 600); do
        if [ -f "$SD/steamui.dll" ] && [ -f "$CEF/steamwebhelper.exe" ]; then
          sz1=$(stat -f %z "$CEF/steamwebhelper.exe" 2>/dev/null || echo 0)
          if [ "$sz1" -gt 200000 ]; then
            sleep 1
            sz2=$(stat -f %z "$CEF/steamwebhelper.exe" 2>/dev/null || echo 0)
            if [ "$sz1" = "$sz2" ]; then
              wrap_steam_cef
              [ -f "$M/allow_update" ] || printf 'BootStrapperInhibitAll=enable\r\nBootStrapperForceSelfUpdate=disable\r\n' > "$SD/steam.cfg"
              pkill -f "steamwebhelper\\.exe" 2>/dev/null || true
              echo "steam first-time bootstrap: webhelper wrapped and steam.cfg locked" >> "$LOGF"
              break
            fi
          fi
        fi
        if [ "$_i" -gt 5 ] && ! kill -0 "$steam_launcher_pid" 2>/dev/null && ! pgrep -fi "steam\\.exe" >/dev/null 2>&1; then
          break
        fi
        sleep 1
      done
    ) >/dev/null 2>&1 &
  fi
  cd "$SD" || { echo "ERROR: Steam フォルダが見つかりません ($SD)" >> "$LOGF"; exit 1; }
  exe_base="${exe##*/}"
else
  case "$exe" in
    */*) exe_dir="${exe%/*}"; exe_base="${exe##*/}" ;;
    *)   exe_dir=".";         exe_base="$exe" ;;
  esac
  cd "$ROOT/games/$id/$ver/$exe_dir" || { echo "ERROR: ゲームフォルダが見つかりません ($ROOT/games/$id/$ver/$exe_dir)" >> "$LOGF"; exit 1; }
fi

exec "$WINE" "$exe_base" ${args[@]+"${args[@]}"} ${extra[@]+"${extra[@]}"} >> "$LOGF" 2>&1
