# DBOOK · 本地阅读器

基于 Wenku8 Flutter 0.5.6 的 Android 定制版，专注本地书籍管理与离线阅读。

[![Android](https://img.shields.io/badge/Android-26%2B-3DDC84?style=flat-square&logo=android&logoColor=white)](https://www.android.com/)
[![Flutter](https://img.shields.io/badge/Flutter-3.50-blue?style=flat-square&logo=flutter&logoColor=white)](https://flutter.dev/)
[![License](https://img.shields.io/badge/License-GPL--3.0-blue?style=flat-square)](assets/licenses/GPL-3.0.txt)

## 功能概览

- **多格式本地导入** — TXT、EPUB、MOBI/AZW、FB2、PDF、DOC、RTF、HTML、Markdown
- **三维书架 + 列表视图** — 按分类、阅读状态、来源筛选，合并同系列分卷
- **沉浸式阅读器** — 双页/分页/滚动三种布局，段落/滑动/封面翻页动画，书籍级字号行距记忆
- **标注系统** — 书签、批注、章节内搜索、全书搜索、长按摘录
- **读书笔记导出 PDF** — 书签库按书分组，展开一本书即可导出 A4 档案风 PDF（封面、档案编号、章节序号、摘录、批注、页眉页码）。原生矢量排版 + 系统字体，文字可选中搜索，不打包字体、不增加安装体积
- **批量清理书签** — 书签库内长按删除按钮，红色进度填满后才弹确认，一次清空整本书的书签与批注
- **备份与恢复** — 书籍、分类、偏好一键导出/导入，纯文件方式
- **本地统计** — 阅读时长、节奏、书籍分布、标记覆盖
- **深色/浅色主题** — 支持系统 Monet 取色，阅读器独立配色
- **档案化编号** — `NO-xxxxx` 格式，书架/详情页/评论页统一

## 已裁剪功能（0.6.0 起）

> 明确不再维护的功能，保持代码仓库干净。

| 砍掉项 | 体积回收 |
|---|---|
| 桌面小组件（9 个 Dart + 8 个 Kotlin + 68 个资源） | ~1MB |
| 局域网续读（LAN handoff） | ~0.5MB |
| 分享功能（quote_card / 摘录图片 / 书评分享） | ~0.5MB |
| 阅读纪念 UI（弹窗 / 卡片导出） | 小 |
| 自动版本更新 + release notes 弹窗 | ~1.5MB |
| iOS / HarmonyOS 适配与更新平台 | 小 |
| bouncycastle PQC 后量子密码属性表 | ~8MB raw |
| 预设标签（校园 / 恋爱 / 奇幻…共 40 个） | 小 |

**release APK 当前 37.2MB**（arm64-v8a，未压缩 native so + dalvik 优化后的安装包约 41MB）。

## 项目约束

- **仅 Android 26+（8.0）** — minSdk 26，只构建 arm64-v8a
- **包名 `org.mewx.dbook`** — 与上游轻小说文库共存
- **Flutter 固定版本 3.50** — pubspec 中 Dart SDK 约束 `^3.11.3`
- **C++ target 固定为 `mobi` + `wenku_mobi`** — 分别负责 mobi 解析和正文转换

## 许可证

GPL v3，详见 [LICENSE](LICENSE) 与 [assets/licenses/](assets/licenses/)。
上游来源：[mikufoxxx/Wenku8_Flutter](https://github.com/mikufoxxx/Wenku8_Flutter)（保留原始版权声明）。
