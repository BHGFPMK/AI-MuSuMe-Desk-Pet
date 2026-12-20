# AI Desk Pet

輕量原生 macOS 像素 AI 娘桌寵，支援 **Claude 娘 / GPT 娘 / Gemini 娘**，自動貼合你的 AI 視窗輸入框上緣並聯動三家 Coding Agent Hooks。

## 支援的軟體與出場規則

- **ChatGPT.app** (`com.openai.codex`) → GPT 娘
- **Claude.app** (`com.anthropic.claudefordesktop`) → Claude 娘
- **Gemini.app** (`com.google.GeminiMacOS`) → Gemini 娘
- **Visual Studio Code.app** (`com.microsoft.VSCode`) → **Claude 娘 ｜ GPT 娘 ｜ Gemini 娘** 排排坐（對應右側欄分頁順序）
- **Antigravity.app**（可選，菜單欄內開關） → Gemini 娘

## 操作方式

- **調整座位**：按住 `Option (⌥)` 鍵約 0.2 秒，直接拖曳桌寵到輸入框最順眼的位置，鬆手即自動記住該軟體專屬座標。
- **滑鼠穿透**：平常完全不擋點擊；滑鼠移到角色上方會自動淡出（可在菜單欄關閉）。
- **多視窗同顯**：左右分屏或雙螢幕時各視窗同時顯示，若被其他視窗遮住會自動隱藏不穿幫；也可在菜單欄切換「僅前景視窗顯示」。開啟／儲存對話框等子視窗不會再多冒出一組 AI 娘。
- **一鍵下班**：點右上角菜單欄 `✦` 圖示 →「Hide Pets (Pause)」或 `⌘⌥P`。

## 追蹤輸入框（Follow Chat Input Box）

開啟後（預設開啟），AI 娘會坐在**真正的輸入框**上：側欄變寬變窄、輸入多行讓輸入框長高時都會跟著移動。

- 需要「輔助使用」權限：菜單欄 →「Grant Accessibility Access…」，在 系統設定 › 隱私權與安全性 › 輔助使用 中勾選 AI Desk Pet。未授權時會退回原本「貼視窗右下角」的定位。
- 找到輸入框後，`Option` 拖曳調整的是「相對輸入框」的座位，與舊的視窗座位分開記憶。
- `build.sh` 的簽名綁定 bundle ID（`com.bhgfpmk.ai-desk-pet`），授權一次後，重新編譯也會保留輔助使用權限。
- VS Code / Claude 等 Electron 應用：新版 Electron 會自動提供輕量的無障礙資訊，沒有副作用。若遇到較舊版本，程式才會改用 `AXManualAccessibility` 開關，此時 VS Code 可能詢問「是否正在使用螢幕閱讀器」，回答 **No**（或設定 `"editor.accessibilitySupport": "off"`）即可維持原樣；關閉此功能或結束程式時會自動還原。
- AI 娘以「屁股」對齊輸入框上緣（三人各自的座位高度已對齊，略微壓住邊框），腳自然垂在輸入框前面。Gemini 的坐姿圖比較矮，畫的時候放大 1.1 倍，讓三人看起來差不多高。
- 切換分頁等導致輸入框暫時找不到時，AI 娘會在原地等最多 2.5 秒，找到新的輸入框後直接移過去。
- 疑難排解：在出問題的畫面上點菜單「Save Input Box Diagnostics」，會在 `~/.ai-desk-pet/` 產生 `diagnostics-時間.txt`，記錄偵測到的所有輸入框與判斷理由。另可 `defaults write com.bhgfpmk.ai-desk-pet aiDeskPet.debug -bool true` 後重開，持續記錄到 `~/.ai-desk-pet/debug.log`。

## 用量顯示（Usage）

不需要 Quota 插件，也不用另外登入：直接讀各家官方工具本來就存在這台 Mac 上的資料。

- **GPT · Codex**：讀 `~/.codex/sessions` 對話記錄裡的用量（5 小時、每週的已用 % 與重置時間）。只讀本機檔案，不連網。只有在這台電腦上用 Codex（CLI、VS Code 插件或 ChatGPT app 的 Codex 模式）時才會更新；過了重置時間會自動視為歸零。
- **Claude**：讀 Claude Code 存在鑰匙圈裡的登入資訊（「Claude Code-credentials」），每 3 分鐘查一次 Claude 的用量（5 小時、每週）。只讀，不會更新或另存 token；token 過期時等 Claude Code 自己更新。讀取是透過 macOS 內建的 `security` 工具（Claude Code 自己也是用它存取這個項目），所以通常不會跳出鑰匙圈的詢問視窗。
- **Gemini · Antigravity**：每 6 分鐘執行一次 Antigravity 的官方指令 `agy usage --json`（`~/.gemini/bin/agy`），取「Gemini Models」那一組的 5 小時與每週額度。Gemini app 本身沒有可讀的用量資料。
- 選單裡的「Refresh Usage」會立刻重新讀取三家。讀不到時，選單會寫出原因。

AI 娘會依剩餘額度（5 小時與每週取較少的那個）改變樣子。閒著的時候換成專屬的圖（`<角色>_low.png`、`<角色>_critical.png`、`<角色>_depleted.png`，由 Gemini 繪製）；工作中或剛完成時維持原本的圖，改在頭旁疊上小圖示：

| 剩餘 | 樣子 |
| --- | --- |
| 30% 以下 | 冒汗滴、黃色電池 |
| 10% 以下 | 紅色電池、托腮，呼吸變慢 |
| 用完 | 閉眼打瞌睡冒「Zzz」，頭上顯示多久後重置 |

- **右鍵點 AI 娘的上半身**：跳出三家的用量。垂在輸入框裡的腳不攔截點擊，左鍵一律穿透。右鍵攔截需要輔助使用權限（與追蹤輸入框共用）。
- **右上角選單**：最上面同樣列出三家的用量。
- 選單中的「Show Usage on Pets」可以關掉 AI 娘身上的提示；「Test Animations」裡可以預覽三種樣子。
- 選單中的「Pets」可以分別開關三位 AI 娘。關掉的那位不會出現（VS Code 裡的那排會自動變短），也不會再讀取她那家的用量，例如沒用 Claude Code 的人關掉 Claude 娘，程式就完全不會碰 Claude Code 的登入資訊。

## 需求

- macOS 13 以上
- Xcode 或 Xcode Command Line Tools（`xcode-select --install`），用來執行 `swiftc` 編譯

## 編譯與啟動

```bash
./build.sh
open "build/AI Desk Pet.app"
```

想長期使用的話，把 `build/AI Desk Pet.app` 複製到 `/Applications` 再開啟，並在菜單中勾選「Launch at Login」。

## 安裝 / 移除三家 Hooks

```bash
# 安裝到 Claude Code、Codex、Antigravity
python3 hooks/install_hooks.py

# 如需完整移除
python3 hooks/install_hooks.py --uninstall
```
