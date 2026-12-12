import {Platform} from "react-native"

import type {MiniappScreen} from "@mentra/engine/miniapp-view"

jest.mock("@mentra/engine-host-internal", () => ({
  miniappOrigin: jest.requireActual("../../../../modules/engine/src/services/miniappOrigin").miniappOrigin,
}))

import {
  handleTranslationLexiconMessage,
  type TranslationLexiconFilePort,
  type TranslationLexiconModule,
} from "@/components/miniapp/TranslationLexiconBridge"

const PACKAGE_NAME = "com.mentra.translation"
const SEED = "Tenzin => 丹增\nTenzin Yangtso => 丹增央措\n"

const ANDROID_SCREEN: MiniappScreen = {
  devBuild: false,
  uiOriginName: PACKAGE_NAME,
  uiOrigin: `https://${PACKAGE_NAME}.miniapp.invalid`,
  uiUri: `https://${PACKAGE_NAME}.miniapp.invalid/ui/index.html`,
  uiRootDir: `file:///data/user/0/org.audreyt.easy2see.live/files/lmas/${PACKAGE_NAME}/1.0.0/`,
} as MiniappScreen

const IOS_SCREEN: MiniappScreen = {
  devBuild: false,
  uiOriginName: PACKAGE_NAME,
  uiOrigin: `miniapp://${PACKAGE_NAME}`,
  uiUri: `miniapp://${PACKAGE_NAME}/ui/index.html`,
  uiRootDir: `file:///documents/lmas/${PACKAGE_NAME}/1.0.0/`,
} as MiniappScreen

function makeNative(store: {text: string} = {text: SEED}, overrides: Partial<TranslationLexiconModule> = {}) {
  return {
    getTranslationLexicon: jest.fn(() => Promise.resolve(store.text)),
    setTranslationLexicon: jest.fn((text: string) => {
      store.text = text
      return Promise.resolve()
    }),
    ...overrides,
  }
}

function makeFiles(overrides: Partial<TranslationLexiconFilePort> = {}): TranslationLexiconFilePort {
  return {
    pickTextFile: jest.fn(() => Promise.resolve({canceled: false as const, bytes: new TextEncoder().encode(SEED)})),
    writeShareFile: jest.fn(() => Promise.resolve("file:///cache/translation-lexicon.txt")),
    shareFile: jest.fn(() => Promise.resolve()),
    ...overrides,
  }
}

function flushMicrotasks(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0))
}

function runInjectedScript(script: string, href: string) {
  const dispatchEvent = jest.fn()
  const deliver = new Function("window", "CustomEvent", script)
  class BridgeEvent {
    constructor(
      readonly type: string,
      readonly options: {detail: unknown},
    ) {}
  }
  deliver({location: {href}, dispatchEvent}, BridgeEvent)
  return dispatchEvent
}

function replyDetail(reply: jest.Mock, href: string): Record<string, unknown> {
  expect(reply).toHaveBeenCalledTimes(1)
  const dispatch = runInjectedScript(reply.mock.calls[0][0] as string, href)
  expect(dispatch).toHaveBeenCalledTimes(1)
  expect(dispatch.mock.calls[0][0].type).toBe("e2s-translation-lexicon-status")
  const guarded = runInjectedScript(reply.mock.calls[0][0] as string, "https://example.invalid/")
  expect(guarded).not.toHaveBeenCalled()
  return dispatch.mock.calls[0][0].options.detail as Record<string, unknown>
}

function send(
  payload: Record<string, unknown>,
  {
    native = makeNative(),
    files = makeFiles() as TranslationLexiconFilePort | null,
    onLexiconChanged = jest.fn(() => Promise.resolve()),
    reply = jest.fn(),
    screen = ANDROID_SCREEN,
    documentUrl = ANDROID_SCREEN.uiOrigin,
    packageName = PACKAGE_NAME,
  }: {
    native?: Partial<TranslationLexiconModule> | null
    files?: TranslationLexiconFilePort | null
    onLexiconChanged?: jest.Mock
    reply?: jest.Mock
    screen?: MiniappScreen | null
    documentUrl?: string | undefined
    packageName?: string
  } = {},
): boolean {
  return handleTranslationLexiconMessage({
    data: JSON.stringify({type: "translationLexicon", ...payload}),
    documentUrl,
    packageName,
    screen,
    native,
    files,
    onLexiconChanged,
    reply,
  })
}

beforeEach(() => {
  jest.replaceProperty(Platform, "OS", "android")
})

describe("handleTranslationLexiconMessage", () => {
  it("returns the saved glossary on trusted Android and iOS screens", async () => {
    const native = makeNative()
    const reply = jest.fn()
    expect(send({action: "status", requestId: "status-1"}, {native, reply})).toBe(true)
    await flushMicrotasks()
    expect(replyDetail(reply, ANDROID_SCREEN.uiUri)).toMatchObject({
      action: "status",
      requestId: "status-1",
      supported: true,
      ok: true,
      text: SEED,
    })

    jest.replaceProperty(Platform, "OS", "ios")
    const iosReply = jest.fn()
    send(
      {action: "status", requestId: 7},
      {native, reply: iosReply, screen: IOS_SCREEN, documentUrl: `${IOS_SCREEN.uiUri}#settings`},
    )
    await flushMicrotasks()
    expect(replyDetail(iosReply, IOS_SCREEN.uiUri)).toMatchObject({requestId: 7, supported: true, text: SEED})
  })

  it("saves normalized text, then refreshes local translation, without logging entries", async () => {
    const store = {text: ""}
    const order: string[] = []
    const native = makeNative(store, {
      setTranslationLexicon: jest.fn((text: string) => {
        order.push("set")
        store.text = text
        return Promise.resolve()
      }),
    })
    const onLexiconChanged = jest.fn(() => {
      order.push("refresh")
      return Promise.resolve()
    })
    const logSpy = jest.spyOn(console, "log").mockImplementation(() => undefined)
    const warnSpy = jest.spyOn(console, "warn").mockImplementation(() => undefined)
    const errorSpy = jest.spyOn(console, "error").mockImplementation(() => undefined)
    const reply = jest.fn()

    send(
      {action: "set", requestId: "set-1", text: "\uFEFF# c\r\nTenzin   Yangtso => 丹增央措\r\nTenzin => 丹增\r\n"},
      {native, onLexiconChanged, reply},
    )
    await flushMicrotasks()

    expect(store.text).toBe("Tenzin Yangtso => 丹增央措\nTenzin => 丹增\n")
    expect(order).toEqual(["set", "refresh"])
    expect(replyDetail(reply, ANDROID_SCREEN.uiUri)).toMatchObject({
      action: "set",
      supported: true,
      ok: true,
      text: store.text,
    })
    const logged = [...logSpy.mock.calls, ...warnSpy.mock.calls, ...errorSpy.mock.calls]
      .map((call) => call.map(String).join(" "))
      .join("\n")
    expect(logged).not.toContain("丹增")
    logSpy.mockRestore()
    warnSpy.mockRestore()
    errorSpy.mockRestore()
  })

  it("rejects invalid text at the host without touching native storage or refresh", async () => {
    const store = {text: SEED}
    const native = makeNative(store)
    const onLexiconChanged = jest.fn(() => Promise.resolve())
    const reply = jest.fn()

    send(
      {action: "set", text: "Ok => 好\nno delimiter\nTENZIN => 丹增\nTenzin => 丹增\n"},
      {native, onLexiconChanged, reply},
    )
    await flushMicrotasks()

    expect(native.setTranslationLexicon).not.toHaveBeenCalled()
    expect(onLexiconChanged).not.toHaveBeenCalled()
    expect(store.text).toBe(SEED)
    const detail = replyDetail(reply, ANDROID_SCREEN.uiUri)
    expect(detail).toMatchObject({action: "set", supported: true, ok: false})
    expect(detail.errors).toEqual([
      expect.objectContaining({line: 2, code: "missing-delimiter"}),
      expect.objectContaining({line: 4, code: "duplicate-source"}),
    ])
  })

  it("keeps the previous glossary and hides native error text when saving fails", async () => {
    const store = {text: SEED}
    const native = makeNative(store, {
      setTranslationLexicon: jest.fn(() => Promise.reject(new Error("disk /private/path 丹增 secret"))),
    })
    const onLexiconChanged = jest.fn(() => Promise.resolve())
    const reply = jest.fn()

    send({action: "set", text: "New => 新\n"}, {native, onLexiconChanged, reply})
    await flushMicrotasks()

    expect(store.text).toBe(SEED)
    expect(onLexiconChanged).not.toHaveBeenCalled()
    const script = reply.mock.calls[0][0] as string
    expect(script).not.toContain("secret")
    expect(script).not.toContain("/private/path")
    expect(replyDetail(reply, ANDROID_SCREEN.uiUri).errors).toEqual([expect.objectContaining({code: "save-failed"})])
  })

  it("surfaces refresh failure without leaking the raw error after saving", async () => {
    const store = {text: ""}
    const native = makeNative(store)
    const onLexiconChanged = jest.fn(() => Promise.reject(new Error("native /secret 丹增")))
    const reply = jest.fn()

    send({action: "set", requestId: "set-refresh-failed", text: "New => 新\n"}, {native, onLexiconChanged, reply})
    await flushMicrotasks()

    expect(store.text).toBe("New => 新\n")
    expect(onLexiconChanged).toHaveBeenCalledTimes(1)
    const script = reply.mock.calls[0][0] as string
    expect(script).not.toContain("/secret")
    expect(script).not.toContain("secret")
    expect(script).not.toContain("丹增")
    expect(script).not.toContain("native /secret")
    const detail = replyDetail(reply, ANDROID_SCREEN.uiUri)
    expect(detail).toMatchObject({
      action: "set",
      requestId: "set-refresh-failed",
      supported: true,
      ok: false,
      text: "New => 新\n",
    })
    expect(detail.errors).toEqual([expect.objectContaining({code: "refresh-failed"})])
    expect(JSON.stringify(detail)).not.toContain("secret")
    expect(JSON.stringify(detail)).not.toContain("丹增")
  })

  it("imports into a preview, then a save/status round-trip persists the normalized file", async () => {
    const store = {text: SEED}
    const native = makeNative(store)
    const raw = "# 我的詞彙\r\nTenzin Yangtso => 丹增央措\r\nTenzin => 丹增\r\n"
    const files = makeFiles({
      pickTextFile: jest.fn(() =>
        Promise.resolve({canceled: false as const, bytes: new TextEncoder().encode(`\uFEFF${raw}`)}),
      ),
    })
    const importReply = jest.fn()
    send({action: "import", requestId: "import-1"}, {native, files, reply: importReply})
    await flushMicrotasks()
    const imported = replyDetail(importReply, ANDROID_SCREEN.uiUri)
    expect(imported).toMatchObject({action: "import", requestId: "import-1", ok: true, text: raw})
    expect(native.setTranslationLexicon).not.toHaveBeenCalled()

    const setReply = jest.fn()
    send({action: "set", text: imported.text}, {native, files, reply: setReply})
    await flushMicrotasks()
    expect(store.text).toBe("Tenzin Yangtso => 丹增央措\nTenzin => 丹增\n")

    const statusReply = jest.fn()
    send({action: "status"}, {native, files, reply: statusReply})
    await flushMicrotasks()
    expect(replyDetail(statusReply, ANDROID_SCREEN.uiUri)).toMatchObject({supported: true, text: store.text})
  })

  it("reports picker cancellation without touching native storage", async () => {
    const native = makeNative()
    const files = makeFiles({pickTextFile: jest.fn(() => Promise.resolve({canceled: true as const}))})
    const reply = jest.fn()
    send({action: "import"}, {native, files, reply})
    await flushMicrotasks()
    expect(replyDetail(reply, ANDROID_SCREEN.uiUri)).toMatchObject({action: "import", canceled: true})
    expect(native.setTranslationLexicon).not.toHaveBeenCalled()
    expect(native.getTranslationLexicon).not.toHaveBeenCalled()
  })

  it("rejects non-UTF-8 and oversize imports", async () => {
    const native = makeNative()
    const nonUtf8Reply = jest.fn()
    send(
      {action: "import"},
      {
        native,
        reply: nonUtf8Reply,
        files: makeFiles({
          pickTextFile: jest.fn(() =>
            Promise.resolve({canceled: false as const, bytes: new Uint8Array([0xff, 0xfe, 0x61])}),
          ),
        }),
      },
    )
    await flushMicrotasks()
    expect(replyDetail(nonUtf8Reply, ANDROID_SCREEN.uiUri).errors).toEqual([
      expect.objectContaining({code: "invalid-utf8"}),
    ])

    const oversizeReply = jest.fn()
    send(
      {action: "import"},
      {
        native,
        reply: oversizeReply,
        files: makeFiles({
          pickTextFile: jest.fn(() =>
            Promise.resolve({canceled: false as const, bytes: new Uint8Array([0x61]), size: 64 * 1024 + 1}),
          ),
        }),
      },
    )
    await flushMicrotasks()
    expect(replyDetail(oversizeReply, ANDROID_SCREEN.uiUri).errors).toEqual([
      expect.objectContaining({code: "too-large"}),
    ])
  })

  it("exports normalized text through the injected share file, and treats dismissal as canceled", async () => {
    const native = makeNative()
    const written: string[] = []
    const files = makeFiles({
      writeShareFile: jest.fn((text: string) => {
        written.push(text)
        return Promise.resolve("file:///cache/translation-lexicon.txt")
      }),
    })
    const reply = jest.fn()
    send({action: "export", text: "# c\nTenzin => 丹增\n"}, {native, files, reply})
    await flushMicrotasks()
    expect(written).toEqual(["Tenzin => 丹增\n"])
    expect(files.shareFile).toHaveBeenCalledWith("file:///cache/translation-lexicon.txt")
    expect(replyDetail(reply, ANDROID_SCREEN.uiUri)).toMatchObject({action: "export", ok: true})

    const dismissReply = jest.fn()
    send(
      {action: "export", text: SEED},
      {
        native,
        reply: dismissReply,
        files: makeFiles({shareFile: jest.fn(() => Promise.reject(new Error("User did not share")))}),
      },
    )
    await flushMicrotasks()
    expect(replyDetail(dismissReply, ANDROID_SCREEN.uiUri)).toMatchObject({
      action: "export",
      ok: true,
      canceled: true,
    })
  })

  it("does not write or share when the export text is invalid", async () => {
    const files = makeFiles()
    const reply = jest.fn()
    send({action: "export", text: "broken line\n"}, {files, reply})
    await flushMicrotasks()
    expect(files.writeShareFile).not.toHaveBeenCalled()
    expect(files.shareFile).not.toHaveBeenCalled()
    expect(replyDetail(reply, ANDROID_SCREEN.uiUri).errors).toEqual([
      expect.objectContaining({line: 1, code: "missing-delimiter"}),
    ])
  })

  it("reports unsupported when the native lexicon methods or file port are missing", async () => {
    const reply = jest.fn()
    send({action: "status"}, {native: {}, reply})
    await flushMicrotasks()
    expect(replyDetail(reply, ANDROID_SCREEN.uiUri)).toMatchObject({
      action: "status",
      supported: false,
      text: "",
    })

    const nullFilesReply = jest.fn()
    send({action: "import"}, {files: null, reply: nullFilesReply})
    await flushMicrotasks()
    expect(replyDetail(nullFilesReply, ANDROID_SCREEN.uiUri)).toMatchObject({supported: false})
  })

  it("consumes and blocks other packages, dev builds, foreign origins and bad payloads", async () => {
    const native = makeNative()
    const files = makeFiles()
    const reply = jest.fn()
    const onLexiconChanged = jest.fn(() => Promise.resolve())
    const cases: Array<Parameters<typeof send>[1]> = [
      {native, files, reply, onLexiconChanged, packageName: "com.mentra.captions"},
      {native, files, reply, onLexiconChanged, screen: {...ANDROID_SCREEN, devBuild: true} as MiniappScreen},
      {native, files, reply, onLexiconChanged, documentUrl: "https://example.invalid"},
      {native, files, reply, onLexiconChanged, screen: null},
    ]
    for (const options of cases) {
      expect(send({action: "set", text: SEED}, options)).toBe(true)
      expect(send({action: "import"}, options)).toBe(true)
      expect(send({action: "export", text: SEED}, options)).toBe(true)
    }
    expect(send({action: "unknown"}, {native, files, reply, onLexiconChanged})).toBe(true)
    expect(send({action: "set"}, {native, files, reply, onLexiconChanged})).toBe(true)
    await flushMicrotasks()
    expect(native.getTranslationLexicon).not.toHaveBeenCalled()
    expect(native.setTranslationLexicon).not.toHaveBeenCalled()
    expect(files.pickTextFile).not.toHaveBeenCalled()
    expect(files.writeShareFile).not.toHaveBeenCalled()
    expect(files.shareFile).not.toHaveBeenCalled()
    expect(onLexiconChanged).not.toHaveBeenCalled()
    expect(reply).toHaveBeenCalledTimes(1)
    expect(replyDetail(reply, ANDROID_SCREEN.uiUri).errors).toEqual([
      expect.objectContaining({code: "invalid-payload"}),
    ])
  })

  it("does not consume unrelated WebView messages", () => {
    expect(
      handleTranslationLexiconMessage({
        data: JSON.stringify({type: "geminiKey", action: "status"}),
        documentUrl: ANDROID_SCREEN.uiOrigin,
        packageName: PACKAGE_NAME,
        screen: ANDROID_SCREEN,
        native: makeNative(),
        files: makeFiles(),
        onLexiconChanged: jest.fn(() => Promise.resolve()),
        reply: jest.fn(),
      }),
    ).toBe(false)
    expect(
      handleTranslationLexiconMessage({
        data: "not-json",
        documentUrl: ANDROID_SCREEN.uiOrigin,
        packageName: PACKAGE_NAME,
        screen: ANDROID_SCREEN,
        native: makeNative(),
        files: makeFiles(),
        onLexiconChanged: jest.fn(() => Promise.resolve()),
        reply: jest.fn(),
      }),
    ).toBe(false)
  })
})
