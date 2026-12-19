StreamMax Android notification small icon

Copy all drawable-* folders into android/app/src/main/res/
Then set the FCM default notification icon in AndroidManifest.xml:
<meta-data android:name="com.google.firebase.messaging.default_notification_icon" android:resource="@drawable/ic_stat_streammax" />

Use white monochrome icon with transparent background. Keep the existing launcher icon unchanged.
