# Nexora 0.5.0 原生网络扩展验证版

面向 macOS 14 及以上的 Apple Silicon Mac。原来的 `Nexora.app` 和 `build.sh` 仍用于本地版。原生构建使用独立目录和编译标记 `NATIVE_NETWORK`，不包含通过 AppleScript 请求管理员权限的代码，也不包含旧版 Network 可执行文件。

## 当前边界

- 本地验证包采用临时签名。它在启动分流前会停止，并使用独立的钥匙串条目和配置目录。正式签名、Apple 公证、系统扩展激活、实际登录自启和整机流量接管仍待验证。
- 原生版的目标是先由用户在系统里批准，再复用已批准的配置。系统可能分别确认扩展、透明代理、DNS 代理、钥匙串和登录项。用户撤销批准或升级扩展后，可能需要再次手动确认。
- 网络扩展随主应用一起分发。流量和 DNS 由同一个系统扩展内的两个 provider 处理。macOS 同一时间只启用一个 DNS 代理。在首次启用前，应用会说明对其他 DNS 代理的影响。纯 IP 分流不申请 DNS 代理。
- 选用 DNS 代理后，该系统设置会保留。停止分流或退出主应用会终止内核、撤销本次会话，系统扩展对普通 DNS 查询继续使用原来的服务器。可在 Nexora 设置中移除网络配置，必要时在系统设置中重新启用原先的 DNS 代理。
- 通过系统 DNS 和虚拟 IP 识别域名，显式 IP 网段直接匹配。应用自带的加密 DNS、旧地址缓存、组播解析等可能绕过按域名分流。匹配 VPN 后，连接由 OpenVPN 出口执行。内部域名的非地址查询（例如 SRV 和 TXT）目前返回空答复，未实现服务发现。
- 扩展启动时确认两个 provider 能共享当前会话。如果目标系统把两个 provider 隔离在不同进程，涉及域名的连接会报错停止。这一点需要在正式签名环境下实测。未添加常驻特权服务或管理员授权兜底。

## 本地验证

从项目根目录运行。依赖 macOS Command Line Tools、Python 3 和 Go 1.26.12。内核使用与本地版相同的源码和补丁，另加 `Core/native.go` 和 `Core/native.patch`。默认使用已有模块缓存，首次构建需要能取得相应的 Go 依赖。

```sh
bash Native/build.sh preview
bash Native/test.sh
python3 Native/Tests/loopback.py
bash test.sh
```

`build/native/preview-path` 记录当前验证包的路径。构建会校验源码、内核、规则快照和嵌套代码签名。测试使用示例证书、模拟节点和本机回环服务。不会注册系统扩展、启用登录项或连接公司 VPN。

## 只发布原生版

DMG 是磁盘映像。临时签名不会获得网络扩展权限。当前 0.5.0 验证包可以打开界面，不能启动系统分流。0.4.1 仍用于本机。发布脚本拒绝上述两个构建。面向 Mac App Store 外的用户时，使用具备权限的开发团队完成 Developer ID 签名和公证。使用者无需加入开发者计划，首次启用时仍需按 macOS 提示批准。

1. 使用已有的授权开发团队，或由发布者本人在 [Apple Developer](https://developer.apple.com/cn/help/account/membership/enrolling-in-the-app/) 注册。个人或组织身份决定签名显示的发布者。
2. 在签名 Mac 上通过「钥匙串访问」的「证书助理」[创建证书签名请求](https://developer.apple.com/help/account/certificates/create-a-certificate-signing-request/)。由账户持有人申请 [Developer ID Application 证书](https://developer.apple.com/cn/help/account/certificates/create-developer-id-certificates/)，把下载的证书导入生成请求的同一把钥匙串。DMG 只需应用签名证书。
3. 在 [Identifiers](https://developer.apple.com/account/resources/identifiers/list) 注册下述两个 ID，并在 [Profiles](https://developer.apple.com/account/resources/profiles/list) 分别生成 Developer ID 描述文件。两个文件都选择同一张应用签名证书。
4. 将两个原始 `.provisionprofile` 文件放进项目根目录的 `Signing/`。这里仅存放两个描述文件，文件名任意。构建会自动匹配钥匙串中的证书、团队和两个 ID。不要发送私钥、专用密码或验证码。

### 权限与手动签名参数

在 Apple Developer 团队中为主应用及其扩展分别创建明确的 App ID，扩展使用主应用 ID 加 `.network`。两个 ID 都需要 Network Extensions 能力，对应 Developer ID 描述文件允许 `app-proxy-provider-systemextension` 和 `dns-proxy-systemextension`。主应用还需 System Extension 安装权限。两个目标使用同一团队的 `TEAMID.主应用ID` App Group。扩展启用沙箱和网络客户端权限。

签名证书与私钥保留在本机钥匙串。仅在手动选择签名材料时同时设置下列五个变量，自动匹配时将它们全部留空并取消导出。

| 变量 | 内容 |
| --- | --- |
| NX_BUNDLE_ID | 团队注册的主应用 Bundle ID |
| NX_TEAM | 10 位 Team ID |
| NX_IDENTITY | 钥匙串中 Developer ID Application 签名身份的 SHA-1 指纹 |
| NX_APP_PROFILE | 主应用 Developer ID 描述文件的本地路径 |
| NX_EXTENSION_PROFILE | 扩展 Developer ID 描述文件的本地路径 |

```sh
python3 Native/bundle.py preflight
bash Native/build.sh release
```

成功后，`build/native/signed-path` 指向签名应用，其旁有待公证的 DMG。脚本检查应用及扩展权限、文件清单和内核签名。构建不会提交公证。

### 提交及检查

首次使用时在这台 Mac 的终端运行 `xcrun notarytool store-credentials Nexora-Notary`，根据提示在本机钥匙串保存公证凭据。使用 Apple 账户时按提示输入 [App 专用密码](https://support.apple.com/zh-cn/102654)。提交前核对签名团队、安装包和版本。以下第一条命令会把 DMG 上传到 Apple，仅在发布者确认后执行。第二条命令查询结果并在通过后装订公证票据，执行签名、映像、Gatekeeper 和应用分发检查。

```sh
python3 Native/distribution.py submit --upload-to-apple
python3 Native/distribution.py finish
```

等待期间保留当前构建和签名材料，仅重复执行 `finish`。若提交中断且 `submission-id` 为空，用 `xcrun notarytool history --keychain-profile Nexora-Notary` 核对记录。只在确认对应提交后将其 UUID 填入该文件。被拒时查看构建目录的 `notary-log.json`。通过后取 `dist/<提交编号>/` 中的 DMG 和 SHA-256 校验文件，再做下方真机验收。

参考 [Apple 打包流程](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) 和 [公证流程](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)。对外发布前另行准备对应版本的 [Mihomo 源码及补丁](../Core/)、[原生内核构建脚本](core.sh)和依赖说明，检查[内核许可证](../Core/LICENSE)和[规则数据的分发条件](../Vendor/Geo/README.md)。勿分享整个工作目录。

## 真机验收

1. 使用测试账户，将通过签名与公证的 Nexora 放入「应用程序」。使用临时测试订阅与测试 VPN。记录系统原有 DNS 代理状态。
2. 首次手动连接，分别测试取消、批准、扩展待批准和重启后启用。检查连接失败时不会显示已连接。
3. 检查多 VPN 同时接入、代理选点和更新、局域网与普通直连。测试浏览器、SSH、数据库、IPv4、IPv6、UDP、DNS、内网查询和网络切换。确认 DNS 代理与流量代理共享会话，内核流量没有进入循环。
4. 开启「开机自启」和「打开时自动连接」，退出重开及重新登录，核对授权次数。关闭系统权限后确认无反复弹窗、无自动覆盖其他 DNS 代理。
5. 测试停止、强制退出、内核崩溃、睡眠恢复、移除网络配置。确认直连可用，原解析服务器可达，本机临时端口和内核均已释放。应用崩溃后还需检查运行时临时目录残留。

参考 [Apple 网络扩展部署要求](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment)、[网络扩展权限](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.networkextension)和 [DNS 代理互斥限制](https://developer.apple.com/documentation/networkextension/nednsproxymanager/isenabled)。
