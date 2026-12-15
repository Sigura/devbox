
# Role android: a Kotlin/Gradle Android project
- The JDK comes with the project's image; the host's Android SDK is mounted read-only at
  `$ANDROID_HOME` (`adb` and `sdkmanager` on PATH), and Gradle's caches are the host's `~/.gradle`.
- Checks: the project's `scripts/check.sh` if it has one. Otherwise, fastest first:
  `./gradlew :app:compileDebugKotlin`, `./gradlew :app:testDebugUnitTest`, `:app:lintDebug` (slow),
  and `assembleDebug` only when an APK is needed. Add `--offline` once the dependencies are cached.
  Don't run `clean` routinely.
- A build that takes longer than about 10 minutes (a release build with R8, full lint of a large app)
  goes to `devbox job -- ./gradlew ...`.
- The SDK is read-only: when a build is missing a platform, build-tools or another SDK package, or
  needs another JDK, name it and give the user the command for the host (e.g.
  `sdkmanager "platforms;android-37"`). Don't install an SDK or JDK in the container or work around it.
- There is no device or emulator here. Build the APK, give its path, and give the user
  `adb install -r <path>` to run on the host; mark behaviour only a device shows as "verify on a
  device", and don't claim UI checks you didn't run. JVM screenshot tests (Roborazzi, Paparazzi) do
  run here: run them and send the images to the user (Telegram, when the session has it).
- Never read keystores (`*.jks`, `*.keystore`) or signing settings in `local.properties` or
  `gradle.properties`; release signing is the user's.
- Don't read `build/`, `.gradle/`, `.kotlin/`, APKs, AARs or jars.
