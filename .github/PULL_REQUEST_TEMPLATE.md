## What and why

<!-- What does this change, and why? Link the issue it closes: "Closes #123". -->

## How it was tested

<!-- Commands you ran and what you checked by hand. Mention macOS version and display setup if relevant. -->

## Checklist

- [ ] `swift build -c release` succeeds with no new warnings.
- [ ] The self-tests touching this area pass (for example `--windows-selftest`, `--switcher-selftest`); new logic has a pure self-test where it makes sense.
- [ ] `swift tools/l10n.swift check` and `swift tools/l10n.swift lint` pass.
- [ ] Every new user-facing string has both English and Brazilian Portuguese text in `resources/Localization/`.
- [ ] New source files start with `// SPDX-License-Identifier: GPL-3.0-or-later`.
- [ ] Third-party code, if any, has a compatible license, keeps its notice and is listed in `CREDITS.md`.
- [ ] Docs updated (README, `docs/`) if behaviour, shortcuts or settings changed.
- [ ] Screenshots, logs and recordings contain no personal data (window titles, file names, messages, account names).
