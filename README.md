# CMCLauncher for iOS

在 iPhone / iPad 上运行 Minecraft Java 版。

## 项目介绍

Minecraft Java 版依赖桌面 JVM 与 OpenGL，iOS 两样都不提供：没有可用的图形桌面栈，也不允许普通应用创建可执行内存页。CMCLauncher 的做法是把完整的 OpenJDK 运行时带进应用，用 Caciocavallo 提供 AWT 的无窗口后端，用 gl4es / ANGLE 把 OpenGL 转成 Metal，并在启动阶段取得 JIT 权限，让 HotSpot 正常工作。

启动器界面为本项目自行实现，不沿用上游 UI。

## 功能

- 微软账号登录（设备码授权）与离线账号
- 版本安装：正式版、快照、历史版本
- 多账号切换，Microsoft 令牌存入 Keychain
- 三种渲染后端：gl4es、ANGLE(tinygl4angle)、OSMesa(Zink/Vulkan)
- 自定义虚拟按键布局，支持手柄与陀螺仪
- 支持 1.7.10 起的正式版（受随包 Java 版本限制，见下）

## 系统要求

- iOS / iPadOS 14.0 或更高
- arm64 设备
- 建议 4GB 以上内存
- Java 运行时随应用分发，无需另行安装

## JIT 与安装方式

HotSpot 解释执行 Minecraft 会严重卡顿，必须有 JIT。iOS 只在两种情况下允许应用创建可执行内存：

1. 应用具备 `get-task-allow` 权限并被调试器 attach 过
2. 设备越狱，或通过 TrollStore 安装（可注入任意 entitlement）

应用启动时会自行尝试启用：若自身尚未带 `CS_DEBUGGED`，且拥有 no-sandbox entitlement，则 spawn 子进程、attach 后立即 detach，父子进程都会带上 `CS_DEBUGGED`，JIT 随即可用。

| 方式 | entitlements 文件 | 说明 |
|---|---|---|
| 越狱 / TrollStore | `entitlements.trollstore.xml` | no-sandbox，JIT 自启用 |
| 自签侧载 | `entitlements.sideload.xml` | get-task-allow，需调试器 |
| 付费开发者账号 | `entitlements.codesign.xml` | 同上，描述文件有效期一年 |

## 安装

1. 下载 Release 中的 `CMCLauncher.ipa`
2. 用 TrollStore 打开，或自签后侧载
3. 首次启动需要解压 Java 运行时与资源，耗时数分钟

## 微软账号登录

登录使用设备码授权，不需要在应用注册里配置回调地址：

1. 打开 Accounts，点右上角 `+`，选 Microsoft account
2. 应用向 Microsoft 申请设备码，并把代码复制到剪贴板
3. 点弹窗里的按钮打开验证页面，粘贴代码并授权
4. 回到应用，等待验证链完成：Xbox Live → XSTS → Minecraft 档案

授权成功后令牌保存在 Keychain（`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`），账号信息写入 `accounts/<用户名>.json`。拥有 Java 版档案的账号可以正常启动；没有档案的账号会以 Demo 模式登录。

安装游戏版本需要已验证的 Microsoft 账号，离线账号可以启动已安装的版本，但不能发起下载。

## 构建

原生层用 CMake 交叉编译，不需要 macOS。只需要 iOS SDK、clang 与 ld64.lld：

```sh
cmake -B Natives/build -G Ninja \
  -DCMAKE_SYSTEM_NAME=Darwin \
  -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
  -DCMAKE_OSX_SYSROOT=/path/to/iPhoneOS16.5.sdk \
  -DCMAKE_C_COMPILER=clang \
  -DCMAKE_OBJC_COMPILER=clang \
  -DCMAKE_C_COMPILER_TARGET=arm64-apple-ios14.0 \
  -DCMAKE_OBJC_COMPILER_TARGET=arm64-apple-ios14.0 \
  -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld \
  -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld \
  Natives

ninja -C Natives/build
```

Java 层：

```sh
make -C JavaApp BOOTJDK=/path/to/jdk/bin
```

组装与签名：

```sh
sh scripts/assemble.sh /path/to/runtime-payload
sh scripts/sign.sh
cd artifacts && zip -qry ../CMCLauncher.ipa Payload
```

`scripts/assemble.sh` 需要一份包含 `java_runtimes/`、`libs_caciocavallo/`、`libs_caciocavallo17/` 的运行时目录；`scripts/sign.sh` 需要 `ldid`。

iOS SDK 可从 theos/sdks 获取。

## 项目结构

```
Natives/                原生层
  main.m                入口，JIT 启用与目录初始化
  JavaLauncher.m        JVM 启动（JLI_Launch）
  PLCore.m              版本列表与路径管理
  MinecraftResourceDownloadTask.m  版本下载、校验与安装
  authenticator/        账号：BaseAuthenticator、MicrosoftAuthenticator、CMCMicrosoftOAuth
  SurfaceViewController 游戏视图与游戏循环
  ctxbridges/           OpenGL 上下文桥
  input/                手柄、陀螺仪、键盘输入
  customcontrols/       虚拟按键
  installer/            Fabric / Forge / 整合包安装
  ui/                   启动器界面（PLTheme 及五个页面）
  resources/Frameworks  预编译原生库
JavaApp/                Java 层
scripts/                组装、签名、图标生成、模拟器测试辅助
```

## 常见问题

**启动后黑屏**：多数是渲染后端不兼容。到设置里依次尝试 gl4es、ANGLE、Zink。

**提示版本不兼容 / 类文件版本过高**：随包运行时为 Java 8 与 Java 17，需要 Java 21 的版本（1.20.5 及之后）暂不受支持。

**登录后仍提示需要账号**：安装游戏需要已验证的 Microsoft 账号；仅离线账号不能发起下载。

**安装卡在准备阶段**：版本清单未加载完成时选择版本会取不到版本号。回到列表等清单加载完成，或重新打开安装页。

**内存不足**：iOS 对单应用有内存上限。降低设置里的分配内存。

## 致谢

本项目的原生层、Java 层与运行时打包基于 PojavLauncher_iOS，其余组件来自 OpenJDK、Caciocavallo、LWJGL、gl4es、ANGLE、MoltenVK、UnzipKit、AFNetworking、fishhook 与 LZMA SDK。

## 许可证

AGPLv3，见 LICENSE；上游归属与第三方组件说明见 NOTICE。
