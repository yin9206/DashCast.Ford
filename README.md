# DashCast.Ford · CarPlay 无线亿连投屏

面向支持无线 Wi-Fi 亿连（EasyConn / CarbitLink）的车机与仪表的 iPhone CarPlay 投屏项目，重点适配 **2022 改款 – 2025 款福特蒙迪欧 27 英寸横屏（4032×756）**。应用在 iPhone 本机建立 CarPlay 会话并实时显示本机画面，经 VideoToolbox 转码后通过亿连 Wi-Fi 通道输出至车机屏幕，同时支持车机触控回传。

本项目基于 [shaoqilan/DashCast.Haojue](https://github.com/shaoqilan/DashCast.Haojue) 二次开发，原始上游为 [thomasdye12/tds-car-kit](https://github.com/thomasdye12/tds-car-kit)，继续采用 **GPL-3.0-or-later** 许可。详细来源与第三方许可见 [NOTICE](NOTICE)、[LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)。

> 社区实验项目，非 Apple、福特（Ford）、豪爵或亿连（Carbit）官方产品。实际效果以具体车机、手机和 iOS 版本测试为准。

## 主要适配内容

面向 **2022 改款 – 2025 款福特蒙迪欧 27 英寸横屏（4032×756 / 推荐半屏 2016×756）** 及其他无线亿连车机，并保持对原有 `800×384` 豪爵仪表的兼容：

- **动态分辨率与亿连协商**：支持最大 `4096×4096` 的视频尺寸协商，按车机 `0x0010` 请求的宽高、帧率与码率动态适配输出；占位画面尺寸不一致时自动按协商分辨率重编码。
- **蒙迪欧半屏预设与自动匹配**：设置页支持选择 CarPlay 分辨率，默认 **自动匹配车机（默认 2016×756 蒙迪欧半屏）**，另内置 `2016×756`、`1920×720`、`1600×720`、`1280×720`、`1024×600`、`800×480`、`800×384` 预设；首次连接车机后自动记录协商尺寸，后续直接点对点渲染。
- **高分辨率 H.264 转码**：VideoToolbox 编码升级为 `H.264 Baseline AutoLevel`，按像素规模动态调整目标码率（`800×384` 为 4 Mbps，`2016×756` 为 8 Mbps，更大宽屏最高 10 Mbps）。
- **宽屏显示比例适配**：大屏 CarPlay 按约 155 PPI 动态计算物理宽高，在 27 英寸半屏下呈现更舒适的 2x 布局比例；小屏仪表保持原 180 mm 基准。
- **车机触控回传**：解析亿连 `0x40010` 单指触控事件，按等比缩放区域反向映射至 CarPlay HID 坐标，并在设置中提供开关（默认开启）。
- **本机画面预览与连接引导**：首页直接展示本机 CarPlay 画面预览、实时握手状态与错误提示、4 步可视化连接引导，以及点击预览区/按钮进入横屏全屏操控。
- **MFi 证书内置，开箱即用**：`App/Identity/` 内置整套 `certificate.p7b`、`leaf.cer`、`private.x963`，安装后无需手动摆放文件即可开启 CarPlay。加载优先级为「文档目录 Identity（可覆盖做 A/B 验证）→ 安装包内置」；认证来源与自检结果会写入运行日志。
- **兼容 xcertplay Remote MFI 远程认证**：支持在「设置 → CarPlay 认证（MFi）」中切换**远程 MFi 服务**（兼容 `shilapi/xcertplay` 的 `GET /mfi/certificate`、`POST /mfi/sign`、`POST /mfi/reset`、可选 Bearer Token、MFI v2/v3 与 BAA 证书，内置连通性测试）或**本地文件**模式。
- **连接成功率与稳定性优化（依据实测日志）**：
  - 回连地址优先选择与车机同 `/24` 网段的本机 IP，修复曾出现的「请求 `192.168.15.122`、实际应为 `192.168.43.81`」错选个人热点接口问题；候选地址与选择理由均记入日志。
  - 取消密集的 `0x4301` 三次重试，改为首次 + 一次 6 秒稀疏重试。实测发现 iOS 首次不回连时密集重试全部无效且会使会话退化。
  - 控制连接建立后 6 秒无首帧主动请求关键帧；已有画面停滞超过 20 秒自动重建解码器并重新同步，避免永久黑屏。
  - 分层失败诊断：区分「iOS 回连失败 / iAP2 认证失败 / 亿连通道失败」，并针对停滞会话给出「关闭 App → 锁屏 1–2 分钟 → 开关 Wi-Fi」的具体操作建议。
- **增强日志与诊断**：记录 `0x4301` 的回连地址、端口、SSID、信道（不记录密码明文）、控制连接耗时、首帧耗时；「设置 → 日志与诊断」可一键**导出诊断摘要**（环境＋配置＋最近链路事件）或**导出完整日志**，完整日志也可在文件 App `Logs` 查看。

## 其他功能

- 独立控制“连接车机”与“开启 CarPlay”，支持占位画面与横屏全屏操作。
- 支持扫码与手动配置 Wi-Fi；IP 留空时自动通过 `_EasyConn._tcp` mDNS 与系统 Wi-Fi 网关发现车机。
- 声音保留在 iPhone 当前输出设备（建议手机通过蓝牙连接车机播放音频）。
- 支持左右舵、方角画面、可配置 CarPlay 控制端口、仪表天气（Open-Meteo）、快捷指令自动化、可选后台保活实验，以及文件 App `Logs` 日志记录。

## 连接步骤

1. **安装应用**：从 GitHub Actions 下载未签名 IPA 并自签安装（建议保留 `TDSCarKitActivity.appex` 扩展）。
2. **配置 MFi 认证（三选一，默认已内置）**：
   - **安装包内置（默认）**：无需任何操作，安装后即可开启 CarPlay。日志显示「证书来源：安装包内置」即表示生效。
   - **远程 MFi 服务（xcertplay API）**：在「设置 → CarPlay 认证（MFi）」选择「远程 MFi 服务」，填写服务地址和可选 Bearer Token，点击「测试远程认证连接」确认通过。
   - **本地文件覆盖**：将自备的 `certificate.p7b`、`leaf.cer`、`private.x963` 放入 iPhone「文件 App → 我的 iPhone → ford carplay → `Identity`」目录即可覆盖内置证书（用于 A/B 验证或换证）。
3. **连接车机网络与蓝牙**：在蒙迪欧车机以分屏/半屏模式打开无线亿连；iPhone 连接车机 Wi-Fi 并授予本地网络权限，蓝牙连接车机以输出音频。
4. **连接车机并开启 CarPlay**：在 App 扫码或设置中保存 Wi-Fi 名称与密码（IP 可留空自动发现），点击「连接车机」后车机将显示占位画面；点击「开启CarPlay」即可在本机预览并同步投屏到车机（暂未放入认证文件时，也可先完成车机连接以验证亿连通道与分辨率）。

更多构建与安装细节见 [构建与安装](docs/BUILDING.md)。

## GitHub Actions 构建

推送至 `main` 或手动触发 **Unsigned iOS IPA** 即可运行测试并构建 arm64 Release 未签名 IPA：

[打开 Actions](https://github.com/ccb6d/DashCast.Ford/actions/workflows/unsigned-ios.yml)

## 目录结构

| 目录 | 说明 |
| --- | --- |
| `App` | iOS 界面、本机 CarPlay、亿连动态协商与触控回传 |
| `Sources` | 协议、加密、视频配置与媒体核心模块 |
| `Activity`、`Shared` | 实时活动扩展及共享模型 |
| `Tests`、`Tools` | 协议单测、视频/触控冒烟测试与构建脚本 |
| `ThirdParty` | 第三方许可声明 |

## 许可证与上游归属

- 上游项目：[shaoqilan/DashCast.Haojue](https://github.com/shaoqilan/DashCast.Haojue)、[thomasdye12/tds-car-kit](https://github.com/thomasdye12/tds-car-kit)（**GPL-3.0-or-later**）
- AirPlay / MFi 协议实现参考或改编自 PlayPort、DiPlay / xcertplay
- 内置 BigInt 采用 MIT 许可；天气数据来源 Open-Meteo（CC BY 4.0）
- 完整版权与许可文本见 [LICENSE](LICENSE)、[NOTICE](NOTICE) 与 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)

> Forked build repository for unsigned iOS IPA CI.
