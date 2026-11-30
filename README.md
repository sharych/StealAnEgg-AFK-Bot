# Steal an Egg — Smart AFK Fishing, Treadmill & Tundra Bot (v6.0)

[![Release Build](https://github.com/sharych/StealAnEgg-AFK-Bot/actions/workflows/release.yml/badge.svg)](https://github.com/sharych/StealAnEgg-AFK-Bot/actions/workflows/release.yml)

An external, screen-reading AFK automation GUI for Roblox **Steal an Egg** available for both **Windows** and **macOS** (Apple Silicon & Intel).

> **Safety Note:** 100% external. Uses standard OS screen capture and mouse/keyboard events with zero memory reading or injection into Roblox.

---

## Table of Contents
1. [Download & Installation](#download--installation)
2. [How to Use — AFK Fishing (`F6`)](#how-to-use--afk-fishing-f6)
3. [How to Use — Treadmill Speed AFK (`F8`)](#how-to-use--treadmill-speed-afk-f8)
4. [How to Use — Tundra AFK (`F9`) & Bat Switch Only (`F10`)](#how-to-use--tundra-afk-f9--bat-switch-only-f10)
5. [Hotkeys & Controls](#hotkeys--controls)
6. [Default Settings Reference](#default-settings-reference)
7. [Troubleshooting](#troubleshooting)
8. [Building from Source](#building-from-source)

---

## Download & Installation

Download the latest ready-to-use files from the **[Releases](https://github.com/sharych/StealAnEgg-AFK-Bot/releases)** page:

### Windows (Windows 10 / 11)
1. Download **`StealAnEgg_AFK_Fishing_Bot_Windows.exe`**.
2. Double-click to run (no Python, Java, or external runtime install needed).
3. *If Windows SmartScreen appears:* click **More info** -> **Run anyway**.

### macOS (macOS 14 Sonoma / macOS 15 Sequoia+)
1. Download and unzip **`StealAnEgg_AFK_Bot_macOS.app.zip`**.
2. Move **`StealAnEgg_AFK_Bot.app`** to your **Applications** folder or Desktop.
3. On first launch, if macOS says it is from an unidentified developer:
   - **macOS 15 Sequoia+:** Click **Done**, then open **System Settings -> Privacy & Security** -> scroll down and click **Open Anyway** (or run `xattr -cr /Applications/StealAnEgg_AFK_Bot.app` in Terminal).
   - **macOS 14 Sonoma:** **Right-click -> Open -> Open**.
4. Grant the required permissions in **System Settings -> Privacy & Security**:
   - **Accessibility** -> Turn ON `StealAnEgg_AFK_Bot` *(if upgrading from an older version, remove `-` and re-add it so macOS refreshes the code signature cache)*
   - **Screen Recording** -> Turn ON `StealAnEgg_AFK_Bot`
5. Restart the app once after toggling permissions.

---

## How to Use — AFK Fishing (`F6`)

1. Equip your **Fishing Rod in Hotbar Slot `9`** (and keep your swap item/egg in **Slot `3`** if using the **2x Hotbar Swap Glitch**).
2. Stand facing the water with the rod **held in hand (NOT cast yet)**.
3. On **Tab 2 -> Casting**, click **`Pick Point (3s Countdown)`** and hover over the water in Roblox if you use a custom screen resolution or windowed layout (settings auto-save across restarts).
4. Press **`F6`** (or click **`FISHING (F6)`**). Press **`F6`** anytime to stop.

---

## How to Use — Treadmill Speed AFK (`F8`)

Designed so your character **never steps off or resets on the treadmill**:

1. Walk onto your treadmill in **Steal an Egg** and confirm your character is running and gaining Speed.
2. Press **`F8`** (or click **`TREADMILL (F8)`**).
3. **Zero `WASD` keys are pressed.** Every randomized **`45–110` seconds** (configurable on **Tab 3**), the bot smoothly Right-Click rotates the camera and returns to center. Press **`F8`** anytime to stop.

---

## How to Use — Tundra AFK (`F9`) & Bat Switch Only (`F10`)

Built for **Update 15: Frozen Awakening (Tundra)** and PvP / monster combat on **Tab 4 (`4. Tundra & Bat Switch`)**:

### Mode A: Full Tundra AFK (`F9`)
1. Open **Tab 4 -> 4. Tundra & Bat Switch**.
2. Set your **`Switch Bat Slots on Swing`** list (comma or space separated, e.g. `1,3,4,5` or `1,2,3`).
3. Configure **Creature Screen Scan**:
   - Use **`Auto (HP Red + Vibrant Mob)`**, **`Health Bar Red Only`**, or click **`Pick Color (3s)`** directly on a Tundra creature in Roblox to lock onto its exact color.
   - Click **`Test Creature Scan Now`** to verify detection.
4. Set **`Move Forward/Back (W/S) if Idle For`** (default **`30` seconds**) — if no creature is reached/found within `30s`, the bot steps forward or backward (and optionally jumps) so your character stays unstuck and discovers new spawns.
5. Focus Roblox and press **`F9`**!

### Mode B: Bat Switch Only — Manual Fight Assist (`F10`)
Want to walk around and fight players or creatures **yourself**, while auto-cycling your bats cleanly on every swing?
1. Set your bat hotbar slots on **Tab 4** (e.g. `1,3,4,5`).
2. Leave **`Auto-Click in F10 Mode`** **OFF** *(default)* so it triggers only when **you** swing. *(Turn it ON if you only want to steer with WASD while it auto-clicks & swaps bats for you.)*
3. Press **`F10`** and click freely in Roblox — **every Left-Click swing automatically swaps to your next bat slot** (`1 -> 3 -> 4 -> 5 -> 1...`) with zero camera lock or auto-walking. Press **`F10`** anytime to stop.

---

## Hotkeys & Controls

| Global Hotkey | Action |
| --- | --- |
| **`F6`** | Start / Stop **AFK Fishing** |
| **`F7`** | **Instant Test 20 Clicks** |
| **`F8`** | Start / Stop **Treadmill Speed AFK** |
| **`F9`** | Start / Stop **Tundra AFK** (Scan + Walk + Bat Switch + 30s Idle Move) |
| **`F10`** | Start / Stop **Bat Switch Only** (Manual Fight Assist) |

---

## Default Settings Reference

| Tab | Setting | Default | Notes |
| --- | --- | --- | --- |
| Tab 1 | **Bite Timeout** | `9.00s` | Max wait before resetting empty line *(increase to ~`20s` if 2x Glitch is OFF)* |
| Tab 1 | **Max Click Safety Cap** | `48` clicks | Hard ceiling per fish if minigame sticks |
| Tab 1 | **Click Speed** | `30ms` | Delay between reel clicks |
| Tab 1 | **Post-Catch Wait** | `2.50s` | Delay for reward popup to clear |
| Tab 2 | **Cast Aim / Hold** | `1138, 362` / `1.10s` | `1920x1080` default + `2x Glitch ON` (`9` & `3`) |
| Tab 3 | **Treadmill Camera Rotate** | `45–110s` (`120 px`) | Smooth Right-Click drag & return + `<`/`>` arrow tap |
| Tab 4 | **Bat Slots / Swings** | `1,3,4,5` / `1` swing | Cycles to next bat after every swing (`85ms` switch delay) |
| Tab 4 | **Idle Patrol Step** | `30s` (`450ms` W/S) | Moves forward/back if idle or no target for 30s |

> **Important:** Settings save automatically to `%AppData%\StealAnEgg_AFK_Bot\settings.cfg` (Windows) and `UserDefaults` (macOS). Set **Screen Sleep** to **Never** and disable **Night Light / Night Shift / True Tone** for overnight runs.

---

## Building from Source

### Windows
Uses built-in .NET Framework 4 (`csc.exe`, Windows 10/11):
```bat
cd windows
build_windows.bat
```

### macOS
Requires Xcode Command Line Tools (`xcode-select --install`) on macOS 14+:
```bash
chmod +x macos/build_mac.sh
./macos/build_mac.sh
```
Outputs a Universal (`arm64` + `x86_64`) app bundle at `macos/build/StealAnEgg_AFK_Bot.app`.
