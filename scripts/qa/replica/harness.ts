// Local harness: load every support-* Edge Function and route /functions/v1/<name>.
const handlers: Record<string, (r: Request) => Response | Promise<Response>> = {};
let current = "";
const realServe = Deno.serve.bind(Deno);
// deno-lint-ignore no-explicit-any
(Deno as any).serve = (a: any, b?: any) => { handlers[current] = typeof a === "function" ? a : b; return {} as any; };
const root = Deno.env.get("FN_ROOT")!;
for (const e of Deno.readDirSync(root)) {
  if (!e.isDirectory || !e.name.startsWith("support-")) continue;
  current = e.name;
  await import(`file://${root}/${e.name}/index.ts`);
}
console.log("loaded", Object.keys(handlers).sort().join(","));
realServe({ port: 8787, onListen: () => console.log("listening 8787") }, (req) => {
  const name = new URL(req.url).pathname.split("/").filter(Boolean).pop()!;
  const h = handlers[name];
  return h ? h(req) : new Response("no fn", { status: 404 });
});
