# WeChatRelay

轻量级 macOS 原生工具，挂载在 **微信 Mac 4.1.13+** 的「合并转发 → 其他应用 → 选择电脑中的应用」系统共享菜单里，一键将带图聊天记录转成 **A4 分页 PDF** 或 **Markdown + 原图目录**，方便直接转发或发给各类 AI。

- **安全合规**：只接收微信官方「转发到其他应用」导出的标准 `.zip` 包，不读微信数据库、不逆向、不注入、不联网。
- **零第三方依赖**：纯原生 Swift（AppKit + WebKit），无需安装完整 Xcode、Python 或 headless Chrome。
- **双入口按需切换**：同一个轻量壳 App 内置两个 macOS Share Extension，且右上角提示浮窗支持一键互转格式。

## 功能

在微信中多选聊天记录 → **合并转发 → 其他应用 → 选择电脑中的应用**，即可看到两个入口：

| 入口 | 作用 | 自动写入剪贴板 | 适用场景 |
| --- | --- | --- | --- |
| **聊天记录转 PDF** | 解包 `.zip`，按对话顺序内嵌图片渲染为 A4 分页 PDF（同时保留 `chat.md` 与原图） | **PDF 文件本身**（直接 `⌘V` 发送） | 转发给同事/群聊，或直接粘贴给 ChatGPT / Gemini / Claude 网页与桌面端 |
| **聊天记录发给 AI** | 解包为 `chat.md` + `media/` 原图 + 保留原始 `.zip` | **导出目录路径**（直接 `⌘V` 粘贴） | 发给本地 Coding Agent / CLI（如 Claude Code、Codex、Antigravity 等） |

处理完成后屏幕右上角会弹出非侵入式浮窗（不抢焦点），支持一键 **在访达中显示**、**打开 PDF**、**复制原 ZIP** 或 **补生成 PDF**。

## 环境要求

- **macOS 13+**
- **微信 Mac 4.1.13 及以上**（支持「合并转发 → 其他应用」）
- **Xcode Command Line Tools**（含 `swiftc`，如未安装可执行 `xcode-select --install`）

## 快速安装

本机编译并本地自签名，无需 Apple Developer 证书，不会触发 Gatekeeper 拦阻：

```bash
git clone https://github.com/HarryWang29/WeChatRelay.git
cd WeChatRelay
chmod +x build.sh register.sh
./build.sh
./register.sh
```

默认安装到 `~/Applications/WeChatRelay.app`（如需安装到 `/Applications`，可运行 `INSTALL_DIR=/Applications ./build.sh && INSTALL_DIR=/Applications ./register.sh`）。

## 导出目录结构

所有转发记录默认归档在 `~/WeChatExports/`，按时间和聊天参与人自动命名：

```text
~/WeChatExports/
└── 2026-12-11_192548_张三、李四等3人的聊天记录/
    ├── 张三、李四等3人的聊天记录.pdf     # A4 分页带图 PDF（PDF 入口生成）
    ├── chat.md                          # 结构化 Markdown（相对路径引用 media/ 图片）
    ├── chat.html                        # 排版后的 HTML（可直接浏览器预览）
    ├── Chat History_20261211_192548.zip # 微信原始导出压缩包
    ├── media/                           # 提取出的原图与附件
    └── raw/                             # 原始解压内容
```

## 工作原理

```text
微信「合并转发 → 其他应用」(.zip / 图片 / 文本)
  │
  ▼
macOS Share Extension（沙盒内 .appex：WeChatToPDF / WeChatToAI）
  │  复制附件并打包为临时 .wechatrelay 交接包，通过 LaunchServices 交给宿主 App
  ▼
WeChatRelay.app（非沙盒后台宿主 App，LSUIElement）
  ├── ditto -xk 解压微信 .zip（兼容中文文件名）
  ├── 解析微信 4.1.13 双行消息头与 [Photo]/[图片] 媒体引用
  ├── 输出 chat.md + media/ + chat.html
  ├── WKWebView + NSPrintOperation 渲染 A4 分页 PDF
  └── 写入剪贴板 + 弹出右上角快捷操作浮窗
```

## 常见问题

**1. 微信的「选择电脑中的应用」里没看到入口？**
- 打开「系统设置 → 通用 → 登录项与扩展 → 共享」，确认勾选 **聊天记录转 PDF** 和 **聊天记录发给 AI**。
- 如果仍未刷新，重新执行一次 `./register.sh` 并重启微信。

**2. 如何修改入口名称或输出目录？**
- 入口显示名在 `build.sh` 底部的 `build_extension` 调用中修改。
- 导出根目录在 `Sources/ChatProcessor.swift` 的 `ChatProcessor.exportsRoot` 中修改，改完重新运行 `./build.sh && ./register.sh`。

**3. 如何彻底卸载？**

```bash
killall WeChatRelay 2>/dev/null || true
pluginkit -r ~/Applications/WeChatRelay.app/Contents/PlugIns/WeChatToPDF.appex
pluginkit -r ~/Applications/WeChatRelay.app/Contents/PlugIns/WeChatToAI.appex
rm -rf ~/Applications/WeChatRelay.app
```

**4. 直接打包 `.app` 发给他人为什么提示「已损坏」？**
- 默认采用本地 Ad-hoc 自签名（`codesign --sign "-"`）。若把编好的 `.app` 直接传给别人，对方需要运行 `xattr -cr /path/to/WeChatRelay.app` 清除下载隔离标记，或直接在目标机器上执行 `./build.sh && ./register.sh` 本地编译。
- 如需公开分发双击即用的 `.dmg`，可传入个人开发者证书签名：`SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh`，再通过 `notarytool` 公证。

## License

[MIT](LICENSE)
