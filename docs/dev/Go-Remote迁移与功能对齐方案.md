# Go-Remote 迁移与功能对齐方案

## 1. 目标

本仓库以 QuickDesk 为上游，目标是保留 QuickDesk 已经成熟的远程控制和媒体引擎，
把 Go-Remote 原有业务功能逐步迁移到 QuickDesk 的产品层、信令层和 Web 层。

核心原则：

- 远程控制、采集、编码、WebRTC、P2P/TURN 运行在 QuickDesk / Chromium Remoting 引擎内。
- 账号、设备、会话、审计、录制索引、权限、业务扩展和 Web 管理界面由本 fork 扩展。
- 默认使用 `quickdesk-remoting` 预编译产物，不要求日常开发编译 Chromium。
- 只有必须修改 Remoting 内核时，才进入 Chromium 编译流程。

## 2. QuickDesk 已经具备的能力

| 能力 | 当前实现 |
|---|---|
| 用户注册、登录、Token | Signaling Server：Go + PostgreSQL + Redis |
| 设备 ID、设备密钥、绑定 | Signaling Server + Host 自动 provisioning |
| 远程桌面和输入 | Chromium Remoting Host/Client |
| WebRTC P2P 和 TURN | 信令 + coturn |
| 音频、剪贴板、文件传输 | Remoting Host/Client + Qt/Web 客户端 |
| 多显示器、虚拟屏、隐私屏 | Host 能力 + Qt UI |
| 连接历史和收藏 | Signaling Server |
| 审计、Webhook、设备分组 | Signaling Server 管理后台 |
| Web 控制端 | `WebClient/` |
| MCP / AI 自动化 | `quickdesk-mcp` + Qt API |
| macOS / Windows 客户端 | Qt 6 + QML |

## 3. Go-Remote 原有能力差异

### 3.1 已完成对齐

- 账号认证、设备绑定、连接历史、收藏和管理员审计已经由 QuickDesk 覆盖。
- 远程桌面、输入、剪贴板、文件传输、音频和多显示器已经由 QuickDesk 覆盖。
- Web 控制端和自托管信令已经由 QuickDesk 覆盖。

### 3.2 当前分支开始补齐

- `session_recordings` 控制面模型和迁移。
- 用户录像索引 API：
  - `GET /v1/me/recordings`
  - `POST /v1/me/recordings`
  - `GET /v1/me/recordings/:id`
  - `DELETE /v1/me/recordings/:id`
- 该能力先提供录像发现、归属和生命周期元数据；媒体文件仍由 Host/Client 引擎生成。

### 3.3 仍需补齐

1. 屏幕录制和回放引擎：Host/Client 生成录像文件并上报 to `/v1/me/recordings`。
2. Web 端录像列表、播放、下载和删除页面。
3. 屏幕墙 / DeskHub：多设备画面集中查看和批量操作。
4. 更完整的远程文件管理器：目录浏览、重命名、删除、分片上传下载。
5. Go-Remote 业务策略：会话策略、通知、计划任务和自定义审计事件。
6. 文档、自动化测试和发布链统一。

## 4. 分阶段实施

### 阶段 A：控制面基础

- 新增录像索引和 API。
- 补充录像事件和审计。
- 为 Web 管理端和用户端提供查询基础。

### 阶段 B：媒体录制

- 在 Host/Client adapter 中增加录制启停控制。
- 生成媒体文件和缩略图。
- 上传/归档后回写录像元数据。

### 阶段 C：Web 回放与管理

- Web 用户端增加录像列表。
- 支持在线播放、下载、删除。
- 管理后台增加录像检索和使用统计。

### 阶段 D：屏幕墙和业务扩展

- 增加多设备屏幕墙。
- 补充设备分组、批量操作和业务策略。
- 接入通知、任务和自定义工作流。

## 5. 上游同步约定

- 上游仓库：`barry-ran/QuickDesk`。
- 开发基线：`upstream/dev`。
- 功能分支：`codex/*`。
- 不直接修改预编译 Remoting 包。
- 涉及 Remoting 内核的需求先评估是否可以通过 adapter、MCP 或 Qt API 完成。

## 6. 移动主控交互对齐

Web 手机模式与 Flutter Android 采用共同的触控板交互契约、显式点击/拖拽入口、全缩放级别双指滚动、焦点缩放、提交态 IME 输入及生命周期取消。详细设计和真机验收边界见[移动端远控交互规范](移动端远控交互规范.md)。共享回归数据位于 `test/fixtures/mobile-gestures.json`，由两端测试分别消费；Flutter 另外验证原生逐指采样到帧合并的路径，不能只依赖同时移动两指的理想化数据。桌面鼠标/键盘及预编译 Remoting 不变。显式拖拽预备后仅轻点会在两端取消预备且不发送点击，后续滑动只移动光标；共享契约覆盖轻点取消、按钮取消、正常拖拽及重新预备。

## 7. App 账户设备与三端排序

账户/设备/收藏的 App 补齐范围、源代码依据、安全边界及其他未对齐能力见 [App 账户设备功能对齐](App账户设备功能对齐.md)。三端排序以共享夹具为准，不将设备心跳时间误作最近使用时间，不因 App 登录自动转移设备归属。


### App 第二阶段：绑定、连接记录与密码重置

本机 Host 凭据现按服务器/API key 隔离；账户页显式确认后才可绑定/转移归属，登录与重连不自动绑定。主控连接记录复用既有 API，按账户/session epoch 隔离终态并禁止不确定 POST 重试。忘记密码复用 preset 的 WebClient URL 与 Qt hash 路由。完整协议依据、旧凭据升级行为与验证边界见 [App 账户设备功能对齐](App账户设备功能对齐.md)。画质设置与被控连接管理作为后续独立 PR 审核；不修改 Remoting 核心。
### App 画质与被控连接管理补齐

App 增加桌面端 best-effort 帧率/优先最低码率/远端分辨率请求、下次连接 codec 偏好和音频静音；Android Host 展示已认证客户端并支持确认后逐个断开、停止后安全刷新访问码。协议字段、能力推断边界和真机待验项见 [App 画质与被控连接管理](App画质与被控连接管理.md)。不宣称 Android 被控支持远端画质调节或音频采集。

### Windows 全屏键盘捕获（方案 A，待 review）

- 控制端 Qt 只负责全屏/焦点策略；`quickdesk_client` 在同一交互桌面安装钩子，继承 Chromium `KeyboardHookWinBase`，不跨进程同步 `SetKeyboardState`。
- 全屏且远程画面聚焦时独占物理键流；窗口化保持现有 Qt 转发与本地系统快捷键行为，不承诺本地组合键的修饰键前缀完全不进入远端。
- `helloResponse.keyboardCapture` 协商能力；`keyboardCapture` 使用 connectionId、generation、windowHandle、processId 和 enabled，400 ms 续租、2 s 超时。失焦/桌面切换/退出/断线释放输入；Ctrl+Alt+Shift+F12 释放并退出全屏。
- 捕获事件按 sequence 经 Qt 确认（保留文件粘贴特例），后端保存原始事件并统一转换/映射；Qt 不再重复发送普通键事件。旧 generation 和乱序确认不执行；待确认队列上限 256。
- Alt/Meta 仅在统一输入入口按连接映射一次；`remoteOs` 从已知设备/收藏元数据传入，未知 OS 保持原键位。CapsLock 使用切换后的锁定状态，人工释放不重放旧锁定状态。
- 此功能需同步部署新版 Qt 与 `quickdesk_client`。旧后端未声明能力时不启用捕获。Windows 原生捕获单测、IPC 冒烟测试在仓库外保存，测试代码不纳入提交。
- Ctrl+Alt+Del 等系统特殊路径继续使用现有远端动作按钮；全屏物理键捕获不是任意系统组合键保证。跨机器/macOS 实际输入法及长时断网恢复仍需实机验收。

开发联调：Qt Debug 默认搜索 Debug remoting；本次 Release 客户端可通过进程环境 `QUICKDESK_CLIENT_PATH=D:\chromium\remoting\src\out\Release\quickdesk_client.exe` 显式选择，避免覆盖旧 Debug 或随包二进制。未设置时保持原搜索顺序。

## 私有服务设备目录

信令服务开启 `PRIVATE_DEVICE_HUB=true` 后，私有目录使用同一个服务器密码。已注册的被控设备按原有九位设备 ID 共享编号。桌面和移动端显示设备状态与可用的缩略图，点设备卡片时向服务器申请本次连接的凭据。设备编号同时可用于本机 stdio MCP 的 `list_private_devices` 和 `connect_device`。两端都运行 QuickDesk 被控服务时，可以分别发起 A → B 和 B → A 的桌面与 MCP 会话。

桌面端以当前登录桌面的主屏生成缩略图，由设备自己的凭据上传，信令服务暂存在 Redis。用户配置服务器地址和密码后，重启桌面端可让被控进程以新配置重新注册。移动端以相同目录连接被控设备，iOS 继续作为主控端。

`STUN_URLS` 和 `TURN_URLS` 支持多个地址，`TURN_ADDITIONAL_RELAYS_JSON` 可配置使用独立密钥的 TURN 中继。所有候选来自同一个信令服务，ICE 先验证候选是否连通，再按候选优先级选路。多个中继服务可互相补位，谁最终承载流量应从连接统计确认。只跑单端 STUN 探测无法得出双端 TURN 路径延迟。

macOS 的 AX 树由被控侧 Skill Host 读取，MCP 的 `get_accessibility_tree` 可与已有截图工具搭配。被控端需授权 macOS 辅助功能。原生桌面 Remoting 的编码工厂仍需实现并验证 H.265，才能向桌面和手机发送可协商的 H.265 视频。移动端可根据接收端能力调整协商顺序。

### 部署和验收顺序

先为信令服务设置 `PRIVATE_SERVER_PASSWORD`，再在客户端设置对应的 WSS 地址和服务器密码。桌面端使用中文设备页，私有模式下访问码从不自动刷新，连接时关闭自动隐私屏。现有远控视图继续提供会话内操作。

需要 SSH 时，同时启用 `PRIVATE_SSH_RELAY=true`。桌面构建可设置 `-DQUICKDESK_BUILD_SSH_HELPER=ON`。在每台需要接受 SSH 的机器上准备独立回环 SSH 服务，在 QuickDesk 的服务器设置填入它监听的端口，再通过 OpenSSH 的 `ProxyCommand` 按设备号连接。SSH 用户公钥和主机密钥由 OpenSSH 验证。将端口改回 0 会停用该设备的 SSH 中继。

IPv6 可用主机名及其 AAAA 记录接入，也可在客户端和 STUN/TURN 配置中使用带方括号的 IPv6 地址。生产验收应在两端查看实际选中的 ICE 候选对，核对地址族、直连或中继状态，并在实际网络下比较建连与传输延迟。

### 同服网页入口

信令镜像随服务打包网页。设定 `PRIVATE_SERVER_PASSWORD=123456` 后，可直接在浏览器打开服务器地址，也可以使用同一个地址下的 `/remote/`。网页第一次输入服务器密码，用短期会话打开设备目录。每台在线设备通过各自的设备编号进入远控，原生协议所需的一次性连接凭据由服务自动取得。桌面和手机输入服务器地址及同一密码。

### macOS H.265

Remoting 的 `codex/macos-hevc` 基于公开的 `v1.0.4` 提供了 VideoToolbox 收发、按协商级别缩放、RTP 协商和编码统计。双方能力兼容时选择 H.265，协商时可退回现有编码。Apple Silicon 已完成本机硬件往返验证，覆盖分辨率变更和关键帧。

完整 Chromium 构建需要按标签的 DEPS 同步工具和依赖，并启用 `proprietary_codecs=true enable_hevc_parser_and_hw_decoder=true rtc_use_h265=true`。公开源码的主控产物是独立 CLI。QuickDesk 桌面包使用 Native Messaging 主控，需要对应的构建源码或匹配的发布产物。取得兼容产物后，可用 CMake 的 `QUICKDESK_REMOTING_PACKAGE_URL` 指向平台归档进行装包和两端会话验收。

## 7. 桌面剪贴板手动同步

远控悬浮菜单提供「发送本机剪贴板」和「接收远端剪贴板」。两端桌面应用均需支持该功能。操作读取来源端当前的纯文本或图片，图片以 PNG 传输，目标端写入并读取确认后显示成功。单次内容上限为 16 MiB，图片最多 3200 万像素。文件管理器里的文件继续走文件传输。

手动同步复用已有远控会话的扩展通道。Qt 两端用每次操作独立的密钥保护剪贴板内容，即使被控端扩展回包被发给其他连接，对方也无法读取该内容。信令服务和 Remoting 预编译包不需要更新。
