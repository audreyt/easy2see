import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import test from "node:test";

test("Easy2See resolves production configuration without a navigation token", () => {
	const config = JSON.parse(
		execFileSync("bun", ["expo", "config", "--json"], {
			encoding: "utf8",
			env: {
				...process.env,
				EASY2SEE: "1",
				NODE_ENV: "production",
				EXPO_NO_TELEMETRY: "1",
				EXPO_PUBLIC_MAPBOX_ACCESS_TOKEN: "",
			},
			maxBuffer: 16 * 1024 * 1024,
		}),
	);
	assert.equal(config.extra.easy2see, true);
	assert.equal(config.ios.bundleIdentifier, "org.audreyt.easy2see");
	assert.equal(config.android.package, "org.audreyt.easy2see");
	assert.equal(config.name, "Easy2See");
	// No native meetings: the iOS build leaves out the calling SDK, which links CallKit.
	assert.deepEqual(
		config.plugins.find((plugin) => Array.isArray(plugin) && plugin[0] === "@mentra/acs-meeting"),
		["@mentra/acs-meeting", { ios: false }],
	);
	assert.equal(config.android.googleServicesFile, undefined);
});
