#!/bin/bash
# add-game.sh import <zip|folder|exe>  -> "id<TAB>ver"
# add-game.sh prefix <id>
# add-game.sh app <id>                -> wrapper .app path
# add-game.sh migrate                 -> migrated ids
set -o pipefail
export LANG="${LANG:-ja_JP.UTF-8}" LC_CTYPE="${LC_CTYPE:-UTF-8}"
ROOT="$HOME/PortDeck"; APPS="$HOME/Applications/PortDeck Games"
mkdir -p "$ROOT/logs" "$ROOT/meta" "$ROOT/games" "$ROOT/prefixes"
LOG="$ROOT/logs/add-game.log"
if [ -f "$LOG" ] && [ "$(stat -f %z "$LOG" 2>/dev/null || echo 0)" -gt 2097152 ]; then
  mv -f "$LOG" "$LOG.old"
fi
exec 3>&1 1>>"$LOG" 2>&1
die(){ echo "ERROR: $*"; echo "$*" >&3; exit 1; }
cmd="$1"; arg="$2"; echo "--- $(date '+%F %T') $cmd $arg"

pick_exe(){
  perl -MFile::Find -e '
    my $root = $ARGV[0];
    $root =~ s{/+$}{};
    my $best;
    find({ wanted => sub {
      if (-d $_ && ! -l $_ && $File::Find::name =~ m{(?:^|/)__MACOSX$}) { $File::Find::prune = 1; return; }
      my @st = lstat($_);
      return unless @st && -f _;
      (my $name = $_) =~ s{^.*/}{};
      return unless $name =~ /\.exe$/i;
      return if $name =~ /^(?:UnityCrashHandler|CrashReportClient|unins|vc_redist|vcredist|dxsetup|dxwebsetup|UE4?PrereqSetup|notification_helper)/i;
      my $full = $File::Find::name;
      my $dir  = $File::Find::dir;
      (my $stem = $name) =~ s/\.[^.]*$//;
      my $score = (-d "$dir/${stem}_Data" || -f "$dir/$stem.pck") ? 100 : 0;
      (my $rel = $full) =~ s{^\Q$root\E/}{};
      my $depth = ($rel =~ tr{/}{/});
      my $dscore = 20 - $depth;
      my $size = $st[7];
      if (!$best || $score > $best->[0] || ($score == $best->[0] && ($dscore > $best->[1] || ($dscore == $best->[1] && $size > $best->[2])))) {
        $best = [$score, $dscore, $size, $full];
      }
    }, no_chdir => 1 }, $root);
    print $best->[3], "\n" if $best;
  ' "$1"
}

engine_of(){
  local d b; d=$(dirname "$1/$2"); b=$(basename "$2"); b="${b%.*}"
  if [ -d "$d/${b}_Data" ]; then echo unity
  elif [ -f "$d/$b.pck" ]; then echo godot
  elif [ -d "$d/www" ] || [ -f "$d/js/rmmz_core.js" ]; then echo rpgmaker
  else echo other; fi
}

# 1回のツリー走査で従来の fingerprint (16文字SHA1) と最新 mtime (built) を同時計算する
scan_meta(){ # dir -> "<fp> <built>"
  perl -MFile::Find -MDigest::SHA=sha1_hex -e '
    chdir $ARGV[0] or exit 1;
    my @lines;
    my $max_m = 0;
    find({ wanted => sub {
      return if $_ eq ".DS_Store";
      my @st = lstat($_);
      return unless @st && -f _;
      my $sz = $st[7];
      my $mt = $st[9];
      $max_m = $mt if $mt > $max_m;
      push @lines, sprintf("%s %d %d\n", $File::Find::name, $sz, $mt);
    }, no_chdir => 0 }, ".");
    my $sha = substr(sha1_hex(join("", sort @lines)), 0, 16);
    printf "%s %d\n", $sha, $max_m;
  ' "$1"
}

fingerprint(){ scan_meta "$1" | cut -d' ' -f1; }
built_of(){ scan_meta "$1" | cut -d' ' -f2; }

clean_name(){ printf '%s' "$1" | perl -pe 's/(?:[\s_\-.]+(?:win(?:dows)?(?:64|32)?|x64|x86|build|release|v\d+(?:\.\d+)*[a-z]?|\d+(?:\.\d+)+[a-z]?|\d{6,8}))+\s*$//i; s/[\/:]/_/g'; }
xml_escape(){ printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
id_for(){
  local b lower; b=$(basename "$1"); b="${b%.*}"
  lower=$(printf '%s' "$b" | tr 'A-Z' 'a-z')
  case "$lower" in game|start|launcher|nw|play|main|"") b="$2" ;; esac
  printf '%s' "$b" | tr '/:' '__'
}
default_args(){ case "$1" in unity) echo "-screen-fullscreen 0 -screen-width 1280 -screen-height 720" ;; godot) echo "--windowed" ;; *) echo "" ;; esac; }

register(){ # id ver rel source fp built
  local id="$1" ver="$2" rel="$3" src="$4" fp="$5" built="$6" meta_pair
  local g="$ROOT/games/$1/$2" vm="$ROOT/meta/$1/versions/$2" eng
  mkdir -p "$vm"
  printf '%s\n' "$rel" > "$vm/exe"; printf '%s\n' "$src" > "$vm/source"
  if [ -z "$fp" ] || [ -z "$built" ]; then
    meta_pair=$(scan_meta "$g")
    [ -n "$fp" ] || fp="${meta_pair%% *}"
    [ -n "$built" ] || built="${meta_pair#* }"
  fi
  echo "$built" > "$vm/built"
  echo "$fp" > "$vm/fingerprint"
  eng=$(engine_of "$g" "$rel"); echo "$eng" > "$ROOT/meta/$id/engine"
  [ -f "$ROOT/meta/$id/args" ] || default_args "$eng" > "$ROOT/meta/$id/args"
  [ -f "$ROOT/meta/$id/runtime" ] || cat "$ROOT/runtimes/default" > "$ROOT/meta/$id/runtime" 2>/dev/null
}

zip_extract(){ # zip dest  (Windows で作られた Shift-JIS 名の zip に対応)
  if zipinfo -1 "$1" 2>/dev/null | perl -MEncode -e 'local $/; my $d=<STDIN>; exit(eval { decode("UTF-8", $d, Encode::FB_CROAK); 1 } ? 0 : 1)'; then
    ditto -x -k "$1" "$2"
  else
    echo "zip names are not UTF-8 -> CP932"
    tar --options hdrcharset=CP932 -xf "$1" -C "$2" || ditto -x -k "$1" "$2"
  fi
}

copy_tree(){ # src dst (同一APFSボリュームならクローンで瞬時に複製)
  cp -cR "$1" "$2" 2>/dev/null || ditto "$1" "$2"
}

dedupe_diff(){ # new prev metaVersionDir : 前ビルドとの差分を記録し、同一ファイルは APFS クローンで一括共有
  perl -MFile::Find -MFile::Compare -MFile::Path=remove_tree -e '
    my ($N, $P, $V) = @ARGV;
    sub scan_dir {
      my ($base) = @_;
      my %map;
      find({ wanted => sub {
        (my $bn = $_) =~ s{^.*/}{};
        return if $bn eq ".DS_Store";
        my @st = lstat($_);
        return unless @st && -f _;
        (my $rel = $File::Find::name) =~ s{^\Q$base\E/}{};
        $map{$rel} = [$st[7], $st[8], $st[9], $st[2] & 07777];
      }, no_chdir => 1 }, $base);
      return \%map;
    }
    my $nmap = scan_dir($N);
    my $pmap = scan_dir($P);
    my ($a, $c, $r, $ns, $ps) = (0, 0, 0, 0, 0);
    my (@diff_lines, @same);

    for my $f (sort keys %$nmap) {
      my ($sz, $at, $mt, $mode) = @{$nmap->{$f}};
      $ns += $sz;
      if (exists $pmap->{$f}) {
        if ($pmap->{$f}[0] == $sz && compare("$P/$f", "$N/$f", 65536) == 0) {
          push @same, [$f, $at, $mt, $mode];
        } else {
          $c++;
          push @diff_lines, "~ $f\n";
        }
      } else {
        $a++;
        push @diff_lines, "+ $f\n";
      }
    }
    for my $f (sort keys %$pmap) {
      $ps += $pmap->{$f}[0];
      if (!exists $nmap->{$f}) {
        $r++;
        push @diff_lines, "- $f\n";
      }
    }

    if (@same) {
      my $clone = "$N.mwclone-$$";
      remove_tree($clone) if -e $clone;
      if (system("/bin/cp", "-cR", $P, $clone) == 0) {
        for my $item (@same) {
          my ($f, $at, $mt, $mode) = @$item;
          my $cf = "$clone/$f";
          next unless -f $cf && !-l $cf;
          chmod($mode, $cf);
          utime($at, $mt, $cf);
          rename($cf, "$N/$f");
        }
      }
      remove_tree($clone) if -e $clone;
    }

    open my $df, ">", "$V/diff_files" or die $!;
    print $df @diff_lines;
    close $df;

    open my $d, ">", "$V/diff" or die $!;
    printf $d "%d %d %d %d\n", $a, $c, $r, ($ns - $ps);
    close $d;
  ' "$1" "$2" "$3"
}

case "$cmd" in
import)
  src="${arg%/}"; [ -e "$src" ] || die "見つかりません: $src"
  tmp="$ROOT/games/.import-$$"; rm -rf "$tmp"; mkdir -p "$tmp"
  trap '[ -n "$tmp" ] && rm -rf "$tmp"' EXIT INT TERM
  case "$src" in
    *.zip|*.ZIP) base=$(basename "$src"); base="${base%.*}"
                 zip_extract "$src" "$tmp" || die "zip を展開できませんでした" ;;
    *.exe|*.EXE) par=$(dirname "$src")
                 case "$par" in "$HOME"|"$HOME/Desktop"|"$HOME/Downloads"|"$HOME/Documents") die "exe ではなく、ゲームのフォルダごとドロップしてください" ;; esac
                 base=$(basename "$par"); copy_tree "$par" "$tmp/$base" || die "コピーに失敗しました" ;;
    *) [ -d "$src" ] || die "zip・フォルダ・exe 以外は未対応です"
       base=$(basename "$src"); copy_tree "$src" "$tmp/$base" || die "コピーに失敗しました" ;;
  esac
  rm -rf "$tmp/__MACOSX"
  # Windows 由来の読み取り専用属性やダウンロード隔離属性を解除（セーブ書き込み失敗や実行ブロックを防ぐ）
  chmod -R u+rwX "$tmp" 2>/dev/null
  xattr -dr com.apple.quarantine "$tmp" 2>/dev/null
  top="$tmp"
  shopt -s dotglob nullglob
  entries=("$tmp"/*)
  shopt -u dotglob nullglob
  [ "${#entries[@]}" -eq 1 ] && [ -d "${entries[0]}" ] && top="${entries[0]}"
  exe=$(pick_exe "$top"); [ -n "$exe" ] || die "起動できる exe が見つかりません"
  rel="${exe#$top/}"
  name=$(clean_name "$base"); [ -n "$name" ] || { name=$(basename "$rel"); name="${name%.*}"; }
  id=$(id_for "$rel" "$name")
  meta_pair=$(scan_meta "$top")
  fp="${meta_pair%% *}"
  built="${meta_pair#* }"
  for v in "$ROOT/meta/$id/versions"/*; do
    if [ -f "$v/fingerprint" ] && [ "$(< "$v/fingerprint")" = "$fp" ]; then
      echo "same as $v"; printf '%s\t%s\n' "$id" "$(basename "$v")" >&3; exit 0
    fi
  done
  prev=$(ls -1 "$ROOT/meta/$id/versions" 2>/dev/null | sort | tail -1)
  ver=$(date +%Y%m%d-%H%M%S)
  mkdir -p "$ROOT/games/$id" "$ROOT/meta/$id"
  mv "$top" "$ROOT/games/$id/$ver" || die "保存に失敗しました"
  rm -rf "$tmp"; tmp=""
  [ -f "$ROOT/meta/$id/name" ] || printf '%s\n' "$name" > "$ROOT/meta/$id/name"
  register "$id" "$ver" "$rel" "$(basename "$src")" "$fp" "$built"
  [ -n "$prev" ] && [ -d "$ROOT/games/$id/$prev" ] && dedupe_diff "$ROOT/games/$id/$ver" "$ROOT/games/$id/$prev" "$ROOT/meta/$id/versions/$ver"
  echo "id=$id ver=$ver exe=$rel prev=$prev"
  printf '%s\t%s\n' "$id" "$ver" >&3 ;;
prefix)
  id="$arg"; p="$ROOT/prefixes/$id"
  [ -d "$p/drive_c" ] && exit 0
  rt=""
  [ -f "$ROOT/meta/$id/runtime" ] && rt=$(< "$ROOT/meta/$id/runtime")
  [ -n "$rt" ] && [ -f "$ROOT/runtimes/$rt/wine_path" ] || { rt=$(< "$ROOT/runtimes/default"); echo "$rt" > "$ROOT/meta/$id/runtime"; }
  t=$(/bin/bash "$ROOT/bin/runtime.sh" template "$rt" 3>&-) || die "Windows 環境の準備に失敗しました: $t"
  [ -d "$t/drive_c" ] || die "Windows 環境のひな形がありません"
  rm -rf "$p"; cp -cR "$t" "$p" 2>/dev/null || cp -R "$t" "$p" || die "Windows 環境を作れませんでした"
  echo "prefix $id <- $t" ;;
app)
  id="$arg"; name=$(< "$ROOT/meta/$id/name")
  latest=$(ls -1 "$ROOT/meta/$id/versions" | sort | tail -1); [ -n "$latest" ] || die "ビルドがありません"
  exe=$(< "$ROOT/meta/$id/versions/$latest/exe")
  old=""
  [ -f "$ROOT/meta/$id/wrapper" ] && old=$(< "$ROOT/meta/$id/wrapper")
  [ -n "$old" ] && rm -rf "$old"
  mkdir -p "$APPS"; app="$APPS/$name.app"; rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  icon=""; t="$ROOT/meta/$id/.iconwork"; rm -rf "$t"; mkdir -p "$t/icon.iconset"
  src_exe="$ROOT/games/$id/$latest/$exe"
  [ -f "$ROOT/meta/$id/steam_dir" ] && src_exe="$(< "$ROOT/meta/$id/steam_dir")/steam.exe"
  if perl "$ROOT/bin/exeicon.pl" "$src_exe" "$t/src.img" &&
     sips -s format png "$t/src.img" --out "$t/icon.png" >/dev/null; then
    cp "$t/icon.png" "$ROOT/meta/$id/icon.png"
    for sz in 16 32 64 128 256 512; do
      sips -z $sz $sz "$t/icon.png" --out "$t/sz_$sz.png" >/dev/null
    done
    cp "$t/sz_16.png"  "$t/icon.iconset/icon_16x16.png"
    cp "$t/sz_32.png"  "$t/icon.iconset/icon_16x16@2x.png"
    cp "$t/sz_32.png"  "$t/icon.iconset/icon_32x32.png"
    cp "$t/sz_64.png"  "$t/icon.iconset/icon_32x32@2x.png"
    cp "$t/sz_128.png" "$t/icon.iconset/icon_128x128.png"
    cp "$t/sz_256.png" "$t/icon.iconset/icon_128x128@2x.png"
    cp "$t/sz_256.png" "$t/icon.iconset/icon_256x256.png"
    cp "$t/sz_512.png" "$t/icon.iconset/icon_256x256@2x.png"
    iconutil -c icns "$t/icon.iconset" -o "$app/Contents/Resources/icon.icns" && icon="<key>CFBundleIconFile</key><string>icon</string>"
  fi
  rm -rf "$t"
  bid="local.portdeck.$(printf '%s' "$id" | shasum | cut -c1-12)"
  xml_name=$(xml_escape "$name")
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>run</string>
<key>CFBundleIdentifier</key><string>$bid</string>
<key>CFBundleName</key><string>$xml_name</string>
<key>CFBundleDisplayName</key><string>$xml_name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSUIElement</key><true/>
$icon
</dict></plist>
PLIST
  printf '#!/bin/bash\nexec /bin/bash "$HOME/PortDeck/bin/launch.sh" %q\n' "$id" > "$app/Contents/MacOS/run"
  chmod +x "$app/Contents/MacOS/run"
  xattr -cr "$app" 2>/dev/null
  codesign --force --sign - "$app" 2>/dev/null
  touch "$app"
  echo "$app" > "$ROOT/meta/$id/wrapper"
  echo "$app" >&3 ;;
steam-install)
  id=Steam; M="$ROOT/meta/$id"; mkdir -p "$M/versions" "$ROOT/games/$id"
  printf 'Steam\n' > "$M/name"; echo steam > "$M/engine"
  want="$arg"
  if [ -z "$want" ] && [ ! -f "$ROOT/runtimes/steam_default" ]; then
    if r=$(/bin/bash "$ROOT/bin/runtime.sh" install-wine 3>&-) && w="${r#* }"; then
      if r2=$(/bin/bash "$ROOT/bin/runtime.sh" install-dxmt "$w" 3>&-) && d="${r2#* }"; then
        echo "$d" > "$ROOT/runtimes/steam_default"
      else
        # DXMT 取得に失敗しても Wine 11 本体なら Steam は起動できる（GPTK/Wine 7.7 へ落ちるのを防ぐ）
        echo "$w" > "$ROOT/runtimes/steam_default"
      fi
    fi
  fi
  if [ -z "$want" ] && [ -f "$ROOT/runtimes/steam_default" ]; then want=$(< "$ROOT/runtimes/steam_default"); fi
  [ -n "$want" ] && [ -f "$ROOT/runtimes/$want/wine_path" ] || want=$(cat "$M/runtime" 2>/dev/null)
  [ -n "$want" ] && [ -f "$ROOT/runtimes/$want/wine_path" ] || want=$(< "$ROOT/runtimes/default")
  cur=$(cat "$M/runtime" 2>/dev/null)
  if [ -d "$ROOT/prefixes/$id/drive_c" ] && [ "$cur" != "$want" ]; then
    mkdir -p "$ROOT/_old"; mv "$ROOT/prefixes/$id" "$ROOT/_old/prefix-Steam-$cur-$$"; rm -f "$M/steam_dir"
    echo "Steam prefix moved ($cur -> $want)"
  fi
  echo "$want" > "$M/runtime"
  [ -f "$M/args" ] || echo "-cef-disable-gpu -no-cef-sandbox" > "$M/args"
  /bin/bash "$ROOT/bin/add-game.sh" prefix "$id" >/dev/null 3>&- || die "Windows 環境を作れませんでした"
  p="$ROOT/prefixes/$id"
  find_steam(){ find "$p/drive_c" -maxdepth 3 -type f -iname steam.exe -path '*Steam*' 2>/dev/null | head -1; }
  S=$(find_steam)
  if [ -z "$S" ]; then
    mkdir -p "$ROOT/cache"
    if [ ! -s "$ROOT/cache/SteamSetup.exe" ]; then
      curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 -o "$ROOT/cache/SteamSetup.exe.part" \
        "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe" &&
        mv -f "$ROOT/cache/SteamSetup.exe.part" "$ROOT/cache/SteamSetup.exe" || { rm -f "$ROOT/cache/SteamSetup.exe.part"; die "Steam のダウンロードに失敗しました"; }
    fi
    W=$(< "$ROOT/runtimes/$(< "$M/runtime")/wine_path")
    ( exec 3>&-; export WINEPREFIX="$p" WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe="
      "$W" "$ROOT/cache/SteamSetup.exe" /S; "$(dirname "$W")/wineserver" -w )
    S=$(find_steam)
    [ -n "$S" ] || { rm -f "$ROOT/cache/SteamSetup.exe"; die "Steam のインストールに失敗しました"; }
  fi
  dirname "$S" > "$M/steam_dir"
  ver=$(ls -1 "$M/versions" | sort | tail -1)
  if [ -z "$ver" ]; then
    ver=$(date +%Y%m%d-%H%M%S); mkdir -p "$M/versions/$ver" "$ROOT/games/$id/$ver"
    echo steam.exe > "$M/versions/$ver/exe"; echo "Steam (Windows)" > "$M/versions/$ver/source"; date +%s > "$M/versions/$ver/built"
  fi
  echo "steam at $S"
  echo "$id" >&3 ;;
migrate)
  mkdir -p "$ROOT/_old"
  for g in "$ROOT/games"/*; do
    [ -d "$g" ] || continue; x=$(basename "$g")
    if [ ! -d "$ROOT/meta/$x" ]; then
      mv "$g" "$ROOT/_old/game-$x-$$"
      [ -d "$ROOT/prefixes/$x" ] && mv "$ROOT/prefixes/$x" "$ROOT/_old/prefix-$x-$$"
      echo "legacy $x -> _old"
    fi
  done
  for m in "$ROOT/meta"/*; do
    [ -f "$m/exe" ] || continue
    oid=$(basename "$m"); rel=$(< "$m/exe"); name=$(cat "$m/name" 2>/dev/null || echo "$oid")
    id=$(id_for "$rel" "$name")
    ver=$(stat -f '%Sm' -t '%Y%m%d-%H%M%S' "$ROOT/games/$oid")
    mv "$ROOT/games/$oid" "$ROOT/games/.mig-$$" || continue
    mkdir -p "$ROOT/games/$id" "$ROOT/meta/$id"
    mv "$ROOT/games/.mig-$$" "$ROOT/games/$id/$ver"
    [ -f "$ROOT/meta/$id/name" ] || printf '%s\n' "$name" > "$ROOT/meta/$id/name"
    [ -f "$m/args" ] && [ ! -f "$ROOT/meta/$id/args" ] && cp "$m/args" "$ROOT/meta/$id/args"
    register "$id" "$ver" "$rel" "$name" "" ""
    rm -rf "$APPS/$name.app"
    if [ "$id" != "$oid" ]; then
      [ -d "$ROOT/prefixes/$oid" ] && [ ! -d "$ROOT/prefixes/$id" ] && mv "$ROOT/prefixes/$oid" "$ROOT/prefixes/$id"
      rm -rf "$m"
    else
      rm -f "$m/exe"
    fi
    echo "migrated $oid -> $id/$ver"; echo "$id" >&3
  done ;;
*) die "unknown command" ;;
esac
