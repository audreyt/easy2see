import {getMentraOSGlobals} from "@mentra/miniapp"
import {useState, useEffect} from "react"

import {GeminiApiKeyStatus} from "../hooks/useGeminiKeyStatus"
import {sottoOnly} from "../../shared/release"
import {GeminiSpokenOutputStatus} from "../hooks/useGeminiSpokenOutput"
import {RecordingNotice, TranslationEngine, TranslationSettings} from "../hooks/useSettings"
import type {TranslationLexiconResult} from "../hooks/useTranslationLexicon"
import {DisplayPreview} from "../hooks/useTranslations"
import {getSpokenOutputPresentation} from "../lib/spokenOutput"
import {TranslationGlossary} from "./TranslationGlossary"

interface SettingsProps {
  settings: TranslationSettings | null
  displayPreview: DisplayPreview | null
  recording?: RecordingNotice | null
  geminiKeyStatus?: GeminiApiKeyStatus | null
  geminiKeySaving?: boolean
  onSaveGeminiKey?: (key: string) => void
  onClearGeminiKey?: () => void
  geminiSpokenOutput?: GeminiSpokenOutputStatus | null
  geminiSpokenOutputSaving?: boolean
  onSetGeminiSpokenOutput?: (enabled: boolean) => void
  translationLexiconText?: string | null
  translationLexiconSupported?: boolean
  translationLexiconLoaded?: boolean
  translationLexiconSaving?: boolean
  translationLexiconImporting?: boolean
  translationLexiconExporting?: boolean
  onSaveTranslationLexicon?: (text: string) => Promise<TranslationLexiconResult>
  onImportTranslationLexicon?: () => Promise<TranslationLexiconResult>
  onExportTranslationLexicon?: (text: string) => Promise<TranslationLexiconResult>
  accentColor?: string
  accentForeground?: string
  onUpdateTranslationEngine: (engine: TranslationEngine) => Promise<boolean>
  onUpdateDisplayLines: (lines: number) => Promise<boolean>
  onUpdateDisplayWidth: (width: number) => Promise<boolean>
  onUpdateWordBreaking: (enabled: boolean) => Promise<boolean>
  onUpdateShowOriginalText: (enabled: boolean) => Promise<boolean>
  onUpdateGlassesDisplayMode: (mode: "translation" | "both") => Promise<boolean>
  onUpdateSaveRecording: (enabled: boolean) => Promise<boolean>
}

export function Settings({
  settings,
  displayPreview,
  recording = null,
  geminiKeyStatus = null,
  geminiKeySaving = false,
  onSaveGeminiKey,
  onClearGeminiKey,
  geminiSpokenOutput = null,
  geminiSpokenOutputSaving = false,
  onSetGeminiSpokenOutput,
  translationLexiconText = null,
  translationLexiconSupported = false,
  translationLexiconLoaded = false,
  translationLexiconSaving = false,
  translationLexiconImporting = false,
  translationLexiconExporting = false,
  onSaveTranslationLexicon,
  onImportTranslationLexicon,
  onExportTranslationLexicon,
  accentColor = "#2089F3",
  accentForeground = "#FFFFFF",
  onUpdateTranslationEngine,
  onUpdateDisplayLines,
  onUpdateDisplayWidth,
  onUpdateWordBreaking,
  onUpdateShowOriginalText,
  onUpdateGlassesDisplayMode,
  onUpdateSaveRecording,
}: SettingsProps) {
  const isAndroid = getMentraOSGlobals().platform === "android"
  const [translationEngine, setTranslationEngine] = useState<TranslationEngine>(
    settings?.translationEngine ?? "local",
  )
  const [geminiKeyDraft, setGeminiKeyDraft] = useState("")
  const [displayLines, setDisplayLines] = useState(settings?.displayLines || 3)
  const [displayWidth, setDisplayWidth] = useState(settings?.displayWidth || 1)
  const [wordBreaking, setWordBreaking] = useState(settings?.wordBreaking ?? false)
  const [showOriginalText, setShowOriginalText] = useState(settings?.showOriginalText ?? true)
  const [glassesDisplayMode, setGlassesDisplayMode] = useState<"translation" | "both">(
    settings?.glassesDisplayMode ?? "translation",
  )
  const [saveRecording, setSaveRecording] = useState(settings?.saveRecording ?? false)

  // Sync local state with props when settings change (e.g., from SSE update or initial load)
  useEffect(() => {
    if (settings) {
      setTranslationEngine(settings.translationEngine ?? "local")
      setDisplayLines(settings.displayLines)
      setDisplayWidth(settings.displayWidth)
      setWordBreaking(settings.wordBreaking)
      setShowOriginalText(settings.showOriginalText ?? true)
      setGlassesDisplayMode(settings.glassesDisplayMode ?? "translation")
      setSaveRecording(settings.saveRecording ?? false)
    }
  }, [settings])

  const handleTranslationEngineChange = async (engine: TranslationEngine) => {
    setTranslationEngine(engine)
    const success = await onUpdateTranslationEngine(engine)
    if (!success) {
      setTranslationEngine(settings?.translationEngine ?? "local")
    }
  }

  const handleSaveGeminiKey = () => {
    const trimmed = geminiKeyDraft.trim()
    if (!trimmed) return
    setGeminiKeyDraft("")
    onSaveGeminiKey?.(trimmed)
  }

  const handleClearGeminiKey = () => {
    setGeminiKeyDraft("")
    onClearGeminiKey?.()
  }

  // Each platform keeps the key in its own secure store; name the one this phone has.
  const keyStoreName = isAndroid ? "Android Keystore" : "iOS Keychain"
  const geminiKeyBadge =
    geminiKeyStatus?.source === "keychain"
        ? {label: "Active (Saved)", tone: "bg-emerald-100 text-emerald-800 dark:bg-emerald-950 dark:text-emerald-300"}
        : {label: "Not configured", tone: "bg-amber-100 text-amber-800 dark:bg-amber-950 dark:text-amber-300"}
  const spokenOutput = getSpokenOutputPresentation({
    status: geminiSpokenOutput,
    translationEngine,
    geminiKeyConfigured: geminiKeyStatus ? geminiKeyStatus.configured : null,
  })
  const spokenOutputBadge = spokenOutput.enabled
    ? {label: "On", tone: "bg-emerald-100 text-emerald-800 dark:bg-emerald-950 dark:text-emerald-300"}
    : {label: "Off (Default)", tone: "bg-gray-100 text-gray-700 dark:bg-zinc-800 dark:text-zinc-300"}

  const handleDisplayLinesChange = async (lines: number) => {
    setDisplayLines(lines) // Optimistic update
    const success = await onUpdateDisplayLines(lines)
    if (!success) {
      // Revert on failure
      setDisplayLines(settings?.displayLines || 3)
    }
  }

  const handleDisplayWidthChange = async (width: number) => {
    setDisplayWidth(width) // Optimistic update
    const success = await onUpdateDisplayWidth(width)
    if (!success) {
      // Revert on failure
      setDisplayWidth(settings?.displayWidth || 1)
    }
  }

  const handleWordBreakingChange = async (enabled: boolean) => {
    setWordBreaking(enabled) // Optimistic update
    const success = await onUpdateWordBreaking(enabled)
    if (!success) {
      // Revert on failure
      setWordBreaking(settings?.wordBreaking ?? false)
    }
  }

  const handleShowOriginalTextChange = async (enabled: boolean) => {
    setShowOriginalText(enabled) // Optimistic update
    const success = await onUpdateShowOriginalText(enabled)
    if (!success) {
      // Revert on failure
      setShowOriginalText(settings?.showOriginalText ?? true)
    }
  }

  const handleGlassesDisplayModeChange = async (mode: "translation" | "both") => {
    setGlassesDisplayMode(mode) // Optimistic update
    const success = await onUpdateGlassesDisplayMode(mode)
    if (!success) {
      // Revert on failure
      setGlassesDisplayMode(settings?.glassesDisplayMode ?? "translation")
    }
  }

  const handleSaveRecordingChange = async (enabled: boolean) => {
    setSaveRecording(enabled) // Optimistic update
    const success = await onUpdateSaveRecording(enabled)
    if (!success) {
      // Revert on failure
      setSaveRecording(settings?.saveRecording ?? false)
    }
  }

  if (!settings) {
    return (
      <div className="flex items-center justify-center h-full">
        <p className="text-gray-500 dark:text-zinc-400">Loading settings...</p>
      </div>
    )
  }

  return (
    <div className="h-full overflow-y-auto px-4 py-6 space-y-6 bg-zinc-100 dark:bg-zinc-950">
      {/* Preview Section */}
      <div className="space-y-3">
        <h3 className="text-base font-semibold text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Preview</h3>
        <div className="p-4 bg-white dark:bg-zinc-900 rounded-2xl shadow-sm border border-gray-100 dark:border-zinc-800 min-h-[100px] overflow-x-auto">
          {displayPreview?.text ? (
            <div className="space-y-0.5">
              {displayPreview.lines.map((line, i) => (
                <p
                  key={i}
                  className={`text-xs font-['Red_Hat_Display'] leading-tight whitespace-pre ${
                    displayPreview.isFinal ? "text-gray-800 dark:text-zinc-200" : "text-gray-500 dark:text-zinc-400"
                  }`}>
                  {line || "\u00A0"} {/* Non-breaking space for empty lines */}
                </p>
              ))}
            </div>
          ) : (
            <p className="text-gray-400 dark:text-zinc-500 text-sm font-['Red_Hat_Display'] leading-relaxed italic">
              Translation will appear here
            </p>
          )}
        </div>
      </div>

      {/* Translation Engine */}
      {!sottoOnly && (
      <div className="space-y-4">
        <h2 className="text-base font-semibold text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">
          Translation Engine
        </h2>

        <div className="bg-white dark:bg-zinc-900 rounded-2xl p-4 shadow-sm border border-gray-100 dark:border-zinc-800 space-y-3">
          <div className="grid grid-cols-3 gap-2">
            {(
              [
                {engine: "auto", label: "Gemini Live (Cloud)"},
                {engine: "tibetan_in", label: "Tibetan Input (Cloud)"},
                {engine: "local", label: "On-Device"},
              ] as const
            ).map(({engine, label}) => (
              <button
                key={engine}
                type="button"
                onClick={() => void handleTranslationEngineChange(engine)}
                className={`py-2.5 px-2 rounded-xl text-sm font-medium font-['Red_Hat_Display'] transition-colors ${
                  translationEngine === engine
                    ? "shadow-sm"
                    : "bg-gray-50 text-gray-900 hover:bg-gray-100 dark:bg-zinc-800 dark:text-zinc-50 dark:hover:bg-zinc-700"
                }`}
                style={translationEngine === engine ? {backgroundColor: accentColor, color: accentForeground} : {}}>
                {label}
              </button>
            ))}
          </div>
          <p className="text-xs text-gray-600 dark:text-zinc-400 font-['Red_Hat_Display'] leading-relaxed">
            {translationEngine === "auto"
              ? isAndroid
                ? "Audio is sent to Gemini cloud processing, with on-device fallback for English ↔ Mandarin (Taiwan)."
                : "Audio is sent to Gemini cloud processing, with Apple on-device fallback for supported languages."
              : translationEngine === "tibetan_in"
                ? "Audio is sent to Gemini cloud processing for spoken Tibetan (བོད་སྐད) translation."
                : isAndroid
                  ? "Runs on this device for English ↔ Mandarin (Taiwan). Other languages and Tibetan require Gemini Live."
                  : "Apple speech and translation run on this device. Language models may need downloading."}
          </p>

          {/* Divider */}
          <div className="h-px bg-gray-100 dark:bg-zinc-800 w-full" />

          {/* Gemini API Key (iOS Keychain runtime configuration) */}
          <div className="space-y-2.5">
            <div className="flex items-center justify-between gap-2">
              <span className="text-sm font-medium text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">
                Gemini API Key
              </span>
              <span
                className={`px-2.5 py-0.5 rounded-full text-[11px] font-semibold font-['Red_Hat_Display'] ${geminiKeyBadge.tone}`}>
                {geminiKeyBadge.label}
              </span>
            </div>

            <div className="flex items-center gap-2">
              <input
                type="password"
                autoComplete="off"
                autoCorrect="off"
                autoCapitalize="off"
                spellCheck={false}
                placeholder={
                  geminiKeyStatus?.configured ? "Paste new key to override…" : "Paste Gemini API key…"
                }
                value={geminiKeyDraft}
                onChange={(e) => setGeminiKeyDraft(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter") handleSaveGeminiKey()
                }}
                aria-label="Gemini API Key"
                className="flex-1 min-w-0 px-3 py-2 rounded-xl bg-gray-50 dark:bg-zinc-800 border border-gray-200 dark:border-zinc-700 text-sm text-gray-900 dark:text-zinc-50 placeholder-gray-400 dark:placeholder-zinc-500 focus:outline-none focus:ring-2 font-['Red_Hat_Display']"
              />
              <button
                type="button"
                disabled={geminiKeySaving || !geminiKeyDraft.trim()}
                onClick={handleSaveGeminiKey}
                className="px-3.5 py-2 rounded-xl text-sm font-semibold font-['Red_Hat_Display'] transition-colors disabled:opacity-40 flex-shrink-0"
                style={{backgroundColor: accentColor, color: accentForeground}}>
                {geminiKeySaving ? "Saving…" : "Save"}
              </button>
              {geminiKeyStatus?.source === "keychain" && (
                <button
                  type="button"
                  disabled={geminiKeySaving}
                  onClick={handleClearGeminiKey}
                  className="px-3 py-2 rounded-xl text-sm font-medium font-['Red_Hat_Display'] bg-gray-100 hover:bg-gray-200 text-gray-700 dark:bg-zinc-800 dark:hover:bg-zinc-700 dark:text-zinc-200 transition-colors disabled:opacity-40 flex-shrink-0">
                  Clear
                </button>
              )}
            </div>
            <p className="text-[11px] text-gray-500 dark:text-zinc-400 font-['Red_Hat_Display'] leading-snug">
              Stored privately in this device&apos;s {keyStoreName}. Required for Gemini Live and Tibetan translation.
            </p>
          </div>

          {spokenOutput.visible && (
            <>
              <div className="h-px bg-gray-100 dark:bg-zinc-800 w-full" />

              <div className="space-y-2.5">
                <div className="flex items-center justify-between gap-2">
                  <span className="text-sm font-medium text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">
                    Spoken Gemini 4 Live Translate
                  </span>
                  <span
                    className={`px-2.5 py-0.5 rounded-full text-[11px] font-semibold font-['Red_Hat_Display'] ${spokenOutputBadge.tone}`}>
                    {spokenOutputBadge.label}
                  </span>
                </div>

                <div className="flex items-center justify-between p-3 bg-gray-50 dark:bg-zinc-800 rounded-xl">
                  <div className="flex-1 pr-4">
                    <p className="text-sm text-gray-700 dark:text-zinc-200 font-['Red_Hat_Display']">
                      {spokenOutput.enabled
                        ? "Plays spoken Gemini 4 Live Translate audio through MemoMind glasses using Gemini cloud and your API key."
                        : "Off by default. Turn on to hear spoken Gemini 4 Live Translate audio through MemoMind glasses (uses Gemini cloud with your API key)."}
                    </p>
                  </div>
                  <button
                    type="button"
                    disabled={geminiSpokenOutputSaving}
                    onClick={() => onSetGeminiSpokenOutput?.(!spokenOutput.enabled)}
                    className={`relative inline-flex h-7 w-12 flex-shrink-0 items-center rounded-full transition-colors disabled:opacity-50 ${
                      spokenOutput.enabled ? "" : "bg-gray-300 dark:bg-zinc-600"
                    }`}
                    style={spokenOutput.enabled ? {backgroundColor: accentColor} : {}}
                    role="switch"
                    aria-checked={spokenOutput.enabled}
                    aria-label="Spoken Gemini 4 Live Translate">
                    <span
                      className={`inline-block h-5 w-5 transform rounded-full bg-white shadow-sm transition-transform ${
                        spokenOutput.enabled ? "translate-x-6" : "translate-x-1"
                      }`}
                    />
                  </button>
                </div>

                <p className="text-[11px] text-gray-500 dark:text-zinc-400 font-['Red_Hat_Display'] leading-snug">
                  {spokenOutput.noticeKind === "on-device"
                    ? "On-Device mode is selected: translation stays offline and text-only. Switch to Gemini Live (Cloud) above to use spoken audio."
                    : spokenOutput.noticeKind === "missing-key"
                      ? "Add your Gemini API key above to use spoken Gemini cloud translation."
                      : "Uses Gemini cloud audio only while a cloud engine is active. On-Device mode stays offline and text-only."}
                </p>
              </div>
            </>
          )}
        </div>
      </div>

      )}

      {/* Glossary (offline English -> zh-TW terms; shown in offline builds too) */}
      {onSaveTranslationLexicon && onImportTranslationLexicon && onExportTranslationLexicon && (
        <TranslationGlossary
          savedText={translationLexiconText}
          supported={translationLexiconSupported}
          loaded={translationLexiconLoaded}
          saving={translationLexiconSaving}
          importing={translationLexiconImporting}
          exporting={translationLexiconExporting}
          onSave={onSaveTranslationLexicon}
          onImport={onImportTranslationLexicon}
          onExport={onExportTranslationLexicon}
          accentColor={accentColor}
          accentForeground={accentForeground}
        />
      )}

      {/* Glasses Display Settings */}
      <div className="space-y-4">
        <h2 className="text-base font-semibold text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Glasses Display Settings</h2>

        <div className="bg-white dark:bg-zinc-900 rounded-2xl p-4 shadow-sm border border-gray-100 dark:border-zinc-800 space-y-6">
          {/* Display Lines */}
          <div className="space-y-3">
            <div className="flex items-center gap-3">
              <svg
                width="24"
                height="24"
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                strokeWidth="2"
                className="text-gray-900 dark:text-zinc-50">
                <path d="M4 8V5a1 1 0 0 1 1-1h3" />
                <path d="M16 4h3a1 1 0 0 1 1 1v3" />
                <path d="M20 16v3a1 1 0 0 1-1 1h-3" />
                <path d="M8 20H5a1 1 0 0 1-1-1v-3" />
              </svg>
              <span className="text-base font-medium text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Display lines</span>
            </div>

            <div className="grid grid-cols-4 gap-2">
              {[2, 3, 4, 5].map((lines) => (
                <button
                  key={lines}
                  onClick={() => handleDisplayLinesChange(lines)}
                  className={`py-3 rounded-xl text-lg font-medium font-['Red_Hat_Display'] transition-colors ${
                    displayLines === lines ? "shadow-sm" : "bg-gray-50 text-gray-900 hover:bg-gray-100 dark:bg-zinc-800 dark:text-zinc-50 dark:hover:bg-zinc-700"
                  }`}
                  style={displayLines === lines ? {backgroundColor: accentColor, color: accentForeground} : {}}>
                  {lines}
                </button>
              ))}
            </div>
          </div>

          {/* Divider */}
          <div className="h-px bg-gray-100 dark:bg-zinc-800 w-full" />

          {/* Display Width */}
          <div className="space-y-3">
            <div className="flex items-center gap-3">
              <svg
                width="24"
                height="24"
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                strokeWidth="2"
                className="text-gray-900 dark:text-zinc-50">
                <path d="M17 8l4 4-4 4" />
                <path d="M7 16l-4-4 4-4" />
                <line x1="3" y1="12" x2="21" y2="12" />
              </svg>
              <span className="text-base font-medium text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Display Width</span>
            </div>

            <div className="grid grid-cols-3 gap-2">
              {[
                {value: 0, label: "Narrow"},
                {value: 1, label: "Medium"},
                {value: 2, label: "Wide"},
              ].map((option) => (
                <button
                  key={option.value}
                  onClick={() => handleDisplayWidthChange(option.value)}
                  className={`py-3 rounded-xl text-base font-medium font-['Red_Hat_Display'] transition-colors ${
                    displayWidth === option.value ? "shadow-sm" : "bg-gray-50 text-gray-900 hover:bg-gray-100 dark:bg-zinc-800 dark:text-zinc-50 dark:hover:bg-zinc-700"
                  }`}
                  style={displayWidth === option.value ? {backgroundColor: accentColor, color: accentForeground} : {}}>
                  {option.label}
                </button>
              ))}
            </div>
          </div>

          {/* Divider */}
          <div className="h-px bg-gray-100 dark:bg-zinc-800 w-full" />

          {/* Word Breaking */}
          <div className="space-y-3">
            <div className="flex items-center gap-3">
              <svg
                width="24"
                height="24"
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                strokeWidth="2"
                className="text-gray-900 dark:text-zinc-50">
                <path d="M4 7h16" />
                <path d="M4 12h10" />
                <path d="M4 17h13" />
                <path d="M18 14l2 2-2 2" />
              </svg>
              <span className="text-base font-medium text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Word Breaking</span>
            </div>

            <div className="flex items-center justify-between p-3 bg-gray-50 dark:bg-zinc-800 rounded-xl">
              <div className="flex-1 pr-4">
                <p className="text-sm text-gray-700 dark:text-zinc-200 font-['Red_Hat_Display']">
                  {wordBreaking
                    ? "Break words with hyphens to fill each line completely"
                    : "Keep words whole, break only at spaces"}
                </p>
              </div>
              <button
                onClick={() => handleWordBreakingChange(!wordBreaking)}
                className={`relative inline-flex h-7 w-12 items-center rounded-full transition-colors ${
                  wordBreaking ? "" : "bg-gray-300 dark:bg-zinc-600"
                }`}
                style={wordBreaking ? {backgroundColor: accentColor} : {}}
                role="switch"
                aria-checked={wordBreaking}>
                <span
                  className={`inline-block h-5 w-5 transform rounded-full bg-white shadow-sm transition-transform ${
                    wordBreaking ? "translate-x-6" : "translate-x-1"
                  }`}
                />
              </button>
            </div>
          </div>

          {/* Glasses Display Content */}
          <div className="space-y-3">
            <div className="flex items-center gap-3">
              <svg
                width="24"
                height="24"
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                strokeWidth="2"
                className="text-gray-900 dark:text-zinc-50">
                <path d="M3 9h18" />
                <path d="M3 15h18" />
                <rect x="3" y="4" width="18" height="16" rx="2" />
              </svg>
              <span className="text-base font-medium text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Display content</span>
            </div>

            <div className="flex gap-2">
              {(
                [
                  {mode: "translation", label: "Translation only"},
                  {mode: "both", label: "Translation + transcription"},
                ] as const
              ).map(({mode, label}) => (
                <button
                  key={mode}
                  onClick={() => handleGlassesDisplayModeChange(mode)}
                  className={`flex-1 px-3 py-2 rounded-xl text-sm font-medium font-['Red_Hat_Display'] transition-colors ${
                    glassesDisplayMode === mode ? "" : "bg-gray-100 text-gray-600 dark:bg-zinc-800 dark:text-zinc-300"
                  }`}
                  style={glassesDisplayMode === mode ? {backgroundColor: accentColor, color: accentForeground} : {}}>
                  {label}
                </button>
              ))}
            </div>
          </div>
        </div>
      </div>

      {/* Phone List Settings */}
      <div className="space-y-4">
        <h2 className="text-base font-semibold text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Translation List</h2>

        <div className="bg-white dark:bg-zinc-900 rounded-2xl p-4 shadow-sm border border-gray-100 dark:border-zinc-800 space-y-3">
          <div className="flex items-center gap-3">
            <svg
              width="24"
              height="24"
              viewBox="0 0 24 24"
              fill="none"
              stroke="currentColor"
              strokeWidth="2"
              className="text-gray-900 dark:text-zinc-50">
              <path d="m5 8 6 6" />
              <path d="m4 14 6-6 2-3" />
              <path d="M2 5h12" />
              <path d="M7 2h1" />
              <path d="m22 22-5-10-5 10" />
              <path d="M14 18h6" />
            </svg>
            <span className="text-base font-medium text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Show original language</span>
          </div>

          <div className="flex items-center justify-between p-3 bg-gray-50 dark:bg-zinc-800 rounded-xl">
            <div className="flex-1 pr-4">
              <p className="text-sm text-gray-700 dark:text-zinc-200 font-['Red_Hat_Display']">
                {showOriginalText
                  ? "Each card shows what was said, plus the translation"
                  : "Each card shows the translation only"}
              </p>
            </div>
            <button
              onClick={() => handleShowOriginalTextChange(!showOriginalText)}
              className={`relative inline-flex h-7 w-12 items-center rounded-full transition-colors ${
                showOriginalText ? "" : "bg-gray-300 dark:bg-zinc-600"
              }`}
              style={showOriginalText ? {backgroundColor: accentColor} : {}}
              role="switch"
              aria-checked={showOriginalText}>
              <span
                className={`inline-block h-5 w-5 transform rounded-full bg-white shadow-sm transition-transform ${
                  showOriginalText ? "translate-x-6" : "translate-x-1"
                }`}
              />
            </button>
          </div>
        </div>
      </div>

      {/* Recording */}
      <div className="space-y-4">
        <h2 className="text-base font-semibold text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">Recording</h2>

        <div className="bg-white dark:bg-zinc-900 rounded-2xl p-4 shadow-sm border border-gray-100 dark:border-zinc-800 space-y-3">
          <div className="flex items-center gap-3">
            <svg
              width="24"
              height="24"
              viewBox="0 0 24 24"
              fill="none"
              stroke="currentColor"
              strokeWidth="2"
              className="text-gray-900 dark:text-zinc-50">
              <path d="M12 2a3 3 0 0 0-3 3v6a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z" />
              <path d="M19 10v1a7 7 0 0 1-14 0v-1" />
              <line x1="12" y1="18" x2="12" y2="22" />
            </svg>
            <span className="text-base font-medium text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">
              Save recording when session ends
            </span>
          </div>

          <div className="flex items-center justify-between p-3 bg-gray-50 dark:bg-zinc-800 rounded-xl">
            <div className="flex-1 pr-4">
              <p className="text-sm text-gray-700 dark:text-zinc-200 font-['Red_Hat_Display']">
                {saveRecording
                  ? "Session audio and a bilingual transcript are saved to Files › On My iPhone › Easy2See › Recordings"
                  : "Nothing is recorded. Turn on to save audio + transcript to Files when the session ends"}
              </p>
            </div>
            <button
              onClick={() => handleSaveRecordingChange(!saveRecording)}
              className={`relative inline-flex h-7 w-12 items-center rounded-full transition-colors ${
                saveRecording ? "" : "bg-gray-300 dark:bg-zinc-600"
              }`}
              style={saveRecording ? {backgroundColor: accentColor} : {}}
              role="switch"
              aria-checked={saveRecording}
              aria-label="Save recording when session ends">
              <span
                className={`inline-block h-5 w-5 transform rounded-full bg-white shadow-sm transition-transform ${
                  saveRecording ? "translate-x-6" : "translate-x-1"
                }`}
              />
            </button>
          </div>

          {recording && recording.state !== "idle" && (
            <p
              className={`text-xs font-['Red_Hat_Display'] px-1 ${
                recording.state === "error"
                  ? "text-red-600 dark:text-red-400"
                  : recording.state === "saved"
                    ? "text-green-600 dark:text-green-400"
                    : "text-gray-500 dark:text-zinc-400"
              }`}>
              {recording.state === "recording" ? "● Recording this session" : recording.message}
            </p>
          )}
        </div>
      </div>
    </div>
  )
}
