const {resolveAndroidPackageName} = require("./scripts/android-package-name.cjs")

// Easy2See collects no telemetry, so its Android build leaves Firebase out, as
// plugins/ios-easy2see-pods.ts does for iOS. The SDK alone adds the Ad Services permissions
// and the install-referrer service, which Google Play asks an advertising ID declaration for.
const easy2SeeDependencies =
  process.env.EASY2SEE === "1"
    ? {
        "@react-native-firebase/app": {platforms: {android: null}},
        "@react-native-firebase/analytics": {platforms: {android: null}},
      }
    : {}

module.exports = {
  project: {
    android: {
      packageName: resolveAndroidPackageName(),
    },
    ios: {},
  },
  dependencies: easy2SeeDependencies,
}
