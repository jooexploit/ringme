# Ringme keep rules (R8). Flutter + plugins ship their own consumer
# rules; these cover our entry points referenced from the manifest /
# method channel so shrinking can never strip them.
-keep class tech.apishoky.ringme_app.** { *; }
-keep class io.flutter.** { *; }
-dontwarn io.flutter.**
