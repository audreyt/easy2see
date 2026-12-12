import {Languages} from "lucide-react"

import {offlineSourceLanguage, resolveOfflineTarget} from "../../shared/offlineLanguages"
import {sottoOnly} from "../../shared/release"
import {TranslationEngine, TranslationSettings} from "../hooks/useSettings"
import {findOfflineLanguage, getFlagEmoji, getLanguageName, getOfflineLanguageName} from "../lib/languages"

const ENGINE_LABELS: Record<TranslationEngine, string> = {
  auto: "Gemini Live · Cloud",
  tibetan_in: "Tibetan Input · Cloud",
  local: "On-Device",
}

interface HeaderProps {
  connected: boolean
  appBarBackground: string
  accentColor: string
  accentForeground: string
  error: string | null
  settings: TranslationSettings | null
  onToggleTargetLanguageSelector: () => void
  onUpdateTranslationEngine: (engine: TranslationEngine) => Promise<boolean>
  onReconnect: () => void
  isTargetLanguageSelectorOpen?: boolean
}

export function Header({
  connected,
  appBarBackground,
  accentColor,
  accentForeground,
  error,
  settings,
  onToggleTargetLanguageSelector,
  onUpdateTranslationEngine,
  onReconnect,
  isTargetLanguageSelectorOpen = false,
}: HeaderProps) {
  const engine: TranslationEngine = settings?.translationEngine ?? "local"
  const isTibetanIn = engine === "tibetan_in"

  const handleToggleTibetanIn = () => {
    void onUpdateTranslationEngine(isTibetanIn ? "auto" : "tibetan_in")
  }

  const offlineTarget = resolveOfflineTarget(settings?.targetLanguage)
  const offlineSource = offlineSourceLanguage(offlineTarget)

  return (
    <div className="w-full flex flex-col">
      {/* Top header bar — reserve right ~112px for the host floating CapsuleMenu */}
      <div
        className="w-full h-[46px] pl-4 pr-[112px] backdrop-blur-lg flex justify-start items-center gap-2.5"
        style={{backgroundColor: appBarBackground}}>
        {/* Title with icon */}
        <div className="flex justify-start items-center gap-2 min-w-0">
          <Languages className="w-5 h-5 flex-shrink-0" color="#FFFFFF" />
          <div className="text-white text-base sm:text-lg font-semibold font-['Red_Hat_Display'] leading-6 truncate">
            Translation
          </div>
        </div>

        {/* Compact engine status indicator — kept on the left clear of CapsuleMenu */}
        {settings && (
          <div
            className="flex items-center gap-1.5 px-2.5 py-0.5 rounded-full bg-white/15 text-white text-[11px] font-semibold font-['Red_Hat_Display'] flex-shrink-0"
            title={`Engine: ${ENGINE_LABELS[engine]}`}>
            <span
              className={`w-1.5 h-1.5 rounded-full ${
                isTibetanIn ? "bg-amber-300" : engine === "local" ? "bg-sky-200" : "bg-emerald-300"
              }`}
            />
            <span>{ENGINE_LABELS[engine]}</span>
          </div>
        )}
      </div>

      {/* Connection error banner */}
      {error && (
        <div className="w-full px-4 py-2 bg-amber-50 dark:bg-amber-950 border-b border-amber-200 dark:border-amber-900 flex justify-between items-center gap-2">
          <div className="flex items-center gap-2 flex-1 min-w-0">
            <div className="w-2 h-2 rounded-full bg-amber-500 flex-shrink-0" />
            <span className="text-amber-800 dark:text-amber-200 text-sm font-medium truncate">{error}</span>
          </div>
          <button
            onClick={onReconnect}
            className="px-3 py-1 bg-amber-500 hover:bg-amber-600 text-white text-sm font-medium rounded-full flex-shrink-0 transition-colors">
            Retry
          </button>
        </div>
      )}

      {/* Target language + 1-tap Tibetan-In control bar - hidden when selector is open */}
      {sottoOnly ? (
        <button
          type="button"
          onClick={onToggleTargetLanguageSelector}
          aria-label="Change target language"
          className="w-full flex items-center gap-2 px-4 py-3 bg-white dark:bg-zinc-900 text-sm text-zinc-900 dark:text-zinc-50 shadow-sm text-left">
          <OfflineLanguageSide code={offlineSource} />
          <span aria-hidden="true">→</span>
          <span aria-hidden="true">{findOfflineLanguage(offlineTarget)?.flag}</span>
          <OfflineLanguageSide code={offlineTarget} primary />
          <svg width="18" height="18" viewBox="0 0 24 24" fill="none" xmlns="http://www.w3.org/2000/svg" className="flex-shrink-0">
            <path d="M6 9L12 15L18 9" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" className="text-gray-600 dark:text-zinc-300" />
          </svg>
        </button>
      ) : !isTargetLanguageSelectorOpen && (
        <div className="w-full px-3 py-2.5 bg-white dark:bg-zinc-900 rounded-bl-2xl rounded-br-2xl backdrop-blur-lg flex items-center justify-between gap-2 shadow-md">
          {settings && (
            <>
              <button
                onClick={onToggleTargetLanguageSelector}
                className="flex-1 min-w-0 flex items-center gap-2 py-0.5 pr-1 rounded-xl hover:bg-gray-50 dark:hover:bg-zinc-800 transition-colors">
                {/* Connection status indicator */}
                <div
                  className={`w-2.5 h-2.5 rounded-full flex-shrink-0 transition-colors ${
                    connected ? "bg-green-500" : "bg-red-500"
                  }`}
                  style={connected ? {backgroundColor: accentColor} : {}}
                  title={connected ? "Connected" : "Disconnected"}
                />

                {/* Target chip */}
                <div className="flex items-center gap-1.5 min-w-0 flex-1 overflow-hidden">
                  <div
                    className="flex items-center gap-1.5 px-2.5 py-1.5 rounded-full min-w-0 max-w-full"
                    style={{backgroundColor: accentColor, color: accentForeground}}>
                    <span className="text-sm flex-shrink-0">{getFlagEmoji(settings.targetLanguage)}</span>
                    <span className="text-xs sm:text-sm font-semibold font-['Red_Hat_Display'] truncate">
                      {getLanguageName(settings.targetLanguage)}
                    </span>
                  </div>
                </div>

                {/* Dropdown arrow */}
                <svg
                  width="18"
                  height="18"
                  viewBox="0 0 24 24"
                  fill="none"
                  xmlns="http://www.w3.org/2000/svg"
                  className="flex-shrink-0">
                  <path
                    d="M6 9L12 15L18 9"
                    stroke="currentColor"
                    strokeWidth="2"
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    className="text-gray-600 dark:text-zinc-300"
                  />
                </svg>
              </button>

              {/* 1-tap Tibetan speech input toggle pill */}
              <button
                type="button"
                onClick={handleToggleTibetanIn}
                aria-pressed={isTibetanIn}
                className={`flex items-center gap-1 px-2.5 py-1.5 rounded-full text-xs font-semibold font-['Red_Hat_Display'] flex-shrink-0 transition-colors border ${
                  isTibetanIn
                    ? "bg-amber-600 text-white border-amber-700 shadow-sm"
                    : "bg-zinc-100 dark:bg-zinc-800 text-zinc-700 dark:text-zinc-200 border-zinc-200 dark:border-zinc-700 hover:bg-zinc-200 dark:hover:bg-zinc-700"
                }`}
                title={
                  isTibetanIn
                    ? "Cloud processing active — tap to return to Gemini Live cloud processing"
                    : "Send spoken Tibetan audio to Gemini cloud processing"
                }>
                <span>🏔️</span>
                <span>བོད་སྐད་ · Cloud</span>
              </button>
            </>
          )}
        </div>
      )}
    </div>
  )
}

function OfflineLanguageSide({code, primary = false}: {code: string; primary?: boolean}) {
  if (code === "zh-TW") {
    return (
      <>
        <span className={primary ? "font-semibold" : undefined} lang="zh-TW">
          臺灣華文
        </span>
        <span className="text-zinc-600 dark:text-zinc-300">{getLanguageName("zh-TW")}</span>
      </>
    )
  }
  return <span className={primary ? "font-semibold" : undefined}>{getOfflineLanguageName(code)}</span>
}
