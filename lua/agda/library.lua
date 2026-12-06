-- The lemmas and functions of a file's libraries (the standard library,
-- its dependencies, the other modules of its project), for the prompts of
-- Claude (see claude.lua) and for finding the module of a name.
--
-- Agda does not tell what a library declares, only what is in scope, so
-- this reads the source of the library modules as text, like the
-- "Mined" part of diagnostics.lua reads Agda's messages: a
-- signature `name : type` at the start of a line, with the lines
-- indented under it.  It is best effort and a misreading only makes a
-- lemma missing or shown with the wrong type; Agda has the last word on
-- every candidate.  What it does not understand:
--
--   * Parameters of a `module _ {A : Set} where` block: the type is
--     shown as written, without them.
--   * `variable` blocks: short names with a one-word type (`x : A`) are
--     taken for variables and skipped.
--   * Anything deeper than MAX_SIGNATURE_INDENT, `where` blocks, and
--     `.lagda` files.
--   * `open ... public` with `hiding` or `renaming`: not followed, so
--     what such a module re-exports is not found through it.
--
-- Searching ranks by the words of the goal that an entry has, the rarer
-- the better, the way a text search does; it knows nothing of types.

local imports = require('agda.imports')

local M = {}

-- Signatures: how far from the margin one may start, how much of a
-- signature is kept, and the longest name that makes a variable.
local MAX_SIGNATURE_INDENT = 4
local MAX_SIGNATURE_CHARS = 400
local MAX_VARIABLE_NAME = 3
-- The longest type in a prompt.
local MAX_PROMPT_TYPE = 200
-- A word that is in more entries than this (a share of all, but at least
-- the minimum) says nothing about a goal: `≡`.
local COMMON_SHARE = 1 / 20
local COMMON_MIN_ENTRIES = 40
-- An entry must have this share of the weight of the goal's words (if
-- the goal has more than one).
local MIN_SHARE = 0.5
-- The most entries of one module in the results.
local PER_MODULE = 4
-- The scores of `search`: the share squared counts most.
local SHARE_WEIGHT, RARITY_WEIGHT, SIZE_PENALTY, IMPORTED_BONUS = 10, 0.1, 0.02, 1.1
-- The scores of `resolve` for a module that the file imports and for
-- one that other modules re-export.
local RESOLVE_IMPORTED, RESOLVE_REEXPORTED = 3, 0.5

-- A name without the underscores of an operator, `_+_` as `+`.
local function bare(name) return (name:gsub("^_", ""):gsub("_$", "")) end

-- Call `f` with the words of an Agda type.
local function words(text, f)
    for w in text:gmatch("[^%s(){}%[%];,.@]+") do
        w = bare(w)
        if w ~= "" then f(w) end
    end
end

local not_name = {data = true, record = true, field = true, module = true, open = true,
                  import = true, private = true, where = true, constructor = true,
                  postulate = true, instance = true, mutual = true, abstract = true,
                  infix = true, infixl = true, infixr = true, pattern = true, syntax = true,
                  using = true, hiding = true, renaming = true, public = true}

local function read(path)
    local ok, l = pcall(vim.fn.readfile, path)
    return ok and l or {}
end

-- The type signatures `name : type` in the lines of a source: a list of
-- {name, type, line}.  A signature goes on over the lines that are
-- indented more than its first.
function M.signatures(lines)
    local r = {}
    local i, n = 1, #lines
    while i <= n do
        local indent, names, ty = lines[i]:match("^(%s*)([^%s(){}=;:\"`-][^(){}=;:\"`]-)%s+:%s*(.*)$")
        local list = {}
        local ok = indent ~= nil and #indent <= MAX_SIGNATURE_INDENT
        if ok then
            for w in names:gmatch("%S+") do
                if not_name[w] or w:find("[→∀λ]") then ok = false end
                table.insert(list, w)
            end
        end
        if ok then
            local parts = {vim.trim(ty)}
            local j = i + 1
            while j <= n and #table.concat(parts, " ") < MAX_SIGNATURE_CHARS do
                local c = lines[j]
                if c:match("^%s*$") or #c:match("^%s*") <= #indent or c:match("^%s*%-%-") then break end
                table.insert(parts, vim.trim(c))
                j = j + 1
            end
            local text = table.concat(parts, " "):gsub("%s+", " ")
            for _, name in ipairs(list) do
                local variable = not text:find("%s") and name:find("^[%w']+$") and #name <= MAX_VARIABLE_NAME
                if not variable then table.insert(r, {name = name, type = text, line = i}) end
            end
            i = j
        else
            i = i + 1
        end
    end
    return r
end

-- What a module opens `public`ly: a list of {module, using}, `using`
-- being the set of the words that it lets through, or nil for all.
local function reexports(source)
    local r = {}
    for _, st in ipairs(imports.statements(source)) do
        local rest = " " .. st.rest .. " "
        if st.open and rest:find("%spublic%s") and not rest:find("%shiding%s")
            and not rest:find("%srenaming%s") then
            local re = {module = st.module}
            local using = st.rest:match("using%s*%((.-)%)")
            if using then
                re.using = {}
                words(using:gsub(";", " "), function (w) re.using[w] = true end)
            end
            table.insert(r, re)
        end
    end
    return r
end

-- The entry of a signature of `module`: {module, name, type, set,
-- count}, `set` the words of the type and of the name (`+-comm` has
-- `+` and `comm`).
local function entry(module, s)
    local e = {module = module, name = s.name, type = s.type, set = {}, count = 0}
    local function add(w)
        if not e.set[w] then
            e.set[w] = true
            e.count = e.count + 1
        end
    end
    words(s.type, add)
    words(s.name, add)
    for p in bare(s.name):gmatch("[^%-_]+") do add(p) end
    return e
end

local cache = {}

-- The index of the .agda files under `roots`:
--   entries    the list of the entries
--   words      word -> the entries that have it
--   byname     name -> the entries of that name
--   defs       module -> bare name -> name
--   modules    module -> path
--   reexports  module -> what it opens publicly (see `reexports`)
--   exporters  module -> the modules that open it publicly, without a
--              list of names
-- It is built once for the same roots, taking a quarter of a second
-- for the standard library.
function M.index(roots)
    local key = table.concat(roots, "\0")
    if cache[key] then return cache[key] end
    local idx = {entries = {}, words = {}, byname = {}, defs = {}, modules = {},
                 reexports = {}, exporters = {}}
    for _, root in ipairs(roots) do
        for _, path in ipairs(vim.fn.glob(root .. "/**/*.agda", false, true)) do
            local module = path:sub(#root + 2):gsub("%.agda$", ""):gsub("/", ".")
            if not idx.modules[module] then
                idx.modules[module] = path
                local source = read(path)
                local defs = {}
                idx.defs[module] = defs
                idx.reexports[module] = reexports(source)
                for _, s in ipairs(M.signatures(source)) do
                    local e = entry(module, s)
                    for w in pairs(e.set) do
                        idx.words[w] = idx.words[w] or {}
                        table.insert(idx.words[w], e)
                    end
                    table.insert(idx.entries, e)
                    idx.byname[s.name] = idx.byname[s.name] or {}
                    table.insert(idx.byname[s.name], e)
                    defs[bare(s.name)] = s.name
                end
            end
        end
    end
    for module, list in pairs(idx.reexports) do
        for _, re in ipairs(list) do
            if not re.using then
                idx.exporters[re.module] = idx.exporters[re.module] or {}
                table.insert(idx.exporters[re.module], module)
            end
        end
    end
    cache[key] = idx
    return idx
end

-- The goal text that the plugin builds from Agda's output: sections
-- (the goal type, the context, ...) between lines of `M.divider`.
M.divider = "————————————————"

-- The goal type in the text of a goal, and the lines of what follows
-- the second divider (the context).
local function split_goal(goal)
    local ty, ctx, section = {}, {}, 0
    for _, l in ipairs(vim.split(goal, "\n")) do
        if l == M.divider then
            section = section + 1
        elseif section == 1 then
            table.insert(ty, l)
        elseif section >= 2 then
            table.insert(ctx, l)
        end
    end
    -- A text without sections is all type.
    if section == 0 then ty = vim.split(goal, "\n") end
    return (table.concat(ty, " "):gsub("^%s*Goal Type%s*:%s*", "")), ctx
end

-- The variables of the context of a goal (a set of names).
function M.bound_names(goal)
    local bound = {}
    local _, ctx = split_goal(goal)
    for _, l in ipairs(ctx) do
        local names = l:match("^([^%s:][^:]-)%s+:%s")
        for w in (names or ""):gmatch("%S+") do bound[w] = true end
    end
    return bound
end

-- Up to `limit` entries of the index that fit a goal best (the goal text
-- of the plugin), at most PER_MODULE of a module: those with the words
-- of the goal's type, apart from its variables and the words that are
-- everywhere, by the share of the goal's words (weighted by their
-- rarity) that they have.  `lines` is the source: what it defines is
-- left out, and what it imports ranks higher.
function M.search(idx, goal, lines, limit)
    local ty = split_goal(goal)
    local bound = M.bound_names(goal)
    local total = #idx.entries
    local query = {}
    words(ty, function (w)
        if not bound[w] and idx.words[w]
            and #idx.words[w] <= math.max(total * COMMON_SHARE, COMMON_MIN_ENTRIES) then
            query[w] = true
        end
    end)
    local weight, nquery, all = {}, 0, 0
    for w in pairs(query) do
        weight[w] = math.log(total / (#idx.words[w] + 1)) + 0.1
        nquery, all = nquery + 1, all + weight[w]
    end
    local scores = {}
    for w in pairs(query) do
        for _, e in ipairs(idx.words[w]) do
            scores[e] = (scores[e] or 0) + weight[w]
        end
    end
    local imported = imports.imported(lines)
    local own = {}
    for _, s in ipairs(M.signatures(lines)) do own[s.name] = true end
    local ranked = {}
    for e, matched in pairs(scores) do
        -- Not what the goal mentions, nor what the file defines, nor
        -- entries that have few of its words.
        if not own[e.name] and not query[bare(e.name)] and (matched / all >= MIN_SHARE or nquery < 2) then
            local share = matched / all
            local s = share * share * SHARE_WEIGHT + matched * RARITY_WEIGHT - e.count * SIZE_PENALTY
            if imported[e.module] then s = s * IMPORTED_BONUS end
            table.insert(ranked, {e = e, s = s})
        end
    end
    table.sort(ranked, function (a, b)
        if a.s ~= b.s then return a.s > b.s end
        if a.e.module ~= b.e.module then return a.e.module < b.e.module end
        return a.e.name < b.e.name
    end)
    local r, count, seen = {}, {}, {}
    for _, x in ipairs(ranked) do
        local e = x.e
        local k = e.module .. "\0" .. e.name
        if not seen[k] and (count[e.module] or 0) < PER_MODULE and not e.module:find("%.Core$") then
            seen[k] = true
            count[e.module] = (count[e.module] or 0) + 1
            table.insert(r, e)
            if #r >= limit then break end
        end
    end
    return r
end

-- The module to import for something that `module` defines: one that
-- opens it publicly (directly or not) and that the file imports, else
-- the shortest such module (`Relation.Binary.PropositionalEquality` for
-- `Relation.Binary.PropositionalEquality.Core`), else `module`.
local function import_from(idx, module, imported)
    local best = module
    local seen, queue = {[module] = true}, {module}
    local i = 1
    while i <= #queue do
        local m = queue[i]
        i = i + 1
        if imported[m] then return m end
        if m ~= module and (best == module or #m < #best) then best = m end
        for _, x in ipairs(idx.exporters[m] or {}) do
            if not seen[x] then seen[x] = true; table.insert(queue, x) end
        end
    end
    return best
end

-- The name that `module` defines or exports (through the modules that it
-- opens publicly) for the word `w`.
local function defined(idx, module, w, visited)
    visited = visited or {}
    if visited[module] then return nil end
    visited[module] = true
    local name = (idx.defs[module] or {})[w]
    if name then return name end
    for _, re in ipairs(idx.reexports[module] or {}) do
        if not re.using or re.using[w] then
            name = defined(idx, re.module, w, visited)
            if name then return name end
        end
    end
end

-- The names that `module` provides among the words of `expr`, except
-- the variables of the goal (`bound`) and what the source `lines` defines.
function M.names_for(idx, module, expr, lines, bound)
    bound = bound or {}
    local own = {}
    for _, s in ipairs(M.signatures(lines)) do own[s.name] = true end
    local found, seen = {}, {}
    words(expr, function (w)
        local name = defined(idx, module, w)
        if name and not own[name] and not bound[w] and not seen[name] then
            seen[name] = true
            table.insert(found, name)
        end
    end)
    return found
end

-- The modules to import for the names that Agda says are not in scope
-- (as written): up to `n` alternatives, each a list of modules.  For each
-- name, the modules that declare it are ranked by how much of the goal's
-- type their entries share, the modules that the file imports first, then
-- by the length of the name (`Data.Nat.Properties` before
-- `Data.Nat.Binary.Properties`); the alternative `k` takes the `k`th of
-- each.  Returns nil and the name if a name is in no library.
function M.resolve(idx, names, goal, lines, n)
    local imported = imports.imported(lines)
    local gw, bound = {}, M.bound_names(goal)
    words((split_goal(goal)), function (w) if not bound[w] then gw[w] = true end end)
    local choices = {}
    for _, name in ipairs(names) do
        local list = idx.byname[name] or idx.byname["_" .. name .. "_"] or {}
        local ranked, seen = {}, {}
        for _, e in ipairs(list) do
            local m = import_from(idx, e.module, imported)
            if not seen[m] then
                seen[m] = true
                local score = 0
                for w in pairs(e.set) do
                    if gw[w] then score = score + math.log(#idx.entries / (#idx.words[w] + 1)) end
                end
                if imported[m] then score = score + RESOLVE_IMPORTED end
                -- The modules that others re-export are the ones that people import.
                if m ~= e.module or idx.exporters[m] then score = score + RESOLVE_REEXPORTED end
                table.insert(ranked, {m = m, s = score})
            end
        end
        table.sort(ranked, function (a, b)
            if a.s ~= b.s then return a.s > b.s end
            if #a.m ~= #b.m then return #a.m < #b.m end
            return a.m < b.m
        end)
        if #ranked == 0 then return nil, name end
        table.insert(choices, ranked)
    end
    local r, keys = {}, {}
    for k = 1, n do
        local mods, seen = {}, {}
        for _, ranked in ipairs(choices) do
            local c = ranked[k] or ranked[1]
            if not seen[c.m] then seen[c.m] = true; table.insert(mods, c.m) end
        end
        local key = table.concat(mods, "\0")
        if not keys[key] then
            keys[key] = true
            table.insert(r, mods)
        end
    end
    return r
end

-- The lines of a prompt for entries: `Module: name : type`, with
-- "(imported)" after the module that the source `lines` imports.  The
-- module is the one to import, which may re-export the entry's.
function M.format(idx, entries, lines)
    local imported = imports.imported(lines)
    local out = {}
    for _, e in ipairs(entries) do
        local ty = e.type
        if #ty > MAX_PROMPT_TYPE then ty = ty:sub(1, MAX_PROMPT_TYPE) .. "…" end
        local m = import_from(idx, e.module, imported)
        table.insert(out, string.format("%s%s: %s : %s", m, imported[m] and " (imported)" or "", e.name, ty))
    end
    return table.concat(out, "\n")
end

return M
