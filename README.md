# Nexora

| 你的 Mac | 下载 0.5.1 · macOS 13 或更高版本 | 大小 |
| --- | --- | ---: |
| **Apple 芯片（M 系列）** | [**下载 Apple 芯片版 DMG**](https://github.com/sq-t/Nexora/releases/download/v0.5.1/Nexora-0.5.1-arm64.dmg) | 29.7 MB |
| **Intel 处理器** | [**下载 Intel 版 DMG**](https://github.com/sq-t/Nexora/releases/download/v0.5.1/Nexora-0.5.1-x86_64.dmg) | 32.1 MB |

打开左上角的「苹果菜单 → 关于本机」，查看「芯片」或「处理器」，只需下载对应的一份。[查看版本说明与校验值](https://github.com/sq-t/Nexora/releases/tag/v0.5.1)

Nexora 是一款 macOS 网络分流应用。你可以同时使用多套 OpenVPN 配置和代理节点，让公司内网、公共网站和局域网设备分别走指定的连接。界面支持简体中文和英语。

[界面预览](#界面预览) · [安装](#安装) · [遇到安全提示](#遇到安全提示) · [首次使用](#首次使用) · [常见问题](#常见问题) · [卸载](#卸载) · [从源码构建](#从源码构建)

<details>
<summary>English · Quick start</summary>

1. In **About This Mac**, check the chip or processor. Download the Apple silicon (`arm64`) or Intel (`x86_64`) DMG above. Both require macOS 13 or later.
2. The app is ad hoc signed. The installer has no Developer ID Installer signature and has not been notarized by Apple. Verify the source and [SHA-256 digest](https://github.com/sq-t/Nexora/releases/tag/v0.5.1) before installing. If macOS blocks the file, review [Apple’s guidance](https://support.apple.com/en-us/102445). Stop if the file is damaged or macOS detects malware.
3. Quit any previous version, open the DMG and run the PKG. The installer requires administrator approval for the on-demand routing service. Open Nexora from Applications and check **Settings → System routing service**.
4. Choose **Overview → Import VPN Profile**, enter your destinations and save. For a proxy, choose **Proxy Servers → Add Subscription** or **Add Server**, then select a server.
5. Review **Routing Rules**, turn off other system proxies and VPNs, then choose **Overview → Check Configuration → Start Routing**.

</details>

## 界面预览

点击截图可查看大图。以下为 Nexora 0.5.1 的实际界面，VPN 配置、订阅、连接状态、流量和延迟均为演示数据。

| 概览 · 查看当前节点与 VPN 访问目标 | 代理节点 · 查看流量并测试节点延迟 |
| :---: | :---: |
| [![概览中显示已开启智能分流、所选节点和三套 VPN 的访问目标](docs/screenshots/overview.png)](docs/screenshots/overview.png) | [![订阅卡片显示流量和到期日，网格列出各节点的协议与延迟](docs/screenshots/nodes.png)](docs/screenshots/nodes.png) |

| OpenVPN · 为每套配置指定域名和网段 | 分流规则 · 输入网址检查匹配结果 |
| :---: | :---: |
| [![为研发网配置域名与网段，DNS 保持自动获取](docs/screenshots/vpn.png)](docs/screenshots/vpn.png) | [![自定义代理、直连与拒绝规则，测试网址优先匹配研发网的更具体域名](docs/screenshots/routing.png)](docs/screenshots/routing.png) |

## 安装

> [!IMPORTANT]
> 0.5.1 使用本地临时签名，安装包没有 Developer ID Installer 签名，也未经过 Apple 公证。安装器会请求管理员权限，并安装一个按需运行的系统分流服务。请先确认来源可信，再决定是否安装。

1. **检查下载文件。** Apple 芯片版文件名以 `arm64.dmg` 结尾，Intel 版以 `x86_64.dmg` 结尾。建议按下方说明核对 SHA-256。
2. **退出旧版。** 如果已在使用 Nexora，先停止分流，再从菜单栏退出。若「应用程序」中装有 0.4.1 等其他发行版本，请先将旧应用移出该文件夹，保留个人配置。
3. **运行安装器。** 双击下载的 `.dmg`，再双击窗口里唯一的 `.pkg`。按安装器提示完成管理员授权。遇到拦截时，请先[查看提示的处理方法](#遇到安全提示)。
4. **打开 Nexora。** 安装完成后推出磁盘映像，从「应用程序」启动 Nexora。在「设置」中确认「系统分流服务」显示「已安装」。安装过程不会自动接管网络。

<details>
<summary>如何校验下载的 DMG？</summary>

打开「终端」，输入 `shasum -a 256`，留一个空格，将下载的 DMG 拖入终端窗口，再按回车。将输出开头的 64 位字符与对应文件的值逐位核对。

```text
f9901b8cdfcb99424b386de99cc53cbc395e592c3767cf16483e27385fffbafa  Nexora-0.5.1-arm64.dmg
5a1e2e60f37332a376ad9cb5b1bba9fe9e86b8616297b474d4ad783271d16969  Nexora-0.5.1-x86_64.dmg
```

校验值一致说明文件与本次发布的副本相同，不能证明软件安全。若不一致，请停止安装并从本页重新下载。

</details>

## 遇到安全提示

### 提示无法验证开发者，或 Apple 无法检查是否包含恶意软件

**只有在确认下载来源、校验值和文件名，并愿意接受未公证软件的风险时，才考虑以下操作。** 如果不确定，请取消安装。

1. 记下被拦截的文件名，点「完成」或「取消」。安装时通常是 `.pkg`，首次启动时可能是 Nexora.app。
2. 打开 **苹果菜单 → 系统设置 → 隐私与安全性**（部分版本称「隐私与安全」），向下滚动到 **安全性**。
3. 找到刚才被拦截的文件，核对名称，只对这一项点 **仍要打开**（Open Anyway）。部分系统会先显示「打开」。
4. 按系统提示确认身份和打开操作。若打开的是安装器，继续完成安装。

**没看到按钮？** 仅打开 DMG 不一定会触发检查，请确认已双击其中的 PKG。该按钮通常只在尝试打开后约一小时内可用。若已超时，可重新打开目标文件后再查看。受公司或学校管理的 Mac 可能禁止此操作，请联系管理员。

### 其他提示

| 看到的提示 | 建议操作 |
| --- | --- |
| 文件已损坏、映像无法挂载或校验值不符 | 停止使用该副本，从本页重新下载并核对 SHA-256。若仍报错，请停止安装。 |
| 将损坏你的电脑、检测到恶意软件或系统已将文件移到废纸篓 | **立即停止，不要恢复或强行打开。** 保留警告内容，向项目维护者反馈。 |
| 安装器要求管理员授权 | 确认是自己刚启动的 Nexora 安装器。安装系统分流服务需要管理员权限，日常启动和停止分流通常无需再次授权。 |
| 钥匙串请求访问 | 这是读取本机加密配置的请求。若要迁移已有配置，在 Nexora 点「解锁配置」，确认请求来自预期的应用后再授权。 |

无需关闭系统安全检查或移除文件的隔离标记。详见 Apple 的[在 Mac 上安全地打开 App](https://support.apple.com/zh-cn/102445)和[单独允许某个 App 的设置说明](https://support.apple.com/zh-cn/guide/mac-help/mh40617/mac)。

## 首次使用

安装包不包含 VPN 账号、代理订阅或节点。两种连接可以单独使用，也可以同时配置。

### 添加公司 VPN

1. 在「概览」点击「导入 VPN 配置」，或点击侧栏「VPN 配置」旁的 **＋**。支持 `.ovpn`、`.conf` 和 `.tblk`，可一次导入多套配置。
2. 按服务端要求填写用户名和密码。仅使用证书认证时可留空。DNS 默认自动获取。
3. 为每套 VPN 填写「访问目标」，每行一个域名、IP 或 CIDR 网段，也可点击「导入目标」批量添加。点击「保存更改」或按 **⌘S**。

例如，可以把 `team.example` 交给办公网，把 `dev.team.example` 和 `10.20.8.0/24` 交给研发网。此时 `git.dev.team.example` 走研发网，`wiki.team.example` 走办公网。请将示例替换为实际目标。

### 添加代理节点

1. 进入「代理节点」，点击「添加订阅」粘贴服务商提供的 HTTPS 订阅地址，也可以点击「添加节点」，使用单个分享链接或手动填写服务器参数。
2. 展开订阅，点击「测试延迟」批量测速，或点击节点上的波形按钮单独测速。点击节点卡片选中要使用的线路。测速不会自动切换节点。
3. 在「分流规则」中选择默认策略。只想代理指定网站时，选择「直连」，再用「添加规则」或「导入规则」指定需要代理的域名。

| 默认策略 | 未匹配规则的域名如何连接 |
| --- | --- |
| 智能分流 | 配置代理后，中国大陆和局域网直连，其他域名走所选节点。 |
| 全局代理 | 未匹配规则的公网域名都走所选节点。 |
| 直连 | 使用本地网络。 |

VPN 目标优先于自定义规则、在线规则和默认策略。直接访问 IP 时，未匹配 IP 或网段规则的连接仍然直连，包括在全局代理模式下。

### 检查并启动

1. 在「分流规则 → 规则匹配测试」粘贴完整网址、域名或 IP，查看预期出口。回到「概览」点击「检查配置」。这两项检查都在本机完成，无法验证账号或线路是否可用。
2. 关闭其他接管系统网络的 VPN、系统代理或 PAC，点击「启动分流」。先用非敏感地址验证实际连接。VPN 会在首次访问匹配目标时按需连接。
3. 关闭窗口后，分流仍会继续。可从菜单栏重新打开 Nexora、停止分流或退出。需要修改 VPN 或分流规则时，先停止分流。

## 常见问题

### 系统分流服务显示「不可用」或「未安装」怎么办？

「不可用」时点击「打开登录项设置」，在 macOS 的[登录项与扩展](https://support.apple.com/zh-cn/guide/mac-help/mtusr003/mac)中检查 Nexora 的后台运行权限。「未安装」或服务版本不匹配时，请退出应用，重新运行对应 DMG 中的完整 PKG。单独复制 App 无法安装服务。

### 能访问内网 IP，却打不开内网域名？

先把域名本身添加到相应 VPN 的「访问目标」。如果服务端和配置文件都没有提供 DNS，展开「访问目标 → DNS」，填写管理员提供的内网 DNS 地址。如果只有浏览器打不开内网，请检查浏览器是否启用了绕过系统解析的独立 DNS。

### 如何登录后自动连接？

在「设置」中启用「开机自启」和「打开时自动连接」。前者在登录 Mac 后打开应用，后者在配置可用时启动分流。若需要手动解锁配置，解锁后请点击「启动分流」。

### 启用分流后网络异常怎么办？

从菜单栏停止分流，检查是否有其他 VPN、系统代理或 PAC 仍在运行。切换网络后，请重新启动分流并重建已有连接。本版不提供断网保护。反馈问题时请隐去订阅链接、密钥、证书和内网地址。

## 卸载

停止分流，在「设置」中关闭「开机自启」，点击「移除服务…」并按提示授权。随后退出 Nexora，将「应用程序」里的 Nexora 移到废纸篓。仅删除应用会留下系统服务登记。移除服务会保留本机个人配置。

## 从源码构建

需要 macOS、Command Line Tools、Python 3 和 Go 1.26.12。Git 源码树不包含安装包、编译好的内核或个人配置。首次构建需联网下载上游源码、规则数据与 Go 依赖。以下命令按本机芯片架构生成 0.5.1 安装包。

```sh
python3 Tools/Prepare.py --refresh-geo
arch=$(uname -m)
GOPROXY=https://proxy.golang.org,direct bash Core/rebuild.sh "$arch"
bash Bundled/build.sh "$arch"
bash Bundled/test.sh "$arch"
```

`--refresh-geo` 会按 GitHub Release 中的 SHA-256 校验并更新本地规则与 `Vendor/Geo/sha256`。已有对应快照时可省略这个参数。架构可指定为 `arm64` 或 `x86_64`。安装包位于 `dist/0.5.1/`。详见[构建和安装说明](Bundled/README.md)。

0.5.1 构建 31 的两份安装包均通过离线校验，尚未在 macOS 13 或 Intel 实机上完成安装与分流验证。

- [0.5.1 系统分流服务与验证说明](Bundled/README.md) · [内核许可证](Core/LICENSE) · [规则数据来源](Vendor/Geo/README.md)
- [0.5.0 原生网络扩展验证版](Native/README.md) · [0.4.1 本地版与技术说明](docs/0.4.1.md)
