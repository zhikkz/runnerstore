# runnerstore — LiveContainer + SideStore + iCTRL Runner（一个 IPA）

把 [iCTRL](https://github.com/OpenMinis/iCTRL) 的自动化引擎（`iCTRLUITests-Runner`）内置进
[LiveContainer](https://github.com/LiveContainer/LiveContainer) + SideStore，
在「我的应用」里加了一个专门的 iCTRL 按钮。原来需要分别安装 LiveContainer+SideStore 和
`iCTRLUITests-Runner.ipa` 两个包，现在一个就够，免费 Apple ID 的 3 个侧载名额少占一个。

> ⚠️ 已在 iOS 模拟器上做了端到端验证（点 iCTRL 按钮启动、runner 在 LiveContainer 进程里通过 XCUITest 工作、
> `ictrl://` 路由、说明页及返回 LiveContainer），**尚未在真机上验证**，见下方「验证情况」和「已知限制」。

## 仓库内容

| 路径 | 内容 |
|---|---|
| `LiveContainer/` | LiveContainer 源码，上游 `main@f7965ef`（2026-11-27，即 LiveContainer+SideStore nightly 的构建来源）。`litehook` 子模块已内联。 |
| `iCTRL/` | iCTRL 源码，上游 `main@bd05371`（2026-11-12，runner 1.98.17），仓库里**未改动**，CI 从源码构建；构建前只打一处补丁（`packaging/patch_ictrl.sh`，见下）。 |
| `packaging/` | 打包脚本：把 SideStore（LiveContainer 维护的 nightly）和 iCTRL runner 放进 `LiveContainer.app`；IPA 校验与模拟器冒烟测试。 |
| `.github/workflows/build.yml` | CI：构建 iCTRL、构建 LiveContainer、打包、校验、模拟器实测。 |

提交历史：第一个提交是两份上游的原样快照，之后的提交是集成改动，
`git diff 7cdf839 HEAD -- LiveContainer` 就是对 LiveContainer 的全部修改。

## 构建（GitHub Actions）

推送后自动运行（`xcode-27` runner，Xcode 27.2）：

1. **ictrl**：在 `iCTRL/` 里执行 `make ipa UNSIGNED=1`，从源码构建 runner 和配套 App。
2. **livecontainer**：`xcodebuild archive` 构建 LiveContainer（与上游 CI 相同）。
3. **package**：`packaging/package_ipa.sh` 生成：
   - `LiveContainer+SideStore+iCTRL.ipa` —— 主产物
   - `LiveContainer+iCTRL.ipa` —— 不带 SideStore 的版本
   - `iCTRL.ipa` —— iCTRL 配套 App（可选，用于挂载 DDI、管理 runner）

   然后用 `packaging/verify_ipa.sh` 对两个 IPA 做静态检查。
4. **simulator-test**：在 iOS 模拟器里跑一遍（见下）。

产物在对应 Actions 运行页面的 Artifacts 里。手动运行工作流（Run workflow）并勾选
`release`，会把这三个 IPA 发布为本仓库的 `nightly` 预发布版，方便在手机上直接下载。

## 使用

1. 像平时安装 LiveContainer+SideStore 一样安装 `LiveContainer+SideStore+iCTRL.ipa`
   （iLoader / SideStore / AltStore 等均可，安装器会连同内置的 runner 一起签名）。
2. 打开**开发者模式**（设置 › 隐私与安全性），并**挂载开发者磁盘映像（DDI）**，重启后需重新挂载：
   StikDebug、iCTRL App 或 Mac 上的 Xcode 均可。StikDebug / `iCTRL.ipa` 也可以作为普通访客
   App 装进 LiveContainer 里运行（未验证），这样理论上只需要 1 个侧载名额。
3. 「我的应用」左上角，SideStore 图标旁边的 **iCTRL 按钮** → 查看 DDI 状态 → **启动 iCTRL Runner**。
   首次启动时 LiveContainer 会先询问**通知**权限（runner 靠通知来批准配对、开关远程访问，请允许），然后切换到 runner。
   **runner 没有界面，启动后 LiveContainer 会自动回到主屏幕，这是正常的**：它在后台运行，出现「🟢 iCTRL 服务已就绪」
   通知就说明成功了；之后按提示输入设备密码（启用 UI 自动化）、允许本地网络。再打开 LiveContainer 会看到
   「iCTRL Runner 正在运行」页面。
   如果 runner 在启动过程中退出，下次打开 LiveContainer 会显示它的输出，同样的内容在
   「文件」› LiveContainer › iCTRLRunner › Library › Logs › `runner-startup.log`，iCTRL 自己的日志在同目录的 `iCTRL/` 下。
4. 之后用法与独立 runner 完全一致：`127.0.0.1:8200`，长按 runner 的通知来批准配对、开关远程访问、停止服务。
   `ictrl://start?callback=…` 链接（iCTRL App、Minis 等代理使用）同样会启动内置 runner。
5. **返回 LiveContainer**：runner 运行时点开 LiveContainer 会显示一个说明页，点「返回 LiveContainer」→「停止 Runner」
   （配对密钥保留，下次启动不用重新配对），或在 runner 通知里选 Stop Server；点「保持后台运行」则回到桌面，runner 继续工作。

## 实现方式

- **与内置 SideStore 同一套机制**：runner 的主程序（Xcode 的 XCTRunner 壳）经 `dylibify` 转成 dylib，
  放在 `Frameworks/iCTRLRunnerApp.framework`；点按钮后 LiveContainer 重启自身，在自己的进程里加载它并调用其
  `main()`（`selected = builtinICTRLRunner`，见 `LiveContainer/LiveContainer/LCBootstrap.m`）。
- **签名**：很多签名器不签嵌套的 `.xctest`（iCTRL README 也提到这会导致 runner 一启动就崩），所以测试包和兼容垫片
  放在 `Frameworks/` 顶层（`iCTRLUITests.framework`、`libXCTCompatShim.dylib`），保证被安装器签名；
  启动前在 `Library/iCTRLRunner/` 下组装成标准 runner 结构（`PlugIns/iCTRLUITests.xctest`），runner 的 bundle id
  改成 LiveContainer 实际安装的 id，让 XCTest / testmanagerd 看到的身份与真实进程一致。iOS 会拿可执行文件旁边的
  Info.plist 校验签名，所以组装出的 runner 里**可执行文件是指向安装包内原文件的符号链接**，测试包则原样复制、
  一个字节都不改，安装器的签名始终有效（`LiveContainer/LiveContainer/Tweaks/ICTRLRunnerSupport.m`）。
- **Info.plist**：LiveContainer 增加 `ictrl` URL scheme、`continuous` 后台模式（XCTRunner 自带的私有模式，
  runner 靠它在后台常驻）、`_ictrl._tcp` Bonjour 服务（`packaging/plist_edit.py`）。
- **URL 路由**：runner 运行时 `ictrl://` 直接交给它；其他访客 App 运行时提示切换；LiveContainer 界面收到时直接启动 runner
  （`LiveContainer/TweakLoader/UIKit+GuestHooks.m`）。
- **说明页**：runner 本身没有界面，`LiveContainer/TweakLoader/ICTRLRunnerOverlay.m` 在它被打开时显示状态和返回按钮。
- **数据**：配对密钥、设置、日志在 LiveContainer 的 `Documents/iCTRLRunner/`。
- **对 iCTRL 的唯一改动**（`packaging/patch_ictrl.sh`，构建时打补丁）：runner 启动时等待通知授权的答复，原版没有时限；
  iOS 只在 App 处于前台时才会弹出这个询问，而 runner 一启动就退到后台，首次启动可能一直卡住、什么也不显示。
  内置版最多等 10 秒，之后无论是否答复都启动服务（LiveContainer 在切换到 runner 之前已经先问过一次）。
- **界面**：`LiveContainerSwiftUI/Views/AppList/LCICTRLRunnerView.swift`（按钮对应的页面），
  `LiveContainerSwiftUI/Models/BuiltInICTRLRunnerAppInfo.swift`；字符串有英文、简体、繁体中文。
- **IPA 内的 bundle id**：iCTRL 的构建让 `.xctest` 与 runner 用同一个 bundle id，拆成 `Frameworks/` 下两个独立
  bundle 后 installd 会以「重复的 bundle id」拒装整个 App，所以 IPA 里的测试包改用 `<runner id>.xctest`
  （这个 id 在签名范围内，运行时保持不变）。

## 验证情况

每次 CI 都会做：

- **静态检查**（`packaging/verify_ipa.sh`，两个 IPA 都查）：runner 三部分的位置和 Mach-O 类型（dylib、保留 `LC_MAIN`、
  rpath）、LiveContainer 的 Info.plist 新增项、新代码确实编进了 LiveContainerShared / TweakLoader / LiveContainerSwiftUI、
  中英文字符串、bundle id 无重复。
- **模拟器端到端测试**（`packaging/simulator_smoke_test.sh`）：把同一份 LiveContainer 代码和 iCTRL runner 编译成模拟器版本，
  按 IPA 的方式嵌入，装进 iOS 27.2 模拟器；另装一份独立的 iCTRL runner（端口 8300）当「手指」去点 LiveContainer 的界面。依次检查：
  1. **runner 在 LiveContainer 进程里运行**：LiveContainer 组装并加载 runner → XCTest 运行 `testStartServer` → testmanagerd
     开启 UI 自动化会话 → `127.0.0.1:8200` 配对成功，`device_info`、**通过 XCUITest 截图**、`page_source`（SpringBoard 的界面树）都正常；模拟器不校验签名，
     所以另用 `codesign --verify` 检查 dyld 从组装好的 runner 里实际加载的文件，签名必须仍然有效；
  2. **`ictrl://` 路由**：runner 运行时打开 `ictrl://start`，经 LiveContainer 交给 runner；
  3. **说明页**：此时 LiveContainer 在前台，显示「iCTRL Runner 正在运行」（界面树和屏幕 OCR 都读得到）；点「保持后台运行」后
     LiveContainer 退到后台、runner 继续服务；再打开 LiveContainer 又出现说明页；「返回 LiveContainer」→「停止 Runner」后
     runner 停止，LiveContainer 重启回到「我的应用」；
  4. **iCTRL 按钮**：点「我的应用」里的 iCTRL 按钮 → 弹出 iCTRL 页面 →「启动 iCTRL Runner」，LiveContainer 重启进入 runner，
     第 1 步配对的密钥仍然有效（不用重新配对）。

  任何一项失败 CI 都会标红。

模拟器覆盖不到的：安装器签名、真机的 DDI（模拟器自带 XCTest，所以页面上 DDI 显示「未挂载」是正常的）、
解锁密码提示（启用 UI 自动化）、真机上的后台存活策略。

## 已知限制

- **尚未在真机上完整验证。** 不行的话请把 LiveContainer 弹出的错误，以及「文件」› LiveContainer › iCTRLRunner ›
  Library › Logs 下的 `runner-startup.log` 和 `iCTRL/` 里的日志发回来。
- **runner 运行期间占用 LiveContainer**：无法同时打开 SideStore 或其他访客 App（runner 必须在 LiveContainer
  主进程里才能后台常驻，所以没用多任务模式）。用 SideStore 刷新签名前先停止 runner。
- **`continuous` 后台模式对整个 LiveContainer 生效**，其他访客 App 在后台也可能不再被挂起，耗电可能增加。
  不需要 iCTRL 时可以继续用上游的 LiveContainer+SideStore。
- DDI 未挂载时不会启动 runner，而是给出提示。

## 更新上游

用新的上游快照替换 `LiveContainer/` 或 `iCTRL/`，再把 `7cdf839..HEAD` 中 `LiveContainer/` 的改动重新应用上去
（冲突主要会出现在 `LCBootstrap.m`、`UIKit+GuestHooks.m`、`LCAppListView.swift`）。更新 iCTRL 时同步修改
`packaging/ictrl/UPSTREAM_COMMIT`。

## 许可

LiveContainer 为 AGPL-3.0（见 `LiveContainer/LICENSE`），iCTRL 为 Apache-2.0（见 `iCTRL/LICENSE`、`iCTRL/NOTICE.md`）。
本仓库的集成改动沿用 LiveContainer 的 AGPL-3.0。
