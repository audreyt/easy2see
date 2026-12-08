import {describe, expect, test} from "bun:test"
import {readdirSync, readFileSync, statSync} from "node:fs"
import {join} from "node:path"

// Glasses text must reach the Even G2 as plain `text` elements so the
// firmware draws it in its own font. `rich_text` (and images) are rasterized
// on the phone into bitmap tiles: blurrier, slower, and limited to a small
// tile pool. Tibetan, which the G2 firmware has no glyphs for, still gets a
// bitmap: the host driver reroutes any text element containing U+0F00–0FFF,
// so miniapp code never needs `rich_text` for it.
const BACKGROUND = join(import.meta.dir, "background")

function* sourceFiles(dir: string): Generator<string> {
  for (const entry of readdirSync(dir)) {
    const p = join(dir, entry)
    if (statSync(p).isDirectory()) yield* sourceFiles(p)
    else if (/\.tsx?$/.test(entry) && !/\.test\.tsx?$/.test(entry) && !entry.endsWith(".d.ts")) yield p
  }
}

describe("G2 firmware font guarantee", () => {
  test("no glasses render path sends rich_text or image elements", () => {
    const offenders: string[] = []
    for (const file of sourceFiles(BACKGROUND)) {
      const code = readFileSync(file, "utf8")
        .replace(/\/\*[\s\S]*?\*\//g, "")
        .replace(/\/\/[^\n]*/g, "")
      if (/["'`]rich_text["'`]|type:\s*["'`]image["'`]/.test(code)) offenders.push(file)
    }
    expect(offenders).toEqual([])
  })
})
