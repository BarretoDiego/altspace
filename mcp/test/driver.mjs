#!/usr/bin/env node
// SPDX-License-Identifier: GPL-3.0-or-later
// Chamadas diretas às ferramentas, sem cliente MCP. Roda em qualquer Mac:
// usa um diretório de fixture e o modo de teste, que registra as URLs em vez de
// abrir o AltSpace. Assim dá para conferir nome, schema, texto e comando de cada ferramenta.

import assert from "node:assert/strict";
import { mkdtemp, mkdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = await mkdtemp(join(tmpdir(), "altspace-mcp-driver-"));
const support = join(root, "support");
await mkdir(support, { recursive: true });
process.env.ALTSPACE_SUPPORT_DIR = support;

const { callTool, resetSent, sent, tools } = await import("../index.js");

const EXPECTED = [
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
];

const FIXTURE = {
  current: "Design",
  displays: [
    {
      uuid: "D1",
      name: "Built-in Retina Display",
      spaces: [
        {
          id: 1,
          number: 1,
          name: "Design",
          symbol: "paintbrush",
          color: "#5C9EFF",
          note: "Cliente A",
          isCurrent: true,
          isFullscreen: false,
          apps: ["Claude", "Dia"],
          windows: [
            { pid: 123, app: "Dia", title: "Docs" },
            { pid: 456, app: "Claude", title: "Chat" },
          ],
        },
        {
          id: 2,
          number: 2,
          name: "Pesquisa",
          symbol: "book",
          color: "",
          note: "",
          isCurrent: false,
          isFullscreen: false,
          apps: ["Safari"],
          windows: [{ pid: 789, app: "Safari", title: "Papers" }],
        },
        {
          id: 3,
          number: 3,
          name: "Design Lab",
          symbol: "hammer",
          color: "",
          note: "",
          isCurrent: false,
          isFullscreen: false,
          apps: [],
          windows: [],
        },
      ],
    },
    {
      uuid: "D2",
      name: "Studio Display",
      spaces: [
        {
          id: 24,
          number: 4,
          name: "Código",
          symbol: "chevron.left.forwardslash.chevron.right",
          color: "#6BD18F",
          note: "",
          isCurrent: false,
          isFullscreen: false,
          apps: ["Code", "Safari"],
          windows: [
            { pid: 101, app: "Safari", title: "Docs da API" },
            { pid: 102, app: "Code", title: "main.swift" },
          ],
        },
        {
          id: 25,
          number: 5,
          name: "Música",
          symbol: "music.note",
          color: "",
          note: "",
          isCurrent: false,
          isFullscreen: false,
          apps: [],
          windows: [],
        },
      ],
    },
  ],
};

const show = (title, result) => {
  console.log(`\n### ${title}${result.isError ? " [erro]" : ""}`);
  console.log(result.content.map((block) => block.text).join("\n"));
};

const stateFile = join(support, "state.json");
const writeState = (value) => writeFile(stateFile, typeof value === "string" ? value : JSON.stringify(value));

// ---- 1. contrato das ferramentas ----
assert.deepEqual(tools.map((tool) => tool.name).sort(), EXPECTED, "lista de ferramentas diferente da esperada");
for (const tool of tools) {
  assert.ok(tool.description.length >= 60, `${tool.name}: descrição curta demais`);
  assert.ok(tool.inputSchema?.shape, `${tool.name}: inputSchema não é z.object`);
  for (const [name, field] of Object.entries(tool.inputSchema.shape)) {
    assert.ok(field.description, `${tool.name}.${name}: parâmetro sem descrição`);
  }
  for (const hint of ["readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"]) {
    assert.equal(typeof tool.annotations[hint], "boolean", `${tool.name}: ${hint} ausente`);
  }
}
const readOnly = tools.filter((tool) => tool.annotations.readOnlyHint).map((tool) => tool.name).sort();
assert.deepEqual(readOnly, ["current_space", "list_spaces", "list_windows", "space_summary"]);
console.log(`ok: ${tools.length} ferramentas, schemas, descrições e annotations`);

// ---- 2. sem state.json: erro claro, sem exceção ----
delete process.env.ALTSPACE_DRY_RUN;
const missing = await callTool("list_spaces");
assert.equal(missing.isError, true, "list_spaces deveria falhar sem state.json");
assert.match(missing.content[0].text, /AltSpace/, "mensagem não menciona o app");
show("list_spaces sem state.json", missing);

// ---- 3. JSON pela metade e fora do formato ----
await writeState('{"current": "Design", "displays": [');
const partial = await callTool("list_spaces");
assert.equal(partial.isError, true);
assert.match(partial.content[0].text, /instante|formato|AltSpace/);
show("list_spaces com JSON truncado", partial);

await writeState({ current: "Design", displays: 3 });
const invalid = await callTool("list_spaces");
assert.equal(invalid.isError, true);
assert.match(invalid.content[0].text, /formato/);
show("list_spaces com JSON inválido", invalid);

// ---- 4. leitura com fixture ----
await writeState(FIXTURE);
process.env.ALTSPACE_DRY_RUN = "1";

const list = await callTool("list_spaces");
assert.ok(!list.isError);
assert.match(list.content[0].text, /\*\s+1\s+Design/);
show("list_spaces", list);

show("current_space", await callTool("current_space"));
show("list_windows", await callTool("list_windows"));
show("list_windows space=2", await callTool("list_windows", { space: 2 }));
show("space_summary", await callTool("space_summary"));
show("space_summary space=Código", await callTool("space_summary", { space: "Código" }));

// ---- 5. comandos: confere a URL exata que o app receberia ----
const command = async (name, args) => {
  resetSent();
  const result = await callTool(name, args);
  assert.ok(!result.isError, `${name} falhou: ${result.content?.[0]?.text}`);
  return { result, url: sent[0], all: [...sent] };
};

let call = await command("switch_space", { space: "Design" });
assert.equal(call.url, undefined, "já está no Space: não deveria mandar comando");
assert.match(call.result.content[0].text, /Já está em Design/);
show("switch_space (já no Space)", call.result);

call = await command("switch_space", { space: 2 });
assert.equal(call.url, "altspace://switch/2");
show("switch_space 2", call.result);

call = await command("next_space");
assert.equal(call.url, "altspace://next");
show("next_space", call.result);

call = await command("previous_space");
assert.equal(call.url, "altspace://previous");
show("previous_space", call.result);

call = await command("last_space");
assert.equal(call.url, "altspace://back");
show("last_space", call.result);

call = await command("rename_space", { space: 2, name: "Pesquisa & Café" });
assert.equal(call.url, "altspace://rename/2?to=Pesquisa%20%26%20Caf%C3%A9");
assert.ok(!call.url.includes("+"), "espaço codificado como +");
show("rename_space 2", call.result);

call = await command("set_space_color", { space: 3, color: "#5C9EFF" });
assert.equal(call.url, "altspace://color/3?to=%235C9EFF");
show("set_space_color 3", call.result);

call = await command("set_space_symbol", { space: 3, symbol: "paintbrush" });
assert.equal(call.url, "altspace://symbol/3?to=paintbrush");
show("set_space_symbol 3", call.result);

call = await command("set_space_note", { space: 3, text: "Cliente A" });
assert.equal(call.url, "altspace://note/3?to=Cliente%20A");
show("set_space_note 3", call.result);

call = await command("set_space_color", { space: 3, color: "" });
assert.equal(call.url, "altspace://color/3?to=");
show("set_space_color 3 (reset)", call.result);

call = await command("show_overview");
assert.equal(call.url, "altspace://overview");
show("show_overview", call.result);

call = await command("move_window", { space: "next" });
assert.equal(call.url, "altspace://move-window/next");
show("move_window next", call.result);

call = await command("move_window", { space: 4 });
assert.equal(call.url, "altspace://move-window/4");
show("move_window 4", call.result);

call = await command("open_url", { url: "example.com" });
assert.equal(call.url, "altspace://open-url?url=https%3A%2F%2Fexample.com%2F");
show("open_url example.com", call.result);

call = await command("focus_window", { app: "Dia" });
assert.deepEqual(call.all, ["open -a Dia"], "janela no Space atual: só ativa o app");
show("focus_window Dia (atual)", call.result);

call = await command("focus_window", { app: "Safari", space: 2 });
assert.deepEqual(call.all, ["altspace://switch/2", "open -a Safari"]);
show("focus_window Safari space=2", call.result);

// ---- 6. erros de argumento não podem virar exceção ----
const ambiguous = await callTool("focus_window", { app: "Safari" });
assert.equal(ambiguous.isError, true, "Safari em dois Spaces deveria pedir desambiguação");
assert.match(ambiguous.content[0].text, /Mais de uma janela/);
show("focus_window Safari (ambíguo)", ambiguous);

const unknown = await callTool("switch_space", { space: "Não Existe" });
assert.equal(unknown.isError, true);
assert.match(unknown.content[0].text, /Nenhum Space chamado/);
show("switch_space inexistente", unknown);

const badUrl = await callTool("open_url", { url: "file:///etc/passwd" });
assert.equal(badUrl.isError, true);
assert.match(badUrl.content[0].text, /http/);
show("open_url file://", badUrl);

const unknownTool = await callTool("nao_existe", {});
assert.equal(unknownTool.isError, true);

console.log(`\nok: ${tools.length} ferramentas testadas (leitura real, comandos em modo de teste)`);
await rm(root, { recursive: true, force: true });
