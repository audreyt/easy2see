import {describe, expect, mock, test} from "bun:test"

import {CaptionsFormatter} from "../../core/CaptionsFormatter"
import {TranslationController} from "./TranslationController"

type CapturedRenderEl = {
  type?: string
  id?: string
  box?: {x: number; y: number; w: number; h: number}
  text?: string
  spokenChars?: number
  upcoming?: string
  secondary?: string
  style?: Record<string, unknown>
}

function bandOf(frame: CapturedRenderEl[] | undefined, id: string): CapturedRenderEl | undefined {
  return frame?.find((el) => el.id === id)
}

/** Mock session that captures translation handlers and glasses render elements. */
function makeDisplayController(arg?: string | {stored?: Record<string, string>; offlineOnly?: boolean}) {
  let translationHandler: ((data: unknown) => void) | undefined
  let transcriptionHandler: ((data: unknown) => void) | undefined
  let audioHandler: ((d: {data: string; sampleRate?: number; format?: string}) => void) | null = null
  const renders: string[] = []
  const renderedElements: CapturedRenderEl[] = []
  const frames: CapturedRenderEl[][] = []
  const uiSends: Array<{channel: string; payload: Record<string, unknown>}> = []
  const storage = new Map<string, string>(
    Object.entries(typeof arg === "string" ? {targetLanguage: arg} : (arg?.stored ?? {})),
  )
  const targets: string[] = []
  const subscribeOptions: Array<Record<string, unknown> | undefined> = []
  const lifecycle = new Map<string, () => void>()
  const blobFiles = new Map<string, {opts: Record<string, unknown>; bytes: number[]; committed: Record<string, unknown> | null; aborted: boolean}>()
  const exportRequests: Array<Record<string, unknown>> = []
  const noop = () => () => {}
  const b64 = (bytes: number[] | Uint8Array) => {
    let s = ""
    for (const b of bytes) s += String.fromCharCode(b)
    return btoa(s)
  }
  const session = {
    translation: {
      to: (target: string, h: (data: unknown) => void, opts?: Record<string, unknown>) => {
        targets.push(target)
        subscribeOptions.push(opts)
        translationHandler = h
        return () => {}
      },
    },
    transcription: {
      on: (h: (data: unknown) => void) => {
        transcriptionHandler = h
        return () => {}
      },
    },
    display: {
      render: (els: CapturedRenderEl[]) => {
        if (els.length > 0) {
          frames.push(els)
          // The translation band is always the last element (and the only one
          // in translation-only mode); "both" mode puts the source band first.
          renderedElements.push(els[els.length - 1])
          const combined = els
            .flatMap((el) => [el.secondary, el.text])
            .filter((s): s is string => typeof s === "string" && s.length > 0)
            .join("\n")
          renders.push(combined)
        }
        return Promise.resolve({status: "displayed"})
      },
    },
    storage: {
      get: (k: string) => Promise.resolve(storage.get(k) ?? null),
      set: (k: string, v: string) => (storage.set(k, v), Promise.resolve()),
    },
    mic: {
      hasPermission: true,
      onAudioChunk: (h: (d: {data: string; sampleRate?: number; format?: string}) => void) => {
        audioHandler = h
        return () => {
          audioHandler = null
        }
      },
    },
    blob: {
      createWriteStream: async (key: string, o: Record<string, unknown>) => {
        const f = {opts: o, bytes: [] as number[], committed: null as Record<string, unknown> | null, aborted: false}
        blobFiles.set(key, f)
        return {
          key,
          write: async (chunk: Uint8Array) => {
            for (const b of chunk) f.bytes.push(b)
          },
          writeAt: async (offset: number, chunk: Uint8Array) => {
            for (let i = 0; i < chunk.length; i++) f.bytes[offset + i] = chunk[i]
          },
          close: async (meta: Record<string, unknown>) => {
            f.committed = meta ?? {}
            return {key, uri: `file:///blobs/${key}`, bytes: f.bytes.length}
          },
          abort: async () => {
            f.aborted = true
          },
        }
      },
    },
    sendRequest: async (payload: Record<string, unknown>) => {
      exportRequests.push(payload)
      return {uri: `file:///Documents/${String(payload.folder)}/${String(payload.filename)}`}
    },
    ui: {
      send: (channel: string, payload: Record<string, unknown>) => uiSends.push({channel, payload}),
      on: noop,
      onOpen: noop,
    },
    actions: {handle: noop},
    capabilities: {modelName: null as string | null, display: {width: 576, height: 288}},
    on: (event: string, callback: () => void) => {
      lifecycle.set(event, callback)
      return () => lifecycle.delete(event)
    },
    onCapabilitiesChange: noop,
    cloud: {onStatusChanged: noop},
  }
  const controller = new TranslationController(
    session as never,
    typeof arg === "object" && arg?.offlineOnly ? {sottoOnly: true} : undefined,
  ) as unknown as {
    start: () => Promise<void>
    stop: () => void
    settings: {targetLanguage: string; translationEngine: string}
    setTargetLanguage: (target: string) => Promise<void>
    setTranslationEngine: (engine: "auto" | "tibetan_in" | "local") => Promise<void>
    setGlassesDisplayMode: (m: string) => Promise<void>
  }
  return {
    controller,
    renders,
    renderedElements,
    frames,
    uiSends,
    session,
    targets,
    subscribeOptions,
    ready: () => lifecycle.get("ready")?.(),
    blobFiles,
    exportRequests,
    feed: (d: unknown) => translationHandler?.(d),
    feedTranscription: (d: unknown) => transcriptionHandler?.(d),
    feedAudio: (pcm: number[] | Uint8Array) => audioHandler?.({data: b64(pcm), sampleRate: 16000, format: "pcm"}),
    hasAudioSub: () => audioHandler !== null,
    blobText: (suffix: string) => {
      const f = [...blobFiles.values()].find((b) => String(b.opts.name).endsWith(suffix))
      return f ? new TextDecoder().decode(new Uint8Array(f.bytes)) : null
    },
  }
}

function makeController() {
  const events: string[] = []
  const cleanups: Array<ReturnType<typeof mock>> = []
  const to = mock((target: string) => {
    events.push(`subscribe:${target}`)
    const cleanup = mock(() => events.push(`cleanup:${target}`))
    cleanups.push(cleanup)
    return cleanup
  })
  const controller = new TranslationController({translation: {to}} as never) as unknown as {
    settings: {targetLanguage: string}
    subscribeTranslation: () => void
  }
  return {controller, events, to, cleanups}
}

describe("TranslationController subscription replacement", () => {
  test("does not churn an unchanged target subscription", () => {
    const {controller, to, cleanups} = makeController()
    controller.subscribeTranslation()
    controller.subscribeTranslation()

    expect(to).toHaveBeenCalledTimes(1)
    expect(cleanups[0]).not.toHaveBeenCalled()
  })

  test("subscribes to the new target before releasing the old one", () => {
    const {controller, events} = makeController()
    controller.subscribeTranslation()
    controller.settings.targetLanguage = "es"
    controller.subscribeTranslation()

    expect(events).toEqual(["subscribe:en", "subscribe:es", "cleanup:en"])
  })
})

describe("TranslationController target defaults", () => {
  test.each([undefined, ""])("uses English when the saved target is %p", async (savedTarget) => {
    const {controller, targets} = makeDisplayController(savedTarget)
    await controller.start()
    expect(targets).toEqual(["en"])
    controller.stop()
  })

  test.each(["es", "de", "ja"])("preserves the saved %s target", async (savedTarget) => {
    const {controller, targets} = makeDisplayController(savedTarget)
    await controller.start()
    expect(targets).toEqual([savedTarget])
    controller.stop()
  })

  test("falls back to English if settings cannot be loaded", async () => {
    const {controller, targets, session} = makeDisplayController()
    session.storage.get = () => Promise.reject(new Error("storage unavailable"))
    await controller.start()
    expect(targets).toEqual(["en"])
    controller.stop()
  })

  test("persists a selected target and reuses it after restart", async () => {
    const {controller, targets, session} = makeDisplayController()
    await controller.start()
    await controller.setTargetLanguage("fr")
    expect(await session.storage.get("targetLanguage")).toBe("fr")
    controller.stop()
    await controller.start()
    expect(targets).toEqual(["en", "fr", "fr"])
    controller.stop()
  })

  test("a zh-TW target reaches session.translation.to verbatim (no zh/zh-CN collapse)", () => {
    const {controller, events, to} = makeController()
    controller.settings.targetLanguage = "zh-TW"
    controller.subscribeTranslation()

    expect(to).toHaveBeenCalledWith("zh-TW", expect.any(Function), {processing: "localOnly", engine: "local"})
    expect(events).toEqual(["subscribe:zh-TW"])
  })

  test("default subscription requires the on-device provider without cloud processing", () => {
    const {controller, to} = makeController()
    controller.subscribeTranslation()

    expect(to).toHaveBeenCalledWith(expect.any(String), expect.any(Function), {processing: "localOnly", engine: "local"})
  })

  test("switching engine re-subscribes and enforces bo <-> tibetan_in guardrails", async () => {
    const {controller, targets, subscribeOptions, session} = makeDisplayController("bo")
    await controller.start()
    expect(targets).toEqual(["bo"])
    expect(subscribeOptions.at(-1)).toEqual({processing: "localOnly", engine: "local"})

    // Turning Tibetan-In ON while target is bo auto-switches target to zh-TW.
    await controller.setTranslationEngine("tibetan_in")
    expect(targets.at(-1)).toBe("zh-TW")
    expect(subscribeOptions.at(-1)).toEqual({processing: "preferLocal", engine: "tibetan_in"})
    expect(await session.storage.get("targetLanguage")).toBe("zh-TW")
    expect(await session.storage.get("translationEngine")).toBe("tibetan_in")

    // Selecting bo target while Tibetan-In is ON auto-switches engine back to auto.
    await controller.setTargetLanguage("bo")
    expect(targets.at(-1)).toBe("bo")
    expect(subscribeOptions.at(-1)).toEqual({processing: "preferLocal", engine: "auto"})
    expect(await session.storage.get("translationEngine")).toBe("auto")

    // Switching to local offline-only re-subscribes with engine: "local".
    await controller.setTranslationEngine("local")
    expect(targets.at(-1)).toBe("bo")
    expect(subscribeOptions.at(-1)).toEqual({processing: "localOnly", engine: "local"})
    controller.stop()
  })

  test("switching into/out of tibetan_in resets active split-bilingual display partials so old text does not linger", async () => {
    const {controller, frames, feed} = makeDisplayController({
      stored: {targetLanguage: "bo", glassesDisplayMode: "both"},
    })
    await controller.start()

    // Interim Mandarin -> Tibetan fills both bands
    feed({
      text: "སྐུ་ཁམས་བཟང་།",
      originalText: "您好，我是測試讀者",
      sourceLanguage: "zh-TW",
      targetLanguage: "bo-IN",
      provider: "gemini-live",
      isFinal: false,
      utteranceId: "u-zh-bo",
    })
    // Chinese source stays on the firmware font; only the Tibetan band is a bitmap.
    expect(bandOf(frames.at(-1), "original")).toMatchObject({type: "text", text: "您好，我是測試讀者"})
    expect(bandOf(frames.at(-1), "translation")).toMatchObject({type: "rich_text", text: "སྐུ་ཁམས་བཟང་།"})

    // Flip to Tibetan-In (auto-switches target to zh-TW) -> old partials cleared!
    await controller.setTranslationEngine("tibetan_in")

    // Next Tibetan -> Mandarin event starts with completely fresh bands
    feed({
      text: "謝謝大家。",
      originalText: "ཐུགས་རྗེ་ཆེ་ཞུ།",
      sourceLanguage: "bo",
      targetLanguage: "zh-TW",
      provider: "gemini-tibetan-in",
      isFinal: true,
      utteranceId: "u-bo-zh",
    })
    // Tibetan-In: Tibetan source band is a bitmap, the Chinese translation is firmware text.
    expect(bandOf(frames.at(-1), "original")).toMatchObject({type: "rich_text", text: "ཐུགས་རྗེ་ཆེ་ཞུ།"})
    expect(bandOf(frames.at(-1), "translation")).toMatchObject({type: "text", text: "謝謝大家。"})
    controller.stop()
  })

  test("gemini-live early outputTranscription with empty originalText is NOT dropped as same-language passthrough", async () => {
    const {controller, renders, feed} = makeDisplayController("bo")
    await controller.start()
    feed({
      text: "སྐུ་ཁམས་བཟང་།",
      originalText: "",
      sourceLanguage: "auto",
      targetLanguage: "bo-IN",
      provider: "gemini-live",
      isFinal: false,
      utteranceId: "g-1",
    })
    expect(renders.at(-1)).toContain("སྐུ་ཁམས་བཟང་།")

    feed({
      text: "您好，我是測試讀者。",
      originalText: "",
      sourceLanguage: "auto",
      targetLanguage: "zh-TW",
      provider: "gemini-tibetan-in",
      isFinal: true,
      utteranceId: "g-2",
    })
    expect(renders.at(-1)).toContain("您好，我是測試讀者。")
    controller.stop()
  })
})

describe("TranslationController glasses display mode", () => {
  test("accepts initial capabilities on ready without device-specific formatting", async () => {
    const {controller, renders, feed, session, ready} = makeDisplayController()
    await controller.start()
    session.capabilities = {modelName: "Nimo-7188", display: {width: 500, height: 220}}
    ready()
    feed({text: "W".repeat(40), originalText: "source", isFinal: true, utteranceId: "nimo-1"})
    expect(renders.at(-1)).toContain("W".repeat(40))
    expect(renders.at(-1)).not.toContain("\n")
  })

  test("switching to 'both' re-renders as two stacked firmware text bands with a thin horizontal divider", async () => {
    const {controller, renders, renderedElements, frames, feed} = makeDisplayController()
    await controller.start()

    feed({text: "Hola mundo", originalText: "Hello world", isFinal: true, utteranceId: "u1", speakerId: "1"})
    const beforeToggle = renders.at(-1) ?? ""
    expect(beforeToggle).toContain("Hola mundo")
    expect(beforeToggle).not.toContain("Hello world") // default mode: translation only
    expect(renderedElements.at(-1)?.type).toBe("text")

    const renderCountBefore = renders.length
    await controller.setGlassesDisplayMode("both")

    // The toggle itself must produce a fresh render: two firmware-font text
    // bands separated by a 40px U+2500 hairline rule, never rich_text.
    expect(renders.length).toBeGreaterThan(renderCountBefore)
    const frame = frames.at(-1) ?? []
    expect(frame.map((el) => el.type)).toEqual(["text", "text", "text"])
    const style = {maxLines: 3, textWindow: "end"}
    expect(frame[0]).toMatchObject({id: "original", box: {x: 0, y: 0, w: 490, h: 124}, style})
    expect(frame[1]).toMatchObject({
      id: "bilingual-divider",
      box: {x: 0, y: 124, w: 490, h: 40},
      text: "\u2500".repeat(24),
      style: {maxLines: 1, breakMode: "character-no-hyphen"},
    })
    expect(frame[2]).toMatchObject({id: "translation", box: {x: 0, y: 164, w: 490, h: 124}, style})
    expect(frame[0].text).toContain("Hello world")
    expect(frame[0].text).not.toContain("Hola mundo")
    expect(frame[2].text).toContain("Hola mundo")
    expect(frame[2].text).not.toContain("Hello world")
  })

  test("switching back to 'translation' drops the original band and keeps one firmware text element", async () => {
    const {controller, renders, frames, feed} = makeDisplayController()
    await controller.start()
    await controller.setGlassesDisplayMode("both")
    feed({text: "Bonjour", originalText: "Hello", isFinal: true, utteranceId: "u1", speakerId: "1"})
    expect(bandOf(frames.at(-1), "original")?.type).toBe("text")
    expect(bandOf(frames.at(-1), "original")?.text).toContain("Hello")

    await controller.setGlassesDisplayMode("translation")
    expect(frames.at(-1)).toHaveLength(1)
    expect(frames.at(-1)?.[0]).toMatchObject({type: "text", id: "translation", box: {x: 0, y: 0, w: 490, h: 288}})
    expect(renders.at(-1)).toContain("Bonjour")
    expect(renders.at(-1)).not.toContain("Hello")
  })

  test("multi-utterance 'both' mode keeps rolling heard originals and translations in separate bands", async () => {
    const {controller, frames, feed} = makeDisplayController("zh-TW")
    await controller.start()
    await controller.setGlassesDisplayMode("both")

    feed({text: "各位午安。", originalText: "Good afternoon.", isFinal: true, sourceLanguage: "en", targetLanguage: "zh-TW", utteranceId: "b1"})
    feed({text: "謝謝大家。", originalText: "Thank you all.", isFinal: true, sourceLanguage: "en", targetLanguage: "zh-TW", utteranceId: "b2"})

    // Chinese stays on the firmware font.
    expect(frames.at(-1)?.every((el) => el.type === "text")).toBe(true)
    expect(bandOf(frames.at(-1), "original")?.text).toBe("Good afternoon. Thank you all.")
    expect(bandOf(frames.at(-1), "translation")?.text).toBe("各位午安。 謝謝大家。")

    // Early interim where English arrives before lagging translation updates top band without wiping bottom band.
    feed({text: "", originalText: "Let us begin", isFinal: false, sourceLanguage: "en", targetLanguage: "zh-TW", utteranceId: "b3"})
    expect(bandOf(frames.at(-1), "original")?.text).toContain("Let us begin")
    expect(bandOf(frames.at(-1), "translation")?.text).toBe("各位午安。 謝謝大家。")

    // Same-language passthrough in 'both' mode goes to the bottom band without duplicating into the top band.
    feed({text: "繼續開始", isFinal: true, sourceLanguage: "zh-TW", targetLanguage: "zh-TW", utteranceId: "b4"})
    expect(bandOf(frames.at(-1), "translation")?.text).toContain("繼續開始")
    expect(bandOf(frames.at(-1), "original")?.text).not.toContain("繼續開始")
  })

  test("Tibetan target (en -> bo-IN) renders Tibetan via bitmap rich_text in both modes; the English band stays firmware text", async () => {
    const {controller, renderedElements, frames, feed} = makeDisplayController({
      stored: {targetLanguage: "bo-IN", glassesDisplayMode: "translation"},
    })
    await controller.start()

    // Translation-only mode: MUST emit inline full-bright rich_text (firmware has no Tibetan glyphs)
    feed({
      text: "བཀྲ་ཤིས་བདེ་ལེགས། ང་ཚོ་མཉམ་དུ་ལས་ཀ་བྱེད།",
      originalText: "Tashi delek. Let us work together.",
      sourceLanguage: "en-US",
      targetLanguage: "bo-IN",
      provider: "gemini-live",
      isFinal: true,
      utteranceId: "bo-only-1",
    })
    const transOnlyEl = renderedElements.at(-1)
    expect(transOnlyEl).toMatchObject({
      type: "rich_text",
      id: "translation",
      box: {x: 88, y: 44, w: 400, h: 200},
      upcoming: "",
      style: {layout: "inline", dimLevel: 7, fontSize: 22},
    })
    expect(transOnlyEl?.text).toContain("བཀྲ་ཤིས་བདེ་ལེགས།")
    expect(transOnlyEl?.spokenChars).toBe(transOnlyEl?.text?.length)

    // 'both' mode: English source band is firmware text, divider sits between, Tibetan bitmap centered below.
    await controller.setGlassesDisplayMode("both")
    feed({
      text: "ཐུགས་རྗེ་ཆེ་ཞུ།",
      originalText: "Thank you very much.",
      sourceLanguage: "en-US",
      targetLanguage: "bo-IN",
      provider: "gemini-live",
      isFinal: true,
      utteranceId: "bo-both-1",
    })
    expect(bandOf(frames.at(-1), "original")).toMatchObject({type: "text", box: {x: 0, y: 0, w: 490, h: 124}})
    expect(bandOf(frames.at(-1), "original")?.text).toContain("Thank you very much.")
    expect(bandOf(frames.at(-1), "bilingual-divider")).toMatchObject({
      type: "text",
      box: {x: 0, y: 124, w: 490, h: 40},
      text: "\u2500".repeat(24),
    })
    const tibetanBand = bandOf(frames.at(-1), "translation")
    expect(tibetanBand).toMatchObject({
      type: "rich_text",
      box: {x: 88, y: 176, w: 400, h: 100},
      upcoming: "",
      style: {layout: "inline", dimLevel: 7, fontSize: 22},
    })
    expect(tibetanBand?.text).toContain("ཐུགས་རྗེ་ཆེ་ཞུ།")
    expect(tibetanBand?.spokenChars).toBe(tibetanBand?.text?.length)
    controller.stop()
  })

  test("Tibetan-In (bo -> zh-TW) in 'both' mode places Tibetan bitmap above the firmware divider and Chinese below", async () => {
    const {controller, frames, feed} = makeDisplayController({
      stored: {targetLanguage: "zh-TW", glassesDisplayMode: "both", translationEngine: "tibetan_in"},
    })
    await controller.start()
    feed({
      text: "謝謝大家。",
      originalText: "ཐུགས་རྗེ་ཆེ་ཞུ།",
      sourceLanguage: "bo",
      targetLanguage: "zh-TW",
      provider: "gemini-tibetan-in",
      isFinal: true,
      utteranceId: "bo-in-1",
    })
    expect(bandOf(frames.at(-1), "original")).toMatchObject({
      type: "rich_text",
      box: {x: 88, y: 12, w: 400, h: 100},
      text: "ཐུགས་རྗེ་ཆེ་ཞུ།",
    })
    expect(bandOf(frames.at(-1), "bilingual-divider")).toMatchObject({
      type: "text",
      box: {x: 0, y: 124, w: 490, h: 40},
      text: "\u2500".repeat(24),
    })
    expect(bandOf(frames.at(-1), "translation")).toMatchObject({
      type: "text",
      box: {x: 0, y: 164, w: 490, h: 124},
      text: "謝謝大家。",
    })
    controller.stop()
  })

  test("bilingual divider scales to Narrow/Medium/Wide widths, stays stable across frames, and never leaks into display preview", async () => {
    for (const [displayWidth, expectedW, expectedCount] of [
      ["0", 403, 19],
      ["1", 490, 24],
      ["2", 576, 28],
    ] as const) {
      const {controller, frames, uiSends, feed} = makeDisplayController({
        stored: {targetLanguage: "zh-TW", glassesDisplayMode: "both", displayWidth},
      })
      await controller.start()
      feed({text: "你好", originalText: "Hello", isFinal: false, sourceLanguage: "en", targetLanguage: "zh-TW", utteranceId: "w1"})
      feed({text: "你好嗎", originalText: "Hello there", isFinal: true, sourceLanguage: "en", targetLanguage: "zh-TW", utteranceId: "w1"})
      await Promise.resolve()

      const div1 = bandOf(frames.at(-2), "bilingual-divider")
      const div2 = bandOf(frames.at(-1), "bilingual-divider")
      expect(div1).toEqual({
        type: "text",
        id: "bilingual-divider",
        box: {x: 0, y: 124, w: expectedW, h: 40},
        text: "\u2500".repeat(expectedCount),
        style: {maxLines: 1, breakMode: "character-no-hyphen"},
      })
      expect(div2).toEqual(div1)

      const previews = uiSends.filter((s) => s.channel === "translation:display-preview")
      expect(previews.length).toBeGreaterThan(0)
      for (const p of previews) {
        expect(String(p.payload.text ?? "")).not.toContain("\u2500")
      }
      controller.stop()
    }
  })

  test("non-positioning displays (canPosition: false) omit the bilingual divider", async () => {
    const {controller, frames, session, feed} = makeDisplayController({
      stored: {targetLanguage: "zh-TW", glassesDisplayMode: "both"},
    })
    ;(session.capabilities as {display: {width: number; height: number; canPosition?: boolean}}).display = {
      width: 576,
      height: 288,
      canPosition: false,
    }
    await controller.start()
    feed({text: "你好", originalText: "Hello", isFinal: true, sourceLanguage: "en", targetLanguage: "zh-TW", utteranceId: "g1-1"})

    const frame = frames.at(-1) ?? []
    expect(frame.map((el) => el.id)).toEqual(["original", "translation"])
    expect(frame[0]?.box).toEqual({x: 0, y: 0, w: 490, h: 144})
    expect(frame[1]?.box).toEqual({x: 0, y: 144, w: 490, h: 144})
    controller.stop()
  })

  test("two Tibetan bands fall back to a single split_bilingual bitmap (the image-tile pool fits one band)", async () => {
    const {controller, frames, feed} = makeDisplayController({
      stored: {targetLanguage: "bo-IN", glassesDisplayMode: "both"},
    })
    await controller.start()
    feed({
      text: "ཐུགས་རྗེ་ཆེ་ཞུ།",
      originalText: "བཀྲ་ཤིས་བདེ་ལེགས།",
      sourceLanguage: "dz",
      targetLanguage: "bo-IN",
      provider: "gemini-live",
      isFinal: true,
      utteranceId: "bo-bo-1",
    })
    expect(frames.at(-1)).toHaveLength(1)
    expect(frames.at(-1)?.[0]).toMatchObject({
      type: "rich_text",
      id: "translation",
      box: {x: 88, y: 44, w: 400, h: 200},
      text: "ཐུགས་རྗེ་ཆེ་ཞུ།",
      secondary: "བཀྲ་ཤིས་བདེ་ལེགས།",
      style: {layout: "split_bilingual", dimLevel: 7, fontSize: 24},
    })
    controller.stop()
  })

  test("non-Tibetan scripts (Cyrillic, Japanese, Korean, Arabic) never use the bitmap renderer", async () => {
    const {controller, frames, feed} = makeDisplayController({stored: {targetLanguage: "ja", glassesDisplayMode: "both"}})
    await controller.start()
    feed({text: "こんにちは、한국어", originalText: "Привет, مرحبا", isFinal: true, sourceLanguage: "ru", targetLanguage: "ja", utteranceId: "s1"})
    expect(frames.length).toBeGreaterThan(0)
    expect(frames.flat().some((el) => el.type === "rich_text")).toBe(false)
    controller.stop()
  })

  test("Tibetan characters inside display text route to rich_text even when targetLanguage is non-Tibetan", async () => {
    const {controller, renderedElements, feed} = makeDisplayController({
      stored: {targetLanguage: "en", glassesDisplayMode: "translation"},
    })
    await controller.start()

    feed({
      text: "Tashi delek (བཀྲ་ཤིས་བདེ་ལེགས།)",
      originalText: "བཀྲ་ཤིས་བདེ་ལེགས།",
      sourceLanguage: "bo-IN",
      targetLanguage: "en",
      provider: "gemini-tibetan-in",
      isFinal: true,
      utteranceId: "bo-mixed-1",
    })
    const el = renderedElements.at(-1)
    expect(el?.type).toBe("rich_text")
    expect(el?.style).toEqual({layout: "inline", dimLevel: 7, fontSize: 22})
    expect(el?.spokenChars).toBe(el?.text?.length)
    controller.stop()
  })
})

describe("CaptionsFormatter multiline separation", () => {
  test("never glues multi-line entries horizontally with a space while keeping single-line entries space-joined", () => {
    const f = new CaptionsFormatter()
    f.processTranscription("譯文一\nOriginal one", true)
    const second = f.processTranscription("譯文二\nOriginal two", true)
    expect(second.displayText).toBe("譯文一\nOriginal one\n譯文二\nOriginal two")

    const partial = f.processTranscription("譯文三\nOriginal three", false)
    expect(partial.displayText).toBe("譯文一\nOriginal one\n譯文二\nOriginal two\n譯文三\nOriginal three")

    // Single-line entries stay space-joined even after a speaker change introduced a newline.
    const single = new CaptionsFormatter()
    single.processTranscription("Hello", true, "1", true)
    single.processTranscription("Hi there", true, "2", true)
    const cont = single.processTranscription("Nice to meet you", true, "2", false)
    expect(cont.displayText).toBe("[1]: Hello\n[2]: Hi there Nice to meet you")
  })
})

describe("TranslationController same-language passthrough (cloud events)", () => {
  // The cloud translation stream now emits speech ALREADY in the target
  // language as a transcription event whose source == target (single-detector
  // design; no second transcription subscription).
  test("same-language event shows in the UI history", async () => {
    const {controller, uiSends, feed} = makeDisplayController("es")
    await controller.start()

    feed({
      text: "Hola mundo",
      isFinal: true,
      sourceLanguage: "es",
      targetLanguage: "es-ES",
      utteranceId: "u1",
      speakerId: "1",
    })

    const card = uiSends.find((s) => s.channel === "translation:live-translation" && s.payload.text === "Hola mundo")
    expect(card).toBeDefined()
  })

  test("same-language reaches the glasses only in 'both' mode", async () => {
    const {controller, renders, feed} = makeDisplayController("es")
    await controller.start()

    feed({text: "Hola", isFinal: true, sourceLanguage: "es", targetLanguage: "es-ES", utteranceId: "u2"})
    expect(renders.some((r) => r.includes("Hola"))).toBe(false) // translation-only: not on glasses

    await controller.setGlassesDisplayMode("both")
    feed({text: "Adios", isFinal: true, sourceLanguage: "es-ES", targetLanguage: "es-ES", utteranceId: "u3"})
    expect(renders.some((r) => r.includes("Adios"))).toBe(true) // both: on glasses
  })

  test("cross-language events reach the glasses in every mode", async () => {
    const {controller, renders, feed} = makeDisplayController("es")
    await controller.start()

    feed({
      text: "Hola mundo",
      originalText: "Hello world",
      isFinal: true,
      sourceLanguage: "en",
      targetLanguage: "es-ES",
      utteranceId: "u4",
    })
    expect(renders.some((r) => r.includes("Hola mundo"))).toBe(true)
  })

  test("passthrough interims with an unidentified source do not leak onto the glasses", async () => {
    // Regression: early interims of a same-language utterance arrive before
    // Soniox has identified the language (source = "auto"/absent, and no
    // originalText since nothing is being translated). A source-vs-target
    // compare says "different" and rendered them in Translation-only mode.
    const {controller, renders, feed} = makeDisplayController("es")
    await controller.start()

    feed({text: "Hola", isFinal: false, sourceLanguage: "auto", targetLanguage: "es-ES", utteranceId: "u5"})
    feed({text: "Hola mun", isFinal: false, sourceLanguage: undefined, targetLanguage: "es-ES", utteranceId: "u5"})
    feed({text: "Hola mundo", isFinal: true, sourceLanguage: "es", targetLanguage: "es-ES", utteranceId: "u5"})

    expect(renders.some((r) => r.includes("Hola"))).toBe(false)

    // Cross-language interims (originalText present, source still unknown)
    // must STILL display in translation-only mode.
    feed({
      text: "Adios",
      originalText: "Goodbye",
      isFinal: false,
      sourceLanguage: "auto",
      targetLanguage: "es-ES",
      utteranceId: "u6",
    })
    expect(renders.some((r) => r.includes("Adios"))).toBe(true)
  })

  test("zh-CN speech into a zh-TW target is a real translation, not a passthrough", async () => {
    // Regression: primary-subtag compare equates zh-CN with zh-TW, so
    // Simplified speech rendered as a same-language passthrough and was
    // suppressed in translation-only mode.
    const {controller, renders, feed} = makeDisplayController()
    await controller.start() // target es, translation-only mode

    feed({text: "繁體中文", originalText: "简体中文", isFinal: true, sourceLanguage: "zh-CN", targetLanguage: "zh-TW", utteranceId: "u7"})
    expect(renders.some((r) => r.includes("繁體中文"))).toBe(true)

    // Same written form on both sides IS a passthrough — still suppressed.
    feed({text: "繁體中文", isFinal: true, sourceLanguage: "zh-Hant", targetLanguage: "zh-TW", utteranceId: "u8"})
    expect(renders.filter((r) => r.includes("繁體中文"))).toHaveLength(1)
  })
})

describe("TranslationController session recording", () => {
  // Deterministic microtask drain — the recorder's begin/finish chains are
  // pure promise continuations (no timers), so N ticks settles them.
  const flush = async () => {
    for (let i = 0; i < 30; i++) await Promise.resolve()
  }

  test("setting off: no audio subscription, no blobs, no export", async () => {
    const {controller, hasAudioSub, blobFiles, exportRequests, feed} = makeDisplayController()
    await controller.start() // subscribes translation; saveRecording defaults off
    await flush()
    feed({text: "Hola", isFinal: true, sourceLanguage: "en", targetLanguage: "es-ES", utteranceId: "r1"})
    await flush()
    expect(hasAudioSub()).toBe(false)
    expect(blobFiles.size).toBe(0)
    expect(exportRequests).toHaveLength(0)
  })

  test("setting on: audio subscribes with the session and unsubscribes on stop", async () => {
    const {controller, hasAudioSub} = makeDisplayController({stored: {saveRecording: "true"}})
    await controller.start()
    await flush()
    expect(hasAudioSub()).toBe(true)
    controller.stop()
    await flush()
    expect(hasAudioSub()).toBe(false)
  })

  test("finals land in the transcript as heard+translation pairs; interims never do", async () => {
    const {controller, feed, feedAudio, blobText} = makeDisplayController({stored: {saveRecording: "true"}})
    await controller.start()
    await flush()
    feedAudio(new Array(3200).fill(1)) // 0.1s of PCM
    feed({text: "Hol", originalText: "Hel", isFinal: false, sourceLanguage: "en", targetLanguage: "es-ES", utteranceId: "r2"})
    feed({text: "Hola mundo", originalText: "Hello world", isFinal: true, sourceLanguage: "en", targetLanguage: "es-ES", utteranceId: "r2"})
    controller.stop()
    await flush()
    const md = blobText(".md")
    expect(md).not.toBeNull()
    expect(md).toContain("heard (en): Hello world")
    expect(md).toContain("translation (es-ES): Hola mundo")
    expect(md).not.toContain("Hel\n")
    expect(blobText(".wav")).not.toBeNull()
  })

  test("turning the setting off mid-session discards the capture", async () => {
    const {controller, hasAudioSub, blobFiles, exportRequests} = makeDisplayController({stored: {saveRecording: "true"}})
    await controller.start()
    await flush()
    expect(hasAudioSub()).toBe(true)
    await (controller as unknown as {setSaveRecording: (b: boolean) => Promise<void>}).setSaveRecording(false)
    expect(hasAudioSub()).toBe(false)
    for (const f of blobFiles.values()) expect(f.aborted).toBe(true)
    expect(exportRequests).toHaveLength(0)
  })
})

describe("TranslationController host unavailability", () => {
  const flush = () => new Promise((resolve) => setTimeout(resolve, 0))
  const availability = (uiSends: Array<{channel: string; payload: Record<string, unknown>}>) =>
    uiSends.filter((s) => s.channel === "translation:availability").map((s) => s.payload.unavailableReason)

  test("Android's missing on-device translator moves the default engine to Gemini Live", async () => {
    const {controller, feed, subscribeOptions, session, uiSends} = makeDisplayController()
    await controller.start()
    expect(subscribeOptions.at(-1)).toEqual({processing: "localOnly", engine: "local"})

    feed({text: "", isFinal: false, unavailable: true, unavailableReason: "android-local-translation-unavailable"})
    await flush()

    expect(subscribeOptions.at(-1)).toEqual({processing: "preferLocal", engine: "auto"})
    expect(await session.storage.get("translationEngine")).toBe("auto")
    expect(uiSends.some((s) => s.channel === "translation:settings-update" && s.payload.translationEngine === "auto")).toBe(true)
    // The notice is not speech: no entry, no banner for a reason the app fixed itself.
    expect(uiSends.some((s) => s.channel === "translation:live-translation")).toBe(false)
    expect(availability(uiSends)).toEqual([])
    controller.stop()
  })

  test("a missing Gemini key reaches the UI, survives a reopen, and clears on the first translation", async () => {
    const {controller, feed, uiSends, session} = makeDisplayController({stored: {translationEngine: "auto"}})
    await controller.start()

    feed({text: "", isFinal: false, unavailable: true, unavailableReason: "cloud-speech-disabled"})
    expect(availability(uiSends)).toEqual(["cloud-speech-disabled"])
    expect(uiSends.some((s) => s.channel === "translation:live-translation")).toBe(false)

    ;(controller as unknown as {sendSnapshot: () => void}).sendSnapshot()
    const snapshot = uiSends.filter((s) => s.channel === "translation:snapshot").at(-1)
    expect(snapshot?.payload.availability).toEqual({unavailableReason: "cloud-speech-disabled"})

    feed({text: "Hello", originalText: "Hallo", sourceLanguage: "de", targetLanguage: "en", isFinal: true, utteranceId: "u1"})
    expect(availability(uiSends)).toEqual(["cloud-speech-disabled", null])
    expect(await session.storage.get("translationEngine")).toBe("auto")
    controller.stop()
  })

  test("other on-device reasons keep the engine the person chose", async () => {
    const {controller, feed, subscribeOptions, session, uiSends} = makeDisplayController()
    await controller.start()

    feed({text: "", isFinal: false, unavailable: true, unavailableReason: "unsupported-language-pair"})
    await flush()

    expect(subscribeOptions.at(-1)).toEqual({processing: "localOnly", engine: "local"})
    expect(await session.storage.get("translationEngine")).toBeNull()
    expect(availability(uiSends)).toEqual(["unsupported-language-pair"])
    controller.stop()
  })
})

describe("TranslationController offline-only targets", () => {
  const availabilityOf = (uiSends: Array<{channel: string; payload: Record<string, unknown>}>) =>
    uiSends.filter((s) => s.channel === "translation:availability").map((s) => s.payload.unavailableReason)

  test("defaults to zh-TW on the local engine", async () => {
    const {controller, targets, subscribeOptions} = makeDisplayController({offlineOnly: true})
    await controller.start()
    expect(targets).toEqual(["zh-TW"])
    expect(subscribeOptions).toEqual([{processing: "localOnly", engine: "local"}])
    expect(controller.settings.translationEngine).toBe("local")
    controller.stop()
  })

  test("preserves a supported stored target and forces the local engine", async () => {
    const {controller, targets, subscribeOptions} = makeDisplayController({
      stored: {targetLanguage: "fr", translationEngine: "auto"},
      offlineOnly: true,
    })
    await controller.start()
    expect(targets).toEqual(["fr"])
    expect(subscribeOptions.at(-1)).toEqual({processing: "localOnly", engine: "local"})
    controller.stop()
  })

  test.each(["af", "xx-YY", "cy"])("falls back to zh-TW for the unavailable stored target %s", async (stored) => {
    const {controller, targets} = makeDisplayController({stored: {targetLanguage: stored}, offlineOnly: true})
    await controller.start()
    expect(targets).toEqual(["zh-TW"])
    controller.stop()
  })

  test("a selected supported target persists across restart", async () => {
    const {controller, targets, session} = makeDisplayController({offlineOnly: true})
    await controller.start()
    await controller.setTargetLanguage("de")
    expect(await session.storage.get("targetLanguage")).toBe("de")
    controller.stop()
    await controller.start()
    expect(targets).toEqual(["zh-TW", "de", "de"])
    controller.stop()
  })

  test("rejects an unavailable target without changing the selection", async () => {
    const {controller, targets, subscribeOptions, session} = makeDisplayController({
      stored: {targetLanguage: "fr"},
      offlineOnly: true,
    })
    await controller.start()
    await controller.setTargetLanguage("af")
    expect(targets).toEqual(["fr"])
    expect(subscribeOptions).toHaveLength(1)
    expect(controller.settings.targetLanguage).toBe("fr")
    expect(await session.storage.get("targetLanguage")).toBe("fr")
    controller.stop()
  })

  test("bo is a valid local Tibetan output target", async () => {
    const {controller, targets, subscribeOptions, session} = makeDisplayController({offlineOnly: true})
    await controller.start()
    await controller.setTargetLanguage("bo")
    expect(targets.at(-1)).toBe("bo")
    expect(subscribeOptions.at(-1)).toEqual({processing: "localOnly", engine: "local"})
    expect(controller.settings.translationEngine).toBe("local")
    expect(await session.storage.get("targetLanguage")).toBe("bo")
    controller.stop()
  })

  test("canonicalizes region variants to supported codes", async () => {
    const {controller, targets, session} = makeDisplayController({offlineOnly: true})
    await controller.start()
    await controller.setTargetLanguage("en-US")
    expect(targets.at(-1)).toBe("en")
    expect(await session.storage.get("targetLanguage")).toBe("en")
    await controller.setTargetLanguage("bo-IN")
    expect(targets.at(-1)).toBe("bo")
    expect(await session.storage.get("targetLanguage")).toBe("bo")
    controller.stop()
  })

  test.each(["auto", "tibetan_in"] as const)("rejects the online engine %s", async (engine) => {
    const {controller, targets, subscribeOptions, session} = makeDisplayController({offlineOnly: true})
    await controller.start()
    await controller.setTranslationEngine(engine)
    expect(targets).toEqual(["zh-TW"])
    expect(subscribeOptions).toEqual([{processing: "localOnly", engine: "local"}])
    expect(controller.settings.translationEngine).toBe("local")
    expect(await session.storage.get("translationEngine")).toBeNull()
    controller.stop()
  })

  test("a missing on-device model surfaces its reason with no auto fallback", async () => {
    const {controller, feed, subscribeOptions, session, uiSends} = makeDisplayController({offlineOnly: true})
    await controller.start()
    feed({text: "", isFinal: false, unavailable: true, unavailableReason: "local-translation-model-missing"})
    expect(availabilityOf(uiSends)).toEqual(["local-translation-model-missing"])
    expect(subscribeOptions.at(-1)).toEqual({processing: "localOnly", engine: "local"})
    expect(controller.settings.translationEngine).toBe("local")
    expect(await session.storage.get("translationEngine")).toBeNull()
    controller.stop()
  })

  test("android-local-unavailable does not switch to Gemini Live offline", async () => {
    const {controller, feed, subscribeOptions, session, uiSends} = makeDisplayController({offlineOnly: true})
    await controller.start()
    feed({text: "", isFinal: false, unavailable: true, unavailableReason: "android-local-translation-unavailable"})
    expect(availabilityOf(uiSends)).toEqual(["android-local-translation-unavailable"])
    expect(subscribeOptions.at(-1)).toEqual({processing: "localOnly", engine: "local"})
    expect(await session.storage.get("translationEngine")).toBeNull()
    controller.stop()
  })
})
