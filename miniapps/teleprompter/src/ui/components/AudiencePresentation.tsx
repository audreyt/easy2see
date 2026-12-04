import {useEffect, useState} from "react"
import type {Presentation, PresentationCue} from "../../shared/presentation"
import {ProjectionCanvas} from "./ProjectionCanvas"

interface AudiencePresentationProps {
  readonly presentation: Presentation | null
  readonly cue: PresentationCue | null
  readonly onReturn: () => void
  readonly onLeave: () => void
}

/** Public surface: only a full-plane still and prepared English, never controls. */
export function AudiencePresentation({presentation, cue, onReturn, onLeave}: AudiencePresentationProps) {
  const [cleared, setCleared] = useState(false)
  useEffect(() => {
    const key = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault()
        onReturn()
      }
      if (event.key.toLowerCase() === "b" || event.key === ".") setCleared(true)
    }
    window.addEventListener("keydown", key)
    return () => {
      window.removeEventListener("keydown", key)
      onLeave()
    }
  }, [onReturn, onLeave])

  const slide = cue && !cleared ? presentation?.slides[cue.slide] : null
  return <ProjectionCanvas
    image={slide?.image ?? ""}
    label={slide?.label ?? ""}
    caption={cleared ? "" : cue?.en ?? ""}
    onClear={() => setCleared(true)}
  />
}

