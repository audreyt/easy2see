import {useEffect, useRef, useState} from "react"
import {parsePresentation} from "../../shared/presentation"
import type {Presentation} from "../../shared/presentation"

interface PresentationPanelProps {
  readonly presentation: Presentation | null
  readonly builtin: Presentation | null
  readonly ready: boolean
  readonly playing: boolean
  readonly externalError?: string
  readonly externalOpen: boolean
  readonly onExternalDisplay?: () => void
  readonly onImport: (presentation: Presentation) => void
  readonly onPresent: () => void
  readonly onClear: () => void
  readonly onClose: () => void
}

export function PresentationPanel({presentation, builtin, ready, playing, externalError, externalOpen, onExternalDisplay, onImport, onPresent, onClear, onClose}: PresentationPanelProps) {
  const [error, setError] = useState("")
  const [loading, setLoading] = useState(false)
  const input = useRef<HTMLInputElement>(null)
  const active = useRef(true)
  useEffect(() => {
    active.current = true
    return () => { active.current = false }
  }, [])

  const importFile = async (file: File) => {
    setLoading(true)
    setError("")
    try {
      const result = parsePresentation(await file.text())
      if (!result.ok) {
        setError(result.error)
        return
      }
      // Decode before replacing the current script; a corrupt raster is not a
      // usable slideshow even if its data URL has a valid MIME/signature.
      for (const slide of result.presentation.slides) {
        const image = new Image()
        image.src = slide.image
        await image.decode()
      }
      if (active.current) onImport(result.presentation)
    } catch (error) {
      if (!(error instanceof Error) && !(error instanceof DOMException)) throw error
      setError("Could not read the file or decode its images. The current script was kept.")
    } finally {
      setLoading(false)
      if (input.current) input.current.value = ""
    }
  }

  return (
    <section className="presentation-panel" aria-label="Audience presentation">
      <h1>Audience presentation</h1>
      <p>Import an offline JSON talk pack. Its Chinese cues replace the script; prepared English follows the same teleprompter cursor.</p>
      {playing && <p role="status" className="presentation-warning">Playback is active. Importing stops playback and resets the script to the beginning.</p>}
      {builtin && (
        <button type="button" className="presentation-primary" disabled={loading} onClick={() => onImport(builtin)}>
          Load {builtin.title}
        </button>
      )}
      <input ref={input} type="file" accept=".json,application/json" aria-label="Presentation JSON file" disabled={loading}
        onChange={(event) => {
          const file = event.currentTarget.files?.[0]
          if (file) void importFile(file)
        }} />
      {loading && <p role="status">Reading and checking images...</p>}
      {error && <p role="alert" className="presentation-error">{error}</p>}
      {presentation && (
        <div className="presentation-loaded">
          <h2>{presentation.title || "Untitled presentation"}</h2>
          <p>{presentation.slides.length} stills · {presentation.cues.length} cues · {presentation.totalWords} script tokens</p>
          {!ready && <p role="status">Waiting for the script reset. If you edited the script, import the pack again.</p>}
          {presentation.ranges.length < presentation.cues.length &&
            <p>Empty or punctuation-only Chinese cues are skipped by voice. Silent-only slides cannot advance automatically.</p>}
          {onExternalDisplay && <button type="button" className="presentation-external" disabled={!ready || loading || externalOpen} onClick={onExternalDisplay}>
            {externalOpen ? "External display open" : "Open external display"}
          </button>}
          {externalError && <p role="alert" className="presentation-error">{externalError}</p>}
          <button type="button" className="presentation-primary" disabled={!ready || loading || !presentation.totalWords} onClick={onPresent}>
            Start audience presentation
          </button>
          <button type="button" disabled={loading} onClick={onClear}>Clear presentation</button>
        </div>
      )}
      <div className="presentation-instructions">
        <h2>Before mirroring</h2>
        <p>Keep this phone awake and the app in the foreground. Start uses the existing on-device Chinese voice follow; no second microphone or server is used.</p>
        <p>The audience canvas is 16:9. Each still fills that entire plane, with English over its reserved top 25%. The view stays black until the first script token is read. The final cue holds when finished.</p>
        {onExternalDisplay ? <p>Open external display uses this host's HDMI presentation console. Connect a display to show only the audience canvas; the phone keeps the playback and cue controls. Closing the console pauses playback.</p> :
          <p>Screen mirroring includes native chrome and the phone's portrait feed; the 16:9 canvas will be letterboxed inside it. This screen cannot rotate or remove native chrome.</p>}
        <p>Tap the audience canvas or press B to clear it to black. Use the phone's system Back gesture or Escape to return. Playback pauses and the audience cursor resets. Disconnect mirroring before returning to operator controls.</p>
      </div>
      <button type="button" onClick={onClose}>Return to script</button>
    </section>
  )
}

