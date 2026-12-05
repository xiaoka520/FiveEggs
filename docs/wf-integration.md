# WUSTFoundation 接入约定

目录结构见 [project-layout.md](project-layout.md)。WF 相关代码集中在 `FiveEggs/Authentication/`。

## 认证状态

- `WUSTLoginResult.isSignedIn`：学校认证完成，包括 `authenticated` 与 `schoolAuthenticated`。
- `isTeachingReady`：教务已可用。教务维护期间保留已确认的学校会话，校园服务可独立使用。
- `teachingSessionUnavailable` 不触发清空账号、密码错误提示或重复发送验证码。
- 学生信息可读取时始终检查账号一致性；维护期间仅使用当前账号已有的加密资料。首次登录尚不能确定学号时，保留 client，使用“重试读取账号”继续原会话。

## 会话与密钥

- 学校 Cookie 缓存使用 `withSchoolSession`，不依赖教务可用性；教务请求仍使用 WF 的教务会话接口。
- 自动续期顺序为可用缓存会话、本机静默密钥、已保存账密。需要人参与的二次验证仅在手动刷新时展示。
- WF 默认系统身份验证；FiveEggs 在用户选择登记静默密钥时显式使用 `.silentExperiment` 并保存账号专属模式。旧记录按 `.system` 处理，不自动升级。
- 私钥仅由本机 App 保管，不导出、不发送给用户、不参与 CloudKit 同步。
- OTP secret 由 WF 存入 iCloud 钥匙串（`AfterFirstUnlock`，同步），同一 Apple ID 的设备无需重新绑定；旧版仅本机记录首次读取时自动迁移。通行密钥私钥在 Secure Enclave，不可同步，每台设备单独登记。
- 设置 → 校园账号 → 静默登录：`自动`（缓存会话 → 静默密钥 → 账密+OTP）、`通行密钥（如有）`、`OTP`（跳过静默密钥）。只影响后台自动续期，手动刷新仍可能展示验证。
- 登录和设备登记的二次验证是不同的挑战，分别使用 WF 对应的续接接口；验证码均需用户点击获取才会发送。

## 教务维护期间的 App 行为

- `CampusSession.request` 原样透传 `teachingSessionUnavailable`，不视为认证拒绝：不续期、不替换 client、不清学校会话。
- 课表以 `TimetableModel.Problem.teachingUnavailable` 区分教务维护与登录失效；有缓存课表时继续显示，只提示“教务系统暂不可用”，按钮为“重试”而非“返回登录”。
- 教务类工具（成绩、考试、培养方案、学分）统一在 `ToolIssueView` 展示“教务系统暂不可用”，保留上次数据。
- 手表/小组件将该状态映射为 `CampusStatus.unavailable`（“教务暂时无法连接”），不会提示重新登录。
- 校车、图书馆、第二课堂、身份码、昵称与头像使用 WF 的站点会话（`withSchoolSession`），不依赖教务可用性。
- 学校 SSO 也无法确认时，WF 抛出原始错误而非 `teachingSessionUnavailable`，App 不得将其当作维护期处理。

## 测试

- `FiveEggsTests` / `CampusAuthenticationTests` 使用 `ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)`，与 App 一致。在 App 宿主内跑测试时若不显式关闭 CloudKit，SwiftData 会以“所有属性须可选”拒绝打开存储。
- `xcodebuild test` 不要带 `CODE_SIGNING_ALLOWED=NO`，否则 macOS 测试 runner 在建立连接前崩溃。

## 验证边界

合成测试覆盖学校认证与教务维护的区分、学校会话缓存、登记工厂、退出失效、账号不匹配和静默密钥隔离；教务维护下 `CampusSession` 不续期、学校服务仍可用、学校 SSO 未确认时不误判为维护。构建通过不代表真实注册、静默登录或所有校园站点已在设备上验收。

## 密钥来源与撤销

登记/移除与密钥登录显式传 `applicationName: "FiveEggs"`，WF 为每个操作流程生成随机 6 位编码，标识为 `FiveEggs K7M2QX`（未传名称时为 `WF K7M2QX`）；编码字符集去掉 O/0、I/1。
HTTP UA 在所有平台统一为桌面 Safari 前缀加该标识（`Mozilla/5.0 (Macintosh; …) FiveEggs K7M2QX`），
不再按 iOS 生成 iPhone/iPad UA：学校设备管理接口对移动 UA 返回 `code=-1`「当前设备不支持此功能」，同一会话桌面 UA 可查可删。
同一流程内 bfp 握手、getUserConf、查询、验证、删除全程使用同一 UA；学校 `ua` 字段是服务端解析结果，并非原始 Header。
设置 → 学校通行密钥 → 移除学校登录密钥：确认 → 学校登录 → 必要时二次验证 → 撤销精确 binding → 本机清理。
验证码仍需用户点击发送。学校未确认成功前保留密钥；学校已确认、仅本机清理失败时只重试本机清理。
新登记加密保存 credentialID；旧记录缺少该 ID 时只撤销学校登记和本机关联，旧私钥不会被误删。

## 撤销与登记隔离

设置弹窗以 `SchoolPasskeyOperation` 驱动 `.sheet(item:)`，不再拆分展示 Bool 与移除 Bool。
移除操作只能创建 `makePasskeyRemoval(applicationName:)`；该 flow 的 register 在任何网络/创建密钥前失败。
HTTP UA 为桌面 Safari 前缀加 App 名称和随机 6 位编码（见「密钥来源与撤销」）；学校 `ua` 是服务端解析结果，并非原始 HTTP Header。
设备名为 `<App> <code>`，不加设备类型前缀；旧设备名和 UA 不会自动改写。

## 验证失败与后续操作失败分开显示

移除流程在验证前查设备并锁定目标；验证通过后直接执行 deleteDevice，不重查验证状态和设备列表。
验证码提交失败保留验证表单；验证通过则关闭表单，由父页面任务继续密钥操作。
后续失败显示在进度页，避免把删除失败显示为验证码失败，也避免验证弹窗消失取消后续操作。
WF `requestRejected(endpoint:code:)` 显示具体失败接口，不输出验证码、密码、Cookie 或用户标识。
移除验证页使用“移除身份验证／验证身份以移除密钥”，不会再显示“继续登记”。

## 设备查询前的浏览器身份初始化

原生会话不会执行学校 common-header.js。WF 现补齐缺少 MULTIFACTOR_BROWSER_FINGERPRINT 时的
/authserver/bfp/info Cookie 握手，随后加载个人中心及 /common/getUserConf，再查询设备。
BFP 为空响应体，不能按 JSON 接口处理；已有身份 Cookie 会复用，不读取或复制 Safari 凭据。
初始化不成功时停止流程，不进入登记/删除。
查询拒绝时可展示经过过滤的服务端原因，避免只有 -1 无法区分具体问题。
真实只读对照确认 Safari 已登录会话能查列表、匿名会话返回登录超时。
iPhone 真实返回 `code=-1`「当前设备不支持此功能」，桌面 Safari 同会话可查可删，但尚未做同会话仅切换 UA 的严格对照；
WF 已改为桌面 UA（`dd6fd94`），等待 iPhone 真实重试验证。

## 配置体积与网页撤销后的清理

学校真实 getUserConf 响应约 2.23 MB，超过此前 1 MB 上限；WF 仅放宽该配置接口到 8 MB。
浏览器经用户确认已撤销 18:36:48 的误新增记录，另两条仍保留；不等同于 App 删除实机验收。
App 再次移除时，若 WF 通过完整列表确认该 ID 已不存在，则直接进入本地清理，不再次登记、删除或发送验证码。
不能完整遍历列表（包括达到分页上限）时不会清理本机关联。

## 2026-12-05 WF 更新对齐

依赖锁定 `dfa626a383c494f7f1f43f68906d679730cc0ce2`。WF 将登录协调、会话、OTP 与通行密钥实现拆分，公开 API 不变，App 继续通过 WUSTLoginClient 调用。
教务会话普通过期或被标记失效时，WF 可利用尚有效的学校 Cookie 尝试 CAS 恢复；失败后 App 仍按原有流程恢复或提示登录。教务维护的 schoolAuthenticated / teachingSessionUnavailable 处理保持不变。
OTP 钥匙串迁移由 WF 管理：迁移保存失败不删除原密钥，App 不自行复制或删除迁移源。设置中的 synchronised 偏好继续传给 KeychainOTPSecretStore。
