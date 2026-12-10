// SPDX-License-Identifier: GPL-3.0-or-later
// Leitura do estado que o app AltSpace espelha em Application Support.
// Nada aqui escreve: o MCP só lê arquivos e manda comandos pelo esquema altspace://.

import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

export const DEFAULT_SUPPORT_DIR = join(homedir(), "Library", "Application Support", "AltSpace");

// O override existe para os testes rodarem contra um diretório de fixture.
export function supportDir() {
  return process.env.ALTSPACE_SUPPORT_DIR || DEFAULT_SUPPORT_DIR;
}

export const statePath = () => join(supportDir(), "state.json");
export const metaPath = () => join(supportDir(), "spaces.json");

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * Lê state.json tolerando o que acontece de verdade:
 * - o app nunca abriu (arquivo ausente) -> problem "missing";
 * - leitura concorrente com a escrita atômica -> tenta de novo e devolve "partial";
 * - arquivo presente mas fora do contrato -> "invalid".
 * Nunca lança: quem chama decide a mensagem.
 */
export async function readState({ retries = 3 } = {}) {
  const path = statePath();
  for (let attempt = 0; attempt < retries; attempt++) {
    let raw;
    try {
      raw = await readFile(path, "utf8");
    } catch (error) {
      if (error.code === "ENOENT") return { state: null, problem: "missing" };
      return { state: null, problem: "unreadable" };
    }

    try {
      const parsed = JSON.parse(raw);
      if (!parsed || typeof parsed !== "object" || !Array.isArray(parsed.displays)) {
        return { state: null, problem: "invalid" };
      }
      return { state: parsed, problem: null };
    } catch {
      // JSON truncado no meio de uma escrita: espera um instante e relê.
      if (attempt < retries - 1) await sleep(60);
    }
  }
  return { state: null, problem: "partial" };
}

/** Todos os Spaces de todas as telas, com o nome da tela junto. */
export function flattenSpaces(state) {
  const spaces = [];
  for (const display of state?.displays ?? []) {
    for (const space of display?.spaces ?? []) {
      if (!space || typeof space !== "object") continue;
      spaces.push({
        ...space,
        displayName: display.name ?? "Tela",
        displayUUID: display.uuid ?? "",
      });
    }
  }
  return spaces;
}

export function currentSpaces(state) {
  return flattenSpaces(state).filter((space) => space.isCurrent === true);
}

/** O Space atual no sentido do app: o da primeira tela, como SpacesModel.currentSpace. */
export function currentSpace(state) {
  return currentSpaces(state)[0] ?? null;
}

/**
 * Acha um Space por número global ou nome (sem diferenciar maiúsculas).
 * O app também aceita prefixo; aqui só quando não há ambiguidade, para nunca
 * renomear ou mover algo no Space errado.
 */
export function findSpace(state, key) {
  if (key === undefined || key === null || String(key).trim() === "") return currentSpace(state);
  const spaces = flattenSpaces(state);
  const text = String(key).trim();
  const byNumber = spaces.find((space) => String(space.number) === text);
  if (byNumber) return byNumber;
  const name = text.toLowerCase();
  const exact = spaces.find((space) => String(space.name ?? "").toLowerCase() === name);
  if (exact) return exact;
  const prefixed = spaces.filter((space) => String(space.name ?? "").toLowerCase().startsWith(name));
  return prefixed.length === 1 ? prefixed[0] : null;
}

export function spaceId(space) {
  return space?.id;
}

/** Referência de path para altspace://: número global é estável e não precisa de escape. */
export function spaceRef(space) {
  if (space?.number !== undefined && space?.number !== null) return String(space.number);
  return encodeURIComponent(String(space?.name ?? ""));
}

/** Janelas de um Space, no formato que o app grava: { pid, app, title }. */
export function windowsOf(space) {
  return (space?.windows ?? []).filter((window) => window && typeof window === "object");
}

/** Nome legível de um Space: "Design (Desktop 3)". */
export function label(space) {
  if (!space) return "desconhecido";
  const number = space.isFullscreen ? "tela cheia" : `Desktop ${space.number ?? "?"}`;
  return `${space.name ?? "sem nome"} (${number})`;
}
