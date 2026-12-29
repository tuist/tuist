---
{
  "title": "使用 macOS 应用运行预览",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "使用 Tuist macOS 菜单栏应用，在设备和模拟器上运行兼容的 Apple 预览。"
}
---
# 使用 macOS 应用运行预览

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/logo.png" style="height: 100px;" />
    <a href="https://tuist.dev/download" style="text-decoration: none;">Download Tuist for macOS</a>
    <img src="/images/guides/features/menu-bar-app.png" style="width: 300px;" />
</div>

对于 Apple 预览，Tuist macOS 菜单栏应用是 CLI 的替代方案，无论构建来自 Xcode、Bazel 还是 Struo。发布工作流的签名和资格要求仍然适用。

## 安装 {#install}

[下载应用](https://tuist.dev/download) 或使用 `brew install --cask tuist/tuist/tuist` 安装.

## 运行构建 {#run-a-build}

在菜单栏应用中选择兼容的设备或模拟器，然后点击 **运行** 在预览页面上。

macOS 应用会先为每个应用请求最新的兼容预览。在旧版服务器上，由于会先选择独立应用再应用平台过滤器，它将回退到分页历史记录，且不会设置可能隐藏可用构建的截断条件。

如需了解访问权限和组织方式，请参阅 <.localized_link href="/guides/features/previews#visibility">可见性与轨道</.localized_link>.
