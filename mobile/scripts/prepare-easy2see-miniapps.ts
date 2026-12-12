import {mkdir, rename, rm, writeFile} from "node:fs/promises"
import {join, resolve} from "node:path"
import {buildBundle} from "../../sdk/miniapp-cli/src/pack"

const root = resolve(import.meta.dir, "../..")
const sottoOnly = process.env.EASY2SEE_SOTTO_ONLY === "1"
const output = join(root, "mobile/assets/easy2see-generated", sottoOnly ? "sotto" : "")
const apps = [
  ["captions", "com.mentra.captions"],
  ["translation", "com.mentra.translation"],
  ["teleprompter", "com.mentra.teleprompter"],
  ["recorder", "com.mentra.recorder"],
  ["conversate", "org.audreyt.conversate"],
] as const

await mkdir(output, {recursive: true})
const entries: string[] = []
for (const [dir, expected] of apps) {
  const cwd = join(root, "miniapps", dir)
  // Never package yesterday's dist, a private deck selected in the developer
  // shell, or credentials loaded from an app's local .env file.
  await rm(join(cwd, "dist"), {recursive: true, force: true})
  const build = Bun.spawn([process.execPath, "--no-env-file", "run", "build.ts"], {
    cwd,
    env: {
      PATH: process.env.PATH,
      HOME: process.env.HOME,
      NODE_ENV: "production",
      EASY2SEE_SOTTO_ONLY: sottoOnly ? "1" : "0",
    },
    stdout: "inherit",
    stderr: "inherit",
  })
  if (await build.exited !== 0) throw new Error(`Build failed for ${dir}`)
  const {archive, packageName, version, zipName} = await buildBundle({cwd})
  if (packageName !== expected) throw new Error(`Unexpected package identity for ${dir}`)
  await writeFile(join(output, zipName), archive)
  entries.push(
    `  {packageName:${JSON.stringify(packageName)},version:${JSON.stringify(version)},module:require(${JSON.stringify("./" + zipName)})}`,
  )
}
// Publish the catalog only after every referenced archive is on disk.
const temp = join(output, `catalog-${process.pid}.tmp`)
await writeFile(temp, `export const BUNDLED_MINIAPPS = [\n${entries.join(",\n")}\n]\n`)
await rename(temp, join(output, "catalog.js"))
