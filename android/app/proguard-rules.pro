# Keep JNA & UniFFI bindings intact
-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-keep class uniffi.** { *; }

# Keep WorkManager worker constructors
-keep class md.th0rgal.foliophotos.data.DcimBackupWorker { *; }
