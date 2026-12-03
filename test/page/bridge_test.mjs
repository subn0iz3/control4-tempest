// Unit check of the weather page's link to its driver (drivers/weatherflow_display/www/app.js): the envelope
// unwrap, the page-id filter, the device filter and the rev filter. Plain node, no packages.
//   node test/page/bridge_test.mjs
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const source = readFileSync(join(here, "../../drivers/weatherflow_display/www/app.js"), "utf8");

let failures = 0;
function check(name, ok) {
  if (ok) {
    console.log("  ok   " + name);
  } else {
    failures++;
    console.error("  FAIL " + name);
  }
}

// app.js with no document only defines WxPage.
const sandbox = { console: { log() {} } };
vm.createContext(sandbox);
vm.runInContext(source, sandbox);
const W = sandbox.WxPage;
check("WxPage defined", W && typeof W.createLink === "function");
check("command names", W.CMD.HELLO === "WX_PAGE_HELLO" && W.CMD.PING === "WX_PAGE_PING" && W.CMD.STATE === "WX_PAGE_STATE");
check("asset root qualified", W.ASSET_ROOT === "controller://driver/weatherflow_display/");

// A fake C4 and fake timers.
function rig() {
  const sent = [];
  const timers = [];
  const shown = [];
  const c4 = {
    subscribed: false,
    subscribeToDataToUi(on) {
      this.subscribed = on;
    },
    sendCommand(name, json, async, toProtocol) {
      sent.push({ name, params: JSON.parse(json), async, toProtocol });
    },
  };
  const t = {
    setTimeout(fn, ms) {
      timers.push({ fn, ms, live: true });
      return timers.length - 1;
    },
    clearTimeout(id) {
      if (timers[id]) timers[id].live = false;
    },
  };
  const link = W.createLink(c4, (m) => shown.push(m), t, "page-1");
  // Runs the newest live timer.
  const tick = () => {
    for (let i = timers.length - 1; i >= 0; i--) {
      if (timers[i].live) {
        timers[i].live = false;
        timers[i].fn();
        return timers[i].ms;
      }
    }
    return null;
  };
  return { c4, sent, timers, shown, link, tick };
}

function env(command, params) {
  return { devicecommand: { command, params: { param: params } } };
}
function stateMsg(fields, wrap) {
  const json = JSON.stringify(fields);
  return env("WX_PAGE_STATE", [{ name: "json", value: wrap ? { static: json } : json }]);
}

console.log("unwrap");
{
  const u = W.unwrap(env("X", [{ name: "a", value: "1" }, { name: "b", value: { static: "2" } }]));
  check("array params", u.command === "X" && u.params.a === "1" && u.params.b === "2");
  const single = W.unwrap(JSON.stringify(env("Y", { name: "json", value: { static: "{}" } })));
  check("string envelope, single param, static value", single.command === "Y" && single.params.json === "{}");
  check("garbage string", W.unwrap("not json") === null);
  check("no devicecommand", W.unwrap({ something: 1 }) === null);
  check("null", W.unwrap(null) === null);
  check("no params", W.unwrap({ devicecommand: { command: "Z" } }).command === "Z");
}

console.log("hello until answered");
{
  const r = rig();
  r.link.start();
  check("subscribed", r.c4.subscribed === true);
  check("hello sent", r.sent.length === 1 && r.sent[0].name === "WX_PAGE_HELLO" && r.sent[0].params.page === "page-1");
  check("async, to protocol", r.sent[0].async === true && r.sent[0].toProtocol === true);
  check("re-hello in 3 s", r.tick() === 3000 && r.sent.length === 2 && r.sent[1].name === "WX_PAGE_HELLO");

  // Foreign messages first, as on a T4: an icon notification and another command. Ignored, no throw.
  check("icon DataToUI ignored", r.link.receive(env("ICON_CHANGED", { name: "icon", value: "rainy" })) === false);
  check("other command ignored", r.link.receive(env("SOMETHING", [{ name: "json", value: "{}" }])) === false);
  check("bad json ignored", r.link.receive(env("WX_PAGE_STATE", [{ name: "json", value: "{" }])) === false);
  check("missing model ignored", r.link.receive(stateMsg({ device: 5, page: "page-1", rev: 1 })) === false);
  check("other page ignored", r.link.receive(stateMsg({ device: 5, page: "page-2", rev: 1, model: { v: 1 } })) === false);
  check("push before answer ignored", r.link.receive(stateMsg({ device: 5, page: null, rev: 7, model: { v: 1 } })) === false);
  check("nothing shown yet", r.shown.length === 0);

  check("our answer shown", r.link.receive(stateMsg({ device: 5, page: "page-1", rev: 3, model: { v: 1, n: "a" } }, true)) === true);
  check("model passed", r.shown.length === 1 && r.shown[0].n === "a");
  const before = r.sent.length;
  check("ping in 15 s", r.tick() === 15000);
  const ping = r.sent[before];
  check("ping carries rev and page", ping && ping.name === "WX_PAGE_PING" && ping.params.rev === 3 && ping.params.page === "page-1");
  check("no more hellos", r.sent.slice(before).every((s) => s.name !== "WX_PAGE_HELLO"));
  check("pings keep going", r.tick() === 15000 && r.sent[r.sent.length - 1].name === "WX_PAGE_PING");

  console.log("after the answer");
  check("other device ignored", r.link.receive(stateMsg({ device: 6, page: null, rev: 9, model: { n: "x" } })) === false);
  check("other page of our device ignored", r.link.receive(stateMsg({ device: 5, page: "page-2", rev: 9, model: { n: "x" } })) === false);
  check("older rev ignored", r.link.receive(stateMsg({ device: 5, page: null, rev: 2, model: { n: "old" } })) === false);
  check("push from our device shown", r.link.receive(stateMsg({ device: 5, page: null, rev: 4, model: { n: "b" } })) === true);
  check("device as string matches", r.link.receive(stateMsg({ device: "5", page: null, rev: 5, model: { n: "c" } })) === true);
  check("shown in order", r.shown.map((m) => m.n).join("") === "abc");
  r.tick();
  check("ping has the new rev", r.sent[r.sent.length - 1].params.rev === 5);
}

console.log("ids from the driver as numbers");
{
  const r = rig();
  r.link.start();
  check("numeric device accepted", r.link.receive(stateMsg({ device: 77, page: "page-1", rev: 1, model: { n: 1 } })) === true);
  check("then string device", r.link.receive(stateMsg({ device: "77", rev: 2, model: { n: 2 } })) === true);
}

if (failures) {
  console.error(`bridge_test: ${failures} failed`);
  process.exit(1);
}
console.log("bridge_test: all passed");
