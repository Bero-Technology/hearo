# Hearo

Mac 上按住一个键说话，松手，文字落在光标处。转写走 Soniox 实时 API。

菜单栏常驻，没有 Dock 图标，没有窗口，不抢焦点。纯 Swift + 系统框架，零第三方依赖，
881KB 二进制，冷启动 ~360ms。

| 动作 | 结果 |
| --- | --- |
| 按住热键说话，松手 | 转写插入当前光标处 |
| 快速点一下热键 | 免手持模式，一直听，再点一下结束 |
| `⌘⇧H` | 听写历史 |
| `⌘⇧V` | 词汇表 |
| `⌘,` | 设置 |

热键默认 `⌘\``，设置里可以改。`fn + 空格` 也支持 —— 一键就能切过去，见下面「热键有两个后端」。

---

## 装

### 一行装完

```bash
curl -fsSL https://raw.githubusercontent.com/Henry8772/hearo/main/install.sh | bash
```

在你自己机器上编译，装进 `/Applications`，启动。只需要 Xcode Command Line Tools
（脚本会检查，缺了就帮你唤起安装），不需要完整 Xcode、不需要工程文件、不需要包管理器。macOS 14+。
再跑一次就是更新。

**本机编出来的 app 没有 quarantine 属性，Gatekeeper 全程不参与** —— 没有「已损坏」弹窗，
不用去系统设置点「仍要打开」。这是免签名场景下唯一真正零摩擦的路径。

### 下载现成的

Releases 里有两个文件，都是 arm64 + x86_64 通用二进制：

| | |
| --- | --- |
| `Hearo-<version>.pkg` | 双击装进 `/Applications`，推荐 |
| `Hearo-<version>-macos.zip` | 想自己决定放哪儿 |

CI 在配了签名 secret 的情况下会出 **Developer ID 签名 + 公证 + stapled** 的包，双击就装，
没有任何警告。没配 secret 时只出 zip，那种 zip 下载后需要：

```bash
xattr -dr com.apple.quarantine ~/Downloads/Hearo.app
```

注意 **macOS 15 开始，右键 →「打开」这个绕过方式已经被砍了** —— 未公证的 app 只能去
系统设置 → 隐私与安全性 → 「仍要打开」。所以要么公证，要么走上面那条本地编译的路。

### 自己编（开发用）

```bash
git clone https://github.com/Henry8772/hearo.git && cd hearo
./build.sh --install     # 编译 + 装到 /Applications + 启动
./build.sh --universal   # arm64 + x86_64
./test.sh                # 纯逻辑自测
```

`build.sh` 会自动挑钥匙串里的 Developer ID Application 证书；没有就 ad-hoc 签名，
两种情况下**权限都不会因为重编译而掉**（下面细说）。`CODESIGN_IDENTITY=-` 可以强制 ad-hoc。

### 出发布包

```bash
./release.sh                # 通用二进制 + Developer ID 签名 + 公证 + stapled pkg/zip
./release.sh --no-notarize  # 只签名，跳过往苹果跑一趟
```

需要钥匙串里有 **两张**证书（是两张，不是一张）：`Developer ID Application` 签 app，
`Developer ID Installer` 签 pkg。公证凭据一次性存进钥匙串，别写进脚本、别放环境变量：

```bash
xcrun notarytool store-credentials hearo-notary \
  --apple-id 你的AppleID --team-id 你的TeamID --password 你的app专用密码
```

app 专用密码在 appleid.apple.com 生成。CI 走 App Store Connect API key，见下面。

## 权限

- **麦克风** —— 必须，第一次启动会问。
- **辅助功能** —— 用来把文字送进当前 App（先试着直接写进输入框，不行就合成 ⌘V），也是「读窗口」
  和「学修改」两个功能的前提。合成媒体键也算发事件，所以「说话时暂停音乐」同样要它。
  不给也能用，文字会停在剪贴板等你自己按 ⌘V。

**授权不会因为更新或重编译而掉。** 这句话是要花力气才能成立的，值得解释一下为什么。

macOS 把每一条权限记录（辅助功能、麦克风）和钥匙串 ACL 都钉在 app 的
**designated requirement** 上。ad-hoc 签名如果不管它，designated requirement 就是**代码哈希**：

```
$ codesign -d -r- Hearo.app
designated => cdhash H"a255fe6d31ae147f…"
```

于是每编译一次、每更新一个版本，代码哈希都变，旧授权全部作废 —— 而**路径和 bundle ID 没变**，
所以系统设置 → 隐私与安全性 → 辅助功能里那一条还在、还是勾着的。你看到「我给了权限」，
app 看到 `AXIsProcessTrusted() == false`，两边都没说谎，只是在说不同的构建。
症状是听写完只显示「缺辅助功能权限 · 已复制」，文字进不了光标处。

所以 `build.sh` 明确把 requirement 钉在 bundle ID 上：

```bash
codesign --sign - -r='designated => identifier "com.henryzhang.hearo"' Hearo.app
```

实测两个代码哈希不同的构建：`identifier "…"` 满足，`cdhash H"…"` 不满足 —— 前者正是
重编译之后授权还在的原因。有 Developer ID 证书时不需要这一手，证书自带的 requirement
是「bundle ID + 这张证书」，同样稳定，而且不像 identifier 那样能被任何声称同一个 bundle ID
的东西满足。CI 里有一条检查专门盯着这个：requirement 里一旦重新出现 `cdhash` 就直接 fail，
免得哪天悄悄把所有用户的授权清一遍。

如果你手上还有一个**旧版本留下的**、钉在代码哈希上的授权记录，它已经不可能生效了，删掉重来：

```bash
tccutil reset Accessibility com.henryzhang.hearo
```

`./build.sh --install` 会自己检测这种情况（读被替换掉那个 app 的 requirement，
里面有 `cdhash` 就说明是旧制度）并顺手清掉，你一般不用手动跑。

## Soniox Key 怎么放

首次启动会弹引导窗：粘贴 key，点「验证」—— 它会真的向 Soniox 换一把 60 秒的临时 key，
所以当场就知道这把 key 行不行，而不是等第一次听写莫名其妙失败。

优先级：

1. **`SONIOX_API_KEY` 环境变量** —— 开发时最省事。
2. **本地存储**，后端按签名自动选（下面细说）。
3. **自建 token 端点**（设置里填 URL）—— 填了就优先用它：每次听写前 POST 一次，
   拿一把短期 key，本机一把长期密钥都不用存。返回 `{"apiKey": "…"}` 即可。

### 为什么不是无脑用钥匙串

钥匙串条目的访问控制绑定在**代码签名身份**上。ad-hoc 签名（`codesign -s -`，本项目默认）
没有证书，身份就是代码哈希 —— 每编译一次就变一次。于是 macOS 把每个构建都当陌生人，弹授权框，
而 `SecItemCopyMatching` 会**一直阻塞到那个框被回答**。这台机器上实测过：重编译后的 app
卡死在 `ClientSession::decrypt` 里出不来，听写全程静默失效。

所以后端是自适应的：

| 签名 | 后端 | 理由 |
| --- | --- | --- |
| 真实证书（Developer ID 或免费自签名） | 登录钥匙串 | ACL 扛得住重编译，永不弹框 |
| ad-hoc | `credentials.json`（0600） | 绝不会卡在一个没人看得见的对话框上 |

用 `CODESIGN_IDENTITY=... ./build.sh` 签过之后会自动切到钥匙串，不用改配置。

## 准确度：让它记住你的词

Soniox 本身很准，但你天天挂在嘴边的人名、产品名、变量名它没见过，就会给你一个
「转写正确、单词错误」的结果 —— 这是需要手动改的主要来源。两层解决，因为它们的失效方式不同：

**1. 词汇表 → 在模型端修正。** 设置里一行一个词，听写前作为 Soniox `context.terms` 发过去，
模型解码时就往这些词上靠。实测同一段音频：

| | 输出 |
| --- | --- |
| 无 context | "push the **hero** repo … deploy it on **convex**" |
| 有 context terms | "push the **Hearo** repo … deploy it on **Convex**" |

大小写和拼写一起对了，零运行时开销。

**2. 常错修正 → 兜住漏网的。** `听成了 → 应该是` 的确定性替换，插入前生效。
英文按整词匹配（`cd` 不会改到 `record` 中间），中文按子串匹配，不区分大小写。

**两层是联动的**：加一条修正，右边那个词会自动进词汇表，于是 Soniox 会慢慢不再听错，
修正规则逐渐变成冗余。改错别字这件事本身就是在教它。

还有个可选的「背景说明」，作为 `context.text` 发送，比词汇表弱，用来做上下文消歧。
Soniox 的 context 上限 8000 token，词汇表在 400 条处截断。

### 说话方式的纠正（可选，默认关）

词汇表管的是「听错的词」，这一层管的是「你说了又收回的话」。人真实说话是这样的：

| | |
| --- | --- |
| 转写 | 其次是我觉得。 呃，我觉得我需要两个，啊不对，其实一个就够了。 |
| 整理后 | 其次，我觉得我需要一个就够了。 |

去口水词、把说到一半的改口收敛成你最后定的那个意思、修转写错的标点。这件事没法在本地做
—— 它需要看懂句子，不是匹配句子。设置里开，填一把 Anthropic key。

代价说清楚：**松手后多一次网络往返**（约 0.5–1.5 秒，Haiku 比 Opus 快），而且**这段文字会
发给 Anthropic** —— 不开的话你说的话只经过 Soniox 一家。所以默认关。

整个模块围绕一条规则写的：**只允许变好或没变化，绝不允许变糟**。文字是直接插进你输入框的，
所以超时、被拒、被截断、模型跑偏去回答你的话（转写内容像个问句时真的会），全部原样插入
未整理的转写。「整理结果比原文长」这一条就是跑偏检测 —— 整理只会删东西。全部有测试覆盖。

### 词汇表不用你自己维护

手动列表会腐烂 —— 你需要的词恰恰是你想不起来去输入的那些。三个自动来源（`⌘⇧V` 打开词汇表）：

**从你改过的词里学（默认开）。** 插入之后 Hearo 会盯着那个输入框 6 秒。你把某个词改掉，
它就 diff 出 `听成的 → 你写的`，把正确写法加进词汇表，并把这一对作为修正规则放进待办队列。
这是唯一一个**不需要你做任何额外动作就会持续变好**的机制 —— Wispr Flow 的
[auto-add to dictionary](https://docs.wisprflow.ai/articles/4678293671-feature-context-awareness)
做的是同一件事。判定刻意保守：只学等长的整词替换、只学出现在本次转写里的词、
形状差太远的算改写不算听错，全部有测试覆盖。

**读当前窗口（默认关）。** 按下热键的瞬间从辅助功能接口抓一遍焦点窗口的文字（实测 Chrome
1155 字符 / 11ms），抽出人名和标识符，作为这次听写的 `context.terms`。屏幕上出现的名字就能
转写对。Wispr Flow 是靠**每几秒截屏并上传图片**做这件事的；这里不截屏、不传图，
只有抽出来的词随本次听写发给 Soniox。默认关，因为那些词确实离开了本机。

**扫你自己的文件。** 指一个仓库或笔记文件夹，把反复出现的标识符和专有名词捞出来；
也可以扫你自己的听写历史。结果进待办队列，一键全加。

## 脚本化

```bash
kill -USR1 $(pgrep -x Hearo)   # 开始 / 结束（免手持模式）
kill -USR2 $(pgrep -x Hearo)   # 丢弃当前这一段
```

Raycast / Keyboard Maestro / Stream Deck 都能这样调。

## 开发

```bash
./build.sh              # build/Hearo.app，约 20s
./build.sh --universal  # arm64 + x86_64
./test.sh               # 纯逻辑自测，用的是 app 自己的源码
./build/Hearo.app/Contents/MacOS/Hearo   # 前台跑，日志直接打到 stderr
/usr/bin/log show --predicate 'subsystem == "com.henryzhang.hearo"' --last 5m --style compact
```

### CI 里配签名

不配这些 secret，CI 照常跑、照常出 zip，只是那个 zip 用户下载后要自己 `xattr`。
配上之后，打 tag 出来的就是签名 + 公证 + stapled 的 pkg 和 zip，代码一行不用改。

| Secret | 是什么 |
| --- | --- |
| `MACOS_CERTIFICATES_P12` | 一个 `.p12` 的 base64，里面装着 Developer ID **Application** 和 **Installer** 两张证书 |
| `MACOS_CERTIFICATES_PASSWORD` | 导出那个 `.p12` 时设的密码 |
| `NOTARY_KEY_P8` | App Store Connect API key（`.p8` 文件）的 base64 |
| `NOTARY_KEY_ID` | 那把 key 的 Key ID |
| `NOTARY_ISSUER_ID` | App Store Connect 的 Issuer ID（一个 UUID） |

导出证书：钥匙串访问里同时选中两张证书 → 右键「导出 2 项」→ `.p12`，然后
`base64 -i certs.p12 | pbcopy`。API key 在 App Store Connect → 用户和访问 → 集成 → App Store Connect API
里建，角色给 Developer 就够，`.p8` 只能下载一次。

CI 用 API key 而不是 app 专用密码，因为 key 可以单独吊销，不牵动你的 Apple ID。

## 设计上的几个决定

**先开麦，再连网。** 热键按下的瞬间麦克风就开始录，WebSocket 并行连接，连上之前的音频
在 `SonioxClient` 里排队，socket 一开就补发。感知延迟是开麦（~10ms），不是握手（~250ms）。
日志里的 `flushing 8894 buffered bytes` 就是它在干活。同一个缓冲也让「自建 token 端点」
那多出来的一次往返只花延迟、不丢字。

**启动路径上一次钥匙串调用都没有。** `SecItemCopyMatching` 会一直阻塞到 macOS 的授权框被
点掉。放在 `init()` 里同步调用会把整个启动冻住 —— 没有菜单栏、没有热键，而且用户根本不知道
有个框在等他。现在读取全在后台线程，需要用到 key 的听写会异步等它。

**热键有两个后端，默认那个不需要任何权限。** `RegisterEventHotKey` 同时给 Pressed 和
Released 事件（按住说话靠的就是这个），而且零权限 —— 所以 ⌘/⌥/⌃/⇧ 组合都走它。但 Carbon
没有 fn 的修饰位，`fn + 空格` 这种组合它压根表达不了，只能用 `CGEventTap`：代价是要辅助
功能权限（本来插入文字也要），而且必须把这一下按键**吞掉**，否则按住 fn+空格 会往你正在
听写的输入框里灌一串空格。tap 只读每个事件的 keycode 和修饰键来判断「是不是我这一组」，
不存、不记、不转发任何按键。设置里可以一键切换，也可以自己录。

**说话时自动暂停音乐，用的是媒体键，不是 AppleScript。** 一次合成的播放/暂停键，Music、
Spotify、浏览器里的视频、播客、IINA、VLC 全都吃；换成 Apple Events 就得在听写中途弹一个
「Hearo 想控制 XX」的授权框，一个 App 一次，而且只能覆盖我们事先想到的那几个。代价是这个键
是**开关**：所以按之前先问 CoreAudio「现在到底有没有东西在出声」（macOS 14.4+ 能精确到是哪个
进程在推输出流，更老的系统退回「默认输出设备有没有在跑」），没人在响就一个键都不发 —— 不然
它会替你**打开**音乐。这一问必须赶在开麦之前：戴耳机的时候输入和输出是同一个 CoreAudio 设备，
晚一步，我们自己的录音就长得跟播放一模一样了。说完再按回来，而且只有当初是我们按停的才按。

已知的边界：有些 App（比如 Chrome 的 audio service）暂停后还会把输出流开着不放，这时我们会
以为它在放。真碰上了，就是第一次按热键把它**播起来**、说完再停掉 —— 设置里「行为」那一栏
可以直接关掉这个功能。日志里 `pausing playback (com.apple.Music)` 会写清楚我们认为是谁在响。

**信号处理器在 `applicationDidFinishLaunching` 的第一行装。** 没接管的 SIGUSR1 默认行为是
杀进程；装晚了，启动期间来一个脚本触发就把 app 干掉了。

**浮窗是固定尺寸的透明面板，胶囊在里面长大。** 窗口 frame 一动不动，所有动画由 SwiftUI 负责，
文字变长时是顺滑生长而不是一帧帧跳。面板 `ignoresMouseEvents`，永远不会吞掉你的点击。
水平方向按屏幕居中而不是按 `visibleFrame` —— 侧边 Dock 会让后者目视偏心。

**已确认的词满亮度，还在变的尾巴半透明。** 直接把模型的 final / non-final 状态画出来。

**波形是滚动的移位寄存器，不是对称音量条。** 30 根细条，新采样从右边推进来，旧的渐隐 ——
能看见刚说完那句话的形状。

## 布局

```
Sources/Core/    AppInfo · Config · SecretStore · Hotkey · AudioCapture
                 SonioxClient · SonioxAuth · TextInjector · HistoryStore
                 MediaPauser（说话时暂停在放的东西）
                 DictationEngine（状态机）
                 —— 准确度：Vocabulary · VocabularyStore · Term · TermExtractor
                              ScreenContext（读窗口）· EditWatcher（学修改）· Seeder（扫文件）
Sources/UI/      Design（设计 token）· PillView · PillController · VocabularyView
                 WelcomeView（首次引导）· SettingsView · HistoryView · HotkeyRecorder
Tools/           makeicon.swift（图标由代码生成）· selftest/
```

数据都在 `~/Library/Application Support/Hearo/`：`config.json` + `history.jsonl`
（一行一条 JSON，`grep` 直接能用）。不存音频。API key 不在里面。
