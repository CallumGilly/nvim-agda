-- The libraries of an Agda file: where their sources are.  This follows
-- Agda's library management (the user manual, "Library Management", Agda
-- 2.8.0), as far as it matters for finding modules:
--
--   * The file's project is the nearest .agda-lib file in its directory
--     or above.  Its `include` directories (default ".") hold its modules,
--     and its `depend`encies are found by name.
--   * Without a project, the libraries named in `defaults` are used.
--   * Names are looked up in `libraries`, a list of .agda-lib files (or
--     of their directories), in AGDA_DIR (default ~/.agda).  A name
--     without the version finds the library whose name has one
--     (`standard-library` finds `standard-library-2.3`).
--
-- Not followed: the version-specific `libraries-<version>` files, the
-- `--library-file` option, `--no-default-libraries`.  What this module
-- does not find, the plugin cannot suggest; Agda itself is not affected.

local M = {}

local function read(path)
    local ok, l = pcall(vim.fn.readfile, path)
    return ok and l or nil
end

-- The directory with Agda's `libraries` and `defaults` files.
local function agda_dir()
    local d = vim.env.AGDA_DIR
    if d and d ~= "" then return d end
    return vim.fs.joinpath(vim.env.HOME or "~", ".agda")
end

-- The fields of an .agda-lib file: {name = ..., depend = {...},
-- include = {...}}.  A field continues on the lines that are indented.
function M.parse(lines)
    local r = {depend = {}, include = {}}
    local field
    for _, l in ipairs(lines) do
        l = l:gsub("%-%-.*$", "")
        local k, rest = l:match("^(%a+)%s*:%s*(.*)$")
        if k then
            field = k
        elseif l:match("^%s+%S") then
            rest = l
        else
            field, rest = nil, nil
        end
        if field and rest then
            if field == "name" then
                local n = vim.trim(rest)
                if n ~= "" then r.name = n end
            elseif field == "depend" or field == "include" then
                for w in rest:gmatch("%S+") do table.insert(r[field], w) end
            end
        end
    end
    return r
end

-- The libraries of `libraries`: a map from name to {path, lib}.
local function known()
    local by_name = {}
    for _, l in ipairs(read(vim.fs.joinpath(agda_dir(), "libraries")) or {}) do
        l = vim.trim(l)
        if l ~= "" and l:sub(1, 1) ~= "#" then
            if vim.fn.isdirectory(l) == 1 then
                l = vim.fn.glob(l .. "/*.agda-lib", false, true)[1] or l
            end
            local lib = M.parse(read(l) or {})
            if lib.name then by_name[lib.name] = {path = l, lib = lib} end
        end
    end
    return by_name
end

-- The source directories of the libraries that `file` uses, the
-- project's first (see the top of this file).
function M.roots(file)
    local by_name = known()
    local function dirs_of(path, lib)
        local base = vim.fs.dirname(path)
        local r = {}
        for _, i in ipairs(#lib.include > 0 and lib.include or {"."}) do
            table.insert(r, vim.fs.normalize(vim.fs.joinpath(base, i)))
        end
        return r
    end
    local roots, seen = {}, {}
    local function add_named(name)
        local e = by_name[name]
        if not e then
            for n, x in pairs(by_name) do
                if n:match("^(.-)%-[%d%.]+$") == name then e = x end
            end
        end
        if not e or seen[name] then return end
        seen[name] = true
        vim.list_extend(roots, dirs_of(e.path, e.lib))
        for _, d in ipairs(e.lib.depend) do add_named(d) end
    end
    local dir = vim.fs.dirname(vim.fs.normalize(file))
    local project = vim.fs.find(function (n) return n:match("%.agda%-lib$") ~= nil end,
                                {path = dir, upward = true, limit = 1})[1]
    if project then
        local lib = M.parse(read(project) or {})
        vim.list_extend(roots, dirs_of(project, lib))
        for _, d in ipairs(lib.depend) do add_named(d) end
    else
        for _, n in ipairs(read(vim.fs.joinpath(agda_dir(), "defaults")) or {}) do
            n = vim.trim(n)
            if n ~= "" and n:sub(1, 1) ~= "#" then add_named(n) end
        end
    end
    return roots
end

return M
