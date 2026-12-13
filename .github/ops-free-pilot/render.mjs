import {resolve} from "node:path";
import {bundle} from "@remotion/bundler";
import {renderMedia, selectComposition} from "@remotion/renderer";

const serveUrl = await bundle({entryPoint: resolve("fixture.tsx")});
const composition = await selectComposition({serveUrl, id: "CloudPilot", logLevel: "warn"});
await renderMedia({
  serveUrl, composition, outputLocation: resolve(process.argv[2]), codec: "h264",
  concurrency: 1, disallowParallelEncoding: true, crf: 20, x264Preset: "veryfast",
  logLevel: "warn",
});
