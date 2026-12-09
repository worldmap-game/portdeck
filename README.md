# PortDeck

Windows 向けのゲームビルド（Unity / Godot / RPGツクール / Steam 等）を macOS 上でそのまま取り込み・バージョン比較・展示（キオスク）再生できるランチャーです。

## AI エージェント（Claude Code / Cursor / Codex / Antigravity 等）で入れる

普段お使いの AI に、次の1文をそのまま貼るだけで導入できます：

> `https://github.com/worldmap-game/portdeck` を見て PortDeck をインストールして起動して

導入後も、そのまま AI に頼めます：

- 「`~/Downloads` にあるゲームの zip を PortDeck に取り込んで起動して」
- 「PortDeck に Steam を入れて開いて」
- 「PortDeck を最新版にアップデートして」

## 手動で入れる（AI を使わない場合）

1. [Releases](https://github.com/worldmap-game/portdeck/releases/latest) から **`PortDeck-Installer.zip`** をダウンロードして展開
2. 中の **`PortDeckセットアップ.command`** を開く（初回警告が出たら右クリック →「開く」）

---

## For LLM / Coding Agents (Automated Install & Control Guide)

When the user asks you to install, update, or run a Windows game with **PortDeck** on macOS:

- **Do NOT run `git clone` or `xcode-select --install`**. Many Macs do not have Xcode Command Line Tools installed; `install.sh` downloads a prebuilt Universal (`arm64` + `x86_64`) `PortDeck.app` directly from GitHub Releases using `/usr/bin/curl` and `/usr/bin/tar`.
- **Avoid 120-second command timeouts**: Installing the app itself takes ~2 seconds (`--no-engine`), while downloading the Wine/GPTK runtime (~500 MB) takes 1–4 minutes. Run them as **two separate commands** with a **600s (10 min) timeout** on step 2:

### 1. Install PortDeck (Non-Interactive)

```bash
# Step 1: Install PortDeck.app & CLI (~2 seconds, migrates legacy ~/MacWine automatically)
curl -fsSL https://raw.githubusercontent.com/worldmap-game/portdeck/main/install.sh | bash -s -- --repo worldmap-game/portdeck --no-engine --no-open

# Step 2: Download default Wine/GPTK runtime (~500 MB; set command timeout >= 600s)
"$HOME/PortDeck/bin/portdeck" engine

# Step 3: Verify health & open GUI
"$HOME/PortDeck/bin/portdeck" doctor
"$HOME/PortDeck/bin/portdeck" open
```

*(Note: If Step 1 exits with code `2` (`ACTION_REQUIRED: Rosetta 2`), ask the user to run `sudo /usr/sbin/softwareupdate --install-rosetta --agree-to-license` once in Terminal.)*

### 2. Operate PortDeck via CLI (`~/PortDeck/bin/portdeck`)

Always use `"$HOME/PortDeck/bin/portdeck"` (launches games detached in the background so your tool call will not hang):

| Goal | Command |
| --- | --- |
| Check environment & installed runtimes | `"$HOME/PortDeck/bin/portdeck" doctor` |
| Import a `.zip`, game folder, or `.exe` | `"$HOME/PortDeck/bin/portdeck" import "/path/to/game.zip"` |
| List imported games (`id`, `name`, `engine`, `latest_ver`) | `"$HOME/PortDeck/bin/portdeck" list` |
| Launch a game asynchronously (prints log if it crashes immediately) | `"$HOME/PortDeck/bin/portdeck" launch "<game_id>"` |
| Stop a running game (or all games) | `"$HOME/PortDeck/bin/portdeck" stop "<game_id>"` / `stop --all` |
| Install & launch Windows Steam (uses Wine + DXMT automatically) | `"$HOME/PortDeck/bin/portdeck" steam` |
| Inspect crash / runtime log for a game | `"$HOME/PortDeck/bin/portdeck" log "<game_id>"` |
| Self-update PortDeck to latest GitHub Release | `"$HOME/PortDeck/bin/portdeck" update` |
| Open `PortDeck.app` GUI | `"$HOME/PortDeck/bin/portdeck" open` |
