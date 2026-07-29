# Quill

Mac 上按一下就能说话的听写工具。按住热键说话，松手，文字直接落在光标处。
转写用 Soniox 实时 API —— 和 audio_note 网页版同一个服务，但走 raw PCM，不再经过浏览器。

菜单栏常驻，没有 Dock 图标，没有窗口，不抢焦点。

## 为什么是纯 Swift

只用系统框架，零第三方依赖：`AVAudioEngine` 采音、`AVAudioConverter` 重采样、
`URLSessionWebSocketTask` 连 Soniox、Carbon `RegisterEventHotKey` 抢全局热键、
`CGEvent` 合成 ⌘V。没有 npm、没有 cargo、没有 WebView。

结果：881KB 二进制，冷启动几十毫秒，编译一次 ~20s。

## 用

```bash
./build.sh             # -> build/Quill.app
./build.sh --install   # 顺便装到 /Applications 并启动
```

首次运行会自动从 `~/fork_git/audio_note_root/audio_note/.env` 里读 `SONIOX_API_KEY`，
存进 `~/Library/Application Support/Quill/config.json`（0600）。没读到就在设置里粘一把。

### 交互

| 动作 | 结果 |
| --- | --- |
| 按住 `⌘\`` 说话，松手 | 转写插入当前光标处 |
| 快速点一下 `⌘\`` | 进入免手持模式，一直听，再点一下结束 |
| 菜单栏 → 丢弃这一段 | 停止且不插入 |
| `⌘⇧H` | 听写历史 |
| `⌘,` | 设置（热键、语言、模型、权限） |

`⌘\`` 和系统的「移动焦点到下一个窗口」是同一个组合键。注册是成功的（全局热键优先级更高），
但如果哪个 App 抢了它，设置里点一下就能换。

### 脚本化

```bash
kill -USR1 $(pgrep -x Quill)   # 开始 / 结束（免手持模式）
kill -USR2 $(pgrep -x Quill)   # 丢弃当前这一段
```

Raycast / Keyboard Maestro / Stream Deck 都能这样调。

## 权限

- **麦克风** —— 必须，第一次启动会问。
- **辅助功能** —— 用来合成 ⌘V。没给也能用，只是文字停在剪贴板上，自己按 ⌘V。
  设置里有直达按钮。**每次重新编译后系统可能要求重新授权**（ad-hoc 签名的哈希变了）。

## 设计上的几个决定

**先开麦，再连网。** 热键按下的瞬间麦克风就开始录，WebSocket 并行连接，连上之前的音频
在 `SonioxClient` 里排队，socket 一开就补发。所以感知延迟是开麦（~10ms），不是握手（~250ms）。
日志里那句 `flushing 8894 buffered bytes` 就是它在干活。

**热键用 Carbon 而不是 CGEventTap。** `RegisterEventHotKey` 不需要任何权限，
而且同时给 Pressed 和 Released 事件 —— 按住说话就是靠这个。裸修饰键（像 Wispr Flow 的 fn）
必须用 event tap，那要辅助功能权限，且每次重编译权限就掉。

**浮窗是固定尺寸的透明面板，胶囊在里面长大。** 窗口 frame 一动不动，所有动画由 SwiftUI 负责，
所以文字变长时是顺滑生长而不是一帧帧跳。面板 `ignoresMouseEvents`，永远不会吞掉你的点击。

**已确认的词满亮度，还在变的尾巴半透明。** 直接把模型的 final / non-final 状态画出来。

**波形是滚动的移位寄存器，不是对称音量条。** 30 根细条，新采样从右边推进来，旧的渐隐——
能看见刚说完的那句话的形状。

## 布局

```
Sources/Core/    AppInfo · Config · Hotkey · AudioCapture · SonioxClient · TextInjector
                 HistoryStore · DictationEngine（状态机）
Sources/UI/      Design（设计 token）· PillView · PillController · HistoryView
                 SettingsView · HotkeyRecorder
Tools/           makeicon.swift（图标由代码生成，和浮窗同一套渐变）
```

数据都在 `~/Library/Application Support/Quill/`：`config.json` + `history.jsonl`
（一行一条 JSON，`grep` 直接能用）。不存音频。
