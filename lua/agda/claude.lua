-- Filling goals with Claude (`\k1`, `\k2`): the parts that do not need
-- the state of the Agda session: settings, prompts, running the
-- `claude` command and reading its output.  The request itself (trying
-- the candidates in Agda) is in fill.lua, the lemmas of the libraries in
-- library.lua, and the README ("Filling goals with Claude") has the
-- whole picture.
--
-- A request has up to two rounds, both ending with a list of candidate
-- expressions:
--   1. "fast": one call without tools, with the source of the file, the
--      goal's type and context, and the lemmas of the libraries that fit
--      the goal, in the prompt (about 2 seconds);
--   2. "agent": if no candidate fits, Claude explores with the tools of
--      the agda-mcp server, and gets the errors of Agda for the first
--      round's candidates.  The MCP server has its own Agda process.
--
-- What this module reads from Claude and from Agda is text, and it is
-- tolerant: `candidates` takes a JSON array in the answer, else its
-- lines; `missing_names` reads the names from Agda's "Not in scope:"
-- error (the format of Agda 2.8.0:
--     1.1-7: error: [NotInScope]
--     Not in scope:
--       +-comm at 1.1-7 (did you mean 'comm'?)
-- ).  If the format changes, no name is found and a candidate that needs
-- an import is simply not retried with one.
local utf8 = require('agda.utf8')

local M = {}

local defaults = {
    -- The feature is off until it is enabled: it runs `claude`, which
    -- sends the file to Anthropic, and may change the imports of the file.
    enable = false,
    -- The command, and the one that starts the MCP server.
    bin = "claude",
    mcp_command = "agda-mcp",
    -- The models of `\k1` and `\k2`.
    models = {"haiku", "sonnet"},
    -- The second round, in which Claude explores with the MCP server.
    agent = true,
    -- Seconds until a round is stopped.
    fast_timeout = 30,
    agent_timeout = 60,
    -- The effort of Claude (`--effort`), and the turns that the second
    -- round may take.
    effort = "low",
    agent_max_turns = 12,
    -- The most candidates that we try per round, and the most bytes of
    -- the source in the prompt.
    max_candidates = 6,
    max_source_bytes = 60000,
    -- Show Claude the lemmas of the libraries of the file (the standard
    -- library...) that fit the goal, and let a candidate add imports
    -- (`imports`), which makes the plugin edit the import lines.
    library = true,
    imports = true,
    -- The most lemmas in the prompt.
    library_limit = 25,
    -- Further arguments of the command.
    extra_args = {},
}

M.settings = vim.deepcopy(defaults)

-- Use the `claude` entry of g:nvim_agda_settings.
function M.configure(config)
    M.settings = vim.tbl_deep_extend("force", vim.deepcopy(defaults), config or {})
end

-- The source with a marker after the goal that starts at `s` and ends
-- at `e` (tables with 1-based `line` and `col` in characters, `e` just
-- after the goal), cut to `max_bytes`: the lines after the goal go first,
-- then the lines at the start (but the first KEEP_HEAD_LINES, which have
-- the imports), always leaving CUT_MARGIN lines around the goal.
-- Returns the text.
local KEEP_HEAD_LINES = 30
local CUT_MARGIN = 20

function M.source(lines, s, e, max_bytes)
    lines = vim.list_slice(lines, 1, #lines)
    local last = lines[e.line]
    local at = utf8.offset(last, e.col) - 1
    lines[e.line] = last:sub(1, at) .. "  {- <<< THIS GOAL -}" .. last:sub(at + 1)
    local size = 0
    for _, l in ipairs(lines) do size = size + #l + 1 end
    local stop, first = #lines, KEEP_HEAD_LINES + 1
    while size > max_bytes and stop > e.line + CUT_MARGIN do
        size = size - #lines[stop] - 1
        stop = stop - 1
    end
    while size > max_bytes and first < s.line - CUT_MARGIN do
        size = size - #lines[first] - 1
        first = first + 1
    end
    local kept = {}
    for i = 1, stop do
        if i <= KEEP_HEAD_LINES or i >= first then table.insert(kept, lines[i]) end
    end
    return table.concat(kept, "\n")
end

local function reply_format()
    local f = "Reply with ONLY a JSON array, the candidate expressions to put in "
        .. "the goal, best first, and nothing else (no prose, no code fence).  "
        .. "Each is a string with an Agda expression that can be given in the "
        .. "goal as it is, e.g. [\"cong suc (+-zero n)\"].  Use `?` for "
        .. "sub-goals that you cannot fill, but never answer with just `?`."
    if M.settings.imports then
        f = f .. "  If a candidate needs a module that the file does not import "
            .. "(or names that its imports do not bring into scope), write it as "
            .. "an object that lists the modules, and the plugin adds them to the "
            .. "imports: {\"expr\": \"+-comm m n\", \"import\": [\"Data.Nat.Properties\"]}.  "
            .. "Give the full module name, never qualify names in the expression."
    end
    return f
end

-- The section of the prompt with the lemmas of the libraries, if any.
local function library_section(o)
    if not o.library or o.library == "" then return "" end
    return "\n\nSome declarations of the libraries that look related to the goal "
        .. "(Module: name : type; \"(imported)\" marks modules that the file already "
        .. "imports, but its `using` list may lack the name, so give the import "
        .. "in the candidate anyway when unsure; this list is incomplete and the "
        .. "types are as written in the library, with its implicit arguments and "
        .. "parameters):\n" .. o.library
end

-- What the user typed in the goal, if anything.
function M.hint(o)
    return (o.hint and o.hint ~= "") and ("\n\nThe goal already contains (a hint from the user): "
                                          .. o.hint) or ""
end

-- The prompt of the first round.  `goal` is the text that Agda shows for
-- the goal (its type and context).
function M.fast_prompt(o)
    return "You fill a goal (hole) in an Agda file.  Prefer applying lemmas "
        .. "and functions that exist in the file or are likely in the "
        .. "imported libraries to proving things again.  " .. reply_format()
        .. "  Give up to " .. M.settings.max_candidates .. " different candidates.\n\n"
        .. "The goal is marked `{- <<< THIS GOAL -}` in the source.  Agda shows it as:\n"
        .. o.goal .. M.hint(o) .. library_section(o)
        .. "\n\nSource of " .. o.name .. ":\n" .. o.source .. "\n"
end

-- The prompt of the second round, for the tools of the MCP server.
function M.agent_prompt(o)
    local tried = {}
    for _, f in ipairs(o.failures) do
        table.insert(tried, "  " .. f[1] .. "\n    Agda: " .. (f[2]:gsub("\n", "\n      ")))
    end
    return "You fill a goal (hole) in the Agda file " .. o.file .. ".  It is at line "
        .. o.line .. ", column " .. o.col .. ", marked `{- <<< THIS GOAL -}` in the "
        .. "source below.  Agda shows it as:\n" .. o.goal .. M.hint(o)
        .. "\n\nThese candidates did not work:\n" .. table.concat(tried, "\n")
        .. "\n\nUse the Agda tools to find one that does: load the module, find the "
        .. "goal by its position, look at the types of the lemmas that might help "
        .. "(infer type), and check candidates with refine with apply:false.  "
        .. "NEVER change the file or apply anything, and do not read it by other "
        .. "means.  Be quick: you have about 40 seconds and a few tool calls.  "
        .. "refine only sees what the file imports: for a lemma of a library that it "
        .. "does not import, check its type with infer type using the full module name "
        .. "(e.g. Data.Nat.Properties.+-comm), then answer with the import as below.  "
        .. "When you have an expression that refine accepts, stop and reply.  "
        .. reply_format() .. library_section(o) .. "\n\nSource:\n" .. o.source .. "\n"
end

-- The candidates in Claude's answer: the first JSON array in it of
-- strings or objects {expr, import}, else its non-empty lines (without
-- list markers and quotes).  A list of {expr, imports}, without
-- duplicates (of the same expression and imports), and at most
-- `max_candidates`.
function M.candidates(text)
    local found = {}
    local i = 1
    while true do
        local s = text:find("[", i, true)
        if not s then break end
        local e = s
        -- The array may contain `]`, so try the closing brackets in turn.
        while true do
            e = text:find("]", e + 1, true)
            if not e then break end
            local ok, v = pcall(vim.json.decode, text:sub(s, e))
            if ok and type(v) == "table" then
                found = v
                break
            end
        end
        if #found > 0 or not e then break end
        i = s + 1
    end
    if #found == 0 then
        for l in text:gmatch("[^\n]+") do
            l = vim.trim(l:gsub("^%s*[-*%d.]+%s+", ""):gsub("^`(.*)`$", "%1"))
            if l ~= "" and not l:find("^```") then table.insert(found, l) end
        end
    end
    local r, seen = {}, {}
    for _, c in ipairs(found) do
        local imports = {}
        if type(c) == "table" and type(c.expr) == "string" then
            local list = c.import or c.imports
            if type(list) == "string" then list = {list} end
            for _, m in ipairs(type(list) == "table" and list or {}) do
                if type(m) == "string" and vim.trim(m) ~= "" then
                    table.insert(imports, vim.trim(m))
                end
            end
            c = c.expr
        end
        if type(c) == "string" then
            c = vim.trim(c)
            local trivial = c:gsub("[%s()]", ""):find("^[?_]*$") ~= nil
            local key = c .. "\0" .. table.concat(imports, "\0")
            if not trivial and not seen[key] and #r < M.settings.max_candidates then
                seen[key] = true
                table.insert(r, {expr = c, imports = imports})
            end
        end
    end
    return r
end

-- The candidates, those without imports first (they need no reload of
-- Agda), else in the order of the answer.
function M.order(cands)
    local plain, with = {}, {}
    for _, c in ipairs(cands) do table.insert(#c.imports == 0 and plain or with, c) end
    return vim.list_extend(plain, with)
end

-- The names that Agda's error says are not in scope.
function M.missing_names(text)
    local names = {}
    local at = text:find("Not in scope:", 1, true)
    if not at then return names end
    for l in text:sub(at):gmatch("[^\n]+") do
        local name = l:match("^%s+(%S+) at %d+%.%d+")
        if name and name ~= "" then table.insert(names, name) end
    end
    return names
end

-- The command line for a round: "fast" or "agent".
function M.argv(kind, model)
    local s = M.settings
    local a = {s.bin, "-p", "--model", model, "--effort", s.effort,
               "--output-format", "stream-json", "--verbose",
               "--strict-mcp-config", "--disable-slash-commands",
               "--setting-sources", "", "--no-session-persistence"}
    if kind == "fast" then
        vim.list_extend(a, {"--tools", "", "--max-turns", "1"})
    else
        local mcp = {mcpServers = {agda = {command = s.mcp_command, args = {"--dynamic-workspaces"}}}}
        vim.list_extend(a, {"--tools", "", "--mcp-config", vim.json.encode(mcp),
                            "--allowedTools", "mcp__agda__*",
                            "--permission-mode", "dontAsk", "--max-turns", tostring(s.agent_max_turns)})
    end
    return vim.list_extend(a, s.extra_args)
end

-- What the tool use `name` with `input` says about the progress.
function M.describe_tool(name, input)
    local tool = name:gsub("^mcp__agda__agda_", "")
    local what = ({
        load_module = "loading the module",
        retrieve_goals = "looking at the goals",
        retrieve_context = "looking at the context",
        retrieve_contexts = "looking at the contexts",
        infer_type = "checking the type of " .. tostring(input.expression or "a term"),
        refine = "checking " .. tostring(input.expression or "a candidate"),
        auto = "trying auto",
        typecheck = "typechecking",
        normalize_expression = "normalising " .. tostring(input.expression or "a term"),
    })[tool]
    return (what or tool):gsub("%s+", " ")
end

-- Run a command with `prompt` on stdin.  `on_tool(name, input)` is
-- called for every tool use, then `on_done(text, err)` once with the
-- final answer (`err` if there is none).  Both are called in the main
-- loop.  Returns a table with `cancel()`.
function M.run(argv, prompt, cwd, timeout, on_tool, on_done)
    local buf, text, finished = "", nil, false
    local function finish(t, err)
        if finished then return end
        finished = true
        vim.schedule(function () on_done(t, err) end)
    end
    local function line(l)
        local ok, ev = pcall(vim.json.decode, l)
        if not ok or type(ev) ~= "table" then return end
        if ev.type == "assistant" and ev.message and type(ev.message.content) == "table" then
            for _, b in ipairs(ev.message.content) do
                if b.type == "tool_use" then
                    vim.schedule(function () if not finished then on_tool(b.name, b.input or {}) end end)
                end
            end
        elseif ev.type == "result" then
            if ev.is_error or type(ev.result) ~= "string" then
                text = nil
                finish(nil, tostring(ev.result or ev.subtype or "no answer"))
            else
                text = ev.result
            end
        end
    end
    local ok, job = pcall(vim.system, argv, {
        stdin = prompt,
        cwd = cwd,
        text = true,
        timeout = timeout * 1000,
        env = {ENABLE_TOOL_SEARCH = "false"},
        stdout = function (_, data)
            if not data then return end
            buf = buf .. data
            while true do
                local nl = buf:find("\n", 1, true)
                if not nl then break end
                line(buf:sub(1, nl - 1))
                buf = buf:sub(nl + 1)
            end
        end,
    }, function (r)
        if buf ~= "" then line(buf) end
        if text then
            finish(text)
        elseif r.code == 124 or r.signal == 15 then
            finish(nil, r.code == 124 and ("timed out after " .. timeout .. "s") or "cancelled")
        else
            finish(nil, vim.trim(r.stderr or "") ~= "" and vim.trim(r.stderr)
                        or ("exit code " .. r.code))
        end
    end)
    if not ok then
        finish(nil, "cannot run " .. argv[1] .. ": " .. tostring(job))
        return {cancel = function () end}
    end
    return {cancel = function ()
        finished = true
        job:kill(15)
    end}
end

return M
