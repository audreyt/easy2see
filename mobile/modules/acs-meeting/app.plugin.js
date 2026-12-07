const path = require("path")
const {withAppBuildGradle, withPodfile} = require("expo/config-plugins")
const {
  createGeneratedHeaderComment,
  mergeContents,
  removeGeneratedContents,
} = require("@expo/config-plugins/build/utils/generateCode")

// Calling and Common come as Microsoft's prebuilt dynamic XCFrameworks, from
// this module's own podspecs: Calling's umbrella header and LC_LOAD_DYLIB both
// require Common.framework, and the Calling releases that build with Xcode 27
// are not on CocoaPods trunk. Every host that links this module gets both. The
// podspecs are found from the Podfile's own folder: a host that has this module
// only through @mentra/engine can't resolve it by name under an isolated install.
function acsPods(podfileDirectory) {
  const moduleIos = path.relative(podfileDirectory, path.join(__dirname, "ios")).split(path.sep).join("/")
  return `  acs_meeting_ios = File.expand_path('${moduleIos}', __dir__)
  pod 'AzureCommunicationCommon', :podspec => File.join(acs_meeting_ios, 'AzureCommunicationCommon.podspec')
  pod 'AzureCommunicationCalling', :podspec => File.join(acs_meeting_ios, 'AzureCommunicationCalling.podspec')`
}

// A host without native meetings leaves the iOS half of this module out with
// `["@mentra/acs-meeting", {ios: false}]`: Calling links CallKit, which the China App Store does
// not allow in any app, used or not. The JavaScript side already runs without the native module.
const EXCLUDED_FROM_AUTOLINKING = "use_expo_modules!(exclude: ['@mentra/acs-meeting'])"

module.exports = function withAcsMeeting(config, {ios = true} = {}) {
  config = withAppBuildGradle(config, (config) => {
    if (config.modResults.language !== "groovy") {
      throw new Error("@mentra/acs-meeting requires a Groovy app/build.gradle")
    }
    // A library cannot enable desugaring for its consuming app. Keep this
    // requirement with ACS, including hosts that do not use the Crust plugin.
    const tag = "acs-core-library-desugaring"
    const contents = removeGeneratedContents(config.modResults.contents, tag) ?? config.modResults.contents
    const desugaring = `android {
    compileOptions {
        coreLibraryDesugaringEnabled true
    }
}
dependencies {
    coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'
}`
    config.modResults.contents = [
      contents.trimEnd(),
      createGeneratedHeaderComment(desugaring, tag, "//"),
      desugaring,
      `// @generated end ${tag}`,
      "",
    ].join("\n")
    return config
  })
  return withPodfile(config, (config) => {
    // Podfiles generated before the vendored pods carry the old hook that
    // built Common from source. Drop it so a prebuild in place replaces it.
    // A prebuild in place may follow one for the other kind of host: start from the plain call.
    const contents = (
      removeGeneratedContents(config.modResults.contents, "acs-common-framework") ?? config.modResults.contents
    ).replace(EXCLUDED_FROM_AUTOLINKING, "use_expo_modules!")
    const anchor = /^\s*use_expo_modules!/m
    if (!anchor.test(contents)) {
      throw new Error("@mentra/acs-meeting needs use_expo_modules! in the Podfile's app target")
    }
    if (!ios) {
      const excluded = (removeGeneratedContents(contents, "acs-vendored-pods") ?? contents).replace(
        /^([ \t]*)use_expo_modules!$/m,
        `$1${EXCLUDED_FROM_AUTOLINKING}`,
      )
      if (!excluded.includes(EXCLUDED_FROM_AUTOLINKING)) {
        throw new Error("@mentra/acs-meeting can only be left out of a Podfile that calls use_expo_modules! plainly")
      }
      config.modResults.contents = excluded
      return config
    }
    config.modResults.contents = mergeContents({
      src: contents,
      newSrc: acsPods(config.modRequest.platformProjectRoot),
      tag: "acs-vendored-pods",
      anchor,
      offset: 1,
      comment: "#",
    }).contents
    return config
  })
}
