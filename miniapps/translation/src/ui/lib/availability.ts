import {sottoOnly} from "../../shared/release"

/**
 * Plain-language text for the host's translation-unavailable reasons. Without
 * it the app shows nothing at all: no microphone, no text, no hint why.
 */
export interface AvailabilityNotice {
  message: string
  /** True when the fix is in this app's Settings (engine or Gemini key). */
  openSettings: boolean
}

export function availabilityNotice(
  reason: string | null | undefined,
  offlineOnly: boolean = sottoOnly,
): AvailabilityNotice | null {
  if (!reason) return null
  if (offlineOnly) {
    switch (reason) {
      case "local-translation-model-missing":
        return {
          message:
            "On-device translation model missing. The model for this language is not on this device yet — translation stays offline.",
          openSettings: false,
        }
      case "local-stt-model-missing":
        return {
          message:
            "On-device speech model missing. The offline speech model is not on this device yet — translation stays offline.",
          openSettings: false,
        }
      default:
        return {message: "On-device translation is unavailable. Reopen Translation to try again.", openSettings: false}
    }
  }
  switch (reason) {
    case "gemini-no-key":
    case "cloud-speech-disabled":
      return {message: "Translation needs your Gemini API key. Add it in Settings.", openSettings: true}
    case "android-local-translation-unavailable":
      return {
        message: "On-Device translation on Android covers English and Mandarin (Taiwan). Choose Gemini Live in Settings for other languages.",
        openSettings: true,
      }
    case "local-stt-model-missing":
      return {
        message: "Downloading on-device speech model. You can also add a Gemini API key in Settings.",
        openSettings: true,
      }
    case "local-translation-model-missing":
      return {
        message: "On-device translation model is missing for this language. Download the model or choose a cloud engine in Settings.",
        openSettings: true,
      }
    case "gemini-offline":
      return {message: "Gemini Live needs an internet connection.", openSettings: false}
    case "gemini-unavailable":
      return {message: "Gemini Live could not start. Check your connection and API key.", openSettings: true}
    case "translation-engine-in-use":
      return {message: "Another app is using a different translation engine.", openSettings: false}
    default:
      return {message: `Translation is unavailable (${reason}).`, openSettings: false}
  }
}
