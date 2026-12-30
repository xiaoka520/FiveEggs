# 工程目录

Xcode 工程使用**同步文件夹**（`project.xcproj` 中 `"kind": "folder"`）：每个目录整体归属一个 target，目录内的文件自动参与编译。在 target 目录内移动或新增 Swift 文件不需要改工程文件。

## FiveEggs/（主 App）

| 目录 | 职责 | 关键文件 |
|---|---|---|
| `App/` | 入口与全局配置 | `FiveEggsApp`（App、运行时、主 Tab）、`AppPalette`、`CampusFeatures`（功能开关） |
| `Authentication/` | 登录、会话、二次验证 | `CampusSession`（会话续期与请求入口）、`CampusAuthentication`、`SecondaryVerification`、`SchoolPasskey`、`OTPAuthURI`、`AccountPasswordVault` |
| `Authentication/` | 平台会话与一卡通 | `SchoolLearningAccess`、`LearningSessionStore`、`LearningPreloader`、`CampusCardSession`、`CampusCardSync` |
| `Account/` | 账号与本地数据 | `WUSTAccount`（SwiftData 模型）、`StudentProfile`、`CampusCache` |
| `Timetable/` | 课表数据层 | `TimetableModel`、`TimetableCampus`、`TimetableClassroom`、`TimetableStore` |
| `Calendar/` | 课程和考试的日历导出与同步 | `AcademicEvents`、`CalendarSync`、`CalendarSettingsView` |
| `Laundry/` | 洗衣房查询、设备偏好、订单和登录 | `LaundryLocator`、`LaundryPreferences`、`LaundryRoomOrder`、`LaundrySession` |
| `Shortcuts/` | Siri、快捷指令、Spotlight 工具索引 | `CampusIntents`、`CampusShortcutData`、`CampusSpotlight` |
| `Review/` | 审核演示状态与示例页面 | `ReviewSettingsViews`，部分模拟入口与对应工具放在一起 |
| `Sync/` | iCloud、手表、小组件 | `CloudSync`、`CompanionDataSource`、`WatchCompanion`、`CampusWidgetPublisher`、`LaundryLiveActivities` |
| `Views/` | 页面 | 登录、我、设置、课表、通行密钥设置等 |
| `Views/Tools/` | 校园工具页 | 成绩、考试与自定义考试、学生评价、培养方案、学分、图书馆、校车、第二课堂、学习任务、通知、洗衣、一卡通与电表选择 |
| `Services/` | 按业务域划分的外部协议实现 | `CampusCard/GSMCrypto`（SM4，当前尚未被调用） |
| `Resources/` | 随 App 打包的协议文本 | AGPL、隐私政策、用户条款、分发例外 |
| `Assets.xcassets`、`en.lproj` | 资源与本地化 | |
| `Info.plist`、`FiveEggs.entitlements` | **留在根目录** | 工程按路径引用（`INFOPLIST_FILE`、`CODE_SIGN_ENTITLEMENTS`），移动会破坏构建 |

一卡通通过 `CampusCardSession` 调用 WF。用电统计与提醒涉及 `Authentication/MeterHistory.swift`、`Authentication/MeterReminder.swift`、`Views/Tools/MeterStatistics.swift` 和 `Views/MeterReminderSettings.swift`。

## UI 设计规范

新增服务或调整界面时，参照 [UI 设计规范](design-guidelines.md) 中的页面位置、分组顺序、组件复用、弹窗高度和真机验收规则。

## 其他 target

| 目录 | target | 说明 |
|---|---|---|
| `FiveEggsWatch/` | `FiveEggsWatch` | watchOS App |
| `CampusWidgets/` | `CampusWidgets`、`CampusWatchWidgets` | 小组件（iOS 与 watchOS） |
| `LaundryLiveActivity/` | `LaundryLiveActivity` | 洗衣实时活动 |
| `WatchShared/` | 多个 target 共享 | `WatchSnapshot`（手表数据契约）、`CourseTint`、`CampusWidgetStore`、小组件 entitlements |
| `Shared/` | `FiveEggs`、`LaundryLiveActivity` | `LaundryActivityAttributes` |
| `FiveEggsTests/` | `FiveEggsTests` | 单元测试（Swift Testing） |
| `FiveEggsUITests/` | `FiveEggsUITests` | UI 测试 |

## 学校单点登录接入规则

同一账号在有效登录期内只完成一次 CAS 登录。先恢复业务会话，再用已有 CAS 凭证换取新的服务票据。应用重启、切页或单个服务拒绝请求都不能直接触发重新登录。合并同账号的并发登录和同服务的并发换票，切换账号后丢弃旧任务的结果。

学习平台当前接入超星和智慧树。雨课堂尚未接入。PTA、希冀、WE Learn 保留各自的凭据和续期规则。

- 五颗蛋由 `CampusSession` 协调学校身份验证。平台仅接收所需的学校认证能力，不向平台提交校园密码。原有超星校园凭据仅用于学校认证，不向其他平台开放。
- `SchoolLearningAccess` 按设备、学号和平台记录自动登录许可。超星手动连接成功后允许自动恢复，智慧树在用户确认协议后允许学校登录。退出平台撤销对应授权。恢复有效快照不会自动授予重新登录权限。
- 智慧树升级时沿用同一学号的旧版自动登录授权，无需再次确认。只迁移授权标记，不读取旧密码。已开启续登同步时优先保留钥匙串中已有的决定，包括明确撤销。
- WF 校验学校回调、账号和平台登录状态。超星使用独立站点会话，智慧树使用隔离的学校 SSO 会话。快照只包含相应平台的 Cookie。需要补充验证时停止自动尝试，临时网络错误交给 `LearningLoginRetry`。
- 登录和预加载分开。预加载不得替用户授权。取消、切换学号或云端替换快照后，不允许旧请求覆盖新记录。
- 接入新平台时单独确认官方入口、回调范围、账号关联、退出语义和快照范围。新增学校平台不会自动加入密码 API 或已有 iCloud 授权范围。测试应覆盖未授权启动、过期恢复、再次验证、账号切换和退出。

## 构建与测试

- 首次构建 iOS 版前，在仓库根目录执行 `bash Scripts/install-alipay-sdk.sh`，详见 [README](../README.zh-CN.md)。
- 包依赖钉在 `FiveEggs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`。
