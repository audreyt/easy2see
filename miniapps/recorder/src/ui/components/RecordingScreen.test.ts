import {describe, expect, it} from "bun:test"
import {createElement} from "react"
import {renderToStaticMarkup} from "react-dom/server"

import {RecordingScreen} from "./RecordingScreen"

describe("RecordingScreen microphone label", () => {
  for (const [micSource, label] of [
    ["glasses", "Glasses mic"],
    ["phone", "Phone mic"],
    [undefined, "Microphone"],
    ["", "Microphone"],
    ["bluetooth", "Microphone"],
  ] as const) {
    it(`shows ${label} for source ${String(micSource)}`, () => {
      const html = renderToStaticMarkup(
        createElement(RecordingScreen, {
          view: "audio",
          onViewChange: () => {},
          status: {recordingId: "test", startedAt: 1, ms: 0, bytes: 44, level: 0, micSource},
          levels: [],
          transcript: "",
          transcriptLang: "",
          paused: false,
          stopping: false,
          onPause: () => {},
          onResume: () => {},
          onStop: () => {},
          onCancel: () => {},
        }),
      )
      const microphoneRow = html.match(/<p\b[^>]*>[\s\S]*?<\/p>/)?.[0]
      expect(microphoneRow?.replace(/<[^>]*>/g, "")).toBe(label)
    })
  }
})
