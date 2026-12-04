import {parsePresentation} from "../shared/presentation"
import type {Presentation} from "../shared/presentation"

declare const TELEPROMPTER_BUILTIN_PACK: string | undefined

const pack = typeof TELEPROMPTER_BUILTIN_PACK === "string" ? TELEPROMPTER_BUILTIN_PACK : ""
const parsed = pack ? parsePresentation(pack) : null

export const builtinPresentation: Presentation | null = parsed?.ok ? parsed.presentation : null

