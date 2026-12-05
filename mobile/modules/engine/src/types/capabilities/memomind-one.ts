/**
 * MemoMind One hardware capabilities.
 *
 * Text, teleprompter, and translation use MemoMind's public GM commands on
 * stock firmware. The BLE microphone stream is not opened yet: capture stays
 * on the phone. Web Bridge bitmaps are not advertised, because stock firmware
 * presents them only while a plugin is running.
 */

import type {Capabilities} from "../hardware"

export const memoMindOne: Capabilities = {
  modelName: "MemoMind One",
  hasCamera: false,
  camera: null,
  hasDisplay: true,
  display: {
    // Firmware screen height and optical distance are levels 0–8.
    // That optical range is the product's roughly 1–5 m virtual depth.
    position: {depth: {min: 0, max: 8}, height: {min: 0, max: 8}},
    count: 1,
    isColor: false,
    color: "monochrome",
    canDisplayBitmap: false,
    // 640×350 is the panel. The scene canvas is the 600×350 Studio area.
    resolution: {width: 640, height: 350},
    maxTextLines: 10,
    adjustBrightness: true,
    width: 600,
    height: 350,
    // Native teleprompter and translation are full-page text, not a free canvas.
    canPosition: false,
    partialUpdate: false,
    intensityLevels: 16,
  },
  hasMicrophone: true,
  microphone: {
    count: 1,
    hasVAD: false,
  },
  hasSpeaker: true,
  speaker: {
    count: 1,
  },
  hasIMU: true,
  imu: {headUpAngle: {min: 0, max: 60}},
  hasButton: true,
  button: {
    count: 1,
    buttons: [
      {
        type: "swipe1d",
        events: ["press", "swipe_up", "swipe_down"],
        isCapacitive: true,
      },
    ],
  },
  hasLight: false,
  light: null,
  power: {
    hasExternalBattery: false,
  },
  hasWifi: false,
  hasOta: false,
}
