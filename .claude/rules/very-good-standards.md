---
paths:
  - "**/*.dart"
  - "**/pubspec.yaml"
---

# Very Good Ventures standards

The owner wants Segno's Dart and Flutter code to keep Very Good Ventures' (VGV)
architecture and way of writing code. Before writing or reviewing Dart, load
the skill for what the change touches, and read the standards files it names.
Load only the ones that match.

| The change touches | Skill |
|--------------------|-------|
| A package, a repository, a data client, or where code belongs | `vgv-ai-flutter-plugin:layered-architecture` |
| A cubit or a bloc, or a test of one | `vgv-ai-flutter-plugin:bloc` |
| Any other test | `vgv-ai-flutter-plugin:testing` |
| Text on screen | `vgv-ai-flutter-plugin:internationalization` |
| Colours, type, spacing | `vgv-ai-flutter-plugin:material-theming` |
| Motion | `vgv-ai-flutter-plugin:animations` |
| Touch targets, contrast, semantics | `vgv-ai-flutter-plugin:accessibility` |
| Passwords, keys, the network | `vgv-ai-flutter-plugin:static-security` |
| A new package | `vgv-ai-flutter-plugin:create-project` |

An agent without the plugin reads the same standards at
<https://engineering.verygood.ventures>.

## Where Segno differs

Segno's own rule wins in these cases, and a review does not report them:

- **Layers and cubits:** `layered-dependencies.md` and `cubit-ownership.md`
  are the exact form of VGV's rules here, with the debt that exists today.
- **Screenshots:** the suites in `test/screenshots/` render the app for people
  to look at. No goldens are committed, and Alchemist is not used.
- **Navigation:** the app does not use `go_router`.
- **Existing code** is not rewritten only to match a standard. Code a change
  adds follows it.
