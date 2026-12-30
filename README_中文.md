# Realme GT7 Overclock · 一二布布版

作者：DaddyFox
版本：2.8.000

本工程包含 Android APK 控制端源码及配套 KernelSU 模块目录。

## APK 与模块
- APK applicationId：`com.gt7.overclock`
- 模块 ID：`realme_gt7_overclock_yierbubu`
- 模块名称：真我GT7超频（一二布布版）
- APK 只通过受限 RootBridge 调用模块 `control.sh`，不替代内核模块。

## 安全兼容策略
本版本移除固件显示 ID 和 OTA 编号的固定字符串限制，但保留 RMX6688、AE031 面板、精确内核版本、三个已验证显示驱动 Build ID 以及原始驱动 SHA-256 检查。未知内核或显示驱动组合会被阻止自动加载。

由于没有 `gt7_trial.ko` 的驱动源代码，不能承诺适配 ABI 已变化的内核，也不能宣称兼容所有 OTA。只有在内核及显示驱动接口保持已验证状态时，固件/OTA 字符串变化才有机会直接兼容。

## 迁移顺序
1. 在 KernelSU 中停用旧模块，不要先卸载，然后重启。
2. 重启后安装 `module/` 内的模块 ZIP。
3. 安装脚本会尝试迁移旧模块配置。
4. 新模块通过安全检查后，再安装新 APK。
5. 新 APK 包名与旧 APK 不同，可以先并存测试。

不要同时启用旧模块和新模块，以免两个版本争用同一个内核驱动。

## APK 构建
工程使用 JDK 17、Gradle 8.9、Android SDK Platform 35。
在 GitHub Actions 中运行 `Build Realme GT7 DaddyFox` 工作流，会生成 APK 与模块 ZIP 两个 Artifact。

## 功能
保留 60/90/120/144/165Hz 切换、120Hz 开机目标、状态诊断、LTPO/ADFR 可选管理和一二布布 WebUI。
