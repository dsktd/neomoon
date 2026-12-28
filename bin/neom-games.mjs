// neom-games.mjs <arRPC's src directory> ['{"allow":[...],"deny":[...]}']: is a game running on this host?
//
// One look at the processes, one line of JSON: {"running": true, "name": "World of Warcraft"}. The host
// service (bin/neom-host) runs it at its tick. The detection is arRPC's process scan alone, with the
// list of games it ships: never its server, which listens on every interface and takes Discord's socket.
// allow and deny name programs (Wow.exe): deny wins over the list, allow adds what the list misses.
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [src, lists = "{}"] = process.argv.slice(2);
const load = (file) => import(pathToFileURL(join(src, "process", file)).href);
const { default: ProcessServer } = await load("index.js");
const { linux } = await load("native/index.js");

const program = (path) => path.toLowerCase().replaceAll("\\", "/").split("/").pop();
const { allow = [], deny = [] } = JSON.parse(lists);
const allowed = new Set(allow.map(program));
const denied = new Set(deny.map(program));

const programs = new Map((await linux.getProcesses()).map(([pid, path]) => [pid, program(path)]));
const found = [];
// Without the constructor, which would scan again every 5 s; its log would go to our output
const scan = Object.create(ProcessServer.prototype);
scan.handlers = {
  message: (_, { args }) => args.activity && !denied.has(programs.get(args.pid)) && found.push(args.activity.name),
};
console.log = () => {};
await scan.scan();
for (const name of programs.values()) if (allowed.has(name) && !denied.has(name)) found.push(name);

process.stdout.write(JSON.stringify({ running: found.length > 0, name: found[0] ?? null }) + "\n");
