import { enableCompileCache } from "node:module";
import { join } from "node:path";

/**
 * The `suica` command. The app and the hooks start it many times an hour, so Node keeps the compiled
 * sources beside the packages: a start takes half the time and a quarter of the CPU. Only imports after
 * this call profit, hence the file of its own.
 */
enableCompileCache(join(import.meta.dirname, "..", "node_modules", ".cache", "suica"));
await import("./commands.ts");
