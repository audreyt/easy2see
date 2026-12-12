import type {MiniappScreen} from "@mentra/engine/miniapp-view"

import {isTrustedTranslationUiMessage} from "./GeminiKeyBridge"
import {
  MAX_TRANSLATION_LEXICON_BYTES,
  parseTranslationLexicon,
  TRANSLATION_LEXICON_FILENAME,
  type TranslationLexiconError,
} from "./translationLexicon"

export const TRANSLATION_LEXICON_REFRESH_FAILED_CODE = "LEXICON_REFRESH_FAILED"

export interface TranslationLexiconModule {
  getTranslationLexicon(): Promise<string>
  setTranslationLexicon(text: string): Promise<void>
}

export type TranslationLexiconPickResult = {canceled: true} | {canceled: false; bytes: Uint8Array; size?: number}

export interface TranslationLexiconFilePort {
  pickTextFile(): Promise<TranslationLexiconPickResult>
  writeShareFile(text: string): Promise<string>
  shareFile(uri: string): Promise<void>
}

type LexiconReply = {
  action: string
  requestId?: string | number
  supported: boolean
  ok?: boolean
  canceled?: boolean
  text?: string
  errors?: TranslationLexiconError[]
}

function isShareCancellation(error: unknown): boolean {
  return error instanceof Error && /did not share|dismiss|cancel/i.test(error.message)
}

function isLexiconRefreshFailedError(error: unknown): boolean {
  return (
    typeof error === "object" &&
    error !== null &&
    "code" in error &&
    (error as {code?: unknown}).code === TRANSLATION_LEXICON_REFRESH_FAILED_CODE
  )
}

/**
 * The installed Translation screen may read/edit the on-device glossary
 * (translation-lexicon.txt) through BluetoothSdk only. Import/export are
 * user-initiated file operations injected by the host; nothing here accepts
 * a caller-supplied path. Glossary entries never cross into host logs.
 */
export function handleTranslationLexiconMessage({
  data,
  documentUrl,
  packageName,
  screen,
  native,
  files,
  reply,
}: {
  readonly data: string
  readonly documentUrl: string | undefined
  readonly packageName: string
  readonly screen: MiniappScreen | null
  readonly native: Partial<TranslationLexiconModule> | null
  readonly files: TranslationLexiconFilePort | null
  readonly reply: (script: string) => void
}): boolean {
  let message: unknown
  try {
    message = JSON.parse(data)
  } catch {
    return false
  }
  if (!message || typeof message !== "object" || !("type" in message) || message.type !== "translationLexicon") {
    return false
  }
  if (!screen || !isTrustedTranslationUiMessage({packageName, documentUrl, screen})) {
    return true
  }
  if (!("action" in message)) return true
  const action = message.action
  if (action !== "status" && action !== "set" && action !== "import" && action !== "export") {
    return true
  }
  const requestId =
    "requestId" in message && (typeof message.requestId === "string" || typeof message.requestId === "number")
      ? message.requestId
      : undefined

  const supported =
    Boolean(native) &&
    typeof native?.getTranslationLexicon === "function" &&
    typeof native?.setTranslationLexicon === "function" &&
    Boolean(files)

  const emit = (detail: LexiconReply) => {
    reply(
      `if(window.location.href.split("#")[0]===${JSON.stringify(screen.uiUri)}){` +
        `window.dispatchEvent(new CustomEvent("e2s-translation-lexicon-status",{detail:${JSON.stringify(detail)}}));}true;`,
    )
  }
  const emitFailure = (code: string, text: string) =>
    emit({
      action,
      requestId,
      supported,
      ok: false,
      errors: [{line: 0, code, message: text}],
    })

  if (!supported) {
    emit({action, requestId, supported: false, ok: false, text: ""})
    return true
  }
  const lexiconNative = native as TranslationLexiconModule
  const filePort = files as TranslationLexiconFilePort

  void (async () => {
    try {
      if (action === "status") {
        const raw: unknown = await lexiconNative.getTranslationLexicon()
        if (typeof raw !== "string") {
          emit({action, requestId, supported: false, ok: false, text: ""})
          return
        }
        emit({action, requestId, supported: true, ok: true, text: raw})
        return
      }

      if (action === "set") {
        if (!("text" in message) || typeof message.text !== "string") {
          emitFailure("invalid-payload", "No glossary text was provided.")
          return
        }
        const parsed = parseTranslationLexicon(message.text)
        if (parsed.errors.length > 0 || parsed.normalizedText === null) {
          emit({action, requestId, supported: true, ok: false, errors: parsed.errors})
          return
        }
        try {
          await lexiconNative.setTranslationLexicon(parsed.normalizedText)
        } catch (error) {
          if (isLexiconRefreshFailedError(error)) {
            emit({
              action,
              requestId,
              supported: true,
              ok: false,
              text: parsed.normalizedText,
              errors: [
                {
                  line: 0,
                  code: "refresh-failed",
                  message:
                    "The glossary was saved, but the active translation session could not refresh. Restart translation to apply changes.",
                },
              ],
            })
            return
          }
          throw error
        }
        emit({action, requestId, supported: true, ok: true, text: parsed.normalizedText})
        return
      }

      if (action === "import") {
        const picked = await filePort.pickTextFile()
        if (picked.canceled) {
          emit({action, requestId, supported: true, ok: false, canceled: true})
          return
        }
        if (
          (typeof picked.size === "number" && picked.size > MAX_TRANSLATION_LEXICON_BYTES) ||
          picked.bytes.length > MAX_TRANSLATION_LEXICON_BYTES
        ) {
          emitFailure("too-large", `The picked file is larger than 64 KiB (${TRANSLATION_LEXICON_FILENAME} limit).`)
          return
        }
        let text: string
        try {
          text = new TextDecoder("utf-8", {fatal: true}).decode(picked.bytes)
        } catch {
          emitFailure("invalid-utf8", "The picked file is not UTF-8 text.")
          return
        }
        emit({action, requestId, supported: true, ok: true, text})
        return
      }

      if (!("text" in message) || typeof message.text !== "string") {
        emitFailure("invalid-payload", "No glossary text was provided.")
        return
      }
      const parsed = parseTranslationLexicon(message.text)
      if (parsed.errors.length > 0 || parsed.normalizedText === null) {
        emit({action, requestId, supported: true, ok: false, errors: parsed.errors})
        return
      }
      const uri = await filePort.writeShareFile(parsed.normalizedText)
      try {
        await filePort.shareFile(uri)
      } catch (error) {
        if (isShareCancellation(error)) {
          emit({action, requestId, supported: true, ok: true, canceled: true})
        } else {
          emitFailure("export-failed", "Could not export the glossary file.")
        }
        return
      }
      emit({action, requestId, supported: true, ok: true})
    } catch {
      // Native/file errors may name paths or entries. Only generic text crosses back.
      if (action === "set") {
        emitFailure("save-failed", "Could not save the glossary on this device. Your previous glossary is unchanged.")
      } else if (action === "import") {
        emitFailure("import-failed", "Could not import that file.")
      } else if (action === "export") {
        emitFailure("export-failed", "Could not export the glossary file.")
      } else {
        emit({action, requestId, supported: false, ok: false, text: ""})
      }
    }
  })()
  return true
}
