# TinySnip 极简截图

**简体中文** · [English](README.md)

TinySnip 是一款轻量的 macOS 菜单栏截图工具。框选区域或选中窗口，随手画个箭头、写句说明，按回车就能复制，不用再打开编辑器。只想要弹窗里的几行字时，也能直接识别、复制，再在同一个窗口翻译。macOS 自带截图和实况文本；TinySnip 把框选、标注和提取文字放在同一个流程里，适合截完就要用的时候。

[下载 Mac 版](https://github.com/YangHanqing/tinysnip/releases/latest) · [项目介绍](https://yanghanqing.github.io/tinysnip/)

![TinySnip 截图选区与标注工具栏](docs/img/capture.png)

## 功能一览

- **截图、标注、复制。** 拖动框选区域，或点击高亮的窗口。可以画箭头、形状、手绘线条，也可以加文字；按回车复制图片，还能导出 PNG。
- **识别文字，就地翻译。** 点击文字扫描图标识别并复制；打开识别结果即可编辑或翻译，不用切换 App。系统翻译需要 macOS 15 或更高版本。可选的 AI 翻译需要配置兼容 OpenAI 的接口，主动翻译时才会向该接口发送文字。
- **遮住敏感内容。** 马赛克和毛玻璃用不透明图案替换盖住的像素。遇到敏感文字，建议框住整个字段，分享前检查成品。

![TinySnip 的识别原文和示意译文](docs/img/ocr.zh-CN.png)

## TinySnip 0.2.1

- 在 AI 翻译设置中选择「思考模式 → 尽量关闭」，可让模型减少思考。如果服务不支持这些参数，TinySnip 会自动按默认设置重试。
- 在「设置 → 通用 → 界面语言」选择语言后，退出并重新打开 TinySnip。支持跟随系统、简体中文、繁體中文、英语、日语、韩语、德语、法语和西班牙语；不会改动 OCR 或翻译语种。
- AI 翻译结果会显示本次请求使用的模型及耗时。
- 设置、识别和翻译结果等 TinySnip 普通窗口可以截图，截图浮层和短时提示不会被截进去。

最新版本可在 [Releases](https://github.com/YangHanqing/tinysnip/releases/latest) 下载。

## 下载与安装

支持 **macOS 14 Sonoma 或更高版本**，适用于 Apple 芯片和 Intel Mac。在 [Releases](https://github.com/YangHanqing/tinysnip/releases/latest) 下载已签名并经 Apple 公证的 DMG，打开后把 TinySnip 拖进「应用程序」。

首次截图需要屏幕录制权限。如果系统要求重启，可在「系统设置 → 隐私与安全性 → 屏幕录制」授权，再重新打开 TinySnip。

## 快捷键

| 操作 | 快捷键 |
| --- | --- |
| 截取区域或窗口（可自定义） | `⌃⌘A` |
| 撤销标注 | `⌘Z` |
| 删除选中的标注 | `Delete` |
| 复制图片 | `Return` |
| 取消截图 | `Esc` |

按住 Shift 拖动可画正方形或正圆。编辑标注文字时，先按 Esc 或 ⌘Return 结束文字编辑，再使用截图快捷键。

## 分享截图前

遮盖姓名、验证码或账号时，建议关闭「仅遮盖文字」，框住整个字段并留点余量。OCR 可能漏字，分享前请检查导出成品。

## 隐私与联网

截图、标注、打码和 OCR 都在本机完成。系统翻译可能下载语言包。AI 翻译使用你配置的接口，API Key 保存在钥匙串。可在「设置 → 更新」关闭自动查询 GitHub 新版本。

## 从源码构建

安装 Xcode 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。运行 `xcodegen generate`，打开 `TinySnip.xcodeproj`，运行 **TinySnip** scheme。

## 许可证

[GNU GPL v3](LICENSE)。
