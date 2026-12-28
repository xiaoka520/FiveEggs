# 五颗蛋

[English](README.md) · 简体中文

> **五颗蛋采用 [GNU AGPL v3](FiveEggs/Resources/AGPL-3.0.txt) 协议开源。** [App Store 分发例外](FiveEggs/Resources/LICENSE-EXCEPTION.md)仅适用于明确授权的代码。

五颗蛋是一款为武汉科技大学学生开发的非官方校园应用，使用校园账号即可登录。

- 查看每周课表，手动添加课程和考试，导出日历文件或同步到系统日历。
- 查询考试安排、成绩和学分进度，在学校开放期间填写学生评价。
- 查看超星、智慧树、WE Learn、希冀和 PTA 的学习任务。
- 单独登录一卡通，查询校园卡余额和宿舍电费。
- 查校车时刻表、查看图书借阅记录、查找空闲洗衣机，查看 U 净订单。

部分服务需要单独登录或授权。你可以用 Siri 和快捷指令查询下一节课或下一场考试，也可以在 Apple Watch 上查看课表，或把课表小组件添加到主屏幕。

[隐私政策](FiveEggs/Resources/PRIVACY.md)

### iOS 支付依赖

构建 iOS 版前，在 macOS 运行 `bash Scripts/install-alipay-sdk.sh`，再打开工程。脚本从支付宝下载 15.8.30 版 SDK，校验压缩包 SHA-256 后在本地安装框架和资源包。第三方 SDK 不随 Git 仓库分发。
