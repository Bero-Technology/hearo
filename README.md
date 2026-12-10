# Hearo

**按住一个键说话，松手，文字落在光标处。** macOS 菜单栏听写工具，用你自己的 ChatGPT 账号转写 —— 不用 API Key，不另外付费。

*Hold a key, talk, let go — the words land at your cursor. A macOS menu-bar dictation app that
transcribes with the ChatGPT account you are already signed into in the Codex app. No API key,
no extra bill.*

```bash
curl -fsSL https://github.com/Bero-Technology/hearo/releases/latest/download/install.sh | bash
```

装完之后它自己会更新到最新版本。

---

## 能做什么

| 动作 | 结果 |
| --- | --- |
| 按住热键说话，松手 | 整段转写，插进当前光标处（任何 App 的任何输入框） |
| 快速点一下热键 | 免手持：一直听，再点一下结束 |
| `⌘⇧H` | 听写历史，本地存，`grep` 能直接搜 |
| `⌘⇧V` | 词汇表 + 常错修正（「听成了 → 应该是」，插入前自动替换） |
| `⌘,` | 设置：热键（按住 / 免手持各可设多个，支持 `fn`）、说话时把系统音量拧到 0、开机启动、自动更新… |

- **中英混说**：一句话里中文夹英文专有名词照样转对。
- **插得进去**：先直接写进输入框（辅助功能接口），不行再合成 `⌘V`，并且记住哪些 App 只认粘贴；真插不进去时会说清楚为什么，文字留在剪贴板。
- **从你的修改里学**：插入后你手动改掉的词，会自动变成一条「常错修正」，下次直接替换。
- **说话时静音**：开口时把输出音量拧到 0，说完拧回来，不会把你的视频/音乐录进去。
- **桌面角色（可选）**：听写时一个 Live2D 角色跟着你的声音动，见下文。
- **轻**：纯 Swift + 系统框架，零第三方依赖，一个 ~3MB 的通用二进制，冷启动 ~360ms，菜单栏常驻，没有 Dock 图标。

## 转写怎么做的（以及代价）

Hearo 没有自己的转写服务，也不存任何密钥。它读 [Codex app](https://openai.com/codex) 留在
`~/.codex/auth.json` 里的 ChatGPT 登录，把你松手时的整段录音（16 kHz WAV）发给 ChatGPT 的
听写接口 —— 就是你在 Codex app 里点麦克风时它调的那一个。一句话约 0.6 秒回来。

要知道的几件事：

- **需要 Codex app 并用 ChatGPT 账号登录过。** 登录过期时打开一次 Codex app 就会刷新；Hearo 只读不写。
- **非官方接口。** 这不是 OpenAI 公开的 API，随时可能改或失效；用的是你个人的 ChatGPT 账号和额度。
- **松手后才出字。** 整段上传、整段返回，说话时浮窗只显示波形。
- **你的录音会到 OpenAI。** 接口返回里显示音频作为 ChatGPT 附件保存 30 天（`asset_ttl: 30d`）。
  听写历史只存在你本机。
- **词汇表不影响识别。** 这个接口不接受词表/提示词（实测传了也被忽略），所以专有名词靠「常错修正」兜底。

## 安装

### 一行命令（推荐）

```bash
curl -fsSL https://github.com/Bero-Technology/hearo/releases/latest/download/install.sh | bash
```

下载最新版（arm64 + x86_64 通用），校验 SHA-256，装进 `/Applications`，启动。再跑一次就是更新。
不需要 Xcode。用 `curl` 下载的文件不带 quarantine 标记，所以**不会弹「无法验证开发者」**。macOS 14+。

### 磁盘映像（.dmg）或安装包（.pkg）

[Releases](https://github.com/Bero-Technology/hearo/releases/latest) 里有两种：

- `Hearo-<版本>.dmg`：打开，把 Hearo 拖进旁边的「应用程序」。
- `Hearo-<版本>.pkg`：双击，一路下一步。

> 目前没有 Apple Developer ID 签名和公证。不管 .dmg 还是 .pkg，用浏览器下载后第一次打开都会被拦
> （拦的是「浏览器下载 + 没公证」，不是文件格式）：去 **系统设置 → 隐私与安全性**，点「仍要打开」。
> 上面那行命令没有这一步。

### 首次启动

1. 引导窗口会检查 Codex 的 ChatGPT 登录，没有就告诉你去哪登录。
2. 给 **麦克风**（必须）和 **辅助功能**（让文字直接落在光标处；不给也能用，文字会留在剪贴板）。
3. 按住 `` ⌘` `` 说话。`` ⌘` `` 本来是 macOS「同一 App 内切换窗口」，被占了的话在设置里换一个，`fn` 也可以。

### 自动更新

装在「应用程序」里的 Hearo 每 6 小时查一次
[最新 release](https://github.com/Bero-Technology/hearo/releases/latest)：有新版本就在后台下载、
核对 SHA-256、bundle ID、版本号和签名，等你没在说话时替换自己并重启（不到一秒）。
权限不会因为更新而掉 —— 每个版本的签名要求都钉在同一个 bundle ID 上。
菜单栏里有「检查更新…」，设置里可以关掉。

## 发新版本

```bash
git tag v0.2.1 && git push origin v0.2.1
```

CI 用 tag 里的版本号编通用二进制，发布 `Hearo-<版本>-macos.zip`、`.dmg`、`.pkg`、
`install.sh` 和 `latest.json`（版本号 + zip 地址 + SHA-256）到这个 tag 的 Release。
所有已安装的 Hearo 读的就是 `releases/latest/download/latest.json`，几个小时内都会自己升上去。

配了 `MACOS_CERTIFICATES_P12` / `NOTARY_KEY_P8` 等 secrets 时走 `release.sh`，出 Developer ID
签名 + 公证的 .dmg 和 .pkg（双击不再被拦）。

## 权限为什么不会掉

macOS 把辅助功能、麦克风授权钉在 app 的 *designated requirement* 上。ad-hoc 签名默认用代码哈希，
每编一次都变，旧授权全部作废，而系统设置里那个勾还亮着。`build.sh` 把 requirement 钉在
bundle ID 上（`designated => identifier "com.henryzhang.hearo"`），CI 里有一步专门检查它不含
`cdhash`。手上有旧版本留下的坏授权：`tccutil reset Accessibility com.henryzhang.hearo`。

## 桌面角色

听写的时候可以让一个角色从浮窗后面爬出来，跟着你的声音动，说完自己走掉。默认关着——一个
没被要求就出现在别人桌面上的角色是个惊吓。**菜单栏 → 桌面角色** 打开。

三拍，没有第四拍：出来、活着、走掉。曾经还有一拍是它临走放下一封信（信就是刚落进输入框的
那段字），想法不错，但多了一拍——你等的事情已经发生之后，屏幕上还有东西在演。

角色有两种，走同一套 id：

| 种类 | 是什么 | 口型 |
|---|---|---|
| **Live2D** | Cubism 模型，参数驱动的网格 | 有，连续跟着声音 |
| 角色包 `.hearokit` | 分层 PNG + 一个 manifest | 有，按帧切换 |

没有「内置角色」。曾经有两个用 `Canvas` 图形拼的猫和女孩，它们是错的东西：一个 HUD 角色
整天挨着真正的画作站着，程序员拼出来的图形每一次都输掉这个对比。一个没有角色的格式，好过
一个有难看角色的格式——空状态会把人送去装角色，难看的那个只会让人以为产品就长这样。

### 装角色

```bash
./Tools/fetch-live2d.sh
```

下官方 SDK，取出 Cubism Core 和七个示例角色，再取 PIXI 和 pixi-live2d-display（都是
MIT），装进 `~/Library/Application Support/Hearo/Live2D/`。**仓库里一个字节都没有**：
Cubism Core 是专有的，角色是 Live2D 的画。

装完之后还有两条路，都在挑选窗口（菜单栏 → 挑一个角色…）底部：

- **从 Live2D 下载…** —— 官方免费角色的完整列表，带他们自己的预览图，点一下下载装好。清单
  是现取的：Live2D 的 `sample-data/js/download.js` 就是一张 id → 压缩包的表，读他们自己
  发布的表不是猜地址，他们改了我们也跟着对。
- **从文件导入…** —— 文件夹或压缩包。nizima 买的、朋友给的、自己做的都走这里。

一个压缩包里可能有好几个角色（Tororo 和 Hijiki 两只猫就在同一个包里），全部装，不是只取
第一个。

### 许可

个人和年营收 1000 万日元以下的企业免费使用官方素材，而且发布协议只在你**发布**的时候才
触发。本地开发和自用，一条都不碰。

我们不内置任何别人的角色——那些许可不是我们说了算的。

### Cubism 2 的老模型

网上流传的免费 Live2D 模型很多是 Cubism 2（`x.moc` + `x.model.json`）。导入器和渲染器都
认，**但运行时不由这个项目下载**：`live2d.min.js` 是 Live2D 的 Cubism 2 core，他们从
2019-09-04 起不再提供，今天网上每一份都是第三方镜像里的专有代码。把它拉到别人机器上不是
这个项目该替他们做的决定。

你自己弄到的话，放进 `~/Library/Application Support/Hearo/Live2D/lib/live2d.min.js`，
老模型就能用了。没有它的时候，老模型会说清楚缺什么，而不是空着。

选运行时的逻辑值得一提，因为直觉是错的：pixi-live2d-display 的「两代通吃」构建**没有
Cubism 2 core 就完全启动不了**，连现代模型都加载不了。所以页面按现场决定用哪个构建，而且
会检查那个 core 真的带着它该有的符号——一个残缺的文件否则会连累所有本来正常的角色。

### 波形的颜色

浮窗的波形穿当前角色的颜色，这样两者读起来是一个东西，而不是一个 App 的强调色恰好站在别人
的画旁边。**设置 → 角色 → 波形颜色**，三种：

| | |
|---|---|
| **跟着角色** | 从角色的图里采 |
| **自己调** | 两个颜色，中间是渐变 |
| **默认** | App 原本的琥珀到珊瑚 |

三种而不是两种：只有一个「自动」开关的话，回到琥珀色的唯一办法就是去挑一个恰好是琥珀色的
角色——那不是一个选择，那是一个巧合。

### 取色是本地算的，没有服务端

```swift
CharacterPalette.prepareAll()
```

```bash
./build/Hearo.app/Contents/MacOS/Hearo --palette
```

跑一次把缺的补上，再跑一次什么都不做。**这正是分发时需要的形状**——仓库里放五个角色，别人
自己又下了五个，那五个在他们本地算自己的颜色，不需要谁预先算好，也不需要一个服务。加一个
新角色约一秒，之后永远读缓存。

只有鲜艳的颜色算数。一张画里最常见的颜色几乎都是某种米色或灰色，用它做出来的渐变是一团
污渍。饱和度门槛 0.22 是量出来的：0.30 时穿深色西装的角色什么都采不到、整个退回默认色；
0.22 时她给出发色的紫配衣领的蓝；再往下答案基本不再变化。

一个色相都没有的角色——白猫、黑猫——拿到的是**它自己的灰阶**，不是 App 的琥珀：琥珀是这个
App 的颜色，不是那只猫的。灰阶的下限抬得很高，因为它坐的胶囊接近全黑，而深色条压在深色条
上不是配色选择，是一条看不见的波形。

### 缩略图

挑选窗口是一个网格，格子里是静图，**选中的那一格是活的**。一个 Live2D 角色是一个跑着的
WebGL 上下文，七个并排就是七个，为一个开二十秒的窗口——而动起来是什么样只对你正在考虑的
那一个才是决定的一部分。

静图由真正的渲染器自己生成（页面加 `?snapshot=1` 渲一帧回传），存下来之前裁掉透明边距，
并且按两倍尺寸渲染——离屏 WebView 没有窗口就没有 backing scale factor，会按 1x 出图，然后
在 Retina 上被放大，那就是「为什么看起来糊」。

## 脚本化

```bash
kill -USR1 $(pgrep -x Hearo)   # 开始 / 结束（免手持模式），需在设置里打开
kill -USR2 $(pgrep -x Hearo)   # 丢弃当前这一段
```

## 开发

```bash
./build.sh              # build/Hearo.app，约 20s
./build.sh --install    # 编完装进 /Applications 并启动
./build.sh --universal --zip --pkg --dmg   # 发布用的几件套
./test.sh               # 纯逻辑自测，用 app 自己的源码，不碰麦克风、不联网
./build/Hearo.app/Contents/MacOS/Hearo   # 前台跑，日志直接打到 stderr
/usr/bin/log show --predicate 'subsystem == "com.henryzhang.hearo"' --last 5m --style compact
```

```
Sources/Core/    DictationEngine（状态机）· AudioCapture · ChatGPTClient（转写）· Updater（自动更新）
                 TextInjector · InsertRoute · HistoryStore · Hotkey · VolumeDucker · MediaPauser
                 Vocabulary · VocabularyStore · EditWatcher（学修改）· Seeder（扫文件）
                 角色：Sidekick* · Live2DCatalog · CharacterImport · PetBehavior · PetPerformance
Sources/UI/      PillView · PillController · SettingsView · WelcomeView · HistoryView · VocabularyView
                 角色：CharacterPicker · CharacterPalette · Live2DView · PetController …
Tools/           selftest/ · setup-signing.sh · fetch-live2d.sh · makeicon.swift
```

数据都在 `~/Library/Application Support/Hearo/`：`config.json`、`history.jsonl`、`vocabulary.json`、
角色。不存音频，没有密钥。

## 命令行

装好的 App 自己就是一组工具，主要是为了让每一样东西都能被单独看见、单独验证：

```bash
Hearo --version                # 也是 CI 的冒烟测试：强制加载所有链接的框架
Hearo --preview [名字]          # 浮窗，合成的声音，不用麦克风也不用权限
Hearo --pet [show]             # 桌宠；show 循环播放那段听写表演
Hearo --pick                   # 角色挑选窗口
Hearo --store                  # 官方角色下载列表
Hearo --live2d <模型名>         # 单独渲染一个 Cubism 模型
Hearo --palette                # 给缺的角色采色，然后打印整张表
Hearo --import <路径>           # 从文件夹或压缩包装一个角色
Hearo --download <id>          # 从 Live2D 官方清单下载一个
Hearo --switch-test            # 在进程内轮换角色，验证切换真的生效
Hearo --screen-test            # 浮窗现在会落在哪块屏、依据是什么
Hearo --mic-test               # 开麦、换掉 queue、再开一次，验证恢复这条路是通的、音频是实时到的
```

`--screen-test` 有一处坑要说明：从终端跑的进程，TCC 把辅助功能权限算在终端头上，所以它
永远报告「没有权限」，焦点窗口那条路必然落空。它能告诉你屏幕布局和鼠标位置，**判断不了
装好的 App 在真实使用时选哪块屏** —— 那个只有日志里的 `screen=` 说了算。

最后一个存在的理由值得写下来：验证「换角色」时我改了磁盘上的 `config.json`，而 App 用的是
内存里那份、根本不读文件——那个测试报告了一条从没跑过的代码路径的成功。**用外部编辑文件来
验证内部状态，是在验证一件没有发生的事。**
