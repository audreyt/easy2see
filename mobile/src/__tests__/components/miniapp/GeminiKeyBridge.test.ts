import {Platform} from "react-native"

import type {MiniappScreen} from "@mentra/engine/miniapp-view"

jest.mock("@mentra/engine-host-internal", () => ({
  miniappOrigin: jest.requireActual("../../../../modules/engine/src/services/miniappOrigin").miniappOrigin,
}))

import {
  GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE,
  handleGeminiKeyMessage,
  isGeminiSpokenOutputSupported,
  type GeminiKeyModule,
} from "@/components/miniapp/GeminiKeyBridge"

const PACKAGE_NAME = "com.mentra.translation"

const ANDROID_SCREEN: MiniappScreen = {
  devBuild: false,
  uiOriginName: PACKAGE_NAME,
  uiOrigin: `https://${PACKAGE_NAME}.miniapp.invalid`,
  uiUri: `https://${PACKAGE_NAME}.miniapp.invalid/ui/index.html`,
  uiRootDir: `file:///data/user/0/${GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE}/files/lmas/${PACKAGE_NAME}/1.0.27/`,
} as MiniappScreen

const IOS_SCREEN: MiniappScreen = {
  devBuild: false,
  uiOriginName: PACKAGE_NAME,
  uiOrigin: `miniapp://${PACKAGE_NAME}`,
  uiUri: `miniapp://${PACKAGE_NAME}/ui/index.html`,
  uiRootDir: `file:///documents/lmas/${PACKAGE_NAME}/1.0.27/`,
} as MiniappScreen

function makeNative(overrides: Partial<GeminiKeyModule> = {}): GeminiKeyModule {
  return {
    getGeminiApiKeyStatus: jest.fn(() => Promise.resolve({configured: false, source: "none"})),
    setGeminiApiKey: jest.fn(() => Promise.resolve({configured: true, source: "keychain"})),
    getGeminiSpokenOutput: jest.fn(() => Promise.resolve(false)),
    setGeminiSpokenOutput: jest.fn((enabled: boolean) => Promise.resolve(enabled)),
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

describe("isGeminiSpokenOutputSupported", () => {
  it("returns true only on Android org.audreyt.easy2see.live when native methods exist", () => {
    const native = makeNative()
    expect(
      isGeminiSpokenOutputSupported({
        platform: "android",
        applicationId: GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE,
        native,
      }),
    ).toBe(true)
  })

  it.each([
    ["ios", GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE, makeNative()],
    ["android", "org.audreyt.easy2see", makeNative()],
    ["android", null, makeNative()],
    ["android", undefined, makeNative()],
    [
      "android",
      GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE,
      {
        getGeminiApiKeyStatus: jest.fn(),
        setGeminiApiKey: jest.fn(),
      },
    ],
    ["android", GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE, null],
  ] as const)("returns false for platform=%s appId=%s", (platform, applicationId, native) => {
    expect(isGeminiSpokenOutputSupported({platform, applicationId, native})).toBe(false)
  })
})

describe("handleGeminiKeyMessage geminiSpokenOutput bridge", () => {
  beforeEach(() => {
    jest.replaceProperty(Platform, "OS", "android")
  })

  it("reads default-off status on Android org.audreyt.easy2see.live and guards delivery to uiUri", async () => {
    const native = makeNative({getGeminiSpokenOutput: jest.fn(() => Promise.resolve(false))})
    const onKeyChanged = jest.fn(() => Promise.resolve())
    const reply = jest.fn()

    const handled = handleGeminiKeyMessage({
      data: JSON.stringify({type: "geminiSpokenOutput", action: "status"}),
      documentUrl: ANDROID_SCREEN.uiOrigin,
      packageName: PACKAGE_NAME,
      applicationId: GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE,
      screen: ANDROID_SCREEN,
      native,
      onKeyChanged,
      reply,
    })

    expect(handled).toBe(true)
    await flushMicrotasks()
    expect(native.getGeminiSpokenOutput).toHaveBeenCalledTimes(1)
    expect(native.setGeminiSpokenOutput).not.toHaveBeenCalled()
    expect(onKeyChanged).not.toHaveBeenCalled()
    expect(reply).toHaveBeenCalledTimes(1)

    const script = reply.mock.calls[0][0] as string
    const trustedDispatch = runInjectedScript(script, `${ANDROID_SCREEN.uiUri}#settings`)
    expect(trustedDispatch).toHaveBeenCalledTimes(1)
    expect(trustedDispatch.mock.calls[0][0].type).toBe("e2s-gemini-spoken-output-status")
    expect(trustedDispatch.mock.calls[0][0].options.detail).toEqual({supported: true, enabled: false})

    const untrustedDispatch = runInjectedScript(script, "https://example.invalid/")
    expect(untrustedDispatch).not.toHaveBeenCalled()
  })

  it("updates spoken output and refreshes local translation on trusted Android live variant", async () => {
    const native = makeNative({setGeminiSpokenOutput: jest.fn((enabled: boolean) => Promise.resolve(enabled))})
    const onKeyChanged = jest.fn(() => Promise.resolve())
    const reply = jest.fn()

    const handled = handleGeminiKeyMessage({
      data: JSON.stringify({type: "geminiSpokenOutput", action: "set", enabled: true}),
      documentUrl: ANDROID_SCREEN.uiOrigin,
      packageName: PACKAGE_NAME,
      applicationId: GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE,
      screen: ANDROID_SCREEN,
      native,
      onKeyChanged,
      reply,
    })

    expect(handled).toBe(true)
    await flushMicrotasks()
    expect(native.setGeminiSpokenOutput).toHaveBeenCalledWith(true)
    expect(onKeyChanged).toHaveBeenCalledTimes(1)
    expect(reply).toHaveBeenCalledTimes(1)

    const dispatch = runInjectedScript(reply.mock.calls[0][0] as string, ANDROID_SCREEN.uiUri)
    expect(dispatch.mock.calls[0][0].options.detail).toEqual({supported: true, enabled: true})
  })

  it("reports unsupported without calling native on non-live Android package or iOS", async () => {
    const native = makeNative()
    const onKeyChanged = jest.fn(() => Promise.resolve())
    const reply = jest.fn()

    handleGeminiKeyMessage({
      data: JSON.stringify({type: "geminiSpokenOutput", action: "set", enabled: true}),
      documentUrl: ANDROID_SCREEN.uiOrigin,
      packageName: PACKAGE_NAME,
      applicationId: "org.audreyt.easy2see",
      screen: ANDROID_SCREEN,
      native,
      onKeyChanged,
      reply,
    })

    await flushMicrotasks()
    expect(native.getGeminiSpokenOutput).not.toHaveBeenCalled()
    expect(native.setGeminiSpokenOutput).not.toHaveBeenCalled()
    expect(onKeyChanged).not.toHaveBeenCalled()
    expect(reply).toHaveBeenCalledTimes(1)
    const androidDispatch = runInjectedScript(reply.mock.calls[0][0] as string, ANDROID_SCREEN.uiUri)
    expect(androidDispatch.mock.calls[0][0].options.detail).toEqual({supported: false, enabled: false})

    jest.replaceProperty(Platform, "OS", "ios")
    reply.mockClear()
    handleGeminiKeyMessage({
      data: JSON.stringify({type: "geminiSpokenOutput", action: "status"}),
      documentUrl: IOS_SCREEN.uiUri,
      packageName: PACKAGE_NAME,
      applicationId: GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE,
      screen: IOS_SCREEN,
      native,
      onKeyChanged,
      reply,
    })

    await flushMicrotasks()
    expect(native.getGeminiSpokenOutput).not.toHaveBeenCalled()
    const iosDispatch = runInjectedScript(reply.mock.calls[0][0] as string, IOS_SCREEN.uiUri)
    expect(iosDispatch.mock.calls[0][0].options.detail).toEqual({supported: false, enabled: false})
  })

  it("consumes and blocks untrusted origins, dev builds, and invalid payloads", async () => {
    const native = makeNative()
    const onKeyChanged = jest.fn(() => Promise.resolve())
    const reply = jest.fn()

    const cases = [
      {
        data: JSON.stringify({type: "geminiSpokenOutput", action: "status"}),
        documentUrl: "https://example.invalid",
        screen: ANDROID_SCREEN,
      },
      {
        data: JSON.stringify({type: "geminiSpokenOutput", action: "status"}),
        documentUrl: ANDROID_SCREEN.uiOrigin,
        screen: {...ANDROID_SCREEN, devBuild: true} as MiniappScreen,
      },
      {
        data: JSON.stringify({type: "geminiSpokenOutput", action: "set", enabled: "yes"}),
        documentUrl: ANDROID_SCREEN.uiOrigin,
        screen: ANDROID_SCREEN,
      },
    ]

    for (const c of cases) {
      expect(
        handleGeminiKeyMessage({
          data: c.data,
          documentUrl: c.documentUrl,
          packageName: PACKAGE_NAME,
          applicationId: GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE,
          screen: c.screen,
          native,
          onKeyChanged,
          reply,
        }),
      ).toBe(true)
    }

    await flushMicrotasks()
    expect(native.getGeminiSpokenOutput).not.toHaveBeenCalled()
    expect(native.setGeminiSpokenOutput).not.toHaveBeenCalled()
    expect(onKeyChanged).not.toHaveBeenCalled()
    expect(reply).not.toHaveBeenCalled()
  })

  it("never leaks native error strings when spoken-output native calls reject", async () => {
    const native = makeNative({
      setGeminiSpokenOutput: jest.fn(() => Promise.reject(new Error("sensitive-internal-token-123"))),
      getGeminiSpokenOutput: jest.fn(() => Promise.resolve(false)),
    })
    const reply = jest.fn()

    handleGeminiKeyMessage({
      data: JSON.stringify({type: "geminiSpokenOutput", action: "set", enabled: true}),
      documentUrl: ANDROID_SCREEN.uiOrigin,
      packageName: PACKAGE_NAME,
      applicationId: GEMINI_SPOKEN_OUTPUT_ANDROID_PACKAGE,
      screen: ANDROID_SCREEN,
      native,
      onKeyChanged: jest.fn(() => Promise.resolve()),
      reply,
    })

    await flushMicrotasks()
    expect(reply).toHaveBeenCalledTimes(1)
    const script = reply.mock.calls[0][0] as string
    expect(script).not.toContain("sensitive-internal-token-123")
    const dispatch = runInjectedScript(script, ANDROID_SCREEN.uiUri)
    expect(dispatch.mock.calls[0][0].options.detail).toEqual({supported: true, enabled: false})
  })
})
