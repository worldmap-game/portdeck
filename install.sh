#!/bin/bash
# PortDeck ワンライナーインストーラ（人間・LLMエージェント両対応 / Git・Xcode不要）
# 実行例:
#   curl -fsSL https://raw.githubusercontent.com/<OWNER>/<REPO>/main/install.sh | bash
# オプション:
#   --repo <owner/repo>   取得元の GitHub リポジトリを指定
#   --from-pkg <tar.gz>   ローカルの PortDeck-update.tar.gz からオフライン導入
#   --no-engine           アプリ本体のみ導入（数秒で完了・Wineエンジンは後で portdeck engine で取得）
#   --no-open             完了後に PortDeck.app を自動で開かない（ヘッドレス/LLM作業用）
set -eo pipefail
export LANG="${LANG:-ja_JP.UTF-8}" LC_CTYPE="${LC_CTYPE:-UTF-8}"

DEFAULT_REPO="worldmap-game/portdeck"
REPO="${PORTDECK_REPO:-$DEFAULT_REPO}"
FROM_PKG=""
SKIP_ENGINE=0
NO_OPEN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --from-pkg) FROM_PKG="$2"; shift 2 ;;
    --no-engine) SKIP_ENGINE=1; shift ;;
    --no-open) NO_OPEN=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: PortDeck は macOS 専用です。" >&2; exit 1
fi

ARCH="$(uname -m)"
echo "==> PortDeck インストールを開始します (macOS $(sw_vers -productVersion) / $ARCH)"

# 1. Apple Silicon の場合は Rosetta 2 を確認（まず sudo なしで導入を試みる）
if [ "$ARCH" = "arm64" ] && ! /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
  echo "==> Rosetta 2 をインストールしています…"
  if ! /usr/sbin/softwareupdate --install-rosetta --agree-to-license 2>/dev/null; then
    if [ -t 0 ]; then
      sudo /usr/sbin/softwareupdate --install-rosetta --agree-to-license
    else
      echo "ACTION_REQUIRED: Rosetta 2 の導入に管理者権限が必要です。ターミナルで以下を1回実行してください:" >&2
      echo "  sudo /usr/sbin/softwareupdate --install-rosetta --agree-to-license" >&2
      exit 2
    fi
  fi
fi

# 2. リリースパッケージ (PortDeck-update.tar.gz) を取得（Xcode Command Line Tools や git は一切不要）
STAGE=$(mktemp -d /tmp/portdeck-install.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT

if [ -n "$FROM_PKG" ]; then
  [ -f "$FROM_PKG" ] || { echo "ERROR: パッケージが見つかりません: $FROM_PKG" >&2; exit 1; }
  cp -p "$FROM_PKG" "$STAGE/pkg.tar.gz"
else
  [ -n "$REPO" ] || { echo "ERROR: リポジトリが未指定です (--repo <owner/repo> を指定してください)" >&2; exit 1; }
  echo "==> 最新リリースを確認しています ($REPO)…"
  DL_URL=""
  if json=$(curl -fsSL --retry 2 --connect-timeout 15 -H "Accept: application/vnd.github+json" "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null); then
    DL_URL=$(printf '%s' "$json" | grep -o '"browser_download_url": *"[^"]*PortDeck-update\.tar\.gz"' | head -1 | sed 's/.*"\(http[^"]*\)"/\1/')
  fi
  if [ -z "$DL_URL" ]; then
    eff=$(curl -fsSLI --retry 2 --connect-timeout 15 -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest") || true
    case "$eff" in
      */releases/tag/*)
        tag="${eff##*/releases/tag/}"; tag="${tag%%\?*}"
        html=$(curl -fsSL --retry 2 --connect-timeout 15 "https://github.com/$REPO/releases/expanded_assets/$tag") || true
        rel=$(printf '%s' "$html" | grep -oE "/$REPO/releases/download/[^\"<> ]*PortDeck-update\.tar\.gz" | head -1)
        [ -n "$rel" ] && DL_URL="https://github.com$rel" ;;
    esac
  fi
  [ -n "$DL_URL" ] || { echo "ERROR: $REPO の最新リリースから PortDeck-update.tar.gz を見つけられませんでした" >&2; exit 1; }
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$STAGE/pkg.tar.gz" "$DL_URL"
fi

mkdir -p "$STAGE/pkg"
tar -xzf "$STAGE/pkg.tar.gz" -C "$STAGE/pkg"
[ -f "$STAGE/pkg/src/setup.command" ] || { echo "ERROR: パッケージ内に setup.command がありません" >&2; exit 1; }
[ -n "$REPO" ] && printf '%s\n' "$REPO" > "$STAGE/pkg/src/update_repo"

# 3. setup.command を非対話オプション付きで実行（既存 ~/MacWine の移行も自動実行）
PORTDECK_SKIP_ENGINE="$SKIP_ENGINE" PORTDECK_NO_OPEN="$NO_OPEN" /bin/bash "$STAGE/pkg/src/setup.command"

# 4. ~/.local/bin があれば portdeck CLI のシンボリックリンクを張る
if mkdir -p "$HOME/.local/bin" 2>/dev/null && [ -w "$HOME/.local/bin" ]; then
  ln -sf "$HOME/PortDeck/bin/portdeck" "$HOME/.local/bin/portdeck"
fi

echo "==> PortDeck の準備が完了しました！"
echo "    GUIアプリ: $HOME/Applications/PortDeck.app"
echo "    CLIツール: $HOME/PortDeck/bin/portdeck (doctor / import / launch / steam / update)"
