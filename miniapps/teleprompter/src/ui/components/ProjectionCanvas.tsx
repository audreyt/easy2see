import {useLayoutEffect, useRef} from "react"

interface ProjectionCanvasProps {
  readonly image: string
  readonly label: string
  readonly caption: string
  readonly onClear?: () => void
}

/** The same reading surface serves local audience view and the native projector. */
export function ProjectionCanvas({image, label, caption, onClear}: ProjectionCanvasProps) {
  const captionElement = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    const element = captionElement.current
    if (!element) return
    const fit = () => {
      let size = element.clientWidth * 0.032
      element.style.fontSize = size + "px"
      while ((element.scrollHeight > element.clientHeight || element.scrollWidth > element.clientWidth) && size > 1) {
        size -= 1
        element.style.fontSize = size + "px"
      }
    }
    const observer = new ResizeObserver(fit)
    observer.observe(element)
    fit()
    return () => observer.disconnect()
  }, [caption])

  return (
    <main className="audience-presentation" aria-label="Audience projection" onPointerDown={onClear}>
      <div className="audience-plane">
        {image && <img className="audience-still" src={image} alt={label} />}
        <div className="audience-caption" lang="en" ref={captionElement}>{caption}</div>
      </div>
    </main>
  )
}
