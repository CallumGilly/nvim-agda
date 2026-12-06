-- The import lines of an Agda source: reading them and adding imports,
-- for the candidates of Claude that need a module (see fill.lua).
--
-- Only the top level is looked at, as Agda's own layout rule makes the
-- lines of a statement those that start at the margin and the lines
-- indented under it:
--
--     open import Data.Nat.Properties
--       using (+-comm; +-assoc)   -- a comment
--
-- A statement that this module cannot take apart (`renaming`, `hiding`,
-- `as`, ...) is left as it is, and a new line is added for what is needed.

local M = {}

-- The modules that the source imports (a set of names).
function M.imported(lines)
    local r = {}
    for _, l in ipairs(lines) do
        local m = l:match("^%s*open%s+import%s+([^%s]+)") or l:match("^%s*import%s+([^%s]+)")
        if m then r[m] = true end
    end
    return r
end

-- The import statements of the lines: a list of {first, last, module,
-- open, rest, line}: the lines of the statement, the module, whether it
-- is `open import`, and what follows the module (in one line, without
-- comments) and the first line.
function M.statements(lines)
    local r = {}
    local i = 1
    while i <= #lines do
        local kw, m, rest = lines[i]:match("^(open%s+import)%s+([^%s]+)(.*)$")
        if not kw then kw, m, rest = lines[i]:match("^(import)%s+([^%s]+)(.*)$") end
        if kw then
            local j = i
            rest = rest:gsub("%s%-%-.*$", "")
            while lines[j + 1] and lines[j + 1]:match("^%s+%S") do
                j = j + 1
                rest = rest .. " " .. vim.trim((lines[j]:gsub("^%s*%-%-.*$", ""):gsub("%s%-%-.*$", "")))
            end
            table.insert(r, {first = i, last = j, module = m, open = kw ~= "import",
                             rest = vim.trim(rest), line = lines[i]})
            i = j + 1
        else
            i = i + 1
        end
    end
    return r
end

-- Add `names` to the `using` list of the statement `st` (in `lines`).
-- Returns false if `st` has no such list.
local function extend_using(lines, st, names)
    local using = st.rest:match("^using%s*%((.-)%)$")
    if not using then return false end
    local have, list = {}, {}
    for n in (using .. ";"):gmatch("([^;]+);") do
        n = vim.trim(n)
        if n ~= "" then table.insert(list, n); have[n] = true end
    end
    for _, n in ipairs(names) do
        if not have[n] then table.insert(list, n); have[n] = true end
    end
    local line = "open import " .. st.module .. " using (" .. table.concat(list, "; ") .. ")"
    if line ~= st.line or st.last ~= st.first then
        for _ = st.first + 1, st.last do table.remove(lines, st.first + 1) end
        lines[st.first] = line
        return true
    end
    return false
end

-- Whether the lines have the statement `line` (apart from spaces).
local function has_line(lines, sts, line)
    local function squash(s) return vim.trim(s:gsub("%s+", " ")) end
    for _, st in ipairs(sts) do
        if squash(table.concat(vim.list_slice(lines, st.first, st.last), " ")) == squash(line) then
            return true
        end
    end
    return false
end

-- Insert the statement `new` after the last import, or else after the
-- module header (with an empty line), or else at the start.
local function insert(lines, sts, new)
    local at = 0
    if #sts > 0 then
        at = sts[#sts].last
    else
        for i, l in ipairs(lines) do
            if l:match("^module%s.*%swhere%s*$") then
                at = i + 1
                table.insert(lines, at, "")
                break
            end
        end
    end
    table.insert(lines, at + 1, new)
end

-- The lines with the imports `specs` added: each is {module, names}
-- (`open import M using (names)`, or all of M without names; the names
-- are added to the `using` list of an import of M that has one, and
-- nothing is added to one that opens all of M) or {line} (the statement
-- as it is).  Returns the lines and whether anything changed.
function M.add(lines, specs)
    lines = vim.list_slice(lines, 1, #lines)
    local changed = false
    for _, spec in ipairs(specs) do
        local sts = M.statements(lines)
        local new, done
        if spec.line then
            new, done = spec.line, has_line(lines, sts, spec.line)
        else
            local names = spec.names or {}
            for _, st in ipairs(sts) do
                if st.module == spec.module and st.open and not done then
                    if st.rest == "" then
                        done = true
                    elseif st.rest:match("^using%s*%(") then
                        changed = extend_using(lines, st, names) or changed
                        done = true
                    end
                end
            end
            if not done then
                new = "open import " .. spec.module
                if #names > 0 then new = new .. " using (" .. table.concat(names, "; ") .. ")" end
            end
        end
        if new and not done then
            insert(lines, sts, new)
            changed = true
        end
    end
    return lines, changed
end

-- The first and last line (in `a`) and the lines of `b` that replace
-- them, for changing `a` into `b`: `nvim_buf_set_lines(0, first - 1, last,
-- true, lines)`.
function M.diff(a, b)
    local p = 0
    while p < #a and p < #b and a[p + 1] == b[p + 1] do p = p + 1 end
    local s = 0
    while s < #a - p and s < #b - p and a[#a - s] == b[#b - s] do s = s + 1 end
    return p + 1, #a - s, vim.list_slice(b, p + 1, #b - s)
end

return M
