#!/usr/bin/env node
// SPDX-License-Identifier: GPL-3.0-or-later
// Servidor MCP do AltSpace (stdio).
// Lê o estado que o app espelha em ~/Library/Application Support/AltSpace e manda
// comandos pelo esquema altspace://. Nada sai deste Mac.

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { realpathSync } from "node:fs";
import {
  activateApp,
  dryRun,
  isRunning,
  resetSent,
  send,
  sent,
  waitFor,
} from "./lib/app.js";
import {
  currentSpace,
  currentSpaces,
  findSpace,
  flattenSpaces,
  label,
  readState,
  spaceRef,
  windowsOf,
} from "./lib/state.js";

const VERSION = "0.1.0";

const NOT_RUNNING = "AltSpace não está rodando. Abra o AltSpace e tente de novo.";
const NOT_WRITTEN =
  "O AltSpace está aberto mas ainda não escreveu state.json. Espere um instante e chame de novo (list_spaces).";
const SUPPORT_HINT =
  'Se o app estiver aberto há tempo, verifique se ele grava em ~/Library/Application Support/AltSpace/state.json.';

const text = (value) => ({ content: [{ type: "text", text: value }] });
const fail = (value) => ({ content: [{ type: "text", text: value }], isError: true });

const RO = { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false };
const CHANGE = { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false };
const SET = { ...CHANGE, idempotentHint: true };

const spaceArg = z
  .union([z.number().int().positive(), z.string().min(1)])
  .describe(
    'Qual Space: o número global (1 = mais à esquerda na tela) ou o nome que list_spaces mostra, sem diferenciar maiúsculas. Ex.: 3 ou "Pesquisa".',
  );
const optionalSpaceArg = spaceArg
  .optional()
  .describe("Qual Space: número ou nome de list_spaces. Deixe de fora para o Space atual.");

const NEXT = ["next", "right", "proximo", "próximo", "seguinte"];
const PREVIOUS = ["previous", "prev", "left", "anterior"];
const BACK = ["back", "last", "voltar", "anterior_historico"];

async function stateError(problem) {
  if (problem === "partial") return fail("O AltSpace está reescrevendo state.json agora; tente de novo em um instante.");
  if (problem === "invalid") return fail(`O state.json do AltSpace não está no formato esperado. ${SUPPORT_HINT}`);
  if (problem === "unreadable") return fail(`Não consegui ler o state.json do AltSpace (permissão?). ${SUPPORT_HINT}`);
  const running = await isRunning();
  return fail(running ? `${NOT_WRITTEN} ${SUPPORT_HINT}` : NOT_RUNNING);
}

async function loadState() {
  const { state, problem } = await readState();
  return { state, problem, error: state ? null : await stateError(problem) };
}

function windowsKey(window) {
  return `${window.pid ?? "?"}|${window.app ?? ""}|${window.title ?? ""}`;
}

/** Troca de Space e tenta confirmar pelo state.json; nunca inventa confirmação. */
async function switchAndReport(beforeId, requested, { dryText } = {}) {
  if (dryRun()) return text(dryText ?? `Pedido para trocar para ${requested} enviado (modo de teste: o app não foi executado).`);
  const confirmed = await waitFor(async () => {
    const { state } = await readState({ retries: 1 });
    const now = currentSpace(state);
    return now && now.id !== beforeId ? now : null;
  });
  if (confirmed) return text(`Agora: ${label(confirmed)} · ${confirmed.displayName}.`);
  return text(`Pedido para trocar para ${requested} enviado; o AltSpace ainda não confirmou em state.json. Chame current_space em um instante.`);
}

async function step(command, requested) {
  const { state, error } = await loadState();
  if (error) return error;
  const before = currentSpace(state);
  await send(command);
  return switchAndReport(before?.id ?? null, requested);
}

export const tools = [
  {
    name: "list_spaces",
    title: "Listar Spaces",
    description:
      "Lista todos os Spaces (desktops) de todas as telas, com número, nome, ícone, cor, nota, apps e contagem de janelas, marcando os atuais. " +
      "Só leitura. Chame primeiro para obter números e nomes válidos para as outras ferramentas. " +
      "Falha com mensagem clara se o AltSpace não estiver rodando ou ainda não tiver escrito o estado.",
    inputSchema: z.object({}),
    annotations: { title: "Listar Spaces", ...RO },
    run: async () => {
      const { state, error } = await loadState();
      if (error) return error;
      const displays = (state.displays ?? []).filter((display) => Array.isArray(display?.spaces));
      const all = flattenSpaces(state);
      const current = currentSpace(state);
      const lines = [`AltSpace — ${displays.length} tela(s), ${all.length} Space(s)`];
      if (current) lines.push(`Atual: ${label(current)} · ${current.displayName}`);
      else if (state.current) lines.push(`Atual: ${state.current}`);
      for (const display of displays) {
        lines.push("", `${display.name ?? "Tela"} — ${display.spaces.length} Space(s)`);
        for (const space of display.spaces) {
          const mark = space.isCurrent ? "*" : " ";
          const number = String(space.number ?? "?").padStart(2, " ");
          const style = [space.symbol, space.color].filter(Boolean).join(" · ");
          const count = windowsOf(space).length;
          const apps = (space.apps ?? []).join(", ");
          const bits = [
            space.isFullscreen ? "tela cheia" : null,
            style || null,
            count ? `${count} janela(s)` : null,
            apps || null,
          ].filter(Boolean);
          lines.push(`  ${mark} ${number}  ${space.name ?? "sem nome"}${bits.length ? ` · ${bits.join(" · ")}` : ""}`);
          if (space.note) lines.push(`        nota: ${space.note}`);
        }
      }
      return text(lines.join("\n"));
    },
  },

  {
    name: "current_space",
    title: "Space atual",
    description:
      "Diz em qual Space o usuário está agora: nome e número (um por tela, quando há várias). " +
      "Só leitura e mais barato que list_spaces quando você só precisa do Space ativo.",
    inputSchema: z.object({}),
    annotations: { title: "Space atual", ...RO },
    run: async () => {
      const { state, error } = await loadState();
      if (error) return error;
      const active = currentSpaces(state);
      if (!active.length) {
        return text(`O AltSpace não marcou nenhum Space como atual${state.current ? ` (state.current = "${state.current}")` : ""}.`);
      }
      if (active.length === 1) return text(`Agora: ${label(active[0])} · ${active[0].displayName}.`);
      return text(`Agora:\n${active.map((space) => `- ${space.displayName}: ${label(space)}`).join("\n")}`);
    },
  },

  {
    name: "switch_space",
    title: "Trocar de Space",
    description:
      "Mostra outro Space na tela do usuário, na hora e sem animação de slide. " +
      'Aceita número ou nome de list_spaces, e também "next", "previous" (vizinhos) ou "back" (o Space anterior). ' +
      "Só muda o que está visível; nenhuma janela se move. Desfazer: space=\"back\". Devolve o Space em que ficou; falha se o nome não existir.",
    inputSchema: z.object({
      space: spaceArg.describe('Número ou nome de list_spaces, ou "next" / "previous" / "back".'),
    }),
    annotations: { title: "Trocar de Space", ...SET },
    run: async ({ space }) => {
      const { state, error } = await loadState();
      if (error) return error;
      const key = String(space).trim().toLowerCase();
      const before = currentSpace(state);
      if (NEXT.includes(key)) {
        await send("next");
        return switchAndReport(before?.id ?? null, "o próximo Space");
      }
      if (PREVIOUS.includes(key)) {
        await send("previous");
        return switchAndReport(before?.id ?? null, "o Space anterior");
      }
      if (BACK.includes(key)) {
        await send("back");
        return switchAndReport(before?.id ?? null, "o Space anterior do histórico");
      }
      const target = findSpace(state, space);
      if (!target) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
      if (target.isCurrent) return text(`Já está em ${label(target)}.`);
      await send(`switch/${spaceRef(target)}`);
      return switchAndReport(before?.id ?? null, label(target));
    },
  },

  {
    name: "next_space",
    title: "Próximo Space",
    description:
      "Avança um Space na ordem do Mission Control, na tela atual (dá a volta no fim). Só muda o que está visível. " +
      "Desfazer: last_space ou previous_space.",
    inputSchema: z.object({}),
    annotations: { title: "Próximo Space", ...SET },
    run: () => step("next", "o próximo Space"),
  },

  {
    name: "previous_space",
    title: "Space anterior",
    description:
      "Volta um Space na ordem do Mission Control, na tela atual (dá a volta no começo). Só muda o que está visível. " +
      "Desfazer: next_space ou last_space.",
    inputSchema: z.object({}),
    annotations: { title: "Space anterior", ...SET },
    run: () => step("previous", "o Space anterior"),
  },

  {
    name: "last_space",
    title: "Voltar ao Space anterior",
    description:
      "Volta ao Space que estava na tela antes do atual, como o histórico do AltSpace. " +
      "Útil para desfazer um switch_space; não faz nada se não houver histórico.",
    inputSchema: z.object({}),
    annotations: { title: "Voltar ao Space anterior", ...SET },
    run: () => step("back", "o Space anterior do histórico"),
  },

  {
    name: "rename_space",
    title: "Renomear Space",
    description:
      'Dá um nome ao Space, que aparece no menu bar, no overview e nas etiquetas do Mission Control. Texto vazio ("") restaura "Desktop N". ' +
      "Substitui o nome anterior; reversível chamando de novo com o nome antigo (list_spaces mostra o atual). Falha se o Space não existir.",
    inputSchema: z.object({
      space: optionalSpaceArg,
      name: z
        .string()
        .max(60)
        .describe('Novo nome, até 60 caracteres. "" restaura "Desktop N".'),
    }),
    annotations: { title: "Renomear Space", ...SET },
    run: async ({ space, name }) => {
      const { state, error } = await loadState();
      if (error) return error;
      const target = findSpace(state, space);
      if (!target) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
      const old = target.name ?? "(sem nome)";
      await send(`rename/${spaceRef(target)}`, { to: name });
      return text(
        String(name).trim() === ""
          ? `Nome de "${old}" removido; volta a ser "Desktop ${target.number}".`
          : `"${old}" (Desktop ${target.number}) agora se chama "${name}". O state.json pode levar um instante para refletir o novo nome.`,
      );
    },
  },

  {
    name: "set_space_color",
    title: "Cor do Space",
    description:
      'Define a cor do Space, em #RRGGBB (ex.: "#5C9EFF"). Texto vazio ("") volta à cor da paleta. ' +
      "Reversível: chame de novo com a cor antiga (list_spaces mostra a atual). Falha se o Space não existir.",
    inputSchema: z.object({
      space: optionalSpaceArg,
      color: z
        .string()
        .regex(/^(#?[0-9a-fA-F]{6})?$/, "Use #RRGGBB ou vazio.")
        .describe('Cor em #RRGGBB, com ou sem #. "" volta à cor da paleta.'),
    }),
    annotations: { title: "Cor do Space", ...SET },
    run: async ({ space, color }) => {
      const { state, error } = await loadState();
      if (error) return error;
      const target = findSpace(state, space);
      if (!target) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
      const value = String(color ?? "").trim();
      const hex = value === "" || value.startsWith("#") ? value : `#${value}`;
      await send(`color/${spaceRef(target)}`, { to: hex });
      return text(
        hex === ""
          ? `Cor de ${label(target)} removida: volta à cor da paleta.`
          : `Cor de ${label(target)} definida para ${hex}.`,
      );
    },
  },

  {
    name: "set_space_symbol",
    title: "Ícone do Space",
    description:
      'Define o ícone (SF Symbol) do Space, como "paintbrush", "hammer" ou "book". Texto vazio ("") remove o ícone e volta ao padrão. ' +
      'Para descobrir nomes válidos, use o app SF Symbols; símbolos inexistentes são ignorados pelo AltSpace. Falha se o Space não existir.',
    inputSchema: z.object({
      space: optionalSpaceArg,
      symbol: z.string().max(80).describe('Nome de um SF Symbol, ex.: "paintbrush". "" remove o ícone.'),
    }),
    annotations: { title: "Ícone do Space", ...SET },
    run: async ({ space, symbol }) => {
      const { state, error } = await loadState();
      if (error) return error;
      const target = findSpace(state, space);
      if (!target) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
      await send(`symbol/${spaceRef(target)}`, { to: symbol });
      return text(
        String(symbol).trim() === ""
          ? `Ícone de ${label(target)} removido (volta ao padrão).`
          : `Ícone de ${label(target)} definido para "${symbol}".`,
      );
    },
  },

  {
    name: "set_space_note",
    title: "Nota do Space",
    description:
      'Define a nota curta que diz para que serve o Space, ex.: "Faturas do cliente A". list_spaces devolve a nota e o overview a mostra. ' +
      'Substitui a nota anterior; texto vazio ("") remove. Reversível lendo a nota antiga em list_spaces. Falha se o Space não existir.',
    inputSchema: z.object({
      space: optionalSpaceArg,
      text: z.string().max(500).describe('A nota, até 500 caracteres. "" remove.'),
    }),
    annotations: { title: "Nota do Space", ...SET },
    run: async ({ space, text: note }) => {
      const { state, error } = await loadState();
      if (error) return error;
      const target = findSpace(state, space);
      if (!target) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
      await send(`note/${spaceRef(target)}`, { to: note });
      return text(String(note).trim() === "" ? `Nota de ${label(target)} removida.` : `Nota de ${label(target)} salva.`);
    },
  },

  {
    name: "show_overview",
    title: "Abrir overview",
    description:
      "Abre ou fecha o overview do AltSpace: a grade com todos os Spaces e previews das janelas, para o usuário escolher. " +
      "É um interruptor: chamar com o overview aberto fecha. Não muda mais nada; para ver os Spaces como dados, use list_spaces.",
    inputSchema: z.object({}),
    annotations: { title: "Abrir overview", ...CHANGE },
    run: async () => {
      if (!(await isRunning())) return fail(NOT_RUNNING);
      await send("overview");
      return text("Overview alternado: se estava aberto, fechou; se estava fechado, abriu.");
    },
  },

  {
    name: "list_windows",
    title: "Listar janelas",
    description:
      "Lista as janelas abertas por Space, com app, título e pid, marcando o Space atual. " +
      "Só leitura. Use space para ver uma só tela de trabalho; é a base para escolher o que focus_window move ou traz para a frente.",
    inputSchema: z.object({
      space: spaceArg.optional().describe("Limita a um Space (número ou nome). Deixe de fora para todos."),
    }),
    annotations: { title: "Listar janelas", ...RO },
    run: async ({ space }) => {
      const { state, error } = await loadState();
      if (error) return error;
      let spaces = flattenSpaces(state);
      if (space !== undefined) {
        const only = findSpace(state, space);
        if (!only) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
        spaces = [only];
      }
      const groups = spaces.filter((candidate) => windowsOf(candidate).length > 0);
      const distinct = new Set();
      for (const candidate of groups) for (const window of windowsOf(candidate)) distinct.add(windowsKey(window));
      if (!groups.length) {
        return text(space !== undefined ? `Nenhuma janela em ${label(spaces[0])}.` : "Nenhuma janela visível nos Spaces.");
      }
      const lines = [];
      for (const candidate of groups) {
        lines.push(`${candidate.isCurrent ? "*" : " "} ${label(candidate)} · ${candidate.displayName}`);
        for (const window of windowsOf(candidate)) {
          lines.push(`    ${window.app ?? "?"}${window.title ? ` — "${window.title}"` : ""} (pid ${window.pid ?? "?"})`);
        }
      }
      return text(`Janelas (${distinct.size}):\n${lines.join("\n")}`);
    },
  },

  {
    name: "focus_window",
    title: "Focar janela",
    description:
      "Leva o usuário até uma janela: troca para o Space dela e ativa o app. " +
      "Informe o app (parte do nome basta) e, se quiser desambiguar, um trecho do título e o space. " +
      "O AltSpace não tem comando para levantar uma janela específica: se o app tiver várias janelas naquele Space, o macOS traz a mais recente. " +
      "Falha com a lista de candidatos se houver mais de uma janela em Spaces diferentes.",
    inputSchema: z.object({
      app: z.string().min(1).describe('Nome ou parte do nome do app, sem diferenciar maiúsculas. Ex.: "Dia".'),
      title: z.string().min(1).optional().describe("Trecho do título da janela, sem diferenciar maiúsculas."),
      space: spaceArg.optional().describe("Limita a busca a um Space (número ou nome)."),
    }),
    annotations: { title: "Focar janela", ...CHANGE },
    run: async ({ app, title, space }) => {
      const { state, error } = await loadState();
      if (error) return error;
      let spaces = flattenSpaces(state);
      if (space !== undefined) {
        const only = findSpace(state, space);
        if (!only) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
        spaces = [only];
      }
      const appQuery = String(app).trim().toLowerCase();
      const titleQuery = title ? String(title).trim().toLowerCase() : null;
      const candidates = [];
      for (const candidate of spaces) {
        for (const window of windowsOf(candidate)) {
          if (!String(window.app ?? "").toLowerCase().includes(appQuery)) continue;
          if (titleQuery && !String(window.title ?? "").toLowerCase().includes(titleQuery)) continue;
          const duplicate = candidates.some(
            (entry) =>
              entry.space.id === candidate.id &&
              entry.window.pid === window.pid &&
              entry.window.title === window.title,
          );
          if (!duplicate) candidates.push({ space: candidate, window });
        }
      }
      if (!candidates.length) {
        const apps = [...new Set(spaces.flatMap((candidate) => candidate.apps ?? []))].sort();
        return fail(
          `Nenhuma janela de "${app}"${title ? ` com "${title}" no título` : ""}. Apps com janelas: ${apps.join(", ") || "nenhum"}.`,
        );
      }
      const onCurrent = candidates.filter((entry) => entry.space.isCurrent);
      let chosen;
      if (onCurrent.length) chosen = onCurrent[0];
      else if (candidates.length === 1) chosen = candidates[0];
      else {
        const list = candidates
          .map((entry) => `- ${entry.window.app} — "${entry.window.title ?? ""}" em ${label(entry.space)}`)
          .join("\n");
        return fail(`Mais de uma janela de "${app}". Repita com space para escolher:\n${list}`);
      }
      const { space: target, window } = chosen;
      if (!target.isCurrent) {
        await send(`switch/${spaceRef(target)}`);
        if (!dryRun()) {
          const confirmed = await waitFor(async () => {
            const { state: now } = await readState({ retries: 1 });
            const active = currentSpace(now);
            return active && active.id === target.id ? active : null;
          });
          if (!confirmed) return fail(`O AltSpace não trocou para ${label(target)}; a janela não foi trazida para a frente.`);
        }
      }
      try {
        await activateApp(window.app ?? app);
      } catch (activationError) {
        return fail(`Trocado para ${label(target)}, mas não consegui ativar "${window.app}": ${activationError.message ?? activationError}`);
      }
      const several = candidates.filter((entry) => entry.space.id === target.id).length > 1;
      return text(
        `Trocado para ${label(target)} e "${window.app}" ativado.` +
          (several
            ? ` Havia ${candidates.length} janela(s) desse app; o macOS traz a mais recente, não necessariamente "${window.title ?? ""}".`
            : ""),
      );
    },
  },

  {
    name: "move_window",
    title: "Mover janela para outro Space",
    description:
      'Move a janela da frente para outro Space, mantendo tamanho e posição. Alvo: número ou nome de list_spaces, ou "next"/"previous". ' +
      "A janela da frente é a última que o usuário focou: num cliente de terminal costuma ser a janela de trabalho; no Claude Desktop é a do próprio Claude. " +
      "A API do macOS pode recusar o movimento em algumas versões; o servidor confirma por state.json quando consegue e avisa quando não.",
    inputSchema: z.object({
      space: spaceArg.describe('Número ou nome de list_spaces, ou "next" / "previous".'),
    }),
    annotations: { title: "Mover janela", ...CHANGE },
    run: async ({ space }) => {
      const { state, error } = await loadState();
      if (error) return error;
      const key = String(space).trim().toLowerCase();

      const moveAndConfirm = async (target, path, description) => {
        const previous = new Set(windowsOf(target).map(windowsKey));
        await send(`move-window/${path}`);
        if (dryRun()) return text(`Pedido para mover a janela da frente para ${description} enviado (modo de teste).`);
        if (!target) {
          return text(`Pedido para mover a janela da frente para ${description} enviado. Confira com list_windows.`);
        }
        const moved = await waitFor(async () => {
          const { state: now } = await readState({ retries: 1 });
          const fresh = flattenSpaces(now).find((candidate) => candidate.id === target.id);
          return fresh && windowsOf(fresh).some((window) => !previous.has(windowsKey(window))) ? fresh : null;
        }, { timeoutMs: 2000 });
        return text(
          moved
            ? `Janela movida para ${label(moved)}.`
            : `Pedido para mover a janela da frente para ${description} enviado, mas o AltSpace não confirmou o movimento em state.json (a API de mover janelas costuma falhar nesta versão do macOS). Confira com list_windows.`,
        );
      };

      // O app resolve "next"/"previous" pelo número global vizinho; usamos o mesmo alvo
      // para poder confirmar o movimento pelo state.json.
      const current = currentSpace(state);
      if (NEXT.includes(key) || PREVIOUS.includes(key)) {
        const delta = NEXT.includes(key) ? 1 : -1;
        const neighbor = current
          ? flattenSpaces(state).find((candidate) => candidate.number === current.number + delta) ?? null
          : null;
        return moveAndConfirm(
          neighbor,
          NEXT.includes(key) ? "next" : "previous",
          NEXT.includes(key) ? "o próximo Space" : "o Space anterior",
        );
      }
      const target = findSpace(state, space);
      if (!target) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
      if (target.isCurrent) return text(`${label(target)} já é o Space atual; a janela não precisa mudar.`);
      return moveAndConfirm(target, spaceRef(target), label(target));
    },
  },

  {
    name: "open_url",
    title: "Abrir link no Space atual",
    description:
      "Abre um link http/https no Space em que o usuário está, em janela nova quando o navegador permitir. " +
      'Use isto em vez de rodar "open" no shell: o open comum joga a página na última janela do navegador, que pode estar em outro Space. ' +
      '"example.com" vira https://example.com. O AltSpace não aceita escolher outro Space por este comando.',
    inputSchema: z.object({
      url: z.string().min(1).describe('O link, ex.: "https://example.com" ou "example.com".'),
    }),
    annotations: { title: "Abrir link", ...CHANGE, openWorldHint: true },
    run: async ({ url }) => {
      if (!(await isRunning())) return fail(NOT_RUNNING);
      let link = String(url).trim();
      if (!/^[a-z][a-z0-9+.-]*:/i.test(link)) link = `https://${link}`;
      let parsed;
      try {
        parsed = new URL(link);
      } catch {
        return fail(`"${url}" não é um link válido.`);
      }
      if (!["http:", "https:"].includes(parsed.protocol)) return fail("Só links http e https podem ser abertos.");
      const { state } = await readState({ retries: 1 });
      const where = currentSpace(state);
      await send("open-url", { url: parsed.href });
      return text(
        `Pedido para abrir ${parsed.href}${where ? ` em ${label(where)}` : " no Space atual"}, em janela nova quando o navegador permitir.`,
      );
    },
  },

  {
    name: "space_summary",
    title: "Resumo de um Space",
    description:
      "Resume um Space em um bloco: posição, tela, nome, ícone, cor, nota, apps e as janelas com título e pid. " +
      "Só leitura. Sem space, resume o Space atual. Use depois de agir para conferir o estado, ou para responder \"o que tem no Desktop 3?\".",
    inputSchema: z.object({
      space: optionalSpaceArg,
    }),
    annotations: { title: "Resumo do Space", ...RO },
    run: async ({ space }) => {
      const { state, error } = await loadState();
      if (error) return error;
      const target = findSpace(state, space);
      if (!target) return fail(`Nenhum Space chamado "${space}". Chame list_spaces para ver os nomes.`);
      const all = flattenSpaces(state);
      const index = all.findIndex((candidate) => candidate.id === target.id);
      const windows = windowsOf(target);
      const lines = [
        `${label(target)} · ${target.displayName}${target.isCurrent ? " · atual" : ""}${target.isFullscreen ? " · tela cheia" : ""}`,
        `Posição: ${index + 1} de ${all.length} Spaces`,
        `Ícone: ${target.symbol || "(padrão)"} · Cor: ${target.color || "(paleta)"}`,
        `Nota: ${target.note || "(nenhuma)"}`,
        `Apps: ${(target.apps ?? []).join(", ") || "(nenhum)"}`,
      ];
      if (windows.length) {
        lines.push(`Janelas (${windows.length}):`);
        for (const window of windows) {
          lines.push(`  - ${window.app ?? "?"}${window.title ? ` — "${window.title}"` : ""} (pid ${window.pid ?? "?"})`);
        }
      } else {
        lines.push("Janelas: nenhuma");
      }
      if (state.current) lines.push(`Space atual: ${state.current}`);
      return text(lines.join("\n"));
    },
  },
];

export async function callTool(name, args = {}) {
  const tool = tools.find((candidate) => candidate.name === name);
  if (!tool) return fail(`Ferramenta desconhecida: ${name}`);
  try {
    return (await tool.run(args ?? {})) ?? text("Feito.");
  } catch (error) {
    return fail(`Erro ao ${name}: ${error?.message ?? error}`);
  }
}

const INSTRUCTIONS = `Servidor MCP do AltSpace: controla os Spaces (desktops) do macOS neste Mac pelo app AltSpace.

Comece por list_spaces para saber os números, nomes, notas e apps de cada Space; as outras ferramentas aceitam número ou nome. Use current_space quando só precisar do Space ativo e space_summary para o retrato de um Space.

Só leitura: list_spaces, current_space, list_windows, space_summary.
Mudam a tela: switch_space, next_space, previous_space, last_space, focus_window, show_overview, open_url.
Mudam a configuração do usuário: rename_space, set_space_color, set_space_symbol, set_space_note, move_window. Renomear, colorir e anotar são fáceis de desfazer (list_spaces mostra os valores atuais); peça confirmação só quando o usuário não pediu a mudança.

Para mostrar uma página (documentação, pull request, dev server local), chame open_url em vez de "open" no shell: o open comum abre na última janela do navegador, que pode estar em outro Space.

Cada comando é um "open -g altspace://..." e só funciona com o AltSpace aberto (macOS 14+). Nada é enviado pela rede. Se uma ferramenta disser que o AltSpace não está rodando, peça ao usuário para abrir o app; se disser que o estado ainda não foi escrito, tente de novo em um instante.`;

const server = new McpServer({ name: "altspace", version: VERSION }, { instructions: INSTRUCTIONS });

for (const tool of tools) {
  server.registerTool(
    tool.name,
    {
      title: tool.title,
      description: tool.description,
      inputSchema: tool.inputSchema,
      annotations: tool.annotations,
    },
    (args) => callTool(tool.name, args),
  );
}

async function main() {
  await server.connect(new StdioServerTransport());
}

// Chamado direto ou pelo symlink de node_modules/.bin (o Node resolve o realpath
// de import.meta.url, mas não o de process.argv[1]): compara os caminhos reais.
function isMain() {
  if (!process.argv[1]) return false;
  try {
    return realpathSync(process.argv[1]) === realpathSync(new URL(import.meta.url));
  } catch {
    return false;
  }
}

if (isMain()) {
  main().catch((error) => {
    console.error(error);
    process.exit(1);
  });
}

export { resetSent, sent };
