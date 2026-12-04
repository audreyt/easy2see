import {createRoot} from "react-dom/client"
import {isPresentationImage} from "../shared/presentation"
import {ProjectionCanvas} from "../ui/components/ProjectionCanvas"

interface DeckBridge {
  readonly setHostDriven: (enabled: boolean) => void
  readonly setExternalMode: (enabled: boolean) => void
  readonly applyState: (state: unknown) => void
}

declare global {
  interface Window {
    __easy2seeDeck?: DeckBridge
  }
}

const container = document.getElementById("root")
if (!container) throw new Error("Projector root is missing")
const root = createRoot(container)
let hostDriven = false
let external = false
let frame = {image: "", label: "", caption: ""}
const render = () => root.render(<ProjectionCanvas
  image={hostDriven && external ? frame.image : ""}
  label={frame.label}
  caption={hostDriven && external ? frame.caption : ""}
/>)

window.__easy2seeDeck = {
  setHostDriven(enabled) {
    hostDriven = enabled
    render()
  },
  setExternalMode(enabled) {
    external = enabled
    render()
  },
  applyState(value) {
    if (typeof value !== "object" || value === null ||
      !("image" in value) || typeof value.image !== "string" || (value.image !== "" && !isPresentationImage(value.image)) ||
      !("label" in value) || typeof value.label !== "string" ||
      !("caption" in value) || typeof value.caption !== "string") return
    frame = {image: value.image, label: value.label, caption: value.caption}
    render()
  },
}
render()
