# Interim `@shimizu/hafa-runtime`

This directory stands in for the `engine-v0.2.x` release of the shared runtime until that release exists. It adapts the public prototype (`Shimizu-Technology/hafa-code`, branch `proto/runtime-test`, commit d5300499) to the published 0.2 package API, so Hafa Class imports only the final subpaths and names.

To move to the release, in one PR:

1. Point `@shimizu/hafa-runtime` in `web/package.json` at the release tarball URL and run `npm install`.
2. Add the new build to `api/config/code_workspace_engine.yml` and set `current`.
3. Delete this directory.

`src/runtime/enginePin.test.ts` fails if the three disagree. Fix runtime behaviour in hafa-code, not here.
