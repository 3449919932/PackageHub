# PackageHub Android

PackageHub 的 Android MVP 版本（当前 v1.0.10），使用 Kotlin + Jetpack Compose 编写，最低支持 Android 8.0（API 26）。

## 当前功能

- **GitHub 登录**：GitHub OAuth Device Flow，浏览器输入一次性验证码自动完成登录；支持自定义 OAuth Client ID，自定义失效时自动回退内置默认值。
- **我的项目**：查看自己的公开 / 私有仓库，支持本地搜索、「全部 / 私有 / 公开」筛选、分页加载和下拉式手动刷新；项目详情支持 Markdown README（标题、列表、引用、代码块、表格卡片/网格、图片多级回退加载、翻译为中文）、逐层只读浏览仓库源码与文件、下载项目源码 ZIP；Release 按版本收进二级详情页，附件可直接下载安装。
- **网盘（只读下载）**：新增底部「网盘」页，读取仓库的 `netdisk` Release 文件列表并下载；只开通下载，不提供上传、删除或新建仓库。
- **下载管理**：设置内可查看全部本地已下载文件，支持安装 APK、分享/打开、单个删除与全部清空。
- **Release 下载安装**：查看项目 Release 与附件；APK 下载完成后可直接拉起系统安装（自动引导开启「安装未知应用」）；其他格式可分享 / 打开；支持 SHA256 自动校验；优先走 GitHub Release Asset API，兼容私有仓库资产跳转。
- **软件源**：用于添加越狱源（Sileo / Cydia 等）或其他提供 `Packages` / `Packages.gz` 的第三方源；首次启动预置「大飞鱼源」（标记「预置」，可删除），解析包名 / 版本 / 架构 / 简介 / SHA256，支持源真实图标、搜索、RootHide / Rootless 标签区分、下载与分享。
- **发现开源**：按关键词搜索 GitHub 公开仓库，或粘贴 GitHub 链接 / `owner/repo` 直接打开；查看仓库信息、顶层文件、Markdown README（支持翻译为中文）和按版本折叠的 Release 详情及附件下载。
- **我的收藏**：查看 GitHub Star 仓库，支持分页加载与取消 Star。
- **设置**：GitHub 头像、昵称、简介、仓库数 / 关注者 / 正在关注、主页入口；API 剩余配额显示开关；SHA256 校验开关；配置备份导出 / 导入（不含登录令牌）；应用锁 PIN；使用说明、关于（大飞鱼 © 2026）、OAuth Client ID 管理。

## 暂未包含（后续可补）

- 在 App 内新建 / 删除仓库、上传源码 zip、编辑 README / 项目描述
- 网盘上传 / 删除 / 新建仓库（Android 端仅只读下载）
- 在 App 内新建 Release、上传 Release 附件
- 网盘功能

## v1.0.10 更新（2026-12-31）

- 项目详情页和公开仓库详情页的 Release 按版本收进二级页面，列表只显示版本摘要、日期、附件数量与总大小，点进后可查看 Release 说明和全部附件
- README 新排版：解析 Markdown 标题、段落、列表、引用、代码块与分隔线；两列表格渲染为卡片，三列及以上渲染为可横向滚动的网格，不再显示原始 `|` 管道文字
- README 新增「翻译为中文」按钮：优先微软 Edge 翻译，失败自动回退 Google / MyMemory，翻译前保护代码、链接、图片与 HTML 标签，支持在原文/译文间切换
- README 图片加载：支持 Markdown 图片与 HTML `<img>`，相对路径按 GitHub Contents API → jsDelivr → raw 顺序回退，SVG 徽章支持解码，远程图片失败时用 weserv 转 PNG 兜底
- 同步合入 v1.0.9 的「我的收藏」（GitHub Star 列表与 Star/取消 Star）

## 构建

需要 JDK 17 和 Android SDK Platform 35 / Build-Tools 35.0.0：

```bash
export JAVA_HOME=/path/to/jdk17
export ANDROID_HOME=/path/to/android-sdk
./gradlew assembleRelease
```

产物：`app/build/outputs/apk/release/app-release.apk`

本地签名密钥位于 `keystore/packagehub-release.jks`（仅用于个人侧载安装，后续升级需保持同一签名）。