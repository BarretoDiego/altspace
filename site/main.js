// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace site: English/Portuguese toggle, release info from releases.json, and graceful
// degradation for screenshots that are not published yet. No dependencies.
(function () {
  "use strict";

  var PT = {
    "skip": "Pular para o conteúdo",
    "nav.features": "Recursos",
    "nav.install": "Instalar",
    "nav.changelog": "Novidades",
    "nav.shortcuts": "Atalhos",
    "nav.faq": "Dúvidas",
    "nav.download": "Baixar",
    "hero.eyebrow": "AltSpace para macOS",
    "hero.title": "Todos os Espaços, janelas e apps do seu Mac numa visão fluida.",
    "sc.title": "Atalhos de teclado",
    "sc.lede": "Cada um destes é um módulo: troque as teclas ou desligue tudo em Ajustes › Atalhos. Estes são os padrões.",
    "sc.spaces": "Espaços",
    "sc.overview": "Visão geral dos Espaços (segure ⌃⌥, toque Tab para percorrer)",
    "sc.jump": "Ir direto ao Espaço 1–10",
    "sc.next": "Próximo Espaço (⌃⌥← para o anterior)",
    "sc.quick": "Troca rápida: digite parte do nome do Espaço",
    "sc.windows": "Janelas",
    "sc.switcher": "Alternador de janelas, com prévias ao vivo de todos os Espaços",
    "sc.apps": "Alternador de apps (substitui o do sistema)",
    "sc.send": "Mandar a janela sob o ponteiro para o Espaço 1–10",
    "sc.find": "Achar qualquer janela pelo título, em todos os Espaços",
    "sc.panels": "Painéis",
    "sc.mc": "Superfície do Mission Control: Espaços em cima, janelas embaixo",
    "sc.expose": "Exposé: todas as janelas deste Espaço",
    "sc.appexpose": "Exposé do app: as janelas do app da frente",
    "sc.launchpad": "Launchpad",
    "sc.mouse": "Mouse e trackpad",
    "sc.drag": "Arrastar",
    "sc.drag.d": "Arraste uma janela até a borda para encaixar (estilo Rectangle) ou entre Espaços na visão geral",
    "sc.corners": "Canto quente",
    "sc.corners.d": "Os cantos de Mission Control e Janelas do app abrem os painéis do AltSpace (180 ms)",
    "sc.swipe": "Deslizar",
    "sc.swipe.d": "Vire páginas do Launchpad ou percorra a lista agrupada",
    "sc.settings": "Ajustes, de qualquer painel",
    "faq.title": "Perguntas frequentes",
    "faq.q1": "O AltSpace é gratuito?",
    "faq.a1": "Sim. É código aberto sob GPL-3.0-or-later, sem conta, sem teste e sem telemetria. O código inteiro está no GitHub e as versões são geradas por um workflow público.",
    "faq.q2": "Ele substitui o Mission Control, o ⌘Tab, o Exposé, o Rectangle e o Launchpad?",
    "faq.a2": "Cada um desses é um módulo. Enquanto o AltSpace roda, ele assume o Mission Control, o Exposé do app, o alternador, o encaixe e o Launchpad, e devolve todos os ajustes do macOS ao sair. Desligue o que quiser manter nativo.",
    "faq.q3": "Quais versões do macOS e quais Macs?",
    "faq.a3": "macOS 14 Sonoma ou posterior, em Apple Silicon e Intel. As versões são universais. O SIP continua ligado e nada roda como root.",
    "faq.q4": "Por que ele pede Acessibilidade e Gravação de Tela?",
    "faq.a4": "Acessibilidade permite ler títulos de janelas, mover janelas entre Espaços e registrar atalhos globais. A Gravação de Tela é usada só para desenhar as prévias ao vivo. Nada é gravado, guardado ou enviado — o app fala com este site uma vez por dia para procurar atualização e com o GitHub para baixá-la.",
    "faq.q5": "Por que o macOS avisa na primeira abertura?",
    "faq.a5": "As versões são assinadas, mas ainda não notarizadas pela Apple. Libere uma vez em Ajustes do Sistema › Privacidade e Segurança › Abrir Mesmo Assim, ou instale pelo comando de Terminal acima — por esse caminho o aviso nunca aparece.",
    "faq.q6": "Consigo manter meus atalhos do Rectangle ou do Swift Shift?",
    "faq.a6": "O AltSpace importa os atalhos de encaixe do Rectangle e os ajustes de arraste do Swift Shift na primeira execução, e pausa o encaixe enquanto o Rectangle está rodando.",
    "faq.q7": "Dá para automatizar ou usar com um cliente de IA?",
    "faq.a7": "Sim. Um esquema de URL altspace:// cobre troca de Espaço, mover janelas, layouts, ambientes e painéis, e o repositório traz um servidor MCP para Claude Code, Codex, Cursor e outros clientes. Nenhum dos dois usa a rede.",
    "install.copy": "Copiar",
    "lang.label": "Idioma",
    "hero.pitch": "Troque de Espaço sem animação, mande uma janela para outra mesa e ache qualquer uma com uma tecla. Substitui o Mission Control, o Exposé do app, o ⌘Tab e o Launchpad — e cada parte pode ser desligada.",
    "hero.download": "Baixar para Mac",
    "hero.latest": "Versão mais recente",
    "hero.requires": "macOS 14 Sonoma ou posterior",
    "hero.free": "Livre e de código aberto (GPL-3.0). Sem conta, sem telemetria. Atualiza-se sozinho.",
    "hero.alt": "A visão geral do AltSpace: sete mesas em duas telas, cada cartão mostrando suas janelas, com um campo de busca no topo.",
    "features.title": "O que o AltSpace faz",
    "features.lede": "Cada recurso é um módulo. Desligue o que você não usa e ele deixa de responder aos atalhos.",
    "f.overview.t": "Visão geral dos Espaços",
    "f.overview.d": "Todos os Espaços de todas as telas com prévias ao vivo das janelas. Dê nome e cor às mesas, busque por app ou título de janela, arraste janelas entre Espaços e troque mesas inteiras de lugar.",
    "f.switcher.t": "Alternador de janelas e apps",
    "f.switcher.d": "⌥Tab para janelas e ⌘Tab para apps, em todos os Espaços. Digite para buscar; feche, oculte ou traga uma janela para cá sem largar o teclado.",
    "f.expose.t": "Exposé",
    "f.expose.d": "As janelas deste Espaço lado a lado, ou todas as janelas agrupadas por Espaço. Solte uma janela em outra mesa para movê-la.",
    "f.appexpose.t": "Exposé do app",
    "f.appexpose.d": "Só as janelas do app da frente, de todos os Espaços, no lugar do Exposé nativo.",
    "f.mc.t": "Mission Control",
    "f.mc.d": "Os Espaços de uma tela no alto e as janelas do Espaço escolhido nas posições reais. Arraste uma janela até um Espaço para mandá-la para lá.",
    "f.launchpad.t": "Launchpad",
    "f.launchpad.d": "Uma grade de apps em tela cheia com busca, páginas e reordenação por arrasto. Responde à tecla Launchpad do teclado.",
    "f.groups.t": "Pastas e grupos",
    "f.groups.d": "Junte apps em pastas, esconda os que você nunca abre e mantenha o layout que você montou.",
    "f.snap.t": "Encaixe e arrasto",
    "f.snap.d": "Metades, quartos e terços pelo teclado ou pelas bordas da tela, com uma prévia de onde a janela vai parar. Segure ⌃⇧ para mover ou redimensionar a janela sob o ponteiro.",
    "f.env.t": "Ambientes",
    "f.env.d": "O AltSpace reconhece os monitores que você conecta e restaura os Espaços, apps e posições de janela dessa configuração.",
    "f.menu.t": "Na barra de menus",
    "f.menu.d": "O nome e a cor do Espaço atual, o tempo de hoje em cada Espaço e todas as superfícies a um clique.",
    "f.settings.t": "Do seu jeito",
    "f.settings.d": "Temas, translucidez e tamanhos por superfície, todos os atalhos e um botão para cada módulo. Em inglês e português do Brasil.",
    "install.title": "Instale em um minuto",
    "install.lede": "Três caminhos, o mesmo app assinado: Homebrew, um comando de Terminal ou a imagem de disco.",
    "install.brew.t": "Homebrew",
    "install.brew.d": "Adicione o tap, confie nele uma vez e instale. Depois disso, brew upgrade mantém atualizado.",
    "install.brew.note": "Já instalou pelo DMG? Acrescente --adopt na última linha.",
    "install.dmg.t": "Imagem de disco",
    "install.dmg.d": "O DMG, para instalar à mão: abra e arraste o AltSpace para Aplicativos.",
    "install.dmg.button": "Baixar o DMG",
    "install.1.t": "Abra a imagem de disco",
    "install.1.d": "Baixe o AltSpace.dmg e clique duas vezes nele. Com pressa? O comando de Terminal abaixo instala sem o aviso do Gatekeeper.",
    "install.2.t": "Arraste o AltSpace para Aplicativos",
    "install.2.d": "Depois ejete a imagem de disco.",
    "install.3.t": "Abra pela primeira vez",
    "install.3.d": "As versões são assinadas, mas ainda não notarizadas pela Apple, então o macOS bloqueia a primeira abertura. Abra Ajustes do Sistema › Privacidade e Segurança, encontre o AltSpace e clique em Abrir Mesmo Assim. O mesmo pelo Terminal: xattr -dr com.apple.quarantine /Applications/AltSpace.app. Depois dessa primeira vez, nada pergunta de novo.",
    "install.term.t": "Terminal, sem aviso nenhum",
    "install.term.d": "Baixa a versão mais recente do jeito que o navegador não faz (o macOS não marca o arquivo como vindo da internet), confere a assinatura e copia para Aplicativos.",
    "install.4.t": "Conceda duas permissões",
    "install.4.d": "A janela de configuração guia você por Acessibilidade (atalhos e mover janelas) e Gravação de Tela (prévias ao vivo). Sem Gravação de Tela, os cartões mostram ícones de apps e nada quebra.",
    "updates.title": "As atualizações chegam sozinhas",
    "updates.d1": "O AltSpace consulta este site uma vez por dia em busca de uma nova versão, mostra o que mudou e instala quando você concorda. Toda atualização é assinada, e o AltSpace recusa uma cuja assinatura não confere.",
    "updates.d2": "Mude isso em Ajustes › Sobre › Atualizações, ou escolha Procurar Atualizações… na barra de menus.",
    "updates.source": "Prefere compilar você mesmo?",
    "updates.sourceLink": "Compilar a partir do código",
    "changelog.title": "Novidades",
    "changelog.empty": "As notas de versão ficam no GitHub.",
    "changelog.all": "Todas as versões no GitHub",
    "footer.privacy": "O AltSpace não coleta nada. Ele só se conecta para procurar atualizações neste site uma vez por dia e, quando você aceita uma, para baixá-la do GitHub.",
    "footer.license": "Licença (GPL-3.0)",
    "footer.privacyLink": "Privacidade e permissões",
    "footer.issues": "Relatar um problema",
    "dyn.version": "Versão {v}",
    "dyn.requires": "macOS {v} ou posterior",
    "dyn.prerelease": "prévia",
    "dyn.latest": "mais recente"
  };
  var EN_DYN = {
    "dyn.version": "Version {v}",
    "dyn.requires": "macOS {v} or later",
    "dyn.prerelease": "prerelease",
    "dyn.latest": "latest"
  };
  var MACOS_NAMES = { "14": "Sonoma", "15": "Sequoia", "26": "Tahoe" };
  var KEY = "altspace.lang";

  var english = {};
  var current = "en";
  var release = null;

  function queriedLanguage() {
    var match = /[?&]lang=([^&]+)/.exec(window.location.search);
    if (!match) { return null; }
    var value = decodeURIComponent(match[1]).toLowerCase();
    if (value.indexOf("pt") === 0) { return "pt-BR"; }
    if (value.indexOf("en") === 0) { return "en"; }
    return null;
  }
  function rememberInURL(lang) {
    try {
      var url = new URL(window.location.href);
      url.searchParams.set("lang", lang);
      window.history.replaceState(null, "", url.toString());
    } catch (e) { /* old browser: the toggle still works, the URL just does not say why */ }
  }

  function storedLanguage() {
    try { return window.localStorage.getItem(KEY); } catch (e) { return null; }
  }
  function storeLanguage(lang) {
    try { window.localStorage.setItem(KEY, lang); } catch (e) { /* private mode: not remembered */ }
  }
  function t(key, vars) {
    var text = (current === "pt-BR" ? PT[key] : null) || english[key] || EN_DYN[key] || key;
    if (vars) { Object.keys(vars).forEach(function (k) { text = text.replace("{" + k + "}", vars[k]); }); }
    return text;
  }

  function captureEnglish() {
    document.querySelectorAll("[data-i18n]").forEach(function (el) { english[el.dataset.i18n] = el.textContent; });
    document.querySelectorAll("[data-i18n-alt]").forEach(function (el) { english[el.dataset.i18nAlt] = el.alt; });
    document.querySelectorAll("[data-i18n-aria]").forEach(function (el) { english[el.dataset.i18nAria] = el.getAttribute("aria-label"); });
    english.__title = document.title;
  }

  function apply(lang) {
    current = lang === "pt-BR" ? "pt-BR" : "en";
    document.documentElement.lang = current;
    document.querySelectorAll("[data-i18n]").forEach(function (el) { el.textContent = t(el.dataset.i18n); });
    document.querySelectorAll("[data-i18n-alt]").forEach(function (el) { el.alt = t(el.dataset.i18nAlt); });
    document.querySelectorAll("[data-i18n-aria]").forEach(function (el) { el.setAttribute("aria-label", t(el.dataset.i18nAria)); });
    document.title = current === "pt-BR" ? "AltSpace: Espaços, janelas e apps para macOS" : english.__title;
    document.querySelectorAll(".lang button").forEach(function (b) {
      b.setAttribute("aria-pressed", String(b.dataset.lang === current));
    });
    renderRelease();
  }

  // Screenshots arrive later; a missing one leaves its feature as text.
  function guardScreenshots() {
    document.querySelectorAll(".feature img").forEach(function (img) {
      function missing() {
        var feature = img.closest(".feature");
        if (feature) { feature.classList.add("no-shot"); }
        img.remove();
      }
      if (img.complete && img.naturalWidth === 0) { missing(); } else { img.addEventListener("error", missing, { once: true }); }
    });
  }

  function formatSize(bytes) {
    var mb = bytes / 1e6;
    return new Intl.NumberFormat(current, { maximumFractionDigits: mb < 10 ? 1 : 0 }).format(mb) + " MB";
  }
  function formatDate(iso) {
    try {
      return new Intl.DateTimeFormat(current, { year: "numeric", month: "long", day: "numeric" }).format(new Date(iso));
    } catch (e) { return iso.slice(0, 10); }
  }

  function renderRelease() {
    if (!release) { return; }
    var latest = release.latest;
    var version = document.getElementById("meta-version");
    var size = document.getElementById("meta-size");
    var req = document.getElementById("meta-req");
    if (latest) {
      version.textContent = t("dyn.version", { v: latest.version });
      version.removeAttribute("data-i18n");
      if (latest.dmg && latest.dmg.size) {
        size.textContent = formatSize(latest.dmg.size);
        size.hidden = false;
      }
      if (latest.minimumSystemVersion) {
        var major = String(latest.minimumSystemVersion).split(".")[0];
        var name = MACOS_NAMES[major] ? major + " " + MACOS_NAMES[major] : latest.minimumSystemVersion;
        req.textContent = t("dyn.requires", { v: name });
        req.removeAttribute("data-i18n");
      }
    }
    var list = document.getElementById("releases");
    var releases = (release.releases || []).slice(0, 6);
    if (!releases.length) { return; }
    list.textContent = "";
    releases.forEach(function (r, index) {
      var details = document.createElement("details");
      details.className = "release";
      if (index === 0) { details.open = true; }
      var summary = document.createElement("summary");
      var v = document.createElement("span");
      v.className = "version";
      v.textContent = "AltSpace " + r.version;
      var time = document.createElement("time");
      time.dateTime = r.date;
      time.textContent = formatDate(r.date);
      summary.append(v, time);
      if (r.prerelease || (latest && r.tag === latest.tag)) {
        var badge = document.createElement("span");
        badge.className = "badge";
        badge.textContent = t(r.prerelease ? "dyn.prerelease" : "dyn.latest");
        summary.append(badge);
      }
      var notes = document.createElement("div");
      notes.className = "notes";
      // Rendered and sanitized by GitHub; make-appcast.py also strips script-like elements.
      notes.innerHTML = r.notes_html || "";
      notes.querySelectorAll("a").forEach(function (a) { a.rel = "noopener"; });
      details.append(summary, notes);
      list.append(details);
    });
  }

  function loadReleases() {
    if (!window.fetch) { return; }
    fetch("releases.json", { cache: "no-cache" })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (data) {
        if (!data) { return; }
        release = data;
        if (data.download_url) { document.getElementById("download").href = data.download_url; }
        renderRelease();
      })
      .catch(function () { /* offline or no release yet: the static text stays */ });
  }

  document.addEventListener("DOMContentLoaded", function () {
    captureEnglish();
    guardScreenshots();
    var initial = queriedLanguage() || storedLanguage() ||
      ((navigator.language || "").toLowerCase().indexOf("pt") === 0 ? "pt-BR" : "en");
    apply(initial);
    document.querySelectorAll(".lang button").forEach(function (button) {
      button.addEventListener("click", function () {
        storeLanguage(button.dataset.lang);
        apply(button.dataset.lang);
        rememberInURL(button.dataset.lang);
      });
    });
    loadReleases();
  });
})();

// Terminal install: copy the command instead of selecting it by hand.
(function () {
  "use strict";
  document.addEventListener("click", function (event) {
    var button = event.target.closest("[data-copy]");
    if (!button) return;
    var source = document.querySelector(button.dataset.copy);
    if (!source) return;
    var text = source.textContent.trim();
    var done = function () {
      var label = button.textContent;
      button.dataset.copied = "1";
      button.textContent = document.documentElement.lang === "pt-BR" ? "Copiado" : "Copied";
      setTimeout(function () { delete button.dataset.copied; button.textContent = label; }, 1600);
    };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(done, function () {});
    } else {
      var area = document.createElement("textarea");
      area.value = text; document.body.appendChild(area); area.select();
      try { document.execCommand("copy"); done(); } catch (e) {}
      document.body.removeChild(area);
    }
  });
})();
