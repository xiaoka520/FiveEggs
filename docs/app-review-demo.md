# 审核演示模式

在登录页选择「学号登录」，账号 `fiveeggs-review`，密码 `FiveEggsReview2026`，阅读并勾选协议后登录。无需真实学校账号或验证码。顶部始终标识「演示模式」，「演示说明」提供操作路径。

## 可体验内容

- 工具：成绩、考试、学分、培养方案、第二课堂、图书馆使用示例数据，保留筛选和详情交互。课表和校园身份码使用虚构数据；身份码不用于真实通行。
- 饮水洗衣：洗衣机、饮水机、淋浴设备提供模拟操作，不支付、下单、解锁或启动真实设备。洗衣机可展示模拟实时活动。
- 我 → 设置：复用正式设置页，支持外观、主题、默认作息、HDR（设备支持时）、实时活动、默认验证码方式、静默登录。
- 学校通行密钥：登记 → 获取演示验证码 → 输入 `123456` → 登记完成；移除使用同一按钮点击两次确认，再进行演示二次验证。学校和本机 Keychain 不产生真实凭据。
- 生物识别：默认关闭，用户手动开启时调用设备真实 Face ID / Touch ID；通过后可进入「体验通行密钥登录」，使用图标触发本机验证，成功后展示演示登录结果。没有配置设备生物识别时提示不可用，不绕过本机验证。
- 安全令牌：模拟配置、验证和删除，示例口令 `123456`，不保存种子，不导入系统「密码」。
- 二次验证体验：复用正式密钥验证表单。邮箱在左、短信在右，默认方法跟随演示偏好。获取后才能提交邮箱/短信验证码，输入错误值展示可重试错误。
- 网络、iCloud、缓存：独立模拟配置、同步结果、清理及重新加载状态，不连接真实账号或 CloudKit，不删除真实缓存。

## 隔离与边界

每次演示使用独立的 UserDefaults suite。设置不写入真实账号偏好，结束演示删除该 suite。安全状态仅存在于 ReviewDemoState，不创建 WUSTLoginClient、学校密钥或 OTP 种子。退出仍使用现有小组件/Watch 演示源恢复逻辑。

演示模式不证明真实学校认证、付款、物理设备或跨设备 CloudKit 同步已验收；审核资料须明确哪些交互为模拟。如审核要求真实设备交互，可另附实际设备操作视频。

## Review Notes（可复制，按本次提交实际情况更新）

Select “学号登录” (Student ID Login), then use:

Username: fiveeggs-review
Password: FiveEggsReview2026

Read and accept the displayed agreements, then tap “登录” (Sign In). This opens the built-in demo mode without a school account or SMS/email delivery. The demo is clearly labeled and uses fictional academic/library data. Tap “演示说明” at the top for feature paths.

Under Me → Settings, you can review verification preferences, passkey enrollment/removal, OTP configuration and biometric login. For simulated verification, tap Get Code first and enter 123456. Biometric verification uses the device's actual Face ID or Touch ID, if configured. No school credentials are created or revoked.

Tools → Drinking Water & Laundry provides simulated washer/water/shower operations. These do not charge money or control physical equipment. Cloud sync and cache controls in demo settings show simulated results and do not upload personal data. Real campus services require the user's own university account and relevant campus equipment.
