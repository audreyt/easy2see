import {useCallback, useEffect, useRef, useState} from "react"
import {useColorScheme, useHistoryState, useSafeArea} from "@mentra/miniapp/ui"

import {BottomNav, type Tab} from "./components/BottomNav"
import {Header} from "./components/Header"
import {ScriptView} from "./components/ScriptView"
import {SettingsView} from "./components/SettingsView"
import {AudiencePresentation} from "./components/AudiencePresentation"
import {PresentationPanel} from "./components/PresentationPanel"
import {builtinPresentation} from "./builtinPresentation"
import {presentationCue} from "../shared/presentation"
import type {Presentation} from "../shared/presentation"
import {useDeveloperMode} from "./hooks/useDeveloperMode"
import {useTeleprompter} from "./hooks/useTeleprompter"
import {useExternalDisplay} from "./hooks/useExternalDisplay"
import {HEADER_FROM, HEADER_TO} from "./lib/theme"

/**
 * App — the WebView root for the teleprompter miniapp.
 *
 * The background JSContext owns all teleprompter logic; this UI is a thin
 * control surface over the channel bus. Two tabs: the Script cockpit
 * (preview + transport + editor) and Settings.
 */
export function App() {
  const [activeTab, setActiveTab] = useHistoryState<Tab>("tab", "script")
  const scheme = useColorScheme()
  const {insets} = useSafeArea()

  // Mirror the host-reported color scheme onto <html> so `.dark` CSS variable
  // overrides and Tailwind `dark:` variants activate together.
  useEffect(() => {
    document.documentElement.classList.toggle("dark", scheme === "dark")
  }, [scheme])
  const {developerMode, holdHandlers} = useDeveloperMode()
  const tp = useTeleprompter()
  const [presentation, setPresentation] = useState<Presentation | null>(null)
  const externalDisplay = useExternalDisplay(presentation, tp)
  const [presentationPanel, setPresentationPanel] = useHistoryState("presentationPanel", false)
  const [audienceOpen, setAudienceOpen] = useHistoryState("audienceOpen", false)
  const [scriptRevision, setScriptRevision] = useState(0)
  const scriptRevisionRef = useRef(0)
  const {pause, loadPresentationScript} = tp
  const presentationRef = useRef(presentation)
  presentationRef.current = presentation
  const currentScriptRef = useRef(tp.settings?.script)
  currentScriptRef.current = tp.settings?.script
  const {restart} = tp
  useEffect(() => {
    if (builtinPresentation && !presentationRef.current && tp.settings?.script === builtinPresentation.script) {
      setPresentation(builtinPresentation)
    }
  }, [tp.settings?.script])
  const returnFromAudience = useCallback(() => setAudienceOpen(false), [setAudienceOpen])
  const leaveAudience = useCallback(() => {
    pause()
    const loaded = presentationRef.current
    if (loaded && currentScriptRef.current === loaded.script) loadPresentationScript(loaded.script)
    else restart()
  }, [pause, loadPresentationScript, restart])

  const importPresentation = (loaded: Presentation) => {
    // Invalidate callbacks from the previous ScriptView, including a debounce
    // scheduled before the picker opened. Remounting also replaces its draft.
    scriptRevisionRef.current += 1
    setScriptRevision(scriptRevisionRef.current)
    setPresentation(loaded)
    loadPresentationScript(loaded.script)
  }

  if (audienceOpen) {
    return <AudiencePresentation
      presentation={presentation}
      cue={presentation ? presentationCue(presentation, tp.settings?.script ?? "", tp.status) : null}
      onReturn={returnFromAudience}
      onLeave={leaveAudience}
    />
  }

  return (
    <div
      className="w-screen h-screen flex overflow-hidden font-sans"
      style={{
        backgroundImage: `linear-gradient(90deg, ${HEADER_FROM}, ${HEADER_TO})`,
        paddingTop: insets.top,
        paddingBottom: insets.bottom,
        paddingLeft: insets.left,
        paddingRight: insets.right,
      }}>
      <div className="min-h-0 flex-1 bg-zinc-100 dark:bg-zinc-950 flex flex-col overflow-hidden">
        <Header connected={tp.connected} />
        {activeTab === "script" && !presentationPanel && (
          <button type="button" className="presentation-entry" onClick={() => setPresentationPanel(true)}>
            Audience presentation{presentation ? ` · ${presentation.title}` : ""}
          </button>
        )}

        <div className="flex-1 min-h-0 overflow-hidden relative">
          {tp.recording?.state === "error" && (
            <div className="absolute top-0 inset-x-0 z-10 px-4 pt-2">
              <p className="text-xs text-white bg-red-600/90 rounded-xl px-3 py-2 shadow">
                {tp.recording.message ?? "Recording could not be saved"}
              </p>
            </div>
          )}
          {!tp.settings ? (
            <div className="flex items-center justify-center h-full">
              <p className="text-zinc-400 dark:text-zinc-500 text-sm">Loading…</p>
            </div>
          ) : activeTab === "settings" ? (
            <SettingsView
              settings={tp.settings}
              onSetWpm={tp.setWpm}
              onSetLines={tp.setLines}
              onSetWidth={tp.setWidth}
              onSetAutoRestart={tp.setAutoRestart}
              onSetShowTimecode={tp.setShowTimecode}
              onSetSaveRecording={tp.setSaveRecording}
            />
          ) : presentationPanel ? (
            <PresentationPanel
              presentation={presentation}
              builtin={presentation === builtinPresentation ? null : builtinPresentation}
              ready={Boolean(presentation && tp.settings.script === presentation.script && tp.status &&
                tp.status.totalWords === presentation.totalWords)}
              playing={tp.status?.state === "playing"}
              externalOpen={externalDisplay.active}
              externalError={externalDisplay.error}
              onExternalDisplay={externalDisplay.supported && presentation?.totalWords ? externalDisplay.open : undefined}
              onImport={importPresentation}
              onPresent={() => {
                tp.setVoiceFollow(true)
                tp.setAutoRestart(false)
                tp.play()
                setAudienceOpen(true)
              }}
              onClear={() => {
                setPresentation(null)
                scriptRevisionRef.current += 1
                setScriptRevision(scriptRevisionRef.current)
                loadPresentationScript("")
              }}
              onClose={() => setPresentationPanel(false)}
            />
          ) : (
            <ScriptView
              key={scriptRevision}
              settings={tp.settings}
              status={tp.status}
              onSetScript={(script) => {
                if (scriptRevision !== scriptRevisionRef.current) return
                tp.setScript(script)
              }}
              onPlay={tp.play}
              onPause={tp.pause}
              onRestart={tp.restart}
              onSeek={tp.seek}
              onNudge={tp.nudge}
              onSetVoiceFollow={tp.setVoiceFollow}
            />
          )}
        </div>

        {developerMode && tp.status && (
          <div className="w-full px-4 py-1.5 bg-zinc-900 text-zinc-300 text-[11px] font-mono flex items-center justify-between">
            <span>
              w {tp.status.wordIndex}/{tp.status.totalWords} · ln {tp.status.topLine}/{tp.status.totalLines}
            </span>
            <span>
              {tp.status.state}
              {tp.status.voiceMode ? " · voice" : " · timed"} · disp {tp.status.hasDisplay ? "1" : "0"}
            </span>
          </div>
        )}

        <BottomNav activeTab={activeTab} onTabChange={setActiveTab} settingsHoldHandlers={holdHandlers} />
      </div>
    </div>
  )
}

export default App

