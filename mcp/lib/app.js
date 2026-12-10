// SPDX-License-Identifier: GPL-3.0-or-later
// Falar com o AltSpace: cada comando é um `open -g "altspace://..."`.
// O -g evita que o app roube o foco de quem chamou.

import { execFile } from "node:child_process";
import { promisify } from "node:util";

const run = promisify(execFile);
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Modo de teste: registra os comandos em vez de executá-los (ver test/driver.mjs).
export const sent = [];

export const dryRun = () => process.env.ALTSPACE_DRY_RUN === "1";

export async function isRunning() {
  if (dryRun()) return true;
  try {
    await run("/usr/bin/pgrep", ["-x", "AltSpace"]);
    return true;
  } catch {
    return false;
  }
}

/**
 * Monta a URL do comando. Valores percent-encoded com %20, nunca "+",
 * porque o app lê os parâmetros com URLComponents.
 */
export function commandURL(path, query = {}) {
  const qs = Object.entries(query)
    .filter(([, value]) => value !== undefined && value !== null)
    .map(([key, value]) => `${encodeURIComponent(key)}=${encodeURIComponent(String(value))}`)
    .join("&");
  return `altspace://${path}${qs ? `?${qs}` : ""}`;
}

export async function send(path, query = {}) {
  const url = commandURL(path, query);
  if (dryRun()) {
    sent.push(url);
    return url;
  }
  try {
    await run("/usr/bin/open", ["-g", url]);
  } catch (error) {
    throw new Error(
      `Não consegui falar com o AltSpace. Confirme que o app está instalado e aberto. (${error.message ?? error})`,
    );
  }
  return url;
}

/** Traz um app para a frente no Space em que ele está. */
export async function activateApp(app) {
  if (dryRun()) {
    sent.push(`open -a ${app}`);
    return;
  }
  await run("/usr/bin/open", ["-a", app]);
}

/**
 * Espera uma condição virar verdadeira (o app reescreve state.json após agir).
 * Devolve o valor quando aparece, ou null no tempo limite.
 */
export async function waitFor(check, { timeoutMs = 2500, intervalMs = 150 } = {}) {
  if (dryRun()) return null;
  const end = Date.now() + timeoutMs;
  while (Date.now() < end) {
    await sleep(intervalMs);
    try {
      const value = await check();
      if (value) return value;
    } catch {
      // estado sendo reescrito: tenta de novo
    }
  }
  return null;
}

export function resetSent() {
  sent.length = 0;
}
