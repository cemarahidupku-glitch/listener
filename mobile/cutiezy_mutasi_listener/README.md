# Cutiezy Listener for Android

Flutter UI with a small native Android `NotificationListenerService`. Native Android is used only for the platform notification callback and the MethodChannel bridge; GitHub Actions builds the complete APK.

## Build from GitHub Actions

Push this folder and `.github/workflows/android-listener-apk.yml` to the repository, then open **Actions → Build Android Listener APK → Run workflow**. Download the `cutiezy-listener-apk` artifact when the workflow finishes. The APK is built for direct testing/sideloading; no Play Store signing key is included.

## User setup

1. Install the APK on the Android phone that receives bank/e-wallet notifications.
2. Tap **Hubungkan melalui browser**, sign in to Cutiezy, and tap the `cutiezy://auth` handoff button.
3. Select the installed bank/e-wallet app. Notification access is not opened at installation or login. The app explains the access first and opens Android Settings only after the user chooses to continue.
4. Tap **Siapkan perangkat**. This registers the phone; it does not start a mutasi request or read notification content.
5. On the website, open **Mutasi → Listener Mutasi**, choose the saved mutasi account, and tap **Mulai tes mutasi**. A member API can also create a request. After the request is active, send a small incoming test transfer.

The app checks the server for a live request before reading notification content. It checks again immediately before reading each notification, and only monitors the selected app. During an active request, notification text is sent over HTTPS to Cutiezy for AI parsing; raw text is not stored. OTP/security-code notifications are filtered. Only a successfully parsed incoming transaction is saved in the existing mutasi system. The request expires after 30 minutes or ends when a transaction is recorded.

The app does not request the phone unlock PIN, bank PIN, OTP, or password. The user unlocks the device manually if Android hides notification content on the lock screen. The user token is encrypted using an AES key held in Android Keystore.

## Server watchdog

Add a cPanel cron job to run `cron/notification-listener-watchdog.php` every five minutes. It sends a Telegram message when an enabled phone has missed its heartbeat for 15 minutes. A phone powered off or without internet cannot send an immediate signal; the next cron run reports it after the threshold.
