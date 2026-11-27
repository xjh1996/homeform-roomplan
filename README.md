# Homeform 房间扫描

Homeform 是一个基于 SwiftUI 与 Apple RoomPlan 的原生 iOS 空间扫描应用，目标设备为配备 LiDAR 的 iPhone / iPad（如 iPhone 16 Pro）。

## 功能

- RoomPlan 实时房间捕捉与中文扫描引导提示
- 完成扫描后展示识别到的墙、门、窗、物体数量与自适应 2D 平面结构示意
- 本地保存房间项目元数据与 `.usdz` 3D 模型
- 在扫描结果页及「空间模型」列表中通过 Quick Look 预览 3D 模型
- 通过系统分享面板（`ShareLink`）导出和发送 USDZ 文件

**导出格式：USDZ。** RoomPlan 可直接导出 USD/USDZ 房间模型；当前 App 使用 `.parametric` 导出选项保存为 `.usdz` 文件，供 iOS Quick Look 与系统分享使用。OBJ、GLB、PLY 等格式尚未实现，需要额外做格式转换。

扫描结果页的结构示意图是基于识别墙体中心、朝向和长度在 XZ 平面绘制的自适应 2D 预览；可旋转的真实 3D 模型通过已导出的 USDZ 文件在 Quick Look 中查看。

## 在 Mac 上打开和运行

1. 将仓库克隆或复制到安装有 Xcode 的 Mac。
2. 双击 `Homeform.xcodeproj`。
3. 在 Xcode 中选择 `Homeform` Scheme，设置自己的 Apple 开发者签名 Team 和 Bundle Identifier。
4. 将支持 LiDAR 的 iPhone / iPad 连接 Mac，选择真机设备并运行。
5. 首次启动时允许相机权限。

本项目最低部署版本为 iOS 17.0。RoomPlan 必须在配备 LiDAR 的真机设备上验证；iOS 模拟器不具备 LiDAR 扫描能力。Windows 环境下无法使用 Xcode 进行编译、签名或真机调试。

## 目录结构

```text
Homeform.xcodeproj/
Homeform/
  App/                 SwiftUI 应用入口、标签导航与设计系统
  Assets.xcassets/     应用资源与 AppIcon 占位配置
  Domain/              房间数据模型与本地 JSON 存储
  Features/Scanner/    RoomPlan 扫描会话、视图包装与扫描流程
  Features/Model/      2D 房间平面结构预览
  Features/Projects/   概览仪表盘与已保存空间模型列表
```
