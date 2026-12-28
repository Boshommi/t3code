// client-runtime resolves its English copy through gt-i18n, which throws until
// it is initialized. Import this before anything that builds labels.
import * as NodeModule from "node:module";

const require = NodeModule.createRequire(
  new URL("../../../packages/client-runtime/package.json", import.meta.url),
);
const { initializeGT } = require("gt-i18n") as {
  initializeGT: (options: { defaultLocale: string }) => unknown;
};
await initializeGT({ defaultLocale: "en" });
