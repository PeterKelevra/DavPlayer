# libVLC usa JNI: conservar sus clases.
-keep class org.videolan.libvlc.** { *; }
-dontwarn org.videolan.**
# kotlinx.serialization
-keepattributes *Annotation*, InnerClasses
-keepclassmembers class com.davplayer.** { *** Companion; }
-keepclasseswithmembers class com.davplayer.** { kotlinx.serialization.KSerializer serializer(...); }
-keep,includedescriptorclasses class com.davplayer.**$$serializer { *; }
-dontwarn org.slf4j.**
