import assert from "node:assert/strict"
import {createRequire} from "node:module"
import {join} from "node:path"
import test from "node:test"
import {resolveAndroidPackageName} from "./android-package-name.cjs"

const require = createRequire(import.meta.url)
const RN_CONFIG = join(import.meta.dirname, "..", "react-native.config.js")
/** The Mentra App's identity, whatever EASY2SEE the shell running these tests exports. */
const mentraPackage = (input) => resolveAndroidPackageName({easy2see: "0", ...input})

test("Easy2See keeps its Android package across regions, tracks and variants", () => {
  for (const track of ["dev", "staging"]) {
    for (const region of ["global", "china"]) {
      assert.equal(
        resolveAndroidPackageName({easy2see: "1", track, region, buildName: " QA Build "}),
        "org.audreyt.easy2see",
      )
    }
  }
  assert.equal(resolveAndroidPackageName({easy2see: "0", track: "dev", buildName: ""}), "com.mentra.mentra.dev")
})

test("react-native autolinking uses the Easy2See package from the environment", () => {
  const previous = process.env.EASY2SEE
  process.env.EASY2SEE = "1"
  delete require.cache[RN_CONFIG]
  try {
    assert.equal(require(RN_CONFIG).project.android.packageName, "org.audreyt.easy2see")
  } finally {
    if (previous === undefined) delete process.env.EASY2SEE
    else process.env.EASY2SEE = previous
    delete require.cache[RN_CONFIG]
  }
})

test("defaults to the Mentra applicationId", () => {
  assert.equal(mentraPackage({track: "staging", region: undefined, buildName: undefined}), "com.mentra.mentra")
})

test("china region uses the cn package", () => {
  assert.equal(mentraPackage({track: "staging", region: "china", buildName: ""}), "com.mentra.mentra.cn")
})

test("MENTRAOS_BUILD_NAME suffixes the base package the same way as app.config.ts", () => {
  assert.equal(mentraPackage({track: "staging", buildName: "stable"}), "com.mentra.mentra.stable")
  assert.equal(mentraPackage({track: "staging", buildName: " QA Build "}), "com.mentra.mentra.qabuild")
  assert.equal(mentraPackage({track: "staging", region: "china", buildName: "stable"}), "com.mentra.mentra.cn.stable")
})

test("invalid or empty variant names stay on the base package", () => {
  assert.equal(mentraPackage({track: "staging", buildName: "1stable"}), "com.mentra.mentra")
  assert.equal(mentraPackage({track: "staging", buildName: "bad-name"}), "com.mentra.mentra")
  assert.equal(mentraPackage({track: "staging", buildName: "   "}), "com.mentra.mentra")
})

test("react-native.config.js evaluates MENTRAOS_BUILD_NAME at load time", () => {
  const previous = process.env.MENTRAOS_BUILD_NAME
  const previousTrack = process.env.MENTRA_APP_TRACK
  const previousEasy2See = process.env.EASY2SEE
  process.env.MENTRAOS_BUILD_NAME = "stable"
  delete process.env.EASY2SEE
  process.env.MENTRA_APP_TRACK = "staging"
  delete require.cache[RN_CONFIG]
  try {
    assert.equal(require(RN_CONFIG).project.android.packageName, "com.mentra.mentra.stable")
  } finally {
    if (previous === undefined) delete process.env.MENTRAOS_BUILD_NAME
    else process.env.MENTRAOS_BUILD_NAME = previous
    if (previousTrack === undefined) delete process.env.MENTRA_APP_TRACK
    else process.env.MENTRA_APP_TRACK = previousTrack
    if (previousEasy2See === undefined) delete process.env.EASY2SEE
    else process.env.EASY2SEE = previousEasy2See
    delete require.cache[RN_CONFIG]
  }
})
