// SPDX-License-Identifier: GPL-3.0-or-later
// Sobe o servidor pelo transporte stdio e confere o protocolo: ferramentas,
// annotations, instruções e o erro amigável quando não há state.json.
// Não precisa do AltSpace nem toca na tela do usuário.

import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const empty = await mkdtemp(join(tmpdir(), "altspace-mcp-smoke-"));
const server = fileURLToPath(new URL("../index.js", import.meta.url));
const client = new Client({ name: "altspace-smoke", version: "1.0.0" });

await client.connect(
  new StdioClientTransport({
    command: process.execPath,
    args: [server],
    env: { ...process.env, ALTSPACE_SUPPORT_DIR: empty, ALTSPACE_DRY_RUN: "" },
  }),
);

const { tools } = await client.listTools();
assert.equal(tools.length, 16, "esperava 16 ferramentas");
const names = tools.map((tool) => tool.name).sort();
assert.deepEqual(names, [
  "current_space",
  "focus_window",
  "last_space",
  "list_spaces",
  "list_windows",
  "move_window",
  "next_space",
  "open_url",
  "previous_space",
  "rename_space",
  "set_space_color",
  "set_space_note",
  "set_space_symbol",
  "show_overview",
  "space_summary",
  "switch_space",
]);
for (const tool of tools) {
  assert.ok(tool.description?.length >= 60, `${tool.name}: descrição curta demais`);
  for (const hint of ["readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"]) {
    assert.equal(typeof tool.annotations?.[hint], "boolean", `${tool.name}: ${hint} ausente`);
  }
}
assert.ok(client.getInstructions()?.length > 200, "instruções do servidor ausentes");

const readOnly = ["list_spaces", "current_space", "list_windows", "space_summary"];
for (const name of readOnly) {
  const result = await client.callTool({ name, arguments: {} });
  assert.equal(result.isError, true, `${name}: sem state.json deveria ser erro tratado`);
  assert.match(result.content[0].text, /AltSpace/, `${name}: mensagem não menciona o app`);
}

const summary = await client.callTool({ name: "space_summary", arguments: { space: 999 } });
assert.equal(summary.isError, true);

const switchCall = await client.callTool({ name: "switch_space", arguments: { space: 1 } });
assert.equal(switchCall.isError, true, "switch sem app deveria falhar antes de abrir o app");

await client.close();
await rm(empty, { recursive: true, force: true });

console.log(`ok: ${tools.length} ferramentas no protocolo, erro tratado sem AltSpace`);
