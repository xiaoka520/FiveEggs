# FiveEggs Privacy Policy

**Last updated:** January 3, 2027

**Effective date:** January 3, 2027

**App version:** FiveEggs 0.2.5

FiveEggs (the “App”) is independently developed and maintained by Enming Cao (the “Developer”) to help Wuhan University of Science and Technology students access and manage campus information.

This Policy explains how the App processes, transfers, stores, and protects your personal information and how you can manage that data. The App does not require a separate FiveEggs account. This Policy applies to FiveEggs and related services released by the Developer. Versions modified or distributed by third parties may handle data differently. The App’s open-source status does not make users’ personal information public.

## 1. Information We Process and Why

When you choose to use a feature, the App may process the information below. The scope depends on the features you enable.

| Category | Information that may be processed | Purpose |
| --- | --- | --- |
| Authentication | Student ID number, campus account, password, mobile phone number, verification codes, cookies, and session credentials | Authenticate your campus account and keep you signed in |
| Student profile | Name, student ID number, school or college, major, class group, and profile photo | Display your student profile |
| Additional student record fields | Date of birth, sex, ethnicity, place of origin and national ID number, as returned by the university | Stored locally with the encrypted student record. These fields are not shown on the profile screen. |
| Teaching Evaluations | Course and instructor details, questions, scores, comments and submission status | Display questionnaires, save drafts to the university system and submit evaluations |
| Campus ID Code | A temporary QR code issued by the university and its validity period | Display and refresh the code for identity verification |
| Academic information | Course timetables, academic calendar, exam schedules, grades, extracurricular credits, progress by category, assessment results, credit progress, training plans, library loans, and campus shuttle queries | Access campus information, manage schedules, and view data offline |
| Learning platforms | Platform account, authentication data, course names, assignments, exams, deadlines and completion status | Sign in and display pending tasks |
| Campus service account | Sign-in credentials, orders, and followed devices for the IoT device service (drinking water, laundry, showers) | Check device status, orders, and settlements |
| Campus card | University ID, card password, CAPTCHA, session credentials, card balance, linked room and meter readings | Sign in separately to check card and dorm electricity balances. After you confirm, the app sends the first meter’s address and identifiers to the school to set your default meter. Meter addresses and identifiers are stored locally. The second meter can optionally sync via CloudKit. When automatic sign-in is enabled, the account, card password, access and refresh tokens, and retry time are stored in Keychain with optional iCloud Keychain sync. Save Password and Sign In Automatically is on by default at first sign-in. You can turn it off before signing in. The App reuses sessions and renews tokens on demand. If automatic sign-in is enabled and no valid refresh credential is available, the App can sign in again using the saved card password. Signing out of the university account keeps saved campus card credentials, meter selections and sync preferences for the next sign-in with the same university ID. Signing out of Campus Card removes the active credentials and keeps local meter selections. If you then sign out of your university account before signing back into Campus Card, the App clears local meter selections. Successfully switching university accounts clears the previous account’s local card credentials and meter selections and disables its credential sync on this device. CAPTCHA answers and unit prices are not stored persistently. Section 2 describes balance caching on Apple Watch. |
| Campus Card transactions and payment settings | Transaction time, merchant, description, amount, balance after payment, card type, limits, facial payment status and card password when verification is required | Show transactions, categorize spending and submit confirmed payment changes to the university |
| Lost and found | Cardholder name and university ID, contact name, pickup location, phone number and registration history | Search or submit university records and arrange pickup |
| Campus Card monthly statistics | Card account, transaction type, month, category totals, count and largest amount | The device Keychain stores the 60 most recently written monthly summaries for quick display. Individual transactions are not cached. Summaries do not sync to iCloud and are cleared when you sign out of Campus Card or successfully switch university accounts. |
| Dorm electricity history | Campus Card account, meter address and identifiers, query time, remaining electricity and electricity balance (including estimates) | Show trends and estimate how long the remaining electricity will last. Readings are kept in the local Keychain. You can separately enable sync for readings and alert preferences. |
| Security token | OTP secret, one-time codes and setup URL containing the secret | Generate sign-in codes and let you transfer the token to another authenticator |
| User-created data | Custom courses, custom exams, App preferences, and settings | Personalize features and sync across devices |
| Device permissions | Camera (scan device QR codes), Bluetooth (match and start the UJing washer for a paid order), location (recommend nearby laundry rooms), notifications (dorm electricity reminders), full calendar access (sync classes and exams), biometrics (Face ID / Touch ID, on-device verification only) | Each is used only when you choose the feature |
| Network communications | IP address and necessary network requests and protocol data | Establish connections and complete service requests |

The App processes information only as necessary to provide the relevant features. Optional features are available at your discretion. If you do not provide required authentication information, the corresponding campus services may be unavailable. Features that do not require that information remain available.

Where information qualifies as sensitive personal information under applicable law, the App processes it only for a specific purpose and when strictly necessary. The App applies appropriate safeguards, and explains why processing is needed and how it may affect you. Acceptance of this policy does not replace any separate consent required by law. Disclosure of authentication credentials can lead to unauthorized access. Keep your devices and accounts secure.

During sign-in and session checks, the App may request your student record to verify your account. The university returns the additional fields together with your basic profile. The sign-in screen does not let you select individual fields. When you sign in, the App saves the record in encrypted form on this device for subsequent access. Signing out does not erase the saved profile. Unauthorized access could expose your identity and other personal details. Protect access to your device.

**Campus Card payments and lost property.** Transactions can reveal spending patterns and places you visit. The university verifies your card password and applies payment changes. FiveEggs reads and changes the facial payment switch without collecting facial images or templates. The operating system handles Face ID or Touch ID and returns only the verification result.

The university stores found-card registrations. The cardholder can see the pickup location and phone number. Avoid using a home address. Clearing local caches leaves the registration in place. Contact the university’s Campus Card office to correct or remove its record.

## 2. Data Transfers and Local Storage

The App relies primarily on client-side processing. When you use campus services, your device sends the relevant authentication information and queries directly to the relevant university systems or third-party services. After you sign in to a learning platform in Settings, the app can refresh and cache your tasks automatically. The Chaoxing task cache follows your cache sync setting. Zhihuishu, WE Learn, Educg and PTA tasks stay on this device.

The Developer does not use servers under their control to receive or centrally store your campus account details, password, or academic information.

To keep you signed in, provide offline access, and save settings, the App may retain necessary login credentials, student information, cached academic information, and user-created content on your device. The campus password, session credentials, student profile, and academic caches are encrypted with a key protected by the device keychain. The App marks its academic cache directory for exclusion from device backups. Custom courses, custom exams, and some settings are saved in app preferences and follow your system backup settings. Verification codes are used only for the corresponding authentication request and are not retained as long-term App data. Your saved campus password supports automatic sign-in. Signing out clears campus session credentials and keeps your campus password encrypted on this device. The App deletes the previous local campus password when you successfully sign in to a different non-demo account. Entering demo mode or failing to sign in leaves the password unchanged.

The App does not use this information for commercial advertising, user profiling, or cross-app tracking.

**Apple platform features and data sharing between devices**

The App stores sign-in credentials, preferred locations, followed devices and device notes for water, laundry and shower services separately for each university ID. Signing out of campus dismisses that account’s device Live Activities. Credentials and preferences remain on this device for the next sign-in with the same university ID. Dismissing a Live Activity does not stop a device or cancel an order. The App automatically migrates older, unlabelled records only when it can identify a single previously signed-in campus account on this device. Otherwise, those records stay on the device without being assigned to a new account. You may need to sign in to those services again.

To help prevent duplicate charges, the local Keychain stores pending actions by account and device, including an identifier, start time, action type, mode and available order number and status. These records are excluded from cloud sync and removed upon resolution. Unresolved actions may remain until the next check.

When you copy a one-time code, the App limits the clipboard item to the current device and schedules its removal at expiry. On a Mac, the App attempts to clear its own code at expiry or on normal exit if the clipboard contents have not changed. This cannot remove copies already read by other apps or clipboard tools.

**The setup URL contains a secret that can generate future codes.** When you choose to copy it and pass biometric verification, the App writes it to the local clipboard without an expiration time. Other apps or clipboard managers that obtain it may generate valid codes. Overwrite the clipboard immediately after importing it into a trusted authenticator. Deletion also requires biometric verification and applies to this device or synced devices as shown. It leaves university enrollment and copies in other authenticators or the clipboard intact.

When the watch app is installed on a paired Apple Watch, the phone can use WatchConnectivity to send sign-in status, timetables, exam times, locations and seats, laundry room and machine status, and estimated completion times. This transfer is independent of iCloud sync. Signing out of campus requests removal of the watch snapshot. Delivery may be delayed when the watch is offline.

**Direct queries on Apple Watch.** When passkey sync is enabled, the Apple Watch passkey option defaults to on. You can turn it off under Privacy and Data in iCloud Keychain settings. The phone may send a binding identifier, campus and term. The watch can use synced credentials to request timetables and exams from the university, keep the academic session in its local Keychain and cache schedules on the watch.

With Campus Card Keychain sync enabled, the phone may send a binding identifier and selected meter details. The watch queries a reachable iPhone first. Otherwise, it can use synced credentials to query the university directly. Its local Keychain caches the latest card balance, meter details, remaining electricity, electricity balance, estimated depletion time and query time. When the watch receives a binding change or sign-out notice, it clears the corresponding old session or cached reading. This may be delayed while offline.

The Mac menu bar can show upcoming classes and exams if enabled. The iPhone Control Center shortcut opens the campus code screen. The iOS app switcher masks certain balances. Other content may remain visible.

For each saved meter, the App keeps the last successful reading of each day in Beijing time. Each time it saves a reading, it keeps only that day and the preceding 29 days for that meter. Older readings may remain longer without a refresh. Signing out of your university account pauses electricity alerts and keeps local readings and alert preferences. When you sign in again with the same university ID, the App reschedules alerts based on the readings. Signing out of Campus Card alone also pauses alerts and keeps local readings and alert preferences. The App clears those readings and preferences if you then sign out of your university account before signing back into Campus Card, or if you successfully switch university accounts.

When iOS allows background refresh, the App can use existing Campus Card sign-in information to request missing readings for the day from the university. In Settings, you can turn dorm electricity reminders on or off for each meter. When enabled, the App stores reminder preferences and scheduled times locally and sends local notifications with your permission. The Lock Screen may show the meter type and a low electricity warning. Turning off reminders still allows the App to record readings.

The App shares display data with widgets through a system app group container. Widgets and Live Activities may show classes, exams or laundry progress on the Home Screen, Lock Screen or watch face. At your request, Siri and Shortcuts can retrieve classes, exams, and available washers or open the shuttle schedule and campus code. The Spotlight index includes tool names, aliases and categories and excludes personal query results. Results may be spoken, displayed or passed to later shortcut actions. Consider nearby people and any shortcuts you share. You can remove widgets or the watch app, turn off Live Activities in the App, and manage Siri and Lock Screen access in system settings.

When checking for updates, the App uses StoreKit to obtain the country or region code of the current App Store storefront. It sends this code and the bundle identifier to Apple’s lookup service. If the storefront region cannot be determined, the App skips the lookup. Apple may receive network information such as your IP address. The request excludes campus accounts and passwords.

Calendar sync is off by default. Enabling it requires full calendar access to create a dedicated calendar in your default calendar account and manage classes and exams added by this device for your current student account. FiveEggs does not upload other calendar contents to the developer. Your calendar provider may sync these events across devices. Turning sync off, signing out or uninstalling the app leaves events in place. Remove them in System Calendar before signing out if needed. Exporting an .ics file requires no calendar access. Keep the file private as it includes event titles, times, locations and notes.

When you save a teaching evaluation draft or submit an evaluation, your device sends the scores and comments directly to the university’s academic system. The university manages the saved content. The Developer does not receive or store your responses on a separate server.

When you open Campus ID Code, the App requests a code from the university or reuses a valid code held in memory. It can refresh the code before it expires. Anyone who obtains a valid code may be able to impersonate you.

**Diagnostic logs.** Debug and TestFlight builds record event times, feature names, request IDs, durations, outcomes and error types on your device for troubleshooting. The App keeps the latest 1,000 entries in memory. System logs may also retain events. In Diagnostic Logs you can view, search, clear, copy, export or share entries. The App does not automatically send these logs to the Developer. Review them before sharing. Clearing the in-app log leaves system logs and previously copied, exported or shared copies intact.

## 3. iCloud Data Sync

If you enable sync and your device allows iCloud access, some features may use Apple iCloud services, including CloudKit, to sync necessary App data to private cloud storage associated with your personal Apple Account. This keeps data consistent across devices.

CloudKit sync is on by default at first launch. It syncs the most recent student ID and sign-in time when enabled. The first seven items use CloudKit. Learning platforms, OTP and silent sign-in keys use iCloud Keychain. The Campus Card switch covers both credentials and the additional meter. Turning off CloudKit pauses meter sync but leaves Keychain sync enabled.

| Synced content | Scope |
| --- | --- |
| University timetable and academic calendar | University timetable and academic calendar |
| Custom courses | Courses you add or edit |
| Custom exams (off by default) | Exam name, term, time, campus, room, seat number, and record identifiers and timestamps for syncing changes and deletions |
| Settings | Appearance, theme palette, default class-schedule campus, and Live Activity switch |
| Cached content | The most recent results of grades, exams, credits, extracurricular credit records, training plans, library pages, and similar |
| IoT device account | Pangguai Life credentials and preferences, and UJing credentials (including the random device ID generated at sign-in), preferred building, followed floors and saved washers (device ID, store name, machine number and note) |
| Dorm electricity history and alerts (off by default) | Hashed identifiers for the university ID, card account and meter, query times, measured electricity and balance, alert switches and their edit times. Estimates, notification permissions, notification IDs and delivery times are excluded. |
| Campus Card (off by default) | iCloud Keychain syncs the saved card account, password, access and refresh tokens and recovery retry state. CloudKit syncs the second meter’s address, location identifiers and selection or removal time. Sync never changes the school default. |
| Learning platforms (off by default) | Sessions for all five platforms, automatic sign-in permissions for Chaoxing and Zhihuishu, the campus password used by Chaoxing and saved renewal credentials for WE Learn, Educg and PTA |
| Security token (OTP) | The OTP secret, synced through iCloud Keychain |
| Silent sign-in key | Newly registered software private keys and school binding identifiers, synced through iCloud Keychain |

Under Me → Privacy & Data, enable electricity history and alert sync for the same university ID on each device. Campus Card credential sync is not required. Only matching saved meters are merged. The latest reading for each Beijing day and the most recent alert preference are kept. Each merge retains that day and the previous 29 days. Cloud copies may remain longer without sync. Disabling sync, removing a meter or signing out does not automatically delete cloud history. Saving the same meter again with sync enabled can restore its readings and alert preferences. Devices authorize and schedule notifications independently.

Enable Campus Card for the same university ID on each trusted device. Meter sync also requires the main iCloud sync switch. Turning it off retains local and cloud copies. You can delete the cloud copy separately. Signing out of Campus Card while sync is enabled also deletes synced credentials. Removing the second meter syncs that removal. Signing out does not delete the CloudKit selection.

Enable learning platform sync on each trusted device using the same Apple Account and campus ID. iCloud Keychain syncs the items listed above. Other devices may sign in automatically. Campus single sign-on cookies, verification codes and Apple passwords are excluded. Apple sign-in to WE Learn and official PTA web sign-in sync only the session.

Automatic renewal is selected by default for SFLEP, Educg and PTA password sign-in. Deselect it to skip saving the password. Credentials are used only for the matching platform account. Session expiry does not clear renewal credentials. Additional verification may still be required.

Existing users must confirm the expanded scope under Privacy & Data → iCloud Keychain. Until then, Educg and PTA passwords and automatic campus sign-in permissions stay on this device. Existing synced sessions take precedence.

Signing out of a platform clears its session and revokes its automatic sign-in permission or renewal credentials, including synced items. The campus password is retained. Changes take effect on other devices after delivery. Turning off sync keeps local copies. Turning it off or signing out of campus keeps cloud records. After disabling sync you can delete cloud records separately without affecting local copies.

Before upload, IoT device account credentials are encrypted with a randomly generated key that syncs through iCloud Keychain. Another device must be signed in to the same Apple Account and receive the key before it can restore the credentials. You can control CloudKit sync on the sign-in screen or under Me → Privacy & Data → iCloud Sync, or turn items off individually. Turning off CloudKit sync does not delete data already synced to the cloud. Separate iCloud Keychain controls manage OTP and silent sign-in key sync independently of the CloudKit switch. Turning off sign-in key sync moves the current account’s private key and binding to device-only Keychain storage and removes their synchronized records; other devices may need to register again.

The App uses a private CloudKit database to sync the data described above except Campus Card credentials, learning platform credentials, OTP secrets and silent sign-in keys and does not publish it to a public database. The Developer does not use a separate backend to read, centrally collect, or use this private synced data. SMS codes and CAPTCHA answers never sync. Newly registered silent sign-in keys sync independently through iCloud Keychain by default and can be switched to device-only storage. Both modes support automatic renewal after the first device unlock following a restart. Existing device-bound keys require registration again to sync. Removing a synced key revokes its school registration and deletes the synced private key and binding.

You can manage the App’s iCloud access in the applicable device settings. Turning off sync may affect your experience across devices. Local features that do not require iCloud remain available.

Apple or the applicable regional service operator provides iCloud. Data storage locations and service terms may vary by account region, operator, and settings. If a cross-border transfer of personal information triggers additional legal obligations, the Developer will provide the required information, including details about the recipient, obtain any required separate consent, and fulfill other applicable legal obligations before the transfer.

For details on how iCloud handles data, see:

- [Apple Privacy Policy](https://www.apple.com/legal/privacy/)
- [iCloud Terms and Conditions](https://www.apple.com/legal/internet-services/icloud/)
- [Contact Apple About Privacy](https://www.apple.com/legal/privacy/contact/)

## 4. Third-Party Services and Disclosure

The App does not sell or rent your personal information or provide it to advertisers or data brokers.

When you choose to use a feature, your device may send relevant information to the following service providers:

| Service provider | Information | Purpose |
| --- | --- | --- |
| [Relevant Wuhan University of Science and Technology systems](https://www.wust.edu.cn/) | Campus authentication and session information, network data, queries, evaluation scores and comments | Authenticate your account, issue a Campus ID Code, retrieve academic, extracurricular, library and shuttle information, and save or submit evaluations |
| University Campus Card system | University ID, card password, CAPTCHA, tokens, room and meter details, transaction filters, payment settings, cardholder name and ID, pickup location and phone | Sign in, renew sessions, check balances and transactions, set a default meter, change limits and facial payment status, and search or submit found-card records |
| [Chaoxing](https://homewh.chaoxing.com/html/agree/privacyPolicy.html) | Campus single sign-on result, Chaoxing session cookies, course and task queries. The campus password is submitted to the university sign-in service. | Retrieve course assignments, AI practice and exams |
| [PTA](https://pintia.cn/) | Separate account, password and session cookies. Verification is available on the official site. Saved renewal passwords can sync as described in Section 3. Web sign-in saves only the session. Account and session sync is optional. Problem sets are encrypted and cached locally only. | Retrieve Wuhan University of Science and Technology problem sets |
| [Educg](https://www.educg.net/) | Separate account, password, verification code and session cookies. The App reads the CAPTCHA on device and does not save the code. Automatic sign-in saves your password in Keychain. The session and saved password may sync as described in Section 3. The encrypted task cache stays on this device. | Sign in and retrieve homepage tasks |
| [SFLEP WE Learn](https://qr.sflep.com/privacy.html) | SFLEP email or phone number, separate password and any required verification codes, or the Apple authorization result. Pending tasks are encrypted and cached on this device. Sessions are saved in Keychain. Local automatic sign-in and password sync have separate controls. | Sign in and retrieve pending tasks |
| [Zhihuishu](https://login.zhihuishu.com/privacyPolicy) | Student ID, campus authentication result and session data. With your permission, the app can use campus single sign-on for automatic sign-in. Sign out of Zhihuishu to revoke permission. | Sign in and retrieve course assignments and exams |
| [Pangguai Life (胖乖生活, IoT device service)](https://www.qiekj.com/) | Mobile phone number, verification codes, sign-in credentials, order and device information | Query, start, and settle drinking water, laundry, and shower devices |
| [UJing](https://wx.zhinengxiyifang.cn/static/user-agreement/app2.0/20261103/ujing_privacy_policy.html) | Phone number, SMS code, random device identifier, sign-in credential, search coordinates, store ID, personal orders and device information | Scan washer codes, look up programs, place orders and verify payment. The QR content is sent to UJing and is not stored in the device list. After a successful scan, the washer ID, store name and machine number are automatically saved locally. These details and your optional note can sync under IoT Device Accounts. When you confirm Bluetooth start, the app matches the washer locally and sends its identifier and status data to UJing for start commands. Find nearby laundry rooms, availability, order history and wash progress. Credentials are encrypted locally and can sync in encrypted form under IoT Device Accounts. Phone numbers and SMS codes are neither stored nor synced by the app. |
| [Life798 (慧生活798)](https://cloud.hnkzy.com/h5/#/pages/app/clause) | Phone number, CAPTCHA answer and request identifier, SMS code, sign-in token, dispenser ID, device status and payment method | Sign in, check status and settle charges. CAPTCHA recognition runs locally. Credentials stay encrypted on this device until sign-out. Confirming use may trigger a charge under an existing Alipay agreement without further confirmation. |
| [Alipay SDK (iOS)](https://opendocs.alipay.com/open/54/01g6qm) | Signed order, payment result, resettable device identifier, basic device and network information | Process payments, prevent fraud, meet legal obligations and optimize network connections. Alipay retains data as necessary for these purposes and as required by law. FiveEggs does not receive your payment password. |
| [Alipay Mini Programs](https://render.alipay.com/p/c/180021120000000653/index.html?agreementId=AG01000912) | Life798 or Ujing Mini Program ID and destination page, plus the QR link containing the dispenser ID when opening Life798 from a scan | Open the selected service or let you review and pay for an order |
| Apple or the applicable regional iCloud service operator | App data enabled for sync and technical information necessary to provide the service | Cloud storage and cross-device sync |

**Provider contacts**

- UJing (无锡小净共享网络科技有限公司) 400-829-8293
- Life798 (长沙云多啦信息技术有限公司) 400-868-8798
- [Alipay payments](https://render.alipay.com/p/yuyan/180020010001196791/preview.html?agreementId=AG00000132) (支付宝支付科技有限公司) 95188

For university and platform contacts, follow the links above. For Apple, see Section 3.

Where the law requires notice and consent before providing information to another personal information processor, the App will fulfill those obligations, except where disclosure is required by law.

## 5. Data Retention and Deletion

Signing out of campus clears the local campus session. The encrypted campus password remains until you successfully sign in to a different non-demo account or clear the relevant local data. Educg, PTA and WE Learn sessions may remain available for your next sign-in with the same student ID. To remove them, sign out of each platform under Settings → Learning Platforms. See Section 3 for retention and deletion of synced credentials. Cached academic information, personal settings, and user-created data are retained for as long as necessary to provide the relevant features. You may request deletion as permitted by law.

Synced iCloud data may remain in your private cloud storage until you delete it through the applicable data management features. Turning off sync, signing out of your campus account, or uninstalling the App may leave previously synced cloud data in place. These actions do not delete information independently stored by university systems.

Clearing the cache under Me → Privacy & Data → Cache Settings removes only this device's cache and keeps cloud data. Data another device fetches afterwards still syncs here, but the cleared older cache is not downloaded back to this device automatically. Clear All Synced Caches clears the local cache first and queues deletion of cloud caches and cached university schedules. After iCloud confirms the request, other devices clear the corresponding old caches when they sync.

You can use the applicable App or operating system features to clear local data or manage iCloud data. If you cannot do so yourself, use the contact details in this Policy to submit a request. Deleting cloud data may affect other devices. Please confirm before proceeding.

If you contact the Developer, the email address, issue description, and other information you provide will be used only to respond to inquiries, feedback, and requests to exercise your rights. The Developer will cease retaining that information for these purposes once the matter is resolved, unless the law requires otherwise. Please do not include campus passwords or verification codes in feedback.

## 6. Information Security

The Developer will take reasonable technical and organizational measures appropriate to the risks of processing to protect personal information against unauthorized access, disclosure, alteration, or loss.

All network communications and electronic storage carry some risk. In the event of a personal information security incident, the Developer will take remedial action and fulfill applicable notification obligations as required by law.

## 7. Your Personal Information Rights

As permitted by law, you may request access to, copies of, corrections to, additions to, or deletion of your personal information. You may also restrict or object to processing, withdraw consent, and request an explanation of the rules governing processing.

You may exercise your rights by stopping use of the relevant feature, signing out of your campus account, disabling iCloud sync, or contacting the Developer. Withdrawing consent does not affect the lawfulness of processing based on consent before withdrawal.

For information independently processed by university systems or Apple, you may contact the corresponding service provider. The Developer will handle requests within their responsibility as required by law and verify your identity to the extent reasonably necessary.

## 8. Protection of Minors

The App is primarily intended for university students. Children under 14 may use services that involve processing their personal information only with guardian consent and once the specific safeguards required by law are in place. Other minors should use the App under their guardian’s guidance as required by applicable law.

## 9. Policy Updates

The Developer may update this Policy in response to changes in features, technology, or legal requirements. If there is a material change to the purposes or methods of processing or to the types of personal information processed, you will receive prominent notice and any required consent will be obtained again in accordance with the law.

## 10. Contact

For privacy questions, complaints, or requests concerning your personal information rights, contact the Developer:

- Developer: Enming Cao
- Email: caoenming520@icloud.com

You may also file a complaint or report with the competent personal information protection authority in accordance with the law.
