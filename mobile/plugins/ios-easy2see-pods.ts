import {ConfigPlugin, withPodfile} from "expo/config-plugins"

// Firebase's own RN config registers an iOS script phase. Exclude both
// packages in Expo's resolver before CocoaPods sees their podspecs.
const withEasy2SeePods: ConfigPlugin = (config) =>
  withPodfile(config, (config) => {
    const anchor = "  config = use_native_modules!(config_command)"
    const exclusion = `  config_command += ['--exclude', '@react-native-firebase/app', '@react-native-firebase/analytics']`
    const podfile = config.modResults.contents
    if (!podfile.includes(anchor)) throw new Error("Easy2See: missing iOS autolinking command")
    if (!podfile.includes(exclusion)) {
      config.modResults.contents = podfile.replace(anchor, `${exclusion}\n${anchor}`)
    }
    return config
  })

export default withEasy2SeePods
