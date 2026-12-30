# PackageHub

个人 GitHub 包管理 App（iOS 15.0+，SwiftUI，零第三方依赖）。

登录 GitHub 账号后浏览名下仓库的 Release 资产（`.deb` / `.ipa`），下载、SHA256 校验、分享到 Sileo / 唤起 TrollStore；另带一个只读的越狱源（`Packages`）浏览器。

> 边界：只做浏览 / 下载 / 校验 / 分享外跳 / 删除远程资产，不做插件注入，不做静默安装。

## 功能清单

**项目（Tab 1）**
- GitHub OAuth Device Flow 登录（不写死 PAT；`client_id` 可填在登录页/设置页，或改 `AppConfig.defaultClientID`）
- 仓库列表：`GET /user/repos?affiliation=owner&visibility=all&sort=updated&per_page=100`，`Link` 头翻页、下拉刷新
- 元数据缓存（ETag + 30 分钟 TTL，可在设置里改），`304` 时沿用本地数据
- 仓库详情：Release 列表（旧版本默认折叠）、按后缀识别 `deb` / `ipa`、显示大小与 `digest`
- 资产操作：后台下载（`URLSessionConfiguration.background`，锁屏不断）、进度、SHA256 校验（优先用 API 的 `digest` 字段）、分享 Sheet、删除 GitHub 资产
- 私有仓下载：走 `GET /repos/{owner}/{repo}/releases/assets/{id}` + `Accept: application/octet-stream`，重定向到预签名 S3 地址时自动去掉 `Authorization` 头
- ipa → TrollStore：公开仓走 `apple-magnifier://install?url=<browser_download_url>`（需在 TrollStore 设置里打开 URL Scheme Enabled）；私有仓回退分享面板
- deb → 分享面板交给 Sileo / Zebra
- API 剩余额度显示（读响应头 `x-ratelimit-*`，低于 100 变橙色警告）

**软件源（Tab 2，只读）**
- 手动添加源（label + baseUrl；普通 App 沙盒读不到 Sileo 的本地源列表）
- 拉取 `{baseUrl}/Packages`，404 时回退 `Packages.gz`（zlib gzip 解压）
- 解析 `Package / Version / Architecture / Filename / SHA256 / Description / Section`（含续行），缓存 1 小时
- 包列表：下载到 `Documents/Sources/...`、校验、分享到 Sileo
- 上传 / 清理旧包：建议放在仓库的 GitHub Actions 里做（`dpkg-deb -f` + `dpkg-scanpackages` 重建 `Packages` 再推 Pages），App 内暂不实现

**设置（Tab 3）**
- 账号信息 / 退出登录（清 Keychain + 清元数据缓存）
- API 剩余配额开关、缓存过期时间（10 分钟 ~ 6 小时）
- 下载行为：自动校验、ipa 下载后唤起 TrollStore、deb 下载后分享 Sileo
- 本地已下载占用统计 / 清除
- OAuth Client ID 编辑、日志查看与导出（日志自动脱敏 Bearer / ghp_ 令牌）、关于

## 目录结构

```
PackageHub/
├── build_ipa.sh                     # Mac 上一键编译 + 打 IPA
├── PackageHub.xcodeproj/
└── PackageHub/
    ├── App/
    │   ├── PackageHubApp.swift      # @main / RootView / MainTabView
    │   └── AppConfig.swift          # Client ID、AppSettings、RateLimitCenter
    ├── Models/Models.swift          # Repo / Release / ReleaseAsset / Source...
    ├── Services/
    │   ├── AuthManager.swift        # Device Flow + Keychain + 会话恢复
    │   ├── GitHubAPI.swift          # REST 调用、ETag、Link 翻页、错误处理
    │   ├── DownloadManager.swift    # 后台 URLSession 下载、重定向去 Authorization、校验
    │   ├── CacheStore.swift         # Application Support 元数据缓存 + Documents 下载目录
    │   ├── SourceService.swift      # Debian Packages 解析 + Packages.gz 解压
    │   ├── SourceFetcher.swift      # 拉取 Packages / Packages.gz
    │   └── Support.swift            # Keychain / SHA256 / 日志 / 格式化 / URL Scheme
    ├── Views/
    │   ├── LoginView.swift
    │   ├── RepoListView.swift
    │   ├── RepoDetailView.swift     # 含 AssetRowView
    │   ├── SourceViews.swift        # 源列表 / 添加 / 详情 / 包行
    │   ├── SettingsView.swift       # 含 LogView
    │   └── Components.swift         # ShareSheet / Badge / VerifyBadge
    ├── Assets.xcassets              # AppIcon（单尺寸 1024）
    └── Info.plist
```

## 在 Mac 上打包 IPA

**前提：完整 Xcode（不是 Command Line Tools / CLT）。**

- 只有 CLT：自带 `clang` / `swiftc` / `make`，但**没有 `xcodebuild`，也没有 iOS SDK、SwiftUI 框架**，编不了 iOS App。
- 装好 Xcode 后确认：
  ```bash
  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
  xcodebuild -version
  ```
- 然后：
  ```bash
  cd PackageHub
  bash build_ipa.sh
  # 产物：dist/PackageHub.ipa（arm64，未签名）
  ```
- 把 IPA AirDrop 到手机 → 用「文件」或 TrollStore 打开 → 安装。TrollStore 会自己签名，不需要开发者证书，不过期。

首次运行 App 前，在 <https://github.com/settings/developers> 新建一个 OAuth App：
1. 勾选 **Enable Device Flow**（必须，否则设备码接口直接 400）
2. 把 **Client ID** 填到 App 登录页的输入框（保存在本机），或写进 `AppConfig.swift` 的 `defaultClientID`
3. Client Secret 不要填、不要放进 App（Device Flow 用不到）

## v1.0.19 更新（2026-12-30）

- 新增系统分享扩展：在任意 App 分享 GitHub 仓库链接时，可以选择「PackageHub」直接打开对应项目页
- 设置页整合：GitHub 账号、安全和外观模式直接放在首页；下载/缓存/存储/备份合并，软件更新与关于合并
- 新增「定向链接」设置：总开关 + 内置 PackageHubRedirect 0.2.2（RootHide / Rootless）安装包，可直接分享到 Sileo / Filza
- Mac / iPad 上传区域支持从 Finder 直接拖入文件
- App 图标样式调整（已在 v1.0.20 恢复手机端原图标）
- README 修复 HTML 标签原样显示、行内图片和多图加载问题；新增「翻译为中文」按钮
- App 内点击 GitHub 仓库根链接会直接打开站内项目页，浏览器外跳仍保留在显式按钮中

## v1.0.20 更新（2026-12-30）

- README 页面重新排版：卡片式标题栏、GitHub 风格标题分隔线、圆角代码块、成组引用块、徽章图片紧凑显示
- 修复 shields.io 等 SVG 徽章无法显示；图片加载失败时自动尝试 PNG 版本或 SVG 转 PNG
- 翻译服务改为优先使用微软 Edge 翻译接口（国内网络通常可直连），失败自动回退 Google 翻译和 MyMemory
- 手机端 App 图标恢复为原来的图标；Mac 端图标改用同款图案，仅增加圆角

## v1.0.21 更新（2026-12-30）

- 项目详情页 Release 资产按版本收进二级页面，首页只显示版本摘要，不再把全部附件直接展开
- 软件源「源管理」里的“编辑源名称、简介与图片”补上图标
- README Markdown 表格改为卡片/网格渲染，不再显示原始 `|` 管道文字；行内代码里的 `<...>` 不再被误删
- 修复翻译后嵌套链接徽章与 HTML 图片丢失的问题；README 图片加载增加 GitHub API / jsDelivr / GitHub 加速 / SVG 转 PNG 多级回退
- 定向链接新增插件安装检测，显示“已检测到安装”或“未检测到安装”；内置 PackageHubRedirect 升级到 0.2.3（RootHide / Rootless）

## 已知边界 / 后续可做

- iOS 最低 15.0（覆盖 iPad 6 的 15.0.1 与 iPhone SE3 的 16.1）；`NavigationView` 而不是 iOS 16 的 `NavigationStack`
- 越狱源的上传 / 删除 / 重建 `Packages` 未在 App 内实现（见上）
- 没有做上传 Release 资产、断点续传 UI（后台 session 本身支持恢复）
- 退出登录只清元数据缓存，已下载文件保留在 `Documents/Downloads`，可在设置里手动清除
- GitHub Actions 云编译：推送到 main 自动跑 `.github/workflows/build-ipa.yml`，IPA 挂到 Release `ci-latest`，构建日志写到 `ci/last-build-log.txt`
