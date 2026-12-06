# Filling goals with Claude

`\k1` (Haiku, fast) and `\k2` (Sonnet, better at harder goals) in a goal
ask Claude to fill it.  This page has the details; the README has the
short version.  The code is in `lua/agda/fill.lua` (the request),
`claude.lua` (the command and the prompts), `library.lua`, `agdalib.lua`
(the libraries) and `imports.lua` (the import lines).

## Turning it on

The feature is off.  It runs the `claude` command, which sends the file
and the goal to Anthropic, and it may add imports to the file, so it
asks to be turned on:

```lua
vim.g.nvim_agda_settings = { claude = { enable = true } }
```

While it is off there are no `\k1` and `\k2` mappings, and `:AgdaClaude`
says how to turn it on.  It needs the [`claude`](https://claude.com/claude-code)
command, logged in, and for the second round the agda-mcp server as
`agda-mcp`.  Text that you typed in the goal is passed as a hint.  The
command again, while it works, cancels it.

## How it works

Aiming at about 2 seconds for simple goals and about 10 for harder ones
once `claude` is warm (its cache is):

1. Claude gets the source of the file, the goal's type and context and
   the lemmas of the file's libraries that mention what the goal does (see
   below), in a single call without tools, and answers with candidate
   expressions.
2. The plugin tries them in its own Agda session, one at a time
   (`Cmd_give`); the first that Agda accepts fills the goal, so nothing
   wrong is ever put in the file.
3. If none fits, Claude gets the errors of Agda and the tools of the
   agda-mcp server (type of a name, refine without applying), and its new
   candidates are tried the same way.

The progress is shown next to the goal (what Claude is doing and the
seconds) and the result in the message area.  If you edit the buffer
meanwhile, nothing is filled.  The tools Claude may use are limited to
those of the MCP server, which is never allowed to change the file.

## Lemmas from outside the file

Goals often need a lemma such as `+-comm` of `Data.Nat.Properties` or
`sym` of `Relation.Binary.PropositionalEquality`:

- The plugin finds the source of the file's libraries as Agda does: the
  `.agda-lib` file above the file and its `depend`encies, else the
  libraries in `defaults` (in `~/.agda` or `$AGDA_DIR`).  The first time
  it indexes the type signatures in them (about a quarter of a second for
  the standard library), and puts the ones that fit the goal best in the
  prompt, with the module to import them from.  The signatures are read as
  text, so it is a text search: it finds `map-++` for a goal with `map` and
  `++`, and nothing for `y ≡ x`, where Claude's own knowledge has to do.
- A candidate may name modules to import,
  `{"expr": "+-comm m n", "import": ["Data.Nat.Properties"]}`.  The plugin
  then adds `open import Data.Nat.Properties using (+-comm)` after the
  last import (or the name to the `using` list of the import of that
  module), saves the file and reloads it, and gives the candidate.  If it
  fails, the imports are taken out again.  Candidates without imports are
  tried first, so goals that need none take no longer.
- If Agda says that a name of a candidate is not in scope, the plugin looks
  the name up in the libraries and tries the candidate again with the
  import that fits best, so a lemma still works when Claude forgets, or
  gets, the module.  Every try with an import takes a reload of Agda, one
  or two seconds with the standard library.
- When a candidate fits, the imports stay in the file (the message says
  which were added).  Nothing is changed otherwise.

On ten goals that need the standard library (`+-comm`, `+-assoc`, `sym`,
`cong₂`, `map-++`, `reverse-involutive`, ...), `\k1` without the second
round filled nine in two to five seconds each; without the library and the
imports it filled none.  The goals that Claude can fill with what is in
the file take the same time as before.

The plugin does not split cases itself: Claude can answer with a
pattern-matching lambda for a goal that needs one, and `\c` splits for you.

## Settings

`claude` in `g:nvim_agda_settings`, all optional:

| Setting | Default | |
|---|---|---|
| `enable` | `false` | Turn the feature on |
| `bin` | `"claude"` | The command |
| `mcp_command` | `"agda-mcp"` | The command of the MCP server (second round) |
| `models` | `{"haiku", "sonnet"}` | The models of `\k1` and `\k2` |
| `effort` | `"low"` | The `--effort` of `claude` |
| `agent` | `true` | The second round |
| `agent_max_turns` | `12` | The turns of the second round |
| `fast_timeout`, `agent_timeout` | `30`, `60` | Seconds until a round is stopped |
| `max_candidates` | `6` | The most candidates tried per round |
| `max_source_bytes` | `60000` | The most of the source in the prompt (the start of the file and the part around the goal are kept) |
| `library` | `true` | Lemmas of the libraries in the prompt |
| `library_limit` | `25` | The most of them |
| `imports` | `true` | Candidates may import modules |
| `extra_args` | `{}` | More arguments of `claude` |
