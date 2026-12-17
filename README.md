# ClairRoute

一个原生的 macOS 代理客户端，内核使用官方 [mihomo](https://github.com/MetaCubeX/mihomo)。

ClairRoute 用 Swift 6 和 SwiftUI 编写，界面简洁，默认只让你指定的 App 走代理，其余流量保持直连。它把“出问题时能把网络恢复原样”当作第一优先级：不管是界面被强制退出、电脑睡眠唤醒，还是切换 Wi-Fi，后台服务都会把它改过的 DNS 和代理设置还原回去。

没有遥测，没有广告，不推荐机场，也不调用任何在线订阅转换服务。

> [!NOTE]
> 目前只支持 **Apple Silicon + macOS 26 或更新版本**。

## 功能一览

- **两种接管方式，分别开关**：增强模式（TUN）在网络层接管所有 TCP / UDP；系统代理只影响遵循 macOS 代理设置的应用。
- **三种出站模式**：规则、全局、直连。
- **节点与订阅**：支持 Shadowsocks（含 SS2022）、VMess、VLESS（含 Reality 和 `xtls-rprx-vision`），传输支持 TCP / WebSocket / gRPC。可以手动填写、粘贴分享链接、导入 Clash / mihomo YAML，或者添加 HTTPS 订阅并定时刷新，还能看到流量用量和到期时间。
- **按 App 分流**：直接从正在运行的 App 里选，或选择一个 `.app`，也支持进程名、域名、域名后缀、关键词和 GEOSITE 分类。规则可拖动排序。
- **连接面板**：实时查看每条连接来自哪个进程、访问了哪里、命中了哪条规则、走了哪个节点，右键就能为它加规则。
- **安全的高级设置**：可以改 DNS、IPv6、TUN 协议栈和 MTU 等，但无法改动监听端口、控制接口或文件路径。
- **自动恢复网络**：界面退出或崩溃、心跳超时、睡眠唤醒、网络切换时都会检查并在必要时恢复原有设置。首次使用还可以做 120 秒限时验收，到期自动回滚。

## 安装 / 更新

在终端运行（安装和更新都是这一行）：

```bash
curl -fsSL https://raw.githubusercontent.com/yufei-zhou/ClairRoute/main/install.sh | bash
```

它会下载最新的发布版，校验签名，然后请求一次电脑登录密码，把 App 装到 `/Applications` 并注册两个后台服务。已经是最新版时什么也不做；正在运行的旧版会先恢复网络再退出。不需要 Xcode，也不需要 Apple 开发者账号。

安装不会开启代理。首次打开应用默认手动连接；后续启动遵循你在“打开应用后”中保存的选择。

### 从源码安装

需要完整安装的 Xcode（macOS 26 SDK）：

```bash
git clone https://github.com/yufei-zhou/ClairRoute.git
cd ClairRoute
bash 'Scripts/Install ClairRoute.command'
```

源码安装会在你的登录钥匙串里创建一个仅用于本机代码签名的证书，用它编译并签名 App、Helper 和 RecoveryGuard，然后请求管理员密码完成安装。分步说明见 [从源码构建](#从源码构建)。

### 发布新版本（维护者）

在持有发布证书的 Mac 上，main 与 origin/main 一致且没有未提交改动时运行：

```bash
Scripts/release.sh 0.2.0 "更新说明"
```

它会跑离线测试、用发布证书编译签名、打包、打 tag 并创建 GitHub Release；不会向 main 提交或推送。

## 快速上手

1. **打开 App**：用 Spotlight 搜索 “ClairRoute”。在“概览 → 启动 → 打开应用后”选择“手动连接”（默认）或“自动连接”，从下次完整启动生效。“登录时启动 ClairRoute”单独决定是否随登录打开应用。它不在 Dock 显示图标，运行时会在菜单栏显示一个：细圆环表示代理未开启，粗圆环加圆点表示运行中，带感叹号表示需要处理。点开可以开关代理、切换出站模式和节点、刷新订阅。关闭窗口后仍在后台运行，已有代理会话继续，从菜单栏或 Spotlight 都能回到窗口。按 Cmd+Q 会恢复网络并彻底退出。
2. **添加节点**：在“节点与订阅”里手动添加、导入分享链接或 YAML，或者添加订阅后点“刷新”。
3. **选择节点**：在节点列表里点“使用”。也可以打开“自动选择节点”：内核运行时定期测试当前节点所在订阅中排在最前面的 5 个节点（数量和间隔可调），优先使用低延迟的可用节点，保留 50 ms 容差以减少频繁切换。后面的节点不参与，是否为低倍率节点取决于订阅顺序；本功能不识别流量倍率。手动点任意节点的“使用”会切回手动选择。自动选节点不会启动已关闭的代理。
4. **先做一次限时验收（推荐）**：在“概览”点“开始 120 秒 TUN 验收”，确认网络正常；120 秒后会自动还原。
5. **正式开启**：在“概览”打开“增强模式（TUN）”，出站模式选“规则”。

自动连接使用上次成功的普通会话的 TUN / 系统代理开关组合；尚无记录时使用 TUN。退出、停止、限时验收和失败的连接都不会覆盖该记录。选择“自动连接”不会立即接管网络；下次启动等待网络、已验签的 Helper 和恢复状态就绪，最多等待约一分钟，然后只尝试连接一次。失败后显示错误，等待手动处理。重新打开已有窗口、刷新订阅或切换网络不会启动新的代理会话。

### 默认走代理的只有 ChatGPT、Netflix 和 HBO

全新安装时有三条规则：

```yaml
rules:
  - 'PROCESS-PATH-REGEX,^/Applications/ChatGPT\.app/,PROXY'
  - 'GEOSITE,netflix,PROXY'
  - 'GEOSITE,hbo,PROXY'
  - 'MATCH,DIRECT'
```

也就是说，`/Applications/ChatGPT.app` 里的进程和 Netflix、HBO 的域名走代理，其他所有流量都直连。旧版本升级时会补上 Netflix 和 HBO 两条规则一次（已有同名 GEOSITE 规则时不会重复添加）；之后删掉也不会再加回来。想让更多 App 或网站走代理，到“规则”页添加，或者把“其余流量”改成 `PROXY`。

修改节点、规则或高级设置后，点右上角的“应用配置”才会作用到正在运行的会话；订阅自动刷新只会更新节点列表，不会悄悄改变正在运行的代理。

有些机场会定期更换节点 IP。刷新订阅后，如果正在使用的订阅里节点的地址、端口或顺序有变化，ClairRoute 会自动应用一次配置，让内核换上新地址。开着自动选择时，如果所有候选节点在内核的上一次测速里都连不上，会自动刷新一次这个订阅（10 分钟内最多一次）。

运行中点击节点“使用”或修改自动选择设置，会立即应用当前保存的完整配置，包括尚未应用的规则和高级设置。应用失败会恢复原节点选择；如果原设置无法写回文件，会请求关闭代理并显示错误。停止状态下这些操作仅保存设置。

当前选中节点所属订阅的代理组会跟随所选节点（或自动选择结果）；其他订阅保持各自的节点组。切换到另一个订阅时会重新生成这些关联。

停用订阅会保留原来的规则、兜底策略和节点选择。应用配置时，指向已停用订阅的规则和兜底暂时按 `DIRECT`（直连）处理；重新启用后恢复原策略。如果当前选中的节点属于已停用订阅，需要先选择可用节点才能应用配置。

## 常见问题

**增强模式和系统代理要一起开吗？**
一般不用。日常推荐“增强模式开、系统代理关、规则模式”。增强模式已经在网络层接管了所有流量；系统代理只对浏览器等遵循系统代理设置的应用生效，适合不想创建 TUN 的场景。

**“直连”模式和关闭开关有什么区别？**
“直连”只是把出站策略设为全部直连，接管仍在进行。想彻底停止，请关闭两个开关，或点“恢复网络并关闭代理”。

**能和 ClashX、Surge 等其他代理客户端同时用吗？**
不要同时开启两个客户端的增强模式。ClairRoute 检测到其他 VPN 或隧道占用默认路由时会拒绝启动 TUN。可以先用“120 秒系统代理验收”在不关闭其他客户端的情况下试用。

**网络出问题了怎么办？**
先在 App 里点“恢复网络并关闭代理”。如果界面打不开，后台的 Helper 会在心跳超时后自动恢复。仍不行时可以重启两个后台服务（会结束当前代理会话）：

```bash
sudo launchctl kickstart -k system/local.nano.ClairRoute.RecoveryGuard
sudo launchctl kickstart -k system/local.nano.ClairRoute.Helper
```

请不要手动删除恢复记录、删除 utun 网卡或清空路由表，这些操作会让 ClairRoute 无法正确还原你的原始设置。

如果系统暂时拒绝恢复 DNS 或代理设置，Helper 会保留仍被这些设置使用的内核，并独立于界面继续重试，重试间隔逐步增加至 30 秒。恢复记录保留期间禁止开启新会话；系统 API 持续失败时，不能保证恢复完成。

**出问题时去哪里看日志？**
后台服务把事件（网络切换、睡眠唤醒、恢复网络、测速失败等）写在 `/Library/Logs/ClairRoute/helper.log`，mihomo 内核的运行日志写在 `/Library/Logs/ClairRoute/core.log`。管理员账户不需要 sudo 就能读，也可以用“控制台”App 打开。每个文件超过 4 MB 时会轮换成 `.1`（内核运行中也会轮换）。日志里有访问的域名和节点地址，但不含密码、UUID 或订阅地址。想看更详细的内核日志，可在高级设置里把 `log-level` 改成 `info`。

**刷新订阅失败怎么办？**
ClairRoute 先按当前的网络路线下载；失败时（例如全局模式下当前节点连不上）会自动改用内核的直连通道再试，最后再重试一次，都失败才报错，并显示第一次失败的原因。自动刷新失败后，10 分钟后会再试。每次失败的原因代码记在 `~/Library/Logs/ClairRoute/app.log`，不含订阅地址。

**我的密码和订阅地址存在哪里？**
存放在 `~/Library/Application Support/ClairRoute/profile.json`，是**明文**，文件权限 `0600`（只有你的账户能读）。能以你的身份运行的程序仍然可以读到它，所以不要把这个文件提交到代码仓库、贴到日志或发给别人。订阅由界面进程直接下载并在本机解析，root 权限的内核看不到订阅地址。

**为什么不放在钥匙串里？**
早期版本把凭据放在钥匙串里，现在改为上面的本机配置文件，日常启动、切换模式和刷新订阅都不再访问钥匙串。如果你的配置来自旧版本，App 会提示你点一次“迁移旧配置”；迁移失败时原数据保持不变。

## 卸载

在“高级与维护”页点“完全卸载…”。App 会先恢复网络、删除本应用保存的节点和订阅，然后打开终端请求管理员密码移除系统组件。

也可以手动执行：先在 App 里恢复网络、删除所有节点和订阅并退出，然后运行

```bash
sudo Scripts/uninstall-local.sh
```

会被移除的内容：`/Applications/ClairRoute.app`、两个 `local.nano.ClairRoute.*` 后台服务、`/Library/Application Support/ClairRoute` 和 `~/Library/Application Support/ClairRoute`。如果检测到还有节点、订阅或未完成的恢复记录，卸载会拒绝执行，以免误删数据。本机签名证书不会被删除，不再需要时可以在“钥匙串访问”里删除 `ClairRoute Local Development`。

## 工作原理

```mermaid
flowchart LR
  GUI[ClairRoute.app<br/>普通用户权限] -->|双向验签的 XPC| Helper[Helper<br/>root]
  GUI --> Profile[profile.json<br/>0600]
  Helper -->|stdin 传入配置| Core[mihomo 内核<br/>root]
  Helper -->|私有 Unix socket| Core
  Helper --> System[DNS / 系统代理]
  Core --> TUN[utun197]
  Guard[RecoveryGuard<br/>root，独立进程] -->|限时验收到期| Restore[恢复网络]
```

- 界面以普通用户身份运行，只能通过一组固定、有长度上限的 XPC 请求和 root 权限的 Helper 通信；双方都校验对方的代码签名。没有执行命令、任意路径、任意 YAML 或 HTTP 转发之类的接口。
- 配置只在内存中生成，经 stdin 交给内核，不会写出含密码的配置文件，也不会出现在命令行参数或日志里。
- 内核的控制接口是 root 私有目录下的 Unix socket，没有 TCP 管理端口；代理入口只监听 `127.0.0.1:17890`，不对局域网开放。
- Helper 按网络服务记录被修改前的 DNS 和代理设置，恢复时只撤销仍由自己设置的值，不会覆盖你或其他软件后来做的修改。
- 订阅、分享链接和 YAML 一律视为不可信输入：解析器有严格的大小和深度限制，拒绝外部脚本、外部 provider 和会改变节点行为的未知字段。订阅里 ClairRoute 不支持的规则类型（如 GEOIP、IP-CIDR）和链接列表中的其他协议会被跳过，并在界面上提示。

更详细的设计说明见 [Docs/Architecture.md](Docs/Architecture.md)。

## 从源码构建

只编译、不安装（得到一个不能开启代理的界面预览版本）：

```bash
bash Scripts/fetch-core.sh        # 下载并校验固定版本内核，不执行
python3 Scripts/build-native.py   # 输出到 .build/Preview/Build/Products/Release/ClairRoute.app
```

分步完成签名构建和安装：

```bash
Scripts/create-local-identity.sh                 # 普通用户运行，输出证书的 40 位 SHA1
IDENTITY='上一步输出的 SHA1'
Scripts/build-local.sh "$IDENTITY"               # 输出到 .build/Local/Build/Products/Release/ClairRoute.app
sudo Scripts/install-local.sh "$IDENTITY"        # 先退出所有 ClairRoute 窗口
```

安装脚本会先把构建产物复制到 root 私有的临时目录，校验签名和 SHA256，备份旧版本后再整体替换；失败时自动回滚。

仓库也包含 `ClairRoute.xcodeproj`（GUI、Helper、RecoveryGuard 三个 target），方便在 Xcode 里浏览和调试。新增源文件后运行 `python3 Scripts/generate-project.py` 更新工程。Xcode 工程默认不签名，正式本机构建请用上面的脚本。

### 测试

```bash
zsh Tests/run.sh             # 解析器、配置生成、资料库事务等离线测试，不访问网络和钥匙串
zsh Tests/core-preflight.sh  # 可选：用固定内核的 -t 模式校验生成的配置
```

离线测试通过只说明代码逻辑正确，不代表真实联网可用。改动网络相关代码后，请在真机上做一次 120 秒限时验收。

### 目录结构

| 目录 | 内容 |
| --- | --- |
| `App/` | SwiftUI 界面、资料库、订阅下载 |
| `Helper/` | root Helper 与 RecoveryGuard |
| `Shared/` | 共用模型、YAML / 订阅解析器、配置生成器 |
| `Scripts/` | 下载内核、构建、签名、安装、卸载 |
| `Tests/` | 离线测试与签名预检 |
| `Resources/` | Info.plist、LaunchDaemon 定义、GEOSITE 数据、第三方许可 |
| `Docs/` | 架构与组件契约 |

## 签名与发布状态

当前使用本机自签名证书加精确证书指纹固定，适合在自己的电脑上使用，但不具备 Developer ID 签名和公证，不能直接分发给别人安装。要做公开发布，还需要 Developer ID 签名、公证、`SMAppService` 注册，以及把 XPC 校验改为 Apple 根证书加 Team ID。详见 [Docs/Architecture.md](Docs/Architecture.md#签名方案)。

## 许可与致谢

- 内核：[MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) v1.19.31，GPL-3.0，原文见 `Resources/mihomo-LICENSE`。内核未做修改，只做了本机代码签名；更新内核只能通过修改固定版本号和摘要后重新构建。
- 域名分类数据：[MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat) 的 `geosite.dat`（2026-09-30 快照，SHA256 固定在 `Resources/GeoManifest.json`）。
- 来源和快照信息见 `Resources/THIRD-PARTY-NOTICES.txt`。mihomo 上游请求衍生软件不要在名称中使用 “mihomo”，因此本项目命名为 ClairRoute，与 MetaCubeX 无关联。

ClairRoute 本身的源码许可证尚未确定。
