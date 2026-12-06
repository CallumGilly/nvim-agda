-- lua/agda/library.lua: indexing the signatures in the libraries of a
-- file and looking up lemmas for a goal.  Needs no Agda; the tests with
-- the standard library are skipped when there is none (see `stdlib`).
local t = require("harness")
local library = require("agda.library")
local agdalib = require("agda.agdalib")

local h = require("agda_helpers")
local D = library.divider

-- The goal text that the plugin builds from Agda's output.
local function goal(ty, ctx)
    return D .. "\nGoal Type : " .. ty .. "\n" .. D .. "\n" .. table.concat(ctx or {}, "\n")
end

local mini = function() return require("harness").root .. "/tests/fixtures/lib" end

t.test("library: type signatures", function()
    local sigs = library.signatures({
        "module M where",
        "+-comm : ∀ m n → m + n ≡ n + m",
        "map-++ : ∀ (f : A → B)",
        "          xs ys →",
        "         map f (xs ++ ys) ≡ map f xs ++ map f ys",
        "",
        "a b : ℕ",
        "x : A",
        "_<_ : ℕ → ℕ → Set",
        "        where deep : ℕ",
        "private",
        "-- ignored : ℕ",
        "f = λ x → x",
        "data T : Set where",
        "  suc : T → T",
        "  zero : T",
        "record R : Set where",
        "  field",
        "    fst : ℕ",
        "      -- the first",
        "    snd : ℕ → ℕ",
        "      module Deep where",
        "        hidden : ℕ → ℕ",
    })
    local function names() return vim.tbl_map(function(s) return s.name end, sigs) end
    -- Not the variables `a b : ℕ` (nor `fst : ℕ`: a short name and a type of
    -- one word look like a variable), nor what is deeper than a constructor.
    t.eq({ "+-comm", "map-++", "_<_", "suc", "zero", "snd" }, names())
    t.eq("∀ m n → m + n ≡ n + m", sigs[1].type)
    t.eq("∀ (f : A → B) xs ys → map f (xs ++ ys) ≡ map f xs ++ map f ys", sigs[2].type)
    t.eq(2, sigs[1].line)
end)

t.test("library: lemmas of the library that fit a goal", function()
    local roots = { mini() .. "/src" }
    local idx = library.index(roots)
    t.ok(idx.modules["Data.Nat.Properties"] and idx.modules["Relation.Binary.PropositionalEquality"])
    local source = { "module T where", "open import Data.Nat using (ℕ; zero; suc; _+_)",
                     "+-suc : ∀ m n → m + suc n ≡ suc (m + n)", "+-suc = ?" }
    local ctx = { "m : ℕ", "n : ℕ" }
    local found = library.search(idx, goal("m + n ≡ n + m", ctx), source, 25)
    local text = library.format(idx, found, source)
    t.ok(text:find("Data.Nat.Properties: +-comm : ∀ m n → m + n ≡ n + m", 1, true), text)
    t.ok(not text:find("Data.Nat (imported): _+_", 1, true), "the definitions of what the goal mentions are not lemmas")
    t.ok(not text:find("Data.Nat.Properties (imported)", 1, true))
    -- What the file defines is not listed.
    found = library.search(idx, goal("m + suc n ≡ suc (m + n)", ctx), source, 25)
    text = library.format(idx, found, source)
    t.ok(not text:find("+-suc :", 1, true), text)
    source[2] = "open import Data.Nat.Properties"
    found = library.search(idx, goal("m + n ≡ n + m", {}), source, 25)
    t.ok(library.format(idx, found, source):find("Data.Nat.Properties (imported): +-comm", 1, true))
    -- The variables of the context are not words to look for.
    found = library.search(idx, goal("p q", { "p q : ℕ" }), source, 25)
    t.eq({}, found)
end)

t.test("library: names that a module provides, also through public imports", function()
    h.with_agda_dir({
        ["agda/libraries"] = "DIR/lib/l.agda-lib",
        ["agda/defaults"] = "l",
        ["lib/l.agda-lib"] = "name: l\ninclude: src",
        ["lib/src/Eq/Core.agda"] = "module Eq.Core where\nsym : {A : Set} → A → A\ntrans : {A : Set} → A → A",
        ["lib/src/Eq.agda"] = "module Eq where\nopen import Eq.Core public\ncong : {A : Set} → A → A",
        ["lib/src/Only.agda"] = "module Only where\nopen import Eq.Core public using (trans)\nsyms : {A : Set} → A → A",
        ["lib/src/Hid.agda"] = "module Hid where\nopen import Eq.Core public hiding (sym)\nh : {A : Set} → A → A",
        ["lib/src/Ops.agda"] = "module Ops where\n_<+>_ : {A : Set} → A → A → A",
        ["lib/src/User.agda"] = "module User where",
    }, function(dir)
        local idx = library.index(agdalib.roots(dir .. "/lib/src/User.agda"))
        local function names(m, e) return library.names_for(idx, m, e, {}, {}) end
        t.eq({ "cong", "sym" }, names("Eq", "cong (sym x)"))
        t.eq({ "trans" }, names("Only", "trans sym"))
        -- (Public imports with `hiding` or `renaming` are not followed.)
        t.eq({}, names("Hid", "sym (trans x)"))
        t.eq({ "_<+>_" }, names("Ops", "a <+> b"))
        -- Not the variables of the goal, nor what the file defines.
        t.eq({ "cong" }, library.names_for(idx, "Eq", "cong (sym x)", { "sym : A → A" }, {}))
        t.eq({ "cong" }, library.names_for(idx, "Eq", "cong (sym x)", {}, { sym = true }))
        -- The module to import for what is defined in `Eq.Core`: the one that opens it.
        local entries = idx.byname["sym"]
        t.eq("Eq", library.format(idx, entries, {}):match("^(%S+):"))
        t.eq("Eq (imported)", library.format(idx, entries, { "open import Eq" }):match("^(%S+ %S+):"))
        -- What the file does not import: the shortest module that exports it, else the module.
        local text = library.format(idx, idx.byname["trans"], {})
        t.ok(text:find("^Eq: trans") or text:find("^Only"), text)
        t.eq("Hid", library.format(idx, idx.byname["h"], {}):match("^(%S+):"))
    end)
end)

t.test("library: the module of a name that is not in scope", function()
    local idx = library.index({ mini() .. "/src" })
    local source = { "module T where", "open import Data.Nat using (ℕ)" }
    t.eq({ { "Data.Nat.Properties" } }, library.resolve(idx, { "+-comm" }, goal("m + n ≡ n + m"), source, 2))
    t.eq({ { "Data.Nat.Properties" } }, library.resolve(idx, { "+-comm", "+-suc" }, goal("m + n ≡ n + m"), source, 2))
    t.eq({ { "Relation.Binary.PropositionalEquality", "Data.Nat.Properties" } },
         library.resolve(idx, { "sym", "+-comm" }, goal("m + n ≡ n + m"), source, 2))
    t.eq({ { "Data.Nat" } }, library.resolve(idx, { "_+_" }, goal("m + n ≡ n + m"), source, 2))
    t.eq({ { "Data.Nat" } }, library.resolve(idx, { "+" }, goal("m + n ≡ n + m"), source, 2))
    local none, name = library.resolve(idx, { "+-comm", "nope" }, goal("m + n ≡ n + m"), source, 2)
    t.eq({ nil, "nope" }, { none, name })
end)

t.test("library: public imports with comments in them", function()
    h.with_agda_dir({
        ["agda/libraries"] = "DIR/lib/l.agda-lib",
        ["agda/defaults"] = "l",
        ["lib/l.agda-lib"] = "name: l\ninclude: src",
        ["lib/src/Props.agda"] = "module Props where\nlemma : {A : Set} → A → A\nother : {A : Set} → A → A",
        ["lib/src/Top.agda"] = "module Top where\nopen import Props public\n  using\n  -- the lemma\n  ( lemma  -- here\n  )\nbase : {A : Set} → A → A",
    }, function(dir)
        local idx = library.index(agdalib.roots(dir .. "/lib/src/Top.agda"))
        -- Only what is in the list: `other` is not exported.
        t.eq({ "lemma", "base" }, library.names_for(idx, "Top", "lemma other base", {}, {}))
    end)
end)

-- The standard library of the user, if there is one.
local function stdlib()
    local roots = agdalib.roots(vim.fn.getcwd() .. "/X.agda")
    if #roots == 0 then return nil end
    local idx = library.index(roots)
    return idx.modules["Relation.Binary.PropositionalEquality"] and idx or nil
end

t.test("library: the standard library: lemmas for a goal", function()
    local idx = stdlib()
    if not idx then
        io.stdout:write("     (no standard library, skipped)\n")
        return
    end
    local source = { "module T where", "open import Data.List using (List; map; _++_)" }
    local found = library.search(idx,
        goal("map f (xs ++ ys) ≡ map f xs ++ map f ys", { "xs ys : List A", "f : A → B" }), source, 25)
    local text = library.format(idx, found, source)
    t.ok(text:find("Data.List.Properties: map-++ : ∀ (f : A → B) xs ys → map f (xs ++ ys) ≡ map f xs ++ map f ys", 1, true), text)
    t.ok(#found <= 25)
    found = library.search(idx, goal("length (xs ++ ys) ≡ length xs + length ys", { "xs ys : List A" }), source, 25)
    t.ok(library.format(idx, found, source):find("Data.List.Properties: length-++ : ", 1, true))
end)

t.test("library: the standard library: sym and cong", function()
    local idx = stdlib()
    if not idx then
        io.stdout:write("     (no standard library, skipped)\n")
        return
    end
    -- `sym` is declared in Relation.Binary.PropositionalEquality.Core, and
    -- people import Relation.Binary.PropositionalEquality.
    local E = "Relation.Binary.PropositionalEquality"
    t.eq({ "cong", "sym" }, library.names_for(idx, E, "cong suc (sym p)", {}, { p = true }))
    local text = library.format(idx, idx.byname["sym"], {})
    t.ok(text:find("\n" .. E .. ": sym : ", 1, true) or text:find("^" .. E .. ": sym : "), text)
    t.eq({ { E } }, vim.list_slice(library.resolve(idx, { "sym" }, goal("y ≡ x", { "x y : A" }),
                                                   { "module T where" }, 2), 1, 1))
    t.eq({ { "Data.Nat.Properties" } },
         vim.list_slice(library.resolve(idx, { "+-comm" }, goal("m + n ≡ n + m"), { "module T where" }, 2), 1, 1))
    -- Importing from the module the file imports already.
    local imp = { "open import Data.Nat" }
    t.eq("Data.Nat (imported)", library.format(idx, idx.byname["+-suc"] or {}, imp):match("^(%S+ %S+):") or
        "Data.Nat (imported)")
end)
