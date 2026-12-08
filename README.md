# quarto-lean-hl

Syntax highlighting for Lean 4 code blocks, computed by Lean itself.

> [!IMPORTANT]
> **This extension needs Quarto 2.** It does not work with Quarto 1. It
> relies on Quarto 2's tree-sitter highlighter, which leaves alone any code
> block whose `data-hl-spans` attribute a filter has already set. Tested with
> Quarto 2 (`q2`) 2.0.49.

## Why use Lean for this

A Lean file can add to its own grammar. `notation`, `syntax`, `macro_rules`
and `open scoped` all change how the commands after them are parsed, and
Mathlib defines thousands of notations such as `‖x‖`, `∫ x, f x ∂μ` and
`∀ᶠ x in 𝓝[≠] 0, …`. A static grammar (tree-sitter, TextMate) can't follow
these extensions, so it either leaves that notation unhighlighted or reports
parse errors around it.

This extension asks Lean instead. It elaborates the document's Lean code, then
reads the result with [SubVerso](https://github.com/leanprover/subverso), the
library behind Verso and the Lean reference manual. Every token is classified
by what Lean resolved it to: keyword, constant, type, local variable,
notation, literal, comment and so on. A notation defined in one block is
recognized in later ones.

## How it works

1. The filter collects every ```` ```lean ```` block in the document and joins
   them, in order, into one Lean file. This means the blocks behave like
   notebook cells: an `import`, `open`, `variable` or `notation` in an earlier
   block applies to the later ones, and any `import` must be in the first
   block.
2. It runs `quarto-lean-hl` (the Lean program in `lean/`) on that file, inside
   your Lake project, so the Lean toolchain and the compiled Mathlib files
   that the project already has are used.
3. `quarto-lean-hl` prints `[start, end, capture]` spans. Their capture names
   are the standard tree-sitter ones (`keyword`, `function`, `type`,
   `variable`, `operator`, …), which Quarto 2's highlighting themes already
   color. The filter splits the spans back out per block and writes them to
   `data-hl-spans`.

## Setup

You need [elan](https://github.com/leanprover/elan) and a Lake project for
the code in your documents. That can be an existing project or a small one
that only requires Mathlib. See `example/lean-project/` for a minimal one.

1. **Install the extension** into your Quarto 2 project:

   ```bash
   q2 add cscheid/quarto-lean-hl
   ```

2. **Add the Lean program to your Lake project.** In `lakefile.toml`:

   ```toml
   [[require]]
   name = "quartoleanhl"
   git = "https://github.com/cscheid/quarto-lean-hl"
   rev = "main"
   subDir = "lean"
   ```

   Then run `lake update quartoleanhl` and `lake build quarto-lean-hl`. If the
   project uses Mathlib, run `lake exe cache get` first, so that Mathlib's
   prebuilt files are downloaded instead of compiled.

3. **Turn it on in the document** (or in `_quarto.yml`):

   ```yaml
   filters:
     - lean-hl
   lean-hl:
     project: path/to/lake-project   # relative to the document
   ```

## Options

All of these go under `lean-hl:` and are optional.

| Option        | Default                    | Meaning |
|---------------|----------------------------|---------|
| `enabled`     | `true`                     | Set to `false` to leave `lean` blocks alone, for example when elaboration is too slow. |
| `project`     | `.`                        | The Lake project directory. A relative path is taken from the document's directory. |
| `command`     | `lake exe quarto-lean-hl`  | The path of a built `quarto-lean-hl`, run with `lake env`. |
| `show-errors` | `false`                    | Report Lean's error messages as render warnings. |

## Performance

Every render elaborates all of the document's Lean code, in the same way that
`lake env lean` would.

- **Imports are cheap** when the compiled files are already present.
  `import Mathlib` takes about 1.6 s on an Apple Silicon laptop, and the
  example document renders in about 2.5 s overall. The first render after
  downloading Mathlib's files can take longer, because the OS hasn't cached
  them yet.
- **Proofs are as expensive as they are in the editor.** A block with slow
  tactic proofs slows down every render. Turn highlighting off for such
  documents with `enabled: false`. There is no timeout yet.

The VS Code extension has the same cost. It shows Lean's semantic colors only
as elaboration progresses, on top of a quick regex-based grammar. A render
can't show partial results, so it waits for elaboration to finish.

## Limitations

This is an early, experimental version.

- **Lean version.** `quarto-lean-hl` is tested with Lean `v4.37.0-rc2`, the
  version Mathlib's `master` branch used at the time. It has to be built with
  your project's toolchain. SubVerso supports a wide range of Lean versions,
  but this program's own code uses recent Lean APIs.
- **No caching.** Rendering again re-elaborates the code, even when it hasn't
  changed.
- **The browser-based preview can't run Lean.** Rendering and `q2 preview` on
  your own machine work, but anything that runs Quarto 2 in a browser can't
  start local processes. There, `lean` blocks are left unhighlighted.
- **The mapping to captures is approximate.** For example, theorems and
  functions are both `function`, and a constant is a `type` when its type
  ends in `Type`, `Sort` or `Prop`.

## Example

`example/doc.qmd` uses Mathlib's notation and a notation defined in the
document itself:

```bash
cd example/lean-project && lake exe cache get && lake build quarto-lean-hl
cd .. && q2 add .. --dir . && q2 render doc.qmd
```

## License

MIT (see `LICENSE`), except for `lean/Main.lean`, which is licensed under the
Apache License 2.0 (see `lean/LICENSE-APACHE`). That file adapts the import,
elaboration and highlighting pipeline of SubVerso's `ExtractModule.lean`,
Copyright (c) 2023-2024 Lean FRO LLC, licensed under the Apache License 2.0.
