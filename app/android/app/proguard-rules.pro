# Extra R8 rules for the release build (Flutter's Gradle plugin adds this file when it exists).

# WorkManager (ShareWorker) keeps its queue in a Room database that Room creates by reflection through the
# generated class's empty constructor. The Room version WorkManager 2.10 brings keeps the class but not that
# constructor under R8's full mode, and the release app then crashed at launch
# (NoSuchMethodException: androidx.work.impl.WorkDatabase_Impl.<init>).
-keep class * extends androidx.room.RoomDatabase { <init>(); }

# WorkManager finds a queued job's worker by class name, which it stores, so keep the name stable across updates.
-keep class app.spotlist.spotlist.ShareWorker { public <init>(android.content.Context, androidx.work.WorkerParameters); }
