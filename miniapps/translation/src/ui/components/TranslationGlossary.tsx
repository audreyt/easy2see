import {useEffect, useMemo, useRef, useState} from "react"

import type {TranslationLexiconResult} from "../hooks/useTranslationLexicon"
import {
  applyTranslationLexicon,
  parseTranslationLexicon,
  TRANSLATION_LEXICON_FILENAME,
  type TranslationLexiconError,
} from "../lib/translationLexicon"

interface TranslationGlossaryProps {
  savedText: string | null
  supported: boolean
  loaded: boolean
  saving: boolean
  importing: boolean
  exporting: boolean
  onSave: (text: string) => Promise<TranslationLexiconResult>
  onImport: () => Promise<TranslationLexiconResult>
  onExport: (text: string) => Promise<TranslationLexiconResult>
  accentColor?: string
  accentForeground?: string
}

const EXAMPLE_SENTENCE = "Tenzin Yangtso met Tenzin."

export function TranslationGlossary({
  savedText,
  supported,
  loaded,
  saving,
  importing,
  exporting,
  onSave,
  onImport,
  onExport,
  accentColor = "#2089F3",
  accentForeground = "#FFFFFF",
}: TranslationGlossaryProps) {
  const [draft, setDraft] = useState("")
  const [search, setSearch] = useState("")
  const [notice, setNotice] = useState<string | null>(null)
  const [remoteErrors, setRemoteErrors] = useState<TranslationLexiconError[]>([])
  const dirtyRef = useRef(false)

  useEffect(() => {
    if (savedText === null || dirtyRef.current) return
    setDraft(savedText)
  }, [savedText])

  const parsed = useMemo(() => parseTranslationLexicon(draft), [draft])
  const savedParsed = useMemo(() => (savedText === null ? null : parseTranslationLexicon(savedText)), [savedText])
  const unchanged =
    parsed.normalizedText !== null && savedParsed !== null && parsed.normalizedText === savedParsed.normalizedText
  const busy = saving || importing || exporting
  const canSave = supported && !busy && parsed.errors.length === 0 && !unchanged
  const canExport = supported && !busy && parsed.errors.length === 0
  const errors = useMemo(() => {
    const seen = new Set<string>()
    const combined: TranslationLexiconError[] = []
    for (const error of [...parsed.errors, ...remoteErrors]) {
      const key = `${error.line}:${error.code}:${error.message}`
      if (seen.has(key)) continue
      seen.add(key)
      combined.push(error)
    }
    return combined.slice(0, 6)
  }, [parsed.errors, remoteErrors])

  const preview = useMemo(() => applyTranslationLexicon(EXAMPLE_SENTENCE, parsed.entries), [parsed.entries])

  const filteredEntries = useMemo(() => {
    const query = search.trim().toLowerCase()
    if (!query) return parsed.entries
    return parsed.entries.filter(
      (entry) => entry.source.toLowerCase().includes(query) || entry.translation.toLowerCase().includes(query),
    )
  }, [parsed.entries, search])

  const editDraft = (value: string) => {
    dirtyRef.current = true
    setDraft(value)
    setNotice(null)
    setRemoteErrors([])
  }

  const handleSave = async () => {
    setNotice(null)
    setRemoteErrors([])
    const result = await onSave(draft)
    if (result.ok) {
      dirtyRef.current = false
      setNotice("Saved on this device. 已儲存到此裝置，下一次翻譯生效。")
    } else {
      if (result.errors.some((error) => error.code === "refresh-failed") && typeof result.text === "string") {
        dirtyRef.current = false
        setDraft(result.text)
      }
      setRemoteErrors(
        result.errors.length > 0
          ? result.errors
          : [{line: 0, code: "save-failed", message: "Could not save the glossary on this device."}],
      )
    }
  }

  const handleImport = async () => {
    setNotice(null)
    setRemoteErrors([])
    const result = await onImport()
    if (result.canceled) {
      setNotice("Import canceled — nothing changed. 已取消匯入，沒有變更任何內容。")
    } else if (result.ok) {
      dirtyRef.current = true
      setDraft(result.text)
      setNotice("Imported into the editor below. Review it, then tap Save. 已匯入下方編輯區，請檢查後按儲存。")
    } else {
      setRemoteErrors(
        result.errors.length > 0
          ? result.errors
          : [{line: 0, code: "import-failed", message: "Could not import that file."}],
      )
    }
  }

  const handleExport = async () => {
    setNotice(null)
    setRemoteErrors([])
    const result = await onExport(draft)
    if (result.ok && result.canceled) {
      setNotice("Export canceled. 已取消匯出。")
    } else if (result.ok) {
      setNotice(`Shared ${TRANSLATION_LEXICON_FILENAME}. 已分享 ${TRANSLATION_LEXICON_FILENAME}。`)
    } else {
      setRemoteErrors(
        result.errors.length > 0
          ? result.errors
          : [{line: 0, code: "export-failed", message: "Could not export the glossary."}],
      )
    }
  }

  const neutralButton =
    "px-3.5 py-2 rounded-xl text-sm font-medium font-['Red_Hat_Display'] bg-gray-100 hover:bg-gray-200 text-gray-700 dark:bg-zinc-800 dark:hover:bg-zinc-700 dark:text-zinc-200 transition-colors disabled:opacity-40"

  return (
    <div className="space-y-4">
      <h2 className="text-base font-semibold text-gray-900 dark:text-zinc-50 font-['Red_Hat_Display']">
        Glossary <span lang="zh-TW">詞彙表</span>
      </h2>

      <div className="bg-white dark:bg-zinc-900 rounded-2xl p-4 shadow-sm border border-gray-100 dark:border-zinc-800 space-y-3">
        <p className="text-sm text-gray-700 dark:text-zinc-300 font-['Red_Hat_Display'] leading-relaxed">
          English → Mandarin (Taiwan) terms for offline translation, saved on this device in{" "}
          <code className="font-mono text-[13px]">{TRANSLATION_LEXICON_FILENAME}</code>. One{" "}
          <code className="font-mono text-[13px]">source =&gt; translation</code> per line.{" "}
          <span lang="zh-TW">英文翻成臺灣華文時使用，只存在這部裝置。每行一組「英文 =&gt; 臺灣華文」。</span>
        </p>

        <div className="p-3 bg-gray-50 dark:bg-zinc-800 rounded-xl space-y-1">
          <p className="text-[11px] font-semibold text-gray-500 dark:text-zinc-400 font-['Red_Hat_Display']">
            EXAMPLE <span lang="zh-TW">範例</span>
          </p>
          <p className="font-mono text-[13px] text-gray-800 dark:text-zinc-200">
            Tenzin =&gt; <span lang="zh-TW">丹增</span>
          </p>
          <p className="font-mono text-[13px] text-gray-800 dark:text-zinc-200">
            Tenzin Yangtso =&gt; <span lang="zh-TW">丹增央措</span>
          </p>
          {parsed.entries.length > 0 && (
            <p className="text-xs text-gray-600 dark:text-zinc-400 font-['Red_Hat_Display'] leading-relaxed">
              {EXAMPLE_SENTENCE} → <span lang="zh-TW">{preview}</span>
            </p>
          )}
          <p className="text-[11px] text-gray-500 dark:text-zinc-400 font-['Red_Hat_Display'] leading-snug">
            Blank lines and lines starting with # are ignored. An empty glossary{" "}
            <span lang="zh-TW">（空白詞彙表）</span> disables all terms.
          </p>
        </div>

        {loaded && !supported && (
          <p className="text-xs font-['Red_Hat_Display'] px-3 py-2 rounded-xl bg-amber-100 text-amber-800 dark:bg-amber-950 dark:text-amber-300 leading-snug">
            This build cannot save a glossary yet — update the Mentra App.{" "}
            <span lang="zh-TW">此版本尚不能儲存詞彙表，請更新 Mentra App。</span>
          </p>
        )}

        <textarea
          value={draft}
          onChange={(e) => editDraft(e.target.value)}
          disabled={!supported}
          rows={6}
          spellCheck={false}
          autoCorrect="off"
          autoCapitalize="off"
          aria-label="Translation glossary"
          placeholder={"Tenzin Yangtso => 丹增央措"}
          className="w-full px-3 py-2.5 rounded-xl bg-gray-50 dark:bg-zinc-800 border border-gray-200 dark:border-zinc-700 font-mono text-sm text-gray-900 dark:text-zinc-50 placeholder-gray-400 dark:placeholder-zinc-500 focus:outline-none focus:ring-2 disabled:opacity-40 font-['Red_Hat_Display']"
        />

        {errors.length > 0 && (
          <div role="alert" className="space-y-1">
            {errors.map((error, index) => (
              <p
                key={`${error.line}:${error.code}:${index}`}
                className="text-xs text-red-600 dark:text-red-400 font-['Red_Hat_Display']">
                {error.message}
              </p>
            ))}
          </div>
        )}
        {notice && (
          <p aria-live="polite" className="text-xs text-emerald-700 dark:text-emerald-300 font-['Red_Hat_Display']">
            {notice}
          </p>
        )}

        <div className="flex flex-wrap gap-2">
          <button
            type="button"
            disabled={!supported || busy}
            onClick={() => void handleImport()}
            className={neutralButton}>
            {importing ? "Importing…" : "Import .txt 匯入"}
          </button>
          <button type="button" disabled={!canExport} onClick={() => void handleExport()} className={neutralButton}>
            {exporting ? "Exporting…" : "Export / Share 匯出"}
          </button>
          <button
            type="button"
            disabled={!canSave}
            onClick={() => void handleSave()}
            className="px-3.5 py-2 rounded-xl text-sm font-semibold font-['Red_Hat_Display'] transition-colors disabled:opacity-40"
            style={{backgroundColor: accentColor, color: accentForeground}}>
            {saving ? "Saving…" : "Save 儲存"}
          </button>
          {!loaded && (
            <span className="text-xs text-gray-500 dark:text-zinc-400 self-center font-['Red_Hat_Display']">
              Loading glossary…
            </span>
          )}
        </div>

        {parsed.entries.length > 0 && (
          <div className="space-y-2">
            <div className="flex items-center gap-2">
              <input
                type="search"
                value={search}
                onChange={(e) => setSearch(e.target.value)}
                aria-label="Search glossary"
                placeholder="Search source or translation… 搜尋英文或中文"
                className="flex-1 min-w-0 px-3 py-2 rounded-xl bg-gray-50 dark:bg-zinc-800 border border-gray-200 dark:border-zinc-700 text-sm text-gray-900 dark:text-zinc-50 placeholder-gray-400 dark:placeholder-zinc-500 focus:outline-none focus:ring-2 font-['Red_Hat_Display']"
              />
              <span className="text-[11px] text-gray-500 dark:text-zinc-400 font-['Red_Hat_Display'] flex-shrink-0">
                {filteredEntries.length}/{parsed.entries.length}
              </span>
            </div>
            <ul className="space-y-1">
              {filteredEntries.slice(0, 50).map((entry) => (
                <li
                  key={`${entry.line}:${entry.source}`}
                  className="flex items-baseline justify-between gap-3 px-3 py-1.5 rounded-lg bg-gray-50 dark:bg-zinc-800 text-sm font-['Red_Hat_Display']">
                  <span className="text-gray-800 dark:text-zinc-200">{entry.source}</span>
                  <span aria-hidden="true" className="text-gray-400">
                    →
                  </span>
                  <span lang="zh-TW" className="text-gray-800 dark:text-zinc-200 text-right">
                    {entry.translation}
                  </span>
                </li>
              ))}
            </ul>
            {filteredEntries.length > 50 && (
              <p className="text-[11px] text-gray-500 dark:text-zinc-400 font-['Red_Hat_Display']">
                Showing first 50 — refine the search. <span lang="zh-TW">僅顯示前 50 筆，請縮小搜尋。</span>
              </p>
            )}
          </div>
        )}
      </div>
    </div>
  )
}
