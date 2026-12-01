# 构建与安装

## GitHub Actions

仓库：<https://github.com/ccb6d/DashCast.Ford>（上游：<https://github.com/shaoqilan/DashCast.Haojue>）

向 `main` 推送代码会运行 **Unsigned iOS IPA**。也可在 Actions 中选择该工作流，点击 **Run workflow**。

| 参数 | 默认行为 |
| --- | --- |
| `version` | 留空使用源码版本；填写时使用 `1.0.0` 这样的三段数字 |
| `build_number` | 留空使用源码构建号；填写时必须是正整数 |

参数仅修改本次运行的工作区，主应用与实时活动扩展使用同一版本，生成的 Xcode 项目随之更新；不会提交回仓库。

构建使用 `macos-15-intel`、Xcode 16.4、Release 和 arm64 真机目标。构建及测试无第三方包下载依赖；所需 Swift 源码已包含在仓库。MFi 证书三件套已随 `App/Identity/` 内置于仓库，工作流令牌只读取仓库，无需额外配置签名、证书、私钥或个人 Wi-Fi secrets。请注意内置私钥会随公开仓库分发，任何人都可提取。

工作流包含项目与公开文件检查、协议测试、音频/视频测试和未签名 IPA 构建。模拟器截图为辅助检查，失败不会替代真机验证。

成功后的产物名称为 `DashCast.Haojue-unsigned-<提交号>`，包含：

- `DashCast-Haojue.ipa`
- `DashCast-Haojue.ipa.sha256`

同时保留构建诊断和模拟器预览产物七天。下载后请按 `.sha256` 文件校验。IPA 文件名固定为 `DashCast-Haojue.ipa`，校验文件名固定为 `DashCast-Haojue.ipa.sha256`。

## 个人签名与认证文件

IPA 未签名，安装前需要自行签名；应同时处理 `TDSCarKitActivity.appex` 实时活动扩展。应用使用非公开系统接口，当前用途是个人签名实验，不以 App Store 审核为目标。

应用支持三种 CarPlay MFi 认证方式（默认已内置，无需配置）：

1. **安装包内置（默认）**：`App/Identity/` 中已内置整套 `certificate.p7b`、`leaf.cer`、`private.x963`，注册为 bundle 资源，安装后即可开启 CarPlay。日志显示「证书来源：安装包内置」即表示生效。
2. **远程 MFi 服务（兼容 `shilapi/xcertplay` Remote MFI 协议）**：在「设置 → CarPlay 认证（MFi）」中选择「远程 MFi 服务」，填写 `http://` 或 `https://` 服务地址及可选 Bearer Token（密钥存于系统钥匙串），支持 `GET /mfi/certificate`、`POST /mfi/sign`、`POST /mfi/reset` 及 MFI / BAA 证书，并可在设置页直接测试连通性。
3. **本地文件覆盖（`Identity` 目录）**：加载优先级为「文档目录 → 安装包内置」。将自备的三份文件放入文件 App 中「我的 iPhone → ford carplay → `Identity`」（与 `Logs` 同级）即可覆盖内置证书，用于 A/B 验证或换证：

```text
Identity/
  certificate.p7b
  leaf.cer
  private.x963
```

放好文件后返回应用，会重新读取此前未能加载的身份；成功后在本次进程内保留。缺失、损坏或不匹配时不能启动 CarPlay，原因写入 `Logs`。更换已加载的身份后重新启动应用。卸载应用会删除其文档，请自行保留备份。

## 本地开发

在有 Xcode 16.4 的 macOS 环境中，可运行：

```sh
python3 Tools/configure_ci_build.py
bash Tools/test.sh
bash Tools/test_audio.sh
bash Tools/test_easyconn.sh
bash Tools/build_unsigned_ipa.sh
```

本地源码校验可使用 `python3 Tools/validate_public_source.py`。
