<p align="center">
  <img src="docs/images/icon.png" width="128" alt="AI MuSuMe Desk Pet icon">
</p>

<h1 align="center">AI MuSuMe Desk Pet</h1>

<p align="center">
  Three tiny AI girls who sit on your chat box and keep you company while you vibe-code.
</p>

<p align="center">
  <b>English</b> · <a href="README.zh-TW.md">繁體中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13+">
  <a href="https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/actions/workflows/build.yml"><img src="https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/Swift-native-orange?logo=swift&logoColor=white" alt="Native Swift">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-8A6CF0" alt="MITNC-1.0 License"></a>
  <a href="https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/releases/latest"><img src="https://img.shields.io/github/v/release/BHGFPMK/AI-MuSuMe-Desk-Pet?label=download&color=2ea44f" alt="download"></a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="760" alt="Claude-chan, GPT-chan and Gemini-chan sitting on a chat input box">
</p>

## AI MuSuMe

| | | |
|:---:|:---:|:---:|
| <img src="Resources/sprites/claude_idle.png" height="150" alt="Claude-chan"> | <img src="Resources/sprites/gpt_idle.png" height="150" alt="GPT-chan"> | <img src="Resources/sprites/gemini_idle.png" height="150" alt="Gemini-chan"> |
| **Claude-chan** | **GPT-chan** | **Gemini-chan** |
| Hangs out on Claude and Claude Code | Hangs out on ChatGPT and Codex | Hangs out on Gemini and Antigravity |

Open VS Code and all three show up together, lined up on your chat box.

## What they do

- 🪑 **They sit on your chat box.** Right on its top edge, legs dangling. Make the sidebar wider, type a few more lines, switch tabs, and they scoot along with it.
- 💻 **They work when your agent works.** Claude Code, Codex or Antigravity starts on a task and out comes the laptop. When it finishes, she waves to let you know.
- 🔋 **They get tired when your 5-hour quota runs low.** Under 30% she starts to sweat, under 10% she's barely holding on, and at 0% she falls asleep until the limit resets. Using up the weekly limit puts her to sleep too.
- 👀 **Right-click one to check your limits.** You'll see the 5-hour and weekly usage for all three providers at once.
- 👻 **They never get in your way.** Clicks go straight through them, and they fade out when your mouse comes close.

<p align="center">
  <img src="docs/images/moods.png" width="760" alt="Every mood: chilling, working, done, low, almost out, out">
</p>

<p align="center">
  <img src="docs/images/usage-menu.png" width="400" alt="Usage for Claude, GPT and Gemini">
</p>

## Where they show up

| App | Who's there |
|---|---|
| Claude | Claude-chan |
| ChatGPT | GPT-chan |
| Gemini | Gemini-chan |
| VS Code | All three, side by side |
| Antigravity (turn on in the menu) | Gemini-chan |

Got more than one window or screen? Each window gets its own girls, and they hide when another window covers them.

## Getting started

You'll need macOS 13 or later (Apple silicon or Intel).

**The easy way:** grab the zip from the [latest release](https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/releases/latest), unzip it, and drag **AI Desk Pet** into Applications. Keep the unzipped folder somewhere too: the `hooks` inside it are used in step 2.

The app isn't signed with a paid Apple developer account, so the first time you open it macOS will refuse. Go to System Settings › Privacy & Security, scroll down, and click **Open Anyway**. You only have to do this once.

**Or build it yourself** (needs Xcode, or just the Command Line Tools: `xcode-select --install`):

```bash
git clone https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet.git
cd AI-MuSuMe-Desk-Pet
./build.sh
open "build/AI Desk Pet.app"
```

A **✦** appears in your menu bar. Then:

1. **Let them find your chat box:** ✦ → **Grant Accessibility Access…**, then switch on *AI Desk Pet* under System Settings › Privacy & Security › Accessibility. This also lets you right-click them. Without it, they sit in the window's bottom-right corner instead.
2. **Let them know when your agent is busy (optional):**
   ```bash
   python3 hooks/install_hooks.py               # Claude Code, Codex and Antigravity
   python3 hooks/install_hooks.py --uninstall   # take them out again
   ```
   Run it from the unzipped folder (or the cloned repo) and leave that folder where it is afterwards. Your existing settings are backed up before anything changes.

   **Codex asks once:** new hooks stay off until you trust them. In Codex, click **Review hooks** next to the chat box (or open Settings › Hooks) and choose **Trust all**. Codex asks again whenever the hooks change, for example if you move the folder and install them again.
3. **Keep them around:** tick **Launch at Login** in the ✦ menu. (Built it yourself? Copy `build/AI Desk Pet.app` to `/Applications` first.)

## Tips

- **Move them:** hold <kbd>⌥ Option</kbd> and drag. Each app remembers its own spot (in VS Code, so does each chat extension).
- **Pick your girls:** ✦ → **Pets** turns each one on or off. Not using Gemini? Switch her off and she stops checking Gemini usage too.
- **Send them home for a bit:** ✦ → **Hide Pets (Pause)**, or <kbd>⌘</kbd><kbd>⌥</kbd><kbd>P</kbd>.
- **Also in the ✦ menu:** pet size, show them only on the active window, turn off the fade-on-hover or the tired looks, and preview every mood under **Test Animations**.

## Where the usage comes from

No extra accounts or logins. The girls reuse what your AI tools already have on your Mac:

- **Claude:** asks Anthropic for your usage with your Claude Code login. The login is only read, never changed. (Claude Code has to be signed in on this Mac.)
- **GPT:** the session logs Codex writes, so it updates whenever you use Codex on this Mac.
- **Gemini:** Antigravity's own `agy` command line tool.

## Something off?

- **VS Code asks if you're using a screen reader?** Just answer *No*.
- **Something else?** Leave the problem on screen and choose ✦ → **Save Input Box Diagnostics**. That saves a report in `~/.ai-desk-pet/`, which you can attach to an [issue](https://github.com/BHGFPMK/AI-MuSuMe-Desk-Pet/issues).

## License

[MITNC-1.0](LICENSE) (MIT + No Claude): the usual MIT freedoms for everyone except Anthropic. Have fun with it.

This is an unofficial fan project, not affiliated with or endorsed by Anthropic, OpenAI or Google. Claude, ChatGPT, Codex, Gemini and Antigravity are trademarks of their respective owners.
