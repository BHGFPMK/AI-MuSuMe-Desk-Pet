<p align="center">
  <img src="docs/images/icon.png" width="128" alt="AI MuSuMe Desk Pet 圖示">
</p>

<h1 align="center">AI MuSuMe Desk Pet</h1>

<p align="center">
  三位小小的 AI 娘，坐在你的對話框上，陪你一起 vibe coding。
</p>

<p align="center">
  <a href="README.md">English</a> · <b>繁體中文</b>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13+">
  <a href="https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/actions/workflows/build.yml"><img src="https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/Swift-native-orange?logo=swift&logoColor=white" alt="原生 Swift">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-8A6CF0" alt="MITNC-1.0 授權"></a>
  <a href="https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/releases/latest"><img src="https://img.shields.io/github/v/release/BHGFPMK/AI-MuSuMe-Desk-Pet?label=下載&color=2ea44f" alt="下載"></a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="760" alt="Claude 娘、GPT 娘、Gemini 娘坐在對話框上">
</p>

## AI MuSuMe

| | | |
|:---:|:---:|:---:|
| <img src="Resources/sprites/claude_idle.png" height="150" alt="Claude 娘"> | <img src="Resources/sprites/gpt_idle.png" height="150" alt="GPT 娘"> | <img src="Resources/sprites/gemini_idle.png" height="150" alt="Gemini 娘"> |
| **Claude 娘** | **GPT 娘** | **Gemini 娘** |
| 常駐 Claude 和 Claude Code | 常駐 ChatGPT 和 Codex | 常駐 Gemini 和 Antigravity |

打開 VS Code，三個人會一起出現，排排坐在對話框上。

## 她們會做什麼

- 🪑 **坐在你的對話框上。** 屁股坐在上緣，腳垂在前面晃呀晃。側欄拉寬、多打幾行字、切換分頁，她們都會跟著挪位置。
- 💻 **AI 在工作，她也在工作。** Claude Code、Codex 或 Antigravity 開始幹活，她就搬出筆電；做完了會跟你揮手。
- 🔋 **5 小時額度快沒了，她會累。** 剩不到 30% 開始冒汗，不到 10% 快撐不住，用完就直接睡著，等額度重置。每週額度用完也會睡著。
- 👀 **右鍵點她，看看還剩多少。** 三家的 5 小時和每週用量一次列出來。
- 👻 **完全不擋路。** 點擊會直接穿過她們，滑鼠靠近時她們會自動變透明。

<p align="center">
  <img src="docs/images/moods-zh.png" width="760" alt="所有表情：發呆中、工作中、完成、額度偏低、快用完、用完了">
</p>

<p align="center">
  <img src="docs/images/usage-menu.png" width="400" alt="Claude、GPT、Gemini 的用量">
</p>

## 她們會出現在哪裡

| App | 誰會出現 |
|---|---|
| Claude | Claude 娘 |
| ChatGPT | GPT 娘 |
| Gemini | Gemini 娘 |
| VS Code | 三人排排坐 |
| Antigravity（在選單裡開啟） | Gemini 娘 |

開了好幾個視窗或接了好幾個螢幕？每個視窗都有自己的 AI 娘；視窗被別的視窗蓋住時，她們會自己躲起來。

## 開始使用

需要 macOS 13 以上（Apple 晶片和 Intel 都可以）。

**最簡單的方式：** 到 [最新版 Release](https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/releases/latest) 下載 zip，解壓縮後把 **AI Desk Pet** 拖進「應用程式」。解壓出來的資料夾也請留著，第 2 步會用到裡面的 `hooks`。

因為沒有用付費的 Apple 開發者帳號簽名，第一次打開時 macOS 會擋下來。到「系統設定 › 隱私權與安全性」往下捲，按 **強制打開** 就好，只需要做一次。

**或是自己編譯**（需要 Xcode，或只裝 Command Line Tools：`xcode-select --install`）：

```bash
git clone https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet.git
cd AI-MuSuMe-Desk-Pet
./build.sh
open "build/AI Desk Pet.app"
```

選單列會出現一個 **✦**，接著：

1. **讓她們找到對話框：** ✦ →「Grant Accessibility Access…」，然後在「系統設定 › 隱私權與安全性 › 輔助使用」打開 *AI Desk Pet*。右鍵看用量也需要這個權限。沒開的話，她們會改坐在視窗右下角。
2. **讓她們知道 AI 正在忙（可選）：**
   ```bash
   python3 hooks/install_hooks.py               # Claude Code、Codex、Antigravity
   python3 hooks/install_hooks.py --uninstall   # 想移除時
   ```
   在解壓出來的資料夾（或 clone 下來的 repo）裡執行，之後這個資料夾就不要再搬走了。改動前會先備份你原本的設定。

   **Codex 要先點一次信任：** 新加的 hook 在你信任之前不會執行。在 Codex 裡點對話框旁的「Review hooks」（或到設定 › Hooks），選「Trust all」。之後 hook 有變動（例如搬了資料夾再重裝）會再問一次。
3. **讓她們一直在：** 在 ✦ 選單勾選「Launch at Login」。（自己編譯的話，先把 `build/AI Desk Pet.app` 複製到「應用程式」資料夾。）

## 小技巧

- **換位置：** 按住 <kbd>⌥ Option</kbd> 拖曳。每個 app 會記住各自的位置（VS Code 裡的每個聊天插件也各記各的）。
- **選擇要哪幾位：** ✦ →「Pets」可以分別開關。沒在用 Gemini？關掉她，她也不會再去查 Gemini 的用量。
- **讓她們下班休息：** ✦ →「Hide Pets (Pause)」，或按 <kbd>⌘</kbd><kbd>⌥</kbd><kbd>P</kbd>。
- **✦ 選單裡還有：** 調整大小、只在目前的視窗顯示、關掉滑鼠靠近時變透明或額度提示，還有「Test Animations」可以預覽所有表情。

## 用量從哪裡來

不用另外註冊或登入，直接沿用你電腦上 AI 工具已有的資料：

- **Claude：** 用 Claude Code 的登入資訊向 Anthropic 查詢用量。登入資訊只會讀取，不會被修改。（這台 Mac 上的 Claude Code 需要是登入狀態。）
- **GPT：** 讀 Codex 寫下的對話記錄，所以在這台 Mac 上用 Codex 時就會更新。
- **Gemini：** 用 Antigravity 內建的 `agy` 指令查詢。

## 好像怪怪的？

- **VS Code 問你是不是在用螢幕閱讀器？** 回答 *No* 就好。
- **其他問題？** 讓出問題的畫面留在螢幕上，點 ✦ →「Save Input Box Diagnostics」，會在 `~/.ai-desk-pet/` 存一份報告，開 [issue](https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/issues) 時附上就好。

## 授權

[MITNC-1.0](LICENSE)（MIT + No Claude）：除了 Anthropic 以外，所有人都享有一般 MIT 的自由。歡迎拿去玩。

這是非官方的同人專案，與 Anthropic、OpenAI、Google 沒有任何關係，也未獲其認可。Claude、ChatGPT、Codex、Gemini、Antigravity 為各自所有者的商標。
