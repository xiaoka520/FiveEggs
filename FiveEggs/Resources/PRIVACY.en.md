# FiveEggs Privacy Policy

**Last updated:** December 16, 2026

**Effective date:** December 16, 2026

FiveEggs (the “App”) is independently developed and maintained by Enming Cao (the “Developer”) to help Wuhan University of Science and Technology students access and manage campus information.

This Policy explains how the App processes, transfers, stores, and protects your personal information and how you can manage that data. The App does not require a separate FiveEggs account. This Policy applies to FiveEggs and related services released by the Developer. Versions modified or distributed by third parties may handle data differently. The App’s open-source status does not make users’ personal information public.

## 1. Information We Process and Why

When you choose to use a feature, the App may process the information below. The scope depends on the features you enable.

| Category | Information that may be processed | Purpose |
| --- | --- | --- |
| Authentication | Student ID number, campus account, password, mobile phone number, verification codes, cookies, and session credentials | Authenticate your campus account and keep you signed in |
| Student profile | Name, student ID number, school or college, major, class group, and profile photo | Display your student profile |
| Academic information | Course timetables, academic calendar, exam schedules, grades, credit progress, training plans, library loans, and campus shuttle queries | Access campus information, manage schedules, and view data offline |
| Learning platforms | Platform account, authentication data, course names, assignments, exams, deadlines and completion status | Sign in and display pending tasks |
| Campus service account | Sign-in credentials, orders, and followed devices for the IoT device service (drinking water, laundry, showers) | Check device status, orders, and settlements |
| Security token | One-time password (OTP) secret | Generate verification codes at sign-in |
| User-created data | Custom courses, App preferences, and settings | Personalize features and sync across devices |
| Device permissions | Camera (scan device QR codes), location (recommend nearby laundry rooms), biometrics (Face ID / Touch ID, on-device verification only) | Each is used only when you choose the feature |
| Network communications | IP address and necessary network requests and protocol data | Establish connections and complete service requests |

The App processes information only as necessary to provide the relevant features. Optional features are available at your discretion. If you do not provide required authentication information, the corresponding campus services may be unavailable. Features that do not require that information remain available.

Where information qualifies as sensitive personal information under applicable law, the App processes it only for a specific purpose and when strictly necessary. The App applies appropriate safeguards, explains the need for processing and its impact on your rights and interests, and obtains separate consent as required by law. Disclosure of authentication credentials can lead to unauthorized access. Keep your devices and accounts secure.

## 2. Data Transfers and Local Storage

The App relies primarily on client-side processing. When you use campus services, your device sends the relevant authentication information and queries directly to the relevant university systems or third-party services. After you sign in to a learning platform in Settings, the app can refresh and cache your tasks automatically. The Chaoxing task cache follows your cache sync setting. Zhihuishu, WE Learn and Educg tasks stay on this device.

The Developer does not use servers under their control to receive or centrally store your campus account details, password, or academic information.

To keep you signed in, provide offline access, and save settings, the App may retain necessary login credentials, student information, cached academic information, and user-created content on your device. The campus password, session credentials, student profile, and academic caches are encrypted with a key protected by the device keychain. The App marks its academic cache directory for exclusion from device backups. Custom courses and some settings are saved in app preferences and follow your system backup settings. Verification codes are used only for the corresponding authentication request and are not retained as long-term App data. Your saved campus password supports automatic sign-in. Signing out clears campus session credentials and keeps your campus password encrypted on this device. The App deletes the previous local campus password when you successfully sign in to a different non-demo account. Entering demo mode or failing to sign in leaves the password unchanged.

The App does not use this information for commercial advertising, user profiling, or cross-app tracking.

## 3. iCloud Data Sync

If you enable sync and your device allows iCloud access, some features may use Apple iCloud services, including CloudKit, to sync necessary App data to private cloud storage associated with your personal Apple Account. This keeps data consistent across devices.

CloudKit sync is on by default at first launch. It syncs the most recent student ID and sign-in time when enabled. The first five items below use CloudKit and can be switched off individually. The last three use independent iCloud Keychain settings that remain in effect when CloudKit is off.

| Synced content | Scope |
| --- | --- |
| University timetable and academic calendar | University timetable and academic calendar |
| Custom courses | Courses you add or edit |
| Settings | Appearance, theme palette, default class-schedule campus, and Live Activity switch |
| Cached content | The most recent results of grades, exams, credits, training plans, library pages, and similar |
| IoT device account | Sign-in credentials and preferences for the device service (drinking water, laundry, showers) |
| Learning platforms (off by default) | Chaoxing, Zhihuishu and WE Learn sessions and credentials, plus the Educg account and session |
| Security token (OTP) | The OTP secret, synced through iCloud Keychain |
| Silent sign-in key | Newly registered software private keys and school binding identifiers, synced through iCloud Keychain |

Enable learning platform sync separately on each device using the same Apple Account and campus account. It syncs the saved campus password used for Chaoxing single sign-on, platform sessions and verified Zhihuishu and SFLEP credentials. Apple sign-in syncs only the WE Learn session. The app never stores your Apple password. Campus single sign-on cookies and permission for automatic Zhihuishu sign-in stay local. A valid session may allow access without a password on another device. After expiry, Zhihuishu may use a saved Zhihuishu or campus password with local permission. WE Learn may use saved credentials for the same SFLEP account. Apple sign-in may require authorization again.

Local automatic sign-in is selected by default on the Zhihuishu, SFLEP and Educg password forms. You can turn it off before signing in. When enabled, the App saves the account and password in this device’s Keychain after successful sign-in for the same campus and platform accounts. Signing out of the platform or successfully switching campus accounts deletes the corresponding local password. The local Educg password is retained if the session expires or automatic verification fails. Sign out of Educg in Learning Platforms settings to remove it. Turning off learning platform sync alone does not disable local automatic sign-in.

Turning on learning platform sync in this version includes Educg. If sync was already on in an earlier version, choose “Include Educg account and session in sync” in iCloud Sync settings. Only the Educg account and session cookies sync. When enabled, the App uses an existing synced session for that student ID if available. Otherwise it adds the local session to iCloud Keychain.

Turning off learning platform sync keeps local copies of synced sessions. Turning it off or signing out of campus leaves synced records in place. After turning it off you can delete synced records for this student ID on the same settings page. Local copies remain available. Signing out of Educg clears its local task cache and removes its synced session if Educg sync is enabled. Signing out of Chaoxing with sync enabled removes its synced session and retains your campus password. Signing out of Zhihuishu or WE Learn with sync enabled removes that platform’s synced session and separate credentials.

Before upload, IoT device account credentials are encrypted with a randomly generated key that syncs through iCloud Keychain. Another device must be signed in to the same Apple Account and receive the key before it can restore the credentials. You can control CloudKit sync on the sign-in screen or in "iCloud Sync" in App settings, or turn items off individually. Turning off CloudKit sync does not delete data already synced to the cloud. Separate iCloud Keychain controls manage OTP and silent sign-in key sync independently of the CloudKit switch. Turning off sign-in key sync moves the current account’s private key and binding to device-only Keychain storage and removes their synchronized records; other devices may need to register again.

The App uses a private CloudKit database to sync the data described above except learning platform credentials, OTP secrets and silent sign-in keys and does not publish it to a public database. The Developer does not use a separate backend to read, centrally collect, or use this private synced data. SMS codes and CAPTCHA answers never sync. Newly registered silent sign-in keys sync independently through iCloud Keychain by default and can be switched to device-only storage. Both modes support automatic renewal after the first device unlock following a restart. Existing device-bound keys require registration again to sync. Removing a synced key revokes its school registration and deletes the synced private key and binding.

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
| Relevant Wuhan University of Science and Technology systems | Campus authentication information, query parameters, and network and session information | Authenticate your account; retrieve student and academic data, library and shuttle information |
| Chaoxing | Campus single sign-on result, Chaoxing session cookies, course and task queries. The campus password is submitted to the university sign-in service. | Retrieve course assignments, AI practice and exams |
| Educg | Separate account, password, verification code and session cookies. The App reads the CAPTCHA on device and does not save the code. Only if you opt into automatic sign-in is your Educg password saved in the device-only Keychain. The Keychain session may sync as described in Section 3. The encrypted task cache stays on this device. | Sign in and retrieve homepage tasks |
| SFLEP WE Learn | SFLEP email or phone number, separate password and any required verification codes, or the Apple authorization result. Pending tasks are encrypted and cached on this device. Sessions are saved in Keychain. Local automatic sign-in and password sync have separate controls. | Sign in and retrieve pending tasks |
| Zhihuishu | Student ID, Zhihuishu password, verification and session data. With your permission, the app can use your saved academic password for automatic sign-in. Sign out of Zhihuishu to revoke permission. | Sign in and retrieve course assignments and exams |
| IoT device service operator | Mobile phone number, verification codes, sign-in credentials, order and device information | Query, start, and settle drinking water, laundry, and shower devices |
| Apple or the applicable regional iCloud service operator | App data enabled for sync and technical information necessary to provide the service | Cloud storage and cross-device sync |

University services, learning platforms and the IoT device service handle information under their own rules and applicable law. You can find contact information for the relevant departments on the [Wuhan University of Science and Technology website](https://www.wust.edu.cn/). Apple’s contact information is listed in Section 3.

Where the law requires notice and consent before providing information to another personal information processor, the App will fulfill those obligations, except where disclosure is required by law.

## 5. Data Retention and Deletion

Signing out of campus clears the local campus session. The encrypted campus password remains until you successfully sign in to a different non-demo account or clear the relevant local data. Educg and WE Learn sessions may remain available for your next sign-in with the same student ID. To remove them, sign out of each platform under Settings → Learning Platforms. See Section 3 for retention and deletion of synced credentials. Cached academic information, personal settings, and user-created data are retained for as long as necessary to provide the relevant features. You may request deletion as permitted by law.

Synced iCloud data may remain in your private cloud storage until you delete it through the applicable data management features. Turning off sync, signing out of your campus account, or uninstalling the App may leave previously synced cloud data in place. These actions do not delete information independently stored by university systems.

Clearing the cache in "Cache Settings" removes only this device's cache and keeps cloud data. Data another device fetches afterwards still syncs here, but the cleared older cache is not downloaded back to this device automatically. Clear All Synced Caches clears the local cache first and queues deletion of cloud caches and cached university schedules. After iCloud confirms the request, other devices clear the corresponding old caches when they sync.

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
