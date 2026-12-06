-- Filling a goal with Claude (`\k1`, `\k2`): a request asks Claude for
-- candidate expressions (see claude.lua) and tries them in the plugin's
-- own Agda session, so that Agda decides what fits.  `Cmd_give` changes
-- nothing when it fails, so a wrong candidate never reaches the file.
--
-- A candidate may need imports (`{"expr": ..., "import": [...]}`; see
-- imports.lua).  For its trial the lines of the import statements of the
-- buffer are changed, the file is saved and loaded again, and then the
-- candidate is given.  Those without imports are tried first, as they
-- need no reload.  If a trial fails, the next one starts from the lines
-- as they were, and when the request ends without a success they are put
-- back and the file is loaded once more, so that Agda, the MCP server of
-- the second round and the user all see the file as it was.  When a
-- candidate with imports fits, the imports stay.  For the names that
-- Agda says are not in scope, the modules are looked up in the libraries
-- (library.lua) and the candidate is tried again with them, after the
-- others.
--
-- The state of the plugin's Agda session belongs to init.lua, which
-- passes `host`, a table of functions to this module (see `M.new`):
-- sending a command, loading the file, running something after the
-- goals came back, and the messages.  It also calls `on_error`,
-- `on_goal_type` and `on_give` when Agda answers.

local claude = require('agda.claude')
local library = require('agda.library')
local imports = require('agda.imports')
local agdalib = require('agda.agdalib')

local M = {}

local ns = vim.api.nvim_create_namespace("agda-claude-ns")
local spinner = {"⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"}
-- How often the progress at the goal is drawn, in milliseconds.
local RENDER_INTERVAL = 100
-- The most modules that we try for a name that is not in scope.
local IMPORT_ALTERNATIVES = 2

-- A request: `host` has
--   buf()                   the buffer of the file
--   goals()                 the goals (id -> {start, end}) of the last load
--   feed(file, cmd)         send a command to Agda
--   goal_cmd(cmd, args, id, content)   the text of a goal command
--   load(file)              save and load the file
--   after_load(f)           run `f` when the goals of the next load are in
--   drop_after_load()       forget it
--   loading()               whether a load is running
--   goal_command(file, id, what, f)    run `f(id)` for the goal (the one
--                           at the cursor if `id` is nil) once the file is loaded
--   hint(id)                the text that the user typed in the goal
--   reset_prompt()          close the goal prompt
--   separator               the line that separates the parts of the
--                           goal's text that Agda sends
--   say(msg), warn(msg), fail(msg)     show a message
-- Returns the object that init.lua keeps for the buffer.
function M.new(host)
    local self = {}
    -- {id, file, model, name, started, status, failures, orig, cur, tick,
    -- hint, goal_text, idx, library, job, timer, mark, keep, restoring}:
    -- `orig` and `cur` are the lines of the buffer at the start and now.
    local state = nil
    -- The candidate that we ask Agda to give: {id, ok, fail}.
    local trial = nil
    -- What gets the lines of the goal type and context when Agda sends them.
    local waiter = nil

    function self.active() return state ~= nil end

    local function render()
        local st = state
        if st == nil or not vim.api.nvim_buf_is_valid(host.buf()) then return end
        local g = host.goals()[st.id]
        if g == nil then return end
        local secs = (vim.uv.hrtime() - st.started) / 1e9
        local text = string.format(" %s Claude %s: %s (%.0fs)",
            spinner[math.floor(secs * 10) % #spinner + 1], st.name, st.status, secs)
        st.mark = vim.api.nvim_buf_set_extmark(host.buf(), ns, g.start.line - 1, 0,
            {id = st.mark, virt_text = {{text, "Comment"}}, virt_text_pos = "eol"})
    end

    local function status(text)
        if state ~= nil then
            state.status = text
            render()
        end
    end

    -- Make the buffer show `lines`, changing as little as possible.
    local function set_lines(lines)
        local cur = vim.api.nvim_buf_get_lines(host.buf(), 0, -1, true)
        local a, b, repl = imports.diff(cur, lines)
        vim.api.nvim_buf_set_lines(host.buf(), a - 1, b, true, repl)
    end

    -- End the request (if there is one), cancelling Claude, and say `msg`.
    function self.stop(msg, hl)
        local st = state
        if st == nil then return end
        state, trial, waiter = nil, nil, nil
        if st.job then st.job.cancel() end
        -- Take the imports of a candidate that was not given out again,
        -- unless the user changed the buffer.
        local buf = host.buf()
        if not st.keep and vim.api.nvim_buf_is_valid(buf)
            and vim.api.nvim_buf_get_changedtick(buf) == st.tick
            and not vim.deep_equal(st.cur, st.orig) then
            set_lines(st.orig)
            host.load(st.file)
        end
        if st.timer then st.timer:stop(); st.timer:close() end
        if vim.api.nvim_buf_is_valid(buf) then
            vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
        end
        if msg then
            if hl == "ErrorMsg" then host.fail(msg) else host.say(msg) end
        end
    end
    local stop = self.stop

    -- Make the buffer show `lines` and load the file, with `then_do`
    -- waiting for the goals.  (Saving the file counts as a change of the
    -- buffer, so the tick is read after it.)
    local function reload(st, lines, then_do)
        set_lines(lines)
        st.cur = lines
        host.after_load(then_do)
        host.load(st.file)
        st.tick = vim.api.nvim_buf_get_changedtick(host.buf())
    end

    -- The imports that the candidate `c` needs, as the specs of
    -- `imports.add`, or nil and why not.
    local function specs_of(st, c)
        local specs = {}
        for _, m in ipairs(c.imports) do
            if m:find("^open%s") or m:find("^import%s") then
                table.insert(specs, {line = m})
            elseif st.idx and next(st.idx.modules) and not st.idx.modules[m] then
                return nil, "there is no module " .. m .. " in the libraries"
            else
                local names = st.idx and library.names_for(st.idx, m, c.expr, st.orig,
                                                           library.bound_names(st.goal_text)) or {}
                table.insert(specs, {module = m, names = names})
            end
        end
        return specs
    end

    local run_round

    -- Try the candidates from the `i`th on, one at a time: Agda tells
    -- whether one fits the goal (and then gives it), or why not.
    local function try(st, cands, i, round)
        if st ~= state then return end
        if i > #cands then
            local function next_round() run_round(st, round + 1) end
            if not vim.deep_equal(st.cur, st.orig) then
                -- Agda and the MCP server should see the file as it was.
                st.restoring = true
                return reload(st, st.orig, function ()
                    st.restoring = false
                    if st == state then next_round() end
                end)
            end
            return next_round()
        end
        if vim.api.nvim_buf_get_changedtick(host.buf()) ~= st.tick or host.goals()[st.id] == nil then
            return stop("the buffer changed while Claude worked, nothing was filled", "WarningMsg")
        end
        local c = cands[i]
        local specs, why = specs_of(st, c)
        if not specs then
            table.insert(st.failures, {c.expr, why})
            return try(st, cands, i + 1, round)
        end
        local want = imports.add(st.orig, specs)
        status(string.format("trying %s (%d/%d)", c.expr, i, #cands))
        trial = {
            id = st.id,
            ok = function (text)
                st.keep = true
                local _, _, added = imports.diff(st.orig, st.cur)
                added = vim.tbl_filter(function (l) return l ~= "" end, added)
                stop(string.format("Claude %s filled the goal in %.1fs: %s%s", st.name,
                    (vim.uv.hrtime() - st.started) / 1e9, text,
                    #added > 0 and ("  (added " .. table.concat(added, "; ") .. ")") or ""))
            end,
            fail = function (text)
                table.insert(st.failures, {c.expr, text})
                -- Names that are not in scope may be in a library: try the
                -- candidate again with the imports that fit them, after the rest.
                local names = claude.missing_names(text)
                if claude.settings.imports and st.idx and not c.auto and #names > 0 then
                    local alts = library.resolve(st.idx, names, st.goal_text, st.orig, IMPORT_ALTERNATIVES)
                    for _, mods in ipairs(alts or {}) do
                        if not vim.deep_equal(mods, c.imports) then
                            table.insert(cands, {expr = c.expr, imports = mods, auto = true})
                        end
                    end
                end
                try(st, cands, i + 1, round)
            end,
        }
        local give = host.goal_cmd("Cmd_give", {"WithoutForce"}, st.id, c.expr)
        if vim.deep_equal(want, st.cur) then
            return host.feed(st.file, give)
        end
        reload(st, want, function ()
            if st == state then host.feed(st.file, give) end
        end)
    end

    -- The lemmas of the libraries that fit the goal, in the prompt, and
    -- the index for the modules of names: the first time they are needed.
    local function find_library(st)
        st.library = ""
        local ok, idx = pcall(function () return library.index(agdalib.roots(st.file)) end)
        if ok then
            st.idx = idx
            local found = library.search(idx, st.goal_text, st.orig, claude.settings.library_limit)
            st.library = library.format(idx, found, st.orig)
        end
    end

    -- Round 1 ("fast") or 2 ("agent"): ask Claude for candidates.
    run_round = function (st, round)
        local s = claude.settings
        if round > 2 or (round == 2 and not s.agent) then
            return stop(string.format("Claude %s found no solution (%d candidates tried)",
                st.name, #st.failures), "WarningMsg")
        end
        if (s.library or s.imports) and st.library == nil then find_library(st) end
        local g = host.goals()[st.id]
        local o = {
            library = s.library and st.library or "",
            name = vim.fs.basename(st.file),
            file = st.file,
            goal = st.goal_text,
            hint = st.hint,
            failures = st.failures,
            line = g.start.line,
            col = g.start.col,
            source = claude.source(vim.api.nvim_buf_get_lines(host.buf(), 0, -1, true),
                                   g.start, g["end"], s.max_source_bytes),
        }
        local kind = round == 1 and "fast" or "agent"
        status(round == 1 and "thinking" or "exploring with Agda's tools")
        st.job = claude.run(claude.argv(kind, st.model), round == 1 and claude.fast_prompt(o)
                            or claude.agent_prompt(o), vim.fs.dirname(st.file),
                            round == 1 and s.fast_timeout or s.agent_timeout,
            function (name, input) status(claude.describe_tool(name, input)) end,
            function (text, err)
                if st ~= state then return end
                if not text then
                    return stop("Claude failed: " .. err, "ErrorMsg")
                end
                local cands = claude.candidates(text)
                if not s.imports then
                    for _, c in ipairs(cands) do c.imports = {} end
                end
                if #cands == 0 then
                    return run_round(st, round + 1)
                end
                try(st, claude.order(cands), 1, round)
            end)
    end

    -- Start a request for the goal `id` (the one at the cursor if nil):
    -- `n` selects the model (in `claude.settings.models`).  Running it
    -- again while it works cancels the request.
    function self.start(file, n, id)
        if state ~= nil then
            return stop("cancelled")
        end
        local model = claude.settings.models[n or 1]
        if model == nil then
            return host.warn("Claude: no model number " .. tostring(n))
        end
        host.goal_command(file, id, "fill the goal with Claude", function (id)
            local buf = host.buf()
            local st = {id = id, file = file, model = model, name = model,
                        started = vim.uv.hrtime(), status = "reading the goal", failures = {},
                        orig = vim.api.nvim_buf_get_lines(buf, 0, -1, true),
                        tick = vim.api.nvim_buf_get_changedtick(buf),
                        hint = host.hint(id)}
            st.cur = st.orig
            state = st
            st.timer = vim.uv.new_timer()
            st.timer:start(0, RENDER_INTERVAL, vim.schedule_wrap(render))
            host.reset_prompt()
            waiter = function (lines)
                if st ~= state then return end
                st.goal_text = table.concat(vim.tbl_map(function (l)
                    return l == host.separator and library.divider or l
                end, lines), "\n")
                run_round(st, 1)
            end
            host.feed(file, host.goal_cmd("Cmd_goal_type_context", {"Simplified"}, id, ""))
        end)
    end

    -- Agda sent an error.  Returns true if it was the answer to a
    -- candidate (which has failed, and the error is not for the user).
    function self.on_error(text)
        if trial ~= nil then
            local tr = trial
            trial = nil
            -- A candidate whose imports do not load: nothing waits for
            -- the goals now.
            if host.loading() then host.drop_after_load() end
            tr.fail(text)
            return true
        end
        if state ~= nil and state.restoring then
            stop("Agda gave an error: " .. text, "ErrorMsg")
        end
        if waiter ~= nil then
            waiter = nil
            stop("Agda gave an error: " .. text, "ErrorMsg")
        end
        return false
    end

    -- Agda sent the type and context of a goal, as the lines `lines`.
    -- Returns true if the request was waiting for them.
    function self.on_goal_type(lines)
        if waiter == nil then return false end
        local w = waiter
        waiter = nil
        w(lines)
        return true
    end

    -- Agda gave `text` in the goal `id`.
    function self.on_give(id, text)
        if trial ~= nil and trial.id == id then
            local tr = trial
            trial = nil
            tr.ok(text)
        end
    end

    return self
end

return M
