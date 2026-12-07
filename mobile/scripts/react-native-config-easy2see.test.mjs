import assert from "node:assert/strict"
import {execFileSync} from "node:child_process"
import path from "node:path"
import test from "node:test"

const mobile = path.resolve(import.meta.dirname, "..")

// The config reads EASY2SEE when it loads, so each case loads it in its own process.
function dependencies(easy2see) {
  const env = {...process.env}
  delete env.EASY2SEE
  if (easy2see) env.EASY2SEE = "1"
  const output = execFileSync(
    "node",
    ["-e", 'console.log(JSON.stringify(require("./react-native.config.js").dependencies))'],
    {cwd: mobile, encoding: "utf8", env},
  )
  return JSON.parse(output)
}

test("Easy2See leaves Firebase out of Android autolinking", () => {
  assert.deepEqual(dependencies(true), {
    "@react-native-firebase/app": {platforms: {android: null}},
    "@react-native-firebase/analytics": {platforms: {android: null}},
  })
})

test("the Mentra App keeps every autolinked dependency", () => {
  assert.deepEqual(dependencies(false), {})
})
