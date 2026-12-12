# Cutiezy Listener for Android

Flutter UI with a small native Android `NotificationListenerService`. Native Android is used only for the platform notification callback and the MethodChannel bridge; GitHub Actions builds the complete APK.

## Build from GitHub Actions

Push this folder and `.github/workflows/android-listener-apk.yml` to the repository, then open **Actions → Build Android Listener APK → Run workflow**. Download the `cutiezy-listener-apk` artifact when the workflow finishes. The APK is built for direct testing/sideloading; no Play Store signing key is included.

## User setup

1. Install the APK on the Android phone that receives bank/e-wallet notifications.
2. Tap **Hubungkan melalui browser**, sign in to Cutiezy, and tap the `cutiezy://auth` handoff button.
3. Select the installed bank/e-wallet app. Notification access is not opened at installation or login; the app first shows a consent explanation, and Android Settings opens only after the user chooses to continue and grant the access.
4. Start a check with the exact incoming amount. The phone must remain on with internet access and the selected app must post a readable incoming-payment notification.

The app does not request the phone unlock PIN, bank PIN, OTP, or password. The user unlocks the device manually if Android hides notification content on the lock screen. The user token is encrypted using an AES key held in Android Keystore. Notification text is parsed on-device and is not sent to the server; only a matching amount, source package, timestamp, and opaque deduplication hash are sent.

## Server watchdog

Add a cPanel cron job to run `cron/notification-listener-watchdog.php` every five minutes. It sends a Telegram message when an enabled phone has missed its heartbeat for 15 minutes. A phone powered off or without internet cannot send an immediate signal; the next cron run reports it after the threshold.
