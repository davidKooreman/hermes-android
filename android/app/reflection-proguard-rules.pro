# The app reaches LocalRuntimeBridge only by Class.forName / getMethod.
# R8 otherwise renames it and the release build reports local Hermes as unsupported.
-keep class com.hermesagent.ares.localruntime.LocalRuntimeBridge { *; }
