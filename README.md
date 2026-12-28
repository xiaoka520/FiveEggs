# FiveEggs

English · [简体中文](README.zh-CN.md)

> **FiveEggs is open source under the [GNU AGPL v3](FiveEggs/Resources/AGPL-3.0.txt).** A limited [App Store distribution exception](FiveEggs/Resources/LICENSE-EXCEPTION.md) applies only to the code it covers.

FiveEggs is an unofficial campus app for students at Wuhan University of Science and Technology (WUST). Sign in with your campus account to get started.

- View your weekly timetable, add classes and exams, and export events or sync them with Calendar.
- Check exam dates, grades, and progress toward your credit requirements. Complete teaching evaluations when the university opens them.
- Review assignments from Chaoxing, Zhihuishu, WE Learn, Educg, and PTA.
- Sign in to Campus Card separately to check your card and dorm electricity balances.
- Look up shuttle schedules, review library loans, find available washing machines, and review UJing orders.

Some services require separate sign-in or permission. Use Siri and Shortcuts to find your next class or exam. You can also check your timetable on Apple Watch or add a widget to your Home Screen.

[Privacy Policy](FiveEggs/Resources/PRIVACY.en.md)

### iOS payment dependency

Before opening the project for an iOS build, run `bash Scripts/install-alipay-sdk.sh` on macOS. It downloads Alipay SDK 15.8.30 from Alipay, checks the archive SHA-256 and installs the framework and resource bundle locally. The third-party SDK is excluded from Git.
