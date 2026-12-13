# iMonitor

一款轻量级原生 macOS 顶部状态栏实时网络流量、CPU 与内存（RAM）监测工具（纯 Swift + AppKit，零第三方依赖）。

## 功能特点

- **状态栏实时网速监测**：每秒采样本机活跃物理网卡（Wi-Fi / 以太网 / USB 网卡等）的实时上传（`↑`）与下载（`↓`）速率，自动排除回环与虚拟隧道重复计数；采用平衡紧凑的纯等宽定宽格式（固定 1 位小数，自动切换 `K/s`、`M/s`、`G/s`），数字与单位零晃动。
- **状态栏实时 CPU 与 RAM 监测**：通过底层 Darwin Mach 内核 API 零开销采集本机 CPU 占用率与活动监视器口径的 RAM 占用率（活跃 + 联动 + 压缩内存，不含可回收文件缓存），自适应浅色与深色系统菜单栏对比度，数字与单位随系统外观自动切换。
- **两种状态栏排列方式**：默认 **紧凑双行**（左列 CPU/RAM，右列 `↑`/`↓`），支持一键切换为 **单行横排**，并支持单独勾选开关网速 / CPU / RAM 显示项。
- **左键查看进程占用排行**：**左键单击顶部状态栏实时数据** 即可在状态栏下方弹出磨砂毛玻璃浮窗，实时展示 **CPU 占用**、**内存占用** 与 **流量消耗** 排行（支持标题栏一键切换「实时」速率与「累计」流量，支持菜单或浮窗底部一键切换 **前 5 名** 纵向三栏 / **前 10 名** 横向三列并排，并附带设置图标按钮方便触控板单指操作），点击外部或按 `Esc` 自动收起；关闭时停止采样，日常后台几乎零占用。
- **原生轻量驻留 & 开机自启**：纯状态栏驻留（无 Dock 图标与桌面遮挡），记住上次偏好设置并支持开机自启动。
- **应用内自动更新 & 关于窗口**：默认开启「每月一次」自动检测 GitHub 最新正式版本（可在菜单关闭或切换为「每年一次」，支持「立即检查更新…」）；发现新版本后后台静默下载并完成 SHA-256 与签名校验，就绪后在状态栏右侧显示更新提示蓝点角标并弹出磨砂提示窗，右键菜单支持一键「重启以更新」，自动原地替换应用包并在重启后弹出更新完成提示；菜单新增「关于 iMonitor」查看版本与开发者信息。

## 直接下载安装（Apple Silicon / M 芯片）

- **系统要求**：macOS 13.0 及以上（Apple Silicon M 系列芯片）
- **安装包下载**（前往 [GitHub Releases](https://github.com/yhking-W/iMonitor/releases/latest) 获取最新版本）：
  - DMG 安装包：[iMonitor-v2.0.0-arm64.dmg](https://github.com/yhking-W/iMonitor/releases/download/v2.0.0/iMonitor-v2.0.0-arm64.dmg)（推荐，双击打开后拖入 `Applications`）
  - ZIP 压缩包：[iMonitor-v2.0.0-arm64.zip](https://github.com/yhking-W/iMonitor/releases/download/v2.0.0/iMonitor-v2.0.0-arm64.zip)（解压后移入 `Applications`）

### 安装步骤

1. 打开 `iMonitor-v2.0.0-arm64.dmg`（或解压 `.zip`），将 `iMonitor.app` 拖入「应用程序（`/Applications`）」文件夹。
2. 由于应用为本地自签名，首次从网络下载后打开可能触发 macOS 隔离拦截提示；在终端执行一次以下命令清除下载标记即可正常双击运行：
   ```bash
   xattr -cr /Applications/iMonitor.app
   ```
3. 启动后，**左键点击顶部状态栏实时数据**即可查看进程占用排行浮窗，**右键点击状态栏**（或点击排行浮窗底部的设置齿轮图标）即可切换排列方式、开关监控项或勾选「开机自启动」。

## 从源码编译

需要安装 macOS Xcode Command Line Tools（`xcode-select --install`）：

```bash
chmod +x build.sh
./build.sh
open iMonitor.app
```

## 目录结构

```text
iMonitor/
├── Sources/
│   ├── iMonitorApp.swift          # 应用入口
│   ├── AppDelegate.swift          # 状态栏生命周期、菜单交互、排行弹窗与更新管理
│   ├── PreferencesStore.swift     # 状态栏排列方式、显示项与排行设置持久化
│   ├── StatusBarMonitorView.swift # 顶部状态栏纯等宽自适应视图（紧凑双行 / 单行横排）
│   ├── TopProcessesPanel.swift    # CPU / RAM / 流量排行磨砂浮窗面板（前 5 / 前 10 双布局）
│   ├── UpdateManager.swift        # GitHub Releases 自动检测更新、静默下载校验与原地替换重启
│   ├── UpdatePanel.swift          # 应用内磨砂玻璃更新提示、进度与更新完成窗口
│   ├── AboutPanel.swift           # 磨砂玻璃「关于 iMonitor」信息窗口
│   ├── NetworkMonitor.swift       # 底层 getifaddrs 网卡流量采样与定宽格式化
│   ├── SystemMonitor.swift        # Mach 内核 CPU/RAM 采样与异步 Top 5 进程采集
│   └── LaunchAtLogin.swift        # 开机自启动管理（SMAppService + LaunchAgent 回退）
├── Resources/
│   └── Info.plist                 # 应用配置（LSUIElement 无 Dock 图标）
├── scripts/
│   ├── generate_icon.swift        # 自动生成 .icns 应用图标
│   └── package_release.sh         # 一键生成 ZIP 与 DMG 发行包
└── build.sh                       # 一键编译与打包 .app 脚本
```
