# 开发与构建

[返回首页](../README.md)

ClipFlow 使用 SwiftUI 和 AppKit 构建。本文面向需要从源码运行、测试或打包应用的开发者。

## 本地运行

开发需要 Swift 6 和完整 Xcode；最低运行系统为 macOS 12。macOS 12 的开机启动需在系统“用户与群组 → 登录项”中手动添加，macOS 13 及以上可在应用内管理。

```bash
swift build
swift run ClipFlowApp
```

运行回归测试需要包含 XCTest 的完整 Xcode：

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

## 构建应用

本机首次构建前，创建固定自签名身份：

```bash
zsh scripts/setup_signing.sh
```

证书为 `ClipFlow Local Development`，有效期 10 年，私钥保存在登录钥匙串。
脚本重复执行会复用原身份；构建过程不会生成新证书或静默退回临时签名。
公钥证书及指纹配置保存在 `~/Library/Application Support/ClipFlow/signing/`，不包含私钥。

```bash
./scripts/build_app.sh
open dist/ClipFlow.app
```

日常使用请将构建后的应用替换安装到固定位置 `/Applications/ClipFlow.app`，并从该位置启动。
从旧的临时签名切换到固定签名后，可能需要重新授予一次辅助功能等权限；之后保持同一证书、`com.clipflow.app` 标识和安装路径，便可维持稳定的代码身份。
系统重置隐私设置、证书更换或权限规则变化仍可能要求重新授权。

请在“钥匙串访问”中妥善备份该证书及私钥（加密的 `.p12`），不要提交到仓库。
换电脑时应导入原身份；重新创建同名证书并不等于同一身份。
也可用 `CLIPFLOW_SIGNING_IDENTITY` 指定已有代码签名证书的 40 位 SHA-1 指纹。

GitHub 托管构建机没有本机私钥，因此现有发布流程显式使用 `CLIPFLOW_ADHOC_SIGN=1`。
该 CI 产物仍为临时签名，不具备上述本机固定签名的权限连续性；本机常规构建不要设置此变量。

生成三种架构的安装包：

```bash
zsh scripts/build_release_dmg.sh v0.4.0
```

## 离线渲染资源

代码高亮使用 highlight.js 11.11.1，Markdown 使用 markdown-it 14.1.0。
脚本和许可证位于 Sources/ClipFlowApp/Renderer/，随应用打包；运行时无需联网。
替换依赖时请保留许可证，并执行 DetailTextRendererTests 验证语言资源、源码转义和预览隔离。

## 更新 README 截图

截图使用真实视图与临时演示数据，不读取个人剪贴历史：

~~~bash
CLIPFLOW_PROJECT_DIR="$PWD" \
CLIPFLOW_SCREENSHOT_DIR="$PWD/docs/images" \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
swift test --filter DocumentationScreenshotTests
~~~

未设置截图目录时，此导出测试会跳过。生成后需人工检查图片。

## 本地质量门禁与正式分发边界

CI 对照已验证的 Xcode 26.3 和最新稳定版。推送 vX.Y.Z 标签后，macOS 任务运行测试并验证 arm64、x86_64、universal 三种镜像。独立发布任务复核 SHA-256，创建 GitHub Release 或补齐缺失的附件，不覆盖同名文件。发布包使用临时签名，未经 Apple 公证；发布说明须标明。版本取自标签，构建号由 scripts/version.sh 统一计算。以 0.5.0 本机最高 Build 45 为基准，公式为 45 + major × 10000 + (minor − 5) × 100 + patch。次版本和补丁各限 0–99，超界拒绝打包。同版本重跑不变，跨次版本或主版本允许跳号。原 v0.5.1 发布包为 41，新脚本重建为 46，v0.5.2 为 47。本地默认读取当前提交可达的最高版本标签；无标签的源码包应显式传入 CLIPFLOW_VERSION。

在一次性副本根目录运行以下命令。不要设置真实 Excel 或截图开关。基准仅在测试进程内构造窗口和合成历史；布局耗时不等于硬件热键到光子延迟。

~~~sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
unset CLIPFLOW_LIVE_EXCEL
xcrun swift test -j 4
CLIPFLOW_BENCHMARK=1 xcrun swift test -j 4 -c release --filter 'IsolationBenchmarkTests|AttachmentShadowTests'
CLIPFLOW_ADHOC_SIGN=1 zsh scripts/build_release_dmg.sh v0.5.2
zsh scripts/verify_release.sh v0.5.2 local
~~~

验证脚本只读挂载刚生成的镜像，并核对摘要、签名、版本、架构和打包前后可执行文件。local 通过不代表 Developer ID、公证、系统安装、升级权限或真机通过。CLIPFLOW_DISTRIBUTION=1 为单独的正式签名选项，不能与临时签名同时使用。仅在另获签名和外发授权后才可用独立的 Developer ID 发行身份制作正式包、提交公证并装订。装订会改变镜像字节，须重新生成校验文件，执行同一脚本的 distribution 模式并核实拟发布包 SHA-256。

升级前在隔离账户核实：macOS 12 与当前系统，Intel 与 Apple 芯片；空白安装、同签名升级、拒绝及撤回辅助功能、屏幕阅读及减少动画、退出重开。只用新建测试数据。Excel 实机测试需单独授权，会占用真实剪贴板；23×6 样本完全合成，不再依赖用户历史。未实测的平台或权限组合不得标为通过。

附件外置目前仅在 AttachmentShadowTests 中对照。缺件或校验失败应保留旧文件，不自动切换生产写入器。文稿同步 v1 没有设备接收回执，删除记录不能只按年龄丢弃；跟踪删除标记增长，后续再做带世代和确认机制的清理。
