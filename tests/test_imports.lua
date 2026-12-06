-- lua/agda/imports.lua: reading and adding the imports of a source.
-- Needs no Agda.
local t = require("harness")
local imports = require("agda.imports")

local function add(lines, specs)
    local r, changed = imports.add(lines, specs)
    return r, changed
end

t.test("library: adding imports", function()
    local src = { "module T where", "", "open import Data.Nat using (ℕ; suc)",
                  "open import Data.List", "", "x = ?" }
    -- A new import after the last one.
    local r, changed = add(src, { { module = "Data.Nat.Properties", names = { "+-comm", "+-suc" } } })
    t.eq({ "module T where", "", "open import Data.Nat using (ℕ; suc)", "open import Data.List",
           "open import Data.Nat.Properties using (+-comm; +-suc)", "", "x = ?" }, r)
    t.ok(changed)
    -- Without the names, all of the module.
    t.eq("open import Foo", (add(src, { { module = "Foo" } }))[5])
    -- Names for an import with a using list.
    r = add(src, { { module = "Data.Nat", names = { "_+_", "suc" } } })
    t.eq("open import Data.Nat using (ℕ; suc; _+_)", r[3])
    t.eq(#src, #r)
    -- Nothing for an import of everything, or for the same line.
    r, changed = add(src, { { module = "Data.List", names = { "map" } },
                            { line = "open import Data.Nat using (ℕ; suc)" } })
    t.eq({ src, false }, { r, changed })
    -- A multi-line using list is written in one line.
    r = add({ "open import M using (a", "  ; b)", "y = ?" }, { { module = "M", names = { "c" } } })
    t.eq({ "open import M using (a; b; c)", "y = ?" }, r)
    -- A qualified or renaming import is not changed: there is another line.
    r = add({ "import M as X", "open import M renaming (a to b)", "y = ?" }, { { module = "M", names = { "c" } } })
    t.eq("open import M using (c)", r[3])
    -- Without imports: after the module header, and a line the way it is.
    r = add({ "module T where", "x = ?" }, { { line = "open import A" }, { module = "B", names = { "b" } } })
    t.eq({ "module T where", "", "open import A", "open import B using (b)", "x = ?" }, r)
    r = add({ "x = ?" }, { { module = "B" } })
    t.eq({ "open import B", "x = ?" }, r)
    t.eq({ "x = ?" }, (add({ "x = ?" }, {})))
end)

t.test("library: the lines to change", function()
    local a = { "1", "2", "3", "4" }
    t.eq({ 3, 2, { "x", "y" } }, { imports.diff(a, { "1", "2", "x", "y", "3", "4" }) })
    t.eq({ 2, 3, { "x" } }, { imports.diff(a, { "1", "x", "4" }) })
    t.eq({ 5, 4, {} }, { imports.diff(a, a) })
    t.eq({ 1, 4, {} }, { imports.diff(a, {}) })
    -- Applying the change gives the other lines.
    local b = { "1", "x", "2", "3", "4", "5" }
    local first, last, repl = imports.diff(a, b)
    local c = vim.list_slice(a, 1, first - 1)
    vim.list_extend(c, repl)
    vim.list_extend(c, a, last + 1, #a)
    t.eq(b, c)
end)

t.test("library: the imports of a source", function()
    t.eq({ ["A.B"] = true, C = true, D = true },
         imports.imported({ "open import A.B using (x)", "import C", "  open import D", "-- open import E" }))
end)

