# 工程目录

Xcode 工程使用**同步文件夹**（`project.xcproj` 中 `"kind": "folder"`）：每个目录整体归属一个 target，目录内的文件自动参与编译。在 target 目录内移动或新增 Swift 文件不需要改工程文件。

## FiveEggs/（主 App）

| 目录 | 职责 | 关键文件 |
|---|---|---|
| `App/` | 入口与全局配置 | `FiveEggsApp`（App、运行时、主 Tab）、`AppPalette`、`CampusFeatures`（功能开关） |
| `Authentication/` | 登录、会话、二次验证 | `CampusSession`（会话续期与请求入口）、`CampusAuthentication`、`SecondaryVerification`、`SchoolPasskey`、`OTPAuthURI`、`AccountPasswordVault` |
| `Account/` | 账号与本地数据 | `WUSTAccount`（SwiftData 模型）、`StudentProfile`、`CampusCache` |
| `Timetable/` | 课表数据层 | `TimetableModel`、`TimetableCampus`、`TimetableClassroom` |
| `Sync/` | iCloud、手表、小组件 | `CloudSync`、`CompanionDataSource`、`WatchCompanion`、`CampusWidgetPublisher`、`LaundryLiveActivities` |
| `Views/` | 页面 | 登录、我、设置、课表、通行密钥设置等 |
| `Views/Tools/` | 校园工具页 | 成绩、考试、培养方案、学分、图书馆、校车、第二课堂、洗衣 |
| `Services/` | 按业务域划分的外部协议实现 | `CampusCard/GSMCrypto`（SM4，当前尚未被调用） |
| `Resources/` | 随 App 打包的协议文本 | AGPL、隐私政策、用户条款、分发例外 |
| `Assets.xcassets`、`en.lproj` | 资源与本地化 | |
| `Info.plist`、`FiveEggs.entitlements` | **留在根目录** | 工程按路径引用（`INFOPLIST_FILE`、`CODE_SIGN_ENTITLEMENTS`），移动会破坏构建 |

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

## 构建与测试

- 包依赖钉在 `FiveEggs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`。
- `tmp/` 是本地工作目录：构建日志、实验脚本、抓取的网页片段。其中的 `derived*` 是 Xcode 构建中间产物，可随时删除。不要把 `derived*` 当作工程的一部分。
- 跑测试的方式见 [wf-integration.md](wf-integration.md#测试)。
