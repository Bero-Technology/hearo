# Hearo — 接手说明

写给一个对这个项目一无所知的 agent。读完这一份就能开始干活，不用先读完 README。
（README 是给用户的，讲功能和取舍；这一份是给你的，讲地形和陷阱。）

---

## 1. 这是什么

macOS 菜单栏听写工具。**按住一个键说话，松手，文字落在光标处。** 转写走 Soniox 实时 API。

- 纯 Swift + 系统框架，**零第三方依赖**，没有 Xcode 工程、没有包管理器
- 整个构建就是 `build.sh` 里的一条 `swiftc`
- 50 个 swift 文件，约 10500 行，98 个提交，仓库 427KB
- 菜单栏常驻，没有主窗口

## 2. 三条命令跑起来

```bash
cd /Users/jz/Coding/bero-talk     # 远端 github.com/Henry8772/hearo
./build.sh --install              # 编译 + 装进 /Applications + 启动
./test.sh                         # 115 项纯逻辑自测，跑完约 20 秒
```

`./build.sh` 单独用时只编译到 `build/Hearo.app`。`--universal` 出通用二进制，`--zip` 打包。
`release.sh` 是签名+公证的发布流程（需要两张 Developer ID 证书，**没有真跑通过**）。

## 3. 分支：只认 main，别碰 dev

| 分支 | 状态 | 该怎么办 |
|---|---|---|
| **`main`** | **唯一真相** | 在这里工作 |
| `production` | 落后 main 9 个提交，内容已全部并入 | 历史遗留，别用 |
| `avatar` | 落后 main 18 个提交，内容已全部并入 | 历史遗留，别用 |
| `origin/dev` | **看着领先 4 个，其实是旧的** | **别在这里工作** |
| `sidekick` | 落后 79 个提交 | 早期分支，忽略 |

**`dev` 这个坑要特别说**：`git log main..origin/dev` 会显示 4 个提交，看起来 dev 有新东西。
其实那 4 个提交的内容早就在 main 上了（合并时哈希变了），而 dev **缺掉整个角色系统、LICENSE、
Tools/ 下的全部脚本**——`git diff main origin/dev` 是 5854 行删除。有人已经在 dev 上白干过一轮。

## 4. 代码地形

```
Sources/Core/   29 个文件，没有 UI 的一切
  DictationEngine   会话状态机（idle→connecting→listening→finalizing→polishing→done）
  AudioCapture      麦克风 → 16kHz mono s16le
  SonioxClient      实时 WebSocket；SonioxAuth 管 token
  TextInjector      把文字送进别的 App（先直接写输入框，不行就合成 ⌘V）；InsertRoute 记住哪些 App 会撒谎
  Hotkey            两套后端：Carbon 管 ⌘⌥⌃⇧ 组合，CGEventTap 管 fn（Carbon 没有 fn 修饰位）
  SecretStore       API key；**故意不用钥匙串**，用 0600 文件（理由见文件内注释）
  Polisher          可选的「说话方式纠正」，走 Anthropic API，默认关
  Vocabulary/Term/ScreenContext/EditWatcher/Seeder   准确度那一层
  Sidekick*/Pet*/Live2DCatalog/CharacterImport       桌面角色那一层

Sources/UI/     19 个文件
  PillController    浮窗（那条胶囊）的窗口管理 ← 事故最多的文件
  PillView          波形绘制
  PetController     桌面角色的窗口与行为
  Live2DView        WKWebView 里跑 Cubism 运行时
  CharacterPalette/PaletteStore   从角色画面取色给波形用
  SettingsView/WelcomeView/HistoryView/VocabularyView/CharacterPicker

Tools/
  selftest/main.swift   115 项测试的全部内容
  fetch-live2d.sh       下载 Cubism 运行时和示例角色
  setup-signing.sh      生成自签名证书（解决"权限每次重编译就掉"）
```

## 5. 怎么验证——这个项目最重要的一条习惯

**这个 App 有一整套命令行入口，专门用来在不碰 GUI 的情况下验证某一件事。**
它们不是玩具，是因为「靠肉眼看 GUI」在这个项目里反复给出过错误结论才长出来的。

```bash
Hearo --version        # 也是 CI 冒烟测试：强制加载所有链接的框架
Hearo --preview [角色]  # 浮窗 + 合成语音，不用麦克风、不用权限
Hearo --pet            # 只跑桌面角色
Hearo --pick           # 角色挑选窗口
Hearo --store          # 官方角色下载列表
Hearo --live2d <模型>   # 单独渲染一个 Cubism 模型
Hearo --palette        # 给所有角色采色并打印
Hearo --import <路径>   # 装一个角色包
Hearo --switch-test    # 在进程内换角色
Hearo --screen-test    # 浮窗会落在哪块屏、依据是什么
Hearo --mic-test       # 开麦、换掉 engine、再开一次；报字节数**和峰值音量**
```

日志全部走 `os_log`，读法：

```bash
log show --predicate 'subsystem == "com.henryzhang.hearo"' --last 10m --style compact
```

## 6. 仓库里没有什么

- **没有任何 Live2D 模型或 Cubism 运行时。** 专有资产 + 别人的美术，跑
  `./Tools/fetch-live2d.sh` 下到 `~/Library/Application Support/Hearo/Live2D/`。
  新克隆的机器上角色列表是空的，这是对的。
- **没有任何电影素材。** issue #18 涉及从《牛来》截帧做角色，那些字节一个都不许进仓库（MIT 开源）。
- **没有密钥。** API key 在 `~/Library/Application Support/Hearo/credentials.json`（0600）。

用户数据全部在 `~/Library/Application Support/Hearo/`：
`config.json` `credentials.json` `history.jsonl` `vocabulary.json` `palettes.json`
`insert-routes.json` `Live2D/` `Sidekicks/`

> **规矩：这个目录里的东西是用户的，即使是你自己刚建的。要删先问。**

## 7. 会咬人的陷阱（这一节最值钱）

下面每一条都是真的花时间踩出来的。新 agent 不看这一节，会把同样的路再走一遍。

**关于验证方法**

1. **改 `config.json` 对正在运行的 App 没有任何作用。** 它启动时读一次，不监视文件。
   靠外部改文件来"测试"某个开关，会得到一个从没跑过的代码路径报告成功。`--switch-test` 就是
   为这个而生的。
2. **`kill -USR1` 触发听写需要 `allowSignalControl`，而这个设置也是启动时读的**——所以要先改
   配置再重启，顺序反了就只会看到 `ignored a signal`。
3. **用信号触发会让 Hearo 变成前台 App。** 任何关于"前台是谁"的结论，用信号测都是无效的。
4. **从终端跑的进程，TCC 把权限算在终端头上，不是 Hearo 头上。** 所以
   `--screen-test` 永远报告"没有辅助功能权限"，命令行跑的录音探针永远录到静音。
   要验权限相关的东西，只能看 GUI 实例的日志。
5. **A/B 一个修复时，必须控制那个修复所针对的变量。** 这个项目里有一次把正确的修复撤销了，
   因为 A/B 是在错误的条件下跑的——实验证明了一件没人在问的事。

**关于 macOS**

6. **`NSWindow.occlusionState` 会撒谎。** 它报 `hidden` 的同时，`CGWindowListCopyWindowInfo`
   明明列着那个窗口在屏上、位置正确、正在作画。追它追错了两轮。用窗口服务器的在屏列表。
7. **`CGWindowList` 的"on screen"不是"落在某块屏幕内"**，而是"已下单、没最小化"。
   把窗口挪到 (-20000,-20000)，它照样算在屏上。所以真实的 `onscreen=false` 意味着
   **窗口不在当前 Space**。
8. **给已经下单的窗口重新赋值 `collectionBehavior` 不会把它搬到当前 Space。**
   要 `orderOut` 再 `orderFrontRegardless`。
9. **麦克风出问题时 macOS 不报错，它交给你一串零。** 没权限是静音，设备不出声也是静音。
   所以"收到了字节"永远不等于"收到了声音"——必须量峰值。
10. **`AVAudioEngine` 睡一觉之后会坏掉，而且在同一个实例上重建 tap 没用**，只有换掉整个
    engine 才行。`AudioCapture.start()` 里有一条三级恢复阶梯。
11. **ad-hoc 签名的 designated requirement 是代码哈希**，所以每次重编译在 TCC 看来都是另一个
    App，权限全掉。`build.sh` 会把 requirement 钉在 bundle ID 上；跑一次
    `Tools/setup-signing.sh` 拿到真证书更彻底。
12. **菜单栏满的时候 macOS 静默丢掉状态栏图标**，AppKit 这边完全看不出来。有检测（问窗口服务器
    要 status layer 上属于自己的窗口），但注意**全屏 App 里菜单栏是隐藏的，那时谁的图标都不在
    屏上**——这种情况必须判"说明不了"，不能判"被丢掉"。
13. **在没有窗口的 accessory App 里调 `NSAlert.runModal()` 会把整个 App 锁死。**
    弹窗没人看得见也没人能关，主线程停摆，进程还活着——看上去像"App 开着但什么都不做"。
    干过一次，别再干。

**关于角色包**

14. `kit.json` 里的 `amount` 是**视图点，不是画布像素**。512 画布画到约 120pt 高，
    1 点 ≈ 4.3 像素。头 bob 给 6，实际位移约 26 像素——切头身两层时重叠留少了会露出白缝。
    **留 60px。**

## 8. 一条贯穿全项目的设计规矩

**同一个问题只在一个地方回答。**

这个项目里同一族 bug 出现过四次：胶囊基线被两处各算一遍、"当前是谁"在 `@Published` 的
willSet 里回头读 store、"HUD 在哪块屏"浮窗问鼠标而桌宠问 `NSScreen.main`、"这模型是哪一代"
桌宠问了而缩略图没问。修法每次都一样：**让一个函数回答，其他人调它。**

README 里「设计上的几个决定」那节有完整版。

## 9. 现在的状态

- `main` = `c7a6190`，工作区干净，115 项测试全过，零编译警告
- 唯一开着的 issue：**#18** 让《牛来》上桌面（把电影截帧做成能动的角色）。
  里面记着实测数据：图 → GLB 约 100 秒，带贴图 + 24 根骨骼 + 1 段动画。
  **但这个 App 没有 3D 渲染器**——只认 Live2D 和分层 PNG。issue 里给了三条路和取舍。
- 最近几个提交都在修同一个症状「波形有时候不出现」。已经找到并修掉两个原因（颜色太暗、
  旧样本透明度 0.30 太低），第三个原因**没找到**，改成了修复阶梯：发现窗口不在屏上就
  重新下单，还不行就重建面板，并记录是在第几级救回来的。
  **如果它再犯，日志会说 `repaired at step N`；如果连重建都救不回来，那是新线索。**

## 10. 用户是谁

Jianian Zheng（Henry），项目作者。中文交流。他会直接说哪里不对，也会打断——照做即可。
他有一个 cofounder 的 agent 也在这个仓库上工作（在自己的 worktree 里）。
