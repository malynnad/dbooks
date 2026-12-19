# dbooks · 本地阅读器（Windows 版）

基于 Wenku8 Flutter 0.5.6 定制的**本地电子书阅读器**，只构建 Windows 端 exe。专注于本地书籍管理与离线阅读，不做在线书源、云同步与账号体系。

[![Windows](https://img.shields.io/badge/Windows-10%2B-0078D6?style=flat-square&logo=windows&logoColor=white)](https://www.microsoft.com/windows)
[![Flutter](https://img.shields.io/badge/Flutter-3.50-blue?style=flat-square&logo=flutter&logoColor=white)](https://flutter.dev/)
[![License](https://img.shields.io/badge/License-GPL--3.0-blue?style=flat-square)](assets/licenses/GPL-3.0.txt)

## 功能概览

- **多格式本地导入** — TXT、EPUB、MOBI / AZW / AZW3 / PRC、PDF、FB2、DOC / DOCX、RTF、HTML、Markdown，支持 ZIP 批量导入
- **立体书架 + 列表双栏** — 左侧立体书架带专属翻页动效，右侧列表联动，按分类、阅读状态、来源筛选，合并同系列分卷
- **双内核阅读器** — PDF 走原生 pdfrx / PDFium（矢量渲染、按需加载）；EPUB / MOBI / TXT 走 foliate-js（WebView2），统一排版引擎
- **图片型 MOBI 固定版式** — 写真集 / 漫画类 MOBI 自动识别为固定版式，整页铺满、比例正确，不被当文字流重排
- **阅读进度记忆** — 按书籍保存章节 / 页码 / 百分比，重新打开自动恢复
- **标注系统** — 书签、批注、章节内搜索、全书搜索、长按摘录
- **读书笔记导出 PDF** — 书签库按书分组，导出 A4 档案风 PDF（封面、档案编号、章节序号、摘录、批注、页眉页码），原生矢量排版 + 系统字体，文字可选中搜索
- **备份与恢复** — 书籍、分类、偏好一键导出 / 导入，纯文件方式

## 阅读内核

| 格式 | 渲染内核 | 说明 |
|---|---|---|
| PDF | pdfrx / PDFium | Flutter 原生视图，矢量渲染、按需加载，不经 WebView2 |
| EPUB | foliate-js | ES module，WebView2 承载，本地 loopback HTTP 提供文件 |
| MOBI / AZW / AZW3 / PRC | 转 EPUB → foliate-js | `kindle_unpack` 解包后重建合法 EPUB；图片型书籍生成固定版式 |
| TXT | 转 EPUB → foliate-js | 按章节拆分后打包 |

立体书架动画（`ArchiveFileCarousel`）与列表双栏是本项目保留的差异化页面，不依赖外部阅读器 UI。

## 已裁剪功能

> 明确不再维护，保持仓库干净。

| 砍掉项 | 说明 |
|---|---|
| 在线书源 / 书城 / 搜索下载 | 不做在线分发通道 |
| 听书 / TTS | — |
| 词典 / 查词 | — |
| 阅读统计 | — |
| 自动版本更新 + release notes 弹窗 | — |
| Android / iOS / 鸿蒙适配与更新平台 | 只保留 Windows 端 |
| 桌面小组件、局域网续读、分享卡片、阅读纪念 UI | — |
| bouncycastle PQC 后量子密码属性表 | ~8MB raw |
| 预设标签（校园 / 恋爱 / 奇幻…共 40 个） | — |

## 项目约束

- **仅 Windows 10+** — 只构建 Windows x64 exe，不保留移动端入口
- **Flutter 固定版本 3.50** — pubspec 中 Dart SDK 约束 `^3.11.3`
- **版本 0.6.2+2280**
- **阅读内核** — PDF 用 pdfrx；EPUB / MOBI / TXT 用 foliate-js（MIT），WebView2 宿主位于 `windows/runner/webview_host.cpp`

## 构建

```bash
flutter pub get
flutter build windows --release
```

产物位于 `build/windows/x64/runner/Release/`，运行 `dbooks.exe`。

### 打包成单个 MSI

需要 [WiX Toolset v3](https://github.com/wixtoolset/wix3/releases) 的二进制（解压即用，无需安装），然后：

```powershell
powershell -ExecutionPolicy Bypass -File installer\build_msi.ps1 -WixBin <wix 解压目录>
```

脚本会先执行 `flutter build windows --release`，再把 Release 目录下全部文件打进 `dist\dbooks-<版本>-x64.msi`。安装按用户进行（`%LOCALAPPDATA%\Programs\dbooks`），不需要管理员权限，会在开始菜单创建快捷方式；已加 `-SkipBuild` 可跳过构建步骤。

## 许可证

GPL v3，详见 [LICENSE](LICENSE) 与 [assets/licenses/](assets/licenses/)。
上游来源：[mikufoxxx/Wenku8_Flutter](https://github.com/mikufoxxx/Wenku8_Flutter)（保留原始版权声明）。
foliate-js 为 MIT 许可，详见 [assets/epub_reader/foliate/LICENSE-foliate.txt](assets/epub_reader/foliate/LICENSE-foliate.txt)。
