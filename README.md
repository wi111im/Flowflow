# Flowflow

**在 Mac 桌面上看同步歌词，听歌时不用切回播放器。**

支持网易云音乐、QQ 音乐和 Apple Music。歌词随播放进度逐字或逐词高亮，也可以显示翻译和下一句。关闭「悬停控制」后，鼠标可以直接点击歌词后面的窗口。

**[下载 Flowflow 1.1.319](https://github.com/wi111im/Flowflow/releases/download/v1.1.319/Flowflow-1.1.319-macOS-arm64.zip)** · [更新日志](RELEASE_NOTES.md) · [English](#english)

适用于搭载 Apple 芯片的 Mac，需 macOS 15 或更高版本。

## 快速开始

1. 下载并解压 ZIP，将 `Flowflow.app` 拖入「应用程序」并打开。

   **首次打开时如果 macOS 提示无法验证开发者**，请先确认你是从上方的下载链接获取的 Flowflow。关闭提示后，打开「系统设置」→「隐私与安全性」，向下滚动到「安全性」，在 Flowflow 的提示旁点击「仍要打开」。如果系统要求验证身份，请按提示操作，再点击「打开」。

2. 在支持的播放器里播放一首歌。点击菜单栏的 Flowflow 图标，查看播放进度和歌词。
3. 如果桌面上没有歌词，点击播放面板底部横条，在快捷菜单中选择「打开歌词」。
4. 歌词不匹配时，从同一菜单进入「设置…」，在「歌词」中选择「搜索歌词」并手动匹配。

## 播放器

### 播放控制与歌曲配色

| 同步歌词 | 歌曲信息 |
| :---: | :---: |
| <img src="assets/preview/compact.png" alt="蓝色播放面板显示当前歌词" width="380"> | <img src="assets/preview/track.png" alt="紫色播放面板显示歌名与歌手" width="380"> |
| 当前句随播放进度高亮。用中间的按钮切歌、暂停或继续播放。 | 面板也可以显示歌名和歌手。进度条和频谱随歌曲换色。 |

### 多行歌词与实时频谱

拖动面板底部的横条，可以把播放器从菜单栏移到桌面。滚动调整歌词区高度，当前句始终在顶部，展开后能看到更多后续歌词。

| 极光频谱 | 曲线频谱 |
| :---: | :---: |
| <img src="assets/preview/aurora.png" alt="多行日文歌词和橙色极光频谱" width="390"> | <img src="assets/preview/curve.png" alt="多行英文歌词和蓝色曲线频谱" width="390"> |
| 多层波形随音乐起伏。 | 用一条发光曲线显示频谱变化。 |

## 桌面歌词

收起播放面板后，歌词仍可悬浮在桌面上。开启「显示后续歌词」后，当前句下方会显示下一句。关闭「悬停控制」即可点击歌词后面的窗口。

| 中文逐字高亮 | 日文歌词高亮 |
| :---: | :---: |
| <img src="assets/preview/lyrics-zh.png" alt="浅色桌面上的中文歌词，已唱部分高亮" width="370"> | <img src="assets/preview/lyrics-ja.png" alt="浅色桌面上的日文歌词，当前词高亮" width="370"> |

| 深色桌面上的中文歌词 | 深色桌面上的葡萄牙语歌词 |
| :---: | :---: |
| <img src="assets/preview/lyrics-zh-dark.png" alt="深色背景上的黄色中文歌词和下一句" width="370"> | <img src="assets/preview/lyrics-pt.png" alt="深色背景上的红色葡萄牙语歌词和下一句" width="370"> |

## 设置

### 歌词

<img src="assets/preview/settings-lyrics.png" alt="歌词设置页，包含歌词搜索、翻译、后续歌词、字体和辉光调节" width="520">

可以手动搜索歌词，分别设置是否显示翻译和下一句。歌曲只有逐行时间戳时，可以开启逐词高亮估算。字体、字号、字重、对齐方式和透明度都能调整，还可以让文字轻微漂浮、随鼓点闪动，或单独调节辉光的强度和范围。

歌词快了或慢了，用播放面板的「−」和「+」微调时间。Flowflow 会按歌曲保存偏移，部分歌曲已有[预设偏移](Resources/DefaultSongOffsets.plist)。

### 窗口与界面

| 深色模式 | 浅色模式 |
| :---: | :---: |
| <img src="assets/preview/settings-dark.png" alt="深色窗口与界面设置页，显示九宫格定位和触觉反馈选项" width="390"> | <img src="assets/preview/settings-light.png" alt="浅色窗口与界面设置页，显示位置微调和频谱开关" width="390"> |

从九宫格选择歌词位置，再用箭头按钮微调。可以固定悬浮窗口的位置，分别开启或关闭悬停控制和窗口切换震动反馈。界面可以跟随系统，也可以固定为深色或浅色。

### 频谱与性能

在「频谱」中切换极光和曲线样式，或关闭底部频谱。开启「省资源模式」后，歌词仍会同步高亮。

## English

**Flowflow brings synced lyrics to your Mac desktop.** Follow songs from Apple Music, NetEase Cloud Music, or QQ Music with word-by-word highlighting, translations, and a preview of the next line. Turn off hover controls to click through the lyrics to the window behind them.

[Download Flowflow 1.1.319](https://github.com/wi111im/Flowflow/releases/download/v1.1.319/Flowflow-1.1.319-macOS-arm64.zip) for Apple silicon Macs running macOS 15 or later. Unzip the archive, move Flowflow to Applications, and open it. Play a song, then click the Flowflow menu bar icon. Use the bar at the bottom of the player to show or hide desktop lyrics.

Flowflow is an independent project and is not affiliated with the supported music services.

## 运行与构建

Flowflow 是独立项目，与上述播放器及其运营方没有隶属或授权关系。播放信息来自已安装并运行的受支持播放器；在线歌词是否可用取决于歌曲和服务状态。

从源码构建需要 Xcode 命令行工具和 Python 3：

```sh
python3 build.py
```

脚本构建 `Flowflow.app`、使用原有本地签名证书签名并运行项目自测。本地签名不是 Apple Developer ID 签名；向其他 Mac 分发时，系统可能要求额外的安全验证。

## 请我喝杯咖啡

如果 Flowflow 对你有帮助，欢迎自愿请我喝杯咖啡。感谢你的支持！

<img src="assets/coffee.jpeg" alt="wi111im 的赞赏码" width="280">

## 许可与来源

Flowflow 官方版本免费提供。GPLv3 允许他人对符合许可的复制、修改或分发行为收费；本声明不限制这些权利。第三方分发者不得虚假声称其版本由 Flowflow 官方发布、获得官方背书，或与项目维护者存在实际不存在的关联。

Flowflow 包含基于 [MeloX](https://github.com/youshen2/MeloX) 修改的代码，主体代码按 [GNU General Public License version 3](LICENSE) 发布。复制、修改或分发本项目时，请遵守该许可证关于提供对应源代码、保留版权声明和按相同许可证分发等条件；具体条款以 `LICENSE` 为准。

第三方代码、资源和模型继续适用各自的许可证，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。上游 MeloX 对 PV Tool 和 BeatNet 分别有独立许可说明；此前对 Flowflow 1.0.113 macOS 构建的检查未发现 PV Tool 模板或 BeatNet 模型文件。本项目的部分继承的本地化文字仍提及它们；这不表示它们的许可证覆盖本项目的其他部分。

源代码包含重建本版本所需的构建脚本、程序代码和随应用发布的资源；音乐、封面和在线歌词仍属于各自权利人，不因本项目的代码许可而改变权利归属。

## 免责声明

本项目出于学习与研究目的开发。Flowflow 不对 GPLv3 覆盖的主体代码附加额外限制；第三方代码、资源和模型仍按各自许可证使用。使用者应自行遵守所在地法律法规、所使用音乐服务的条款以及音乐内容的版权要求。

项目按许可证所述不提供担保；因使用本项目产生的风险由使用者自行承担。

下载后请于 24 小时内删除。此条仅为建议，不作为使用、复制、修改或分发的条件，也不限制 GPLv3 或其他适用许可证赋予的权利。
