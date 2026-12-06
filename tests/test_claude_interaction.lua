-- Filling goals with Claude (`\k1`) against a stand-in for the claude
-- command (tests/bin/claude) that prints prepared answers, and the real
-- Agda or its transcript.  See also tests/test_claude.lua.
local t = require("harness")
local h = require("agda_helpers")

t.after_each = h.finish

-- The stream-json answer of the stand-in for call `n`.
local function answer(n, text, tools)
    local lines = {}
    for _, tool in ipairs(tools or {}) do
        table.insert(lines, vim.json.encode({ type = "assistant", message = { content = {
            { type = "tool_use", name = tool, input = { expression = "refl" } } } } }))
    end
    table.insert(lines, vim.json.encode({ type = "result", subtype = "success",
                                          is_error = false, result = text }))
    vim.fn.writefile(lines, h.ctx.dir .. "/claude-out-" .. n)
end

local function open(name, settings)
    h.open(name, { fixture = "Claude.agda", settings = { claude = vim.tbl_extend("force", {
        enable = true, bin = t.root .. "/tests/bin/claude" }, settings or {}) } })
    -- No libraries (the file defines everything it uses).
    h.use_no_library()
    vim.cmd("AgdaLoad")
    h.wait_idle()
    h.cursor_at("= ?", 1, 2)
    h.messages = {}
end

-- Like `open`, with the fixture library tests/fixtures/lib (modules of the
-- names of the standard library's, in a library of its own) as the only
-- library of Agda and the plugin.
local function open_lib(name, fixture, settings)
    h.open(name, { fixture = fixture, settings = { claude = vim.tbl_extend("force", {
        enable = true, bin = t.root .. "/tests/bin/claude" }, settings or {}) } })
    h.use_mini_library()
    vim.cmd("AgdaLoad")
    h.wait_idle()
    h.messages = {}
end

-- Wait for the message that ends the request.
local function wait_done()
    t.ok(vim.wait(20000, function()
        for _, m in ipairs(h.messages) do
            if m:find("Claude", 1, true) or m == "cancelled" or m:find("the buffer changed", 1, true) then return true end
        end
    end, 10), "Claude's request ended: " .. vim.inspect(h.messages))
    h.wait_idle()
end

local function last_line()
    local l = h.lines()
    return l[#l]
end

t.test("claude: the first candidate that Agda accepts fills the goal", function()
    open("claude_fill")
    answer(1, '["+-zeroo n", "cong suc (+-zero n)", "refl"]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("test n = cong suc (+-zero n)", last_line())
    t.ok(table.concat(h.messages, "\n"):find("Claude haiku filled the goal in", 1, true), vim.inspect(h.messages))
    local args = vim.fn.readfile(h.ctx.dir .. "/claude-args.log")
    t.eq(1, #args, "one call")
    t.ok(args[1]:find("--model haiku", 1, true))
    local prompt = table.concat(vim.fn.readfile(h.ctx.dir .. "/claude-prompt-1"), "\n")
    t.ok(prompt:find("{- <<< THIS GOAL -}", 1, true), "marker")
    t.ok(prompt:find("suc (n + zero) ≡ suc n", 1, true), "goal type")
    t.ok(prompt:find("+-zero : ∀ n", 1, true), "source")
    -- The wrong candidate did not make `error_count` force a reload.
    local cmds = vim.tbl_map(function(c) return c:match("Direct (.*)$") end, h.sent_commands())
    t.eq({ '(Cmd_goal_type_context Simplified 0 noRange "")',
           '(Cmd_give WithoutForce 0 noRange "+-zeroo n")',
           '(Cmd_give WithoutForce 0 noRange "cong suc (+-zero n)")' }, vim.list_slice(cmds, 2))
end)

t.test("claude: the second round uses the tools and the errors of Agda", function()
    open("claude_agent")
    answer(1, '["nope"]')
    answer(2, '["cong suc (+-zero n)"]', { "mcp__agda__agda_load_module", "mcp__agda__agda_refine" })
    vim.cmd("AgdaClaude 2")
    wait_done()
    t.eq("test n = cong suc (+-zero n)", last_line())
    local args = vim.fn.readfile(h.ctx.dir .. "/claude-args.log")
    t.ok(args[1]:find("--model sonnet", 1, true) and args[2]:find("--mcp-config", 1, true))
    local prompt = table.concat(vim.fn.readfile(h.ctx.dir .. "/claude-prompt-2"), "\n")
    t.ok(prompt:find("nope", 1, true) and prompt:find("Agda: ", 1, true), "failures in the prompt")
    t.ok(prompt:find("line 25, column 10", 1, true), "position of the goal")
end)

t.test("claude: no solution leaves the goal alone", function()
    open("claude_none", { agent = false })
    answer(1, "I do not know")
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("test n = ?", last_line())
    t.ok(h.messages[#h.messages]:find("found no solution (1 candidates tried)", 1, true), h.messages[#h.messages])
end)

t.test("claude: errors of the command are reported", function()
    open("claude_error")
    vim.fn.writefile({ vim.json.encode({ type = "result", subtype = "error_during_execution",
                                         is_error = true, result = "Not logged in" }) },
                     h.ctx.dir .. "/claude-out-1")
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq({ "E: Claude failed: Not logged in" }, h.take_errors())
    t.eq("test n = ?", last_line())
end)

t.test("claude: the command again cancels the request", function()
    open("claude_cancel")
    answer(1, '["cong suc (+-zero n)"]')
    vim.fn.writefile({ "5" }, h.ctx.dir .. "/claude-sleep-1")
    vim.cmd("AgdaClaude 1")
    vim.wait(300)
    vim.cmd("AgdaClaude 1")
    wait_done()
    vim.wait(300)
    t.eq({ "cancelled" }, h.messages)
    t.eq("test n = ?", last_line())
end)

t.test("claude: editing the buffer meanwhile fills nothing", function()
    open("claude_edit")
    answer(1, '["cong suc (+-zero n)"]')
    vim.fn.writefile({ "1" }, h.ctx.dir .. "/claude-sleep-1")
    vim.cmd("AgdaClaude 1")
    vim.wait(200)
    vim.api.nvim_buf_set_lines(0, 0, 0, true, { "-- edit" })
    wait_done()
    t.eq("test n = ?", last_line())
    t.ok(h.messages[#h.messages]:find("the buffer changed", 1, true), h.messages[#h.messages])
end)

-- The goal after `signature` (the line with the pattern) is filled.
local function goal_line(pattern)
    for i, l in ipairs(h.lines()) do
        if l:find(pattern, 1, true) then return l end
    end
end

t.test("claude: a candidate adds a name to an import that has a using list", function()
    open_lib("claude_lib_using", "ClaudeLib.agda")
    h.cursor_at("symm p = ?", 1, 9)
    answer(1, '["sym p", {"expr": "sym p", "import": ["Relation.Binary.PropositionalEquality"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("symm p = sym p", goal_line("symm p ="))
    t.eq("open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong; sym)", h.lines()[4])
    t.ok(table.concat(h.messages, "\n"):find("(added open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong; sym))", 1, true),
         vim.inspect(h.messages))
    -- The prompt has the lemmas of the library and says how to import.
    local prompt = table.concat(vim.fn.readfile(h.ctx.dir .. "/claude-prompt-1"), "\n")
    t.ok(prompt:find("Relation.Binary.PropositionalEquality (imported): sym : {A : Set} {x y : A} → x ≡ y → y ≡ x", 1, true), prompt)
    t.ok(prompt:find("\"import\"", 1, true), "the format of imports")
end)

t.test("claude: a candidate imports a module that the file does not", function()
    open_lib("claude_lib_new", "ClaudeLib.agda")
    h.cursor_at("comm m n = ?", 1, 11)
    answer(1, '[{"expr": "+-comm m n", "import": ["Data.Nat.Properties"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("comm m n = +-comm m n", goal_line("comm m n ="))
    t.eq("open import Data.Nat.Properties using (+-comm)", h.lines()[5])
    t.eq("", h.lines()[6])
    local prompt = table.concat(vim.fn.readfile(h.ctx.dir .. "/claude-prompt-1"), "\n")
    t.ok(prompt:find("Data.Nat.Properties: +-comm : ∀ m n → m + n ≡ n + m", 1, true), prompt)
end)

t.test("claude: the names of the expression are imported, and not those in scope", function()
    open_lib("claude_lib_names", "ClaudeLib.agda")
    h.cursor_at("step m n = ?", 1, 11)
    answer(1, '[{"expr": "cong suc (+-comm m n)", "import": ["Data.Nat.Properties", "Relation.Binary.PropositionalEquality"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("step m n = cong suc (+-comm m n)", goal_line("step m n ="))
    t.eq("open import Data.Nat.Properties using (+-comm)", h.lines()[5])
    -- `cong` was imported already: the existing list stays as it is.
    t.eq("open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong)", h.lines()[4])
end)

t.test("claude: a name that is not in scope is looked up in the library", function()
    open_lib("claude_lib_resolve", "ClaudeLib.agda")
    h.cursor_at("comm m n = ?", 1, 11)
    -- No import, so Agda says that the name is not in scope.
    answer(1, '["+-comm m n"]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("comm m n = +-comm m n", goal_line("comm m n ="))
    t.eq("open import Data.Nat.Properties using (+-comm)", h.lines()[5])
    h.messages = {}
    -- The wrong module: the name is not in the module's scope either.
    h.cursor_at("symm p = ?", 1, 9)
    answer(2, '[{"expr": "sym p", "import": ["Data.Nat"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("symm p = sym p", goal_line("symm p ="))
    t.eq("open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong; sym)", h.lines()[4])
end)

t.test("claude: failed imports are taken out again", function()
    open_lib("claude_lib_fail", "ClaudeLib.agda", { agent = false })
    local before = h.lines()
    h.cursor_at("comm m n = ?", 1, 11)
    answer(1, '[{"expr": "nope m n", "import": ["Data.Nat.Properties"]}, '
              .. '{"expr": "nope m n", "import": ["Data.Nope"]}, '
              .. '{"expr": "nope m n", "import": ["open import Data.Nat.Properties using (nope)"]}, '
              .. '"refl"]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq(before, h.lines())
    t.eq(before, vim.fn.readfile(h.ctx.file))
    t.ok(h.messages[#h.messages]:find("found no solution (4 candidates tried)", 1, true), h.messages[#h.messages])
    -- The goal is still there for Agda: giving something now works.
    h.messages = {}
    h.cursor_at("comm m n = ?", 1, 11)
    answer(2, '[{"expr": "+-comm m n", "import": ["Data.Nat.Properties"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("comm m n = +-comm m n", goal_line("comm m n ="))
end)

t.test("claude: the second round gets the file without the imports of the first", function()
    open_lib("claude_lib_agent", "ClaudeLib.agda")
    local before = h.lines()
    h.cursor_at("comm m n = ?", 1, 11)
    answer(1, '[{"expr": "nope m n", "import": ["Data.Nat.Properties"]}]')
    answer(2, '[{"expr": "+-comm m n", "import": ["Data.Nat.Properties"]}]', { "mcp__agda__agda_infer_type" })
    vim.cmd("AgdaClaude 2")
    wait_done()
    t.eq("comm m n = +-comm m n", goal_line("comm m n ="))
    local prompt = table.concat(vim.fn.readfile(h.ctx.dir .. "/claude-prompt-2"), "\n")
    t.ok(prompt:find("nope m n", 1, true), "the failure")
    t.ok(not prompt:find("open import Data.Nat.Properties using (nope", 1, true))
    -- The source in the prompt is the original one, with the goal at its line.
    t.ok(prompt:find("line 12, column 12", 1, true), prompt)
    t.ok(not prompt:find("open import Data.Nat.Properties", 1, true) or
         prompt:find("Data.Nat.Properties: +-comm", 1, true))
end)

t.test("claude: imports are ignored with the setting off", function()
    open_lib("claude_lib_off", "ClaudeLib.agda", { imports = false, agent = false, library = false })
    local before = h.lines()
    h.cursor_at("comm m n = ?", 1, 11)
    answer(1, '[{"expr": "+-comm m n", "import": ["Data.Nat.Properties"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq(before, h.lines())
    local prompt = table.concat(vim.fn.readfile(h.ctx.dir .. "/claude-prompt-1"), "\n")
    t.ok(not prompt:find("\"import\"", 1, true) and not prompt:find("declarations of the libraries", 1, true))
end)

-- The same with the standard library of the user.
local function stdlib_ok()
    local roots = require("agda.agdalib").roots(h.ctx.file)
    return #roots > 0 and require("agda.library").index(roots).modules["Relation.Binary.PropositionalEquality"] ~= nil
end

local function open_stdlib(name)
    h.open(name, { fixture = "ClaudeStdlib.agda", settings = { claude = {
        enable = true, bin = t.root .. "/tests/bin/claude", agent = false } } })
    if not stdlib_ok() then return false end
    vim.cmd("AgdaLoad")
    h.wait_idle()
    h.messages = {}
    return true
end

t.test("claude: stdlib: sym from Relation.Binary.PropositionalEquality", function()
    if h.skip_unless_live() then return end
    if not open_stdlib("claude_stdlib_sym") then return end
    h.cursor_at("symm p = ?", 1, 9)
    answer(1, '[{"expr": "sym p", "import": ["Relation.Binary.PropositionalEquality"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("symm p = sym p", goal_line("symm p ="))
    t.eq("open import Relation.Binary.PropositionalEquality using (_≡_; sym)", h.lines()[5])
end)

t.test("claude: stdlib: cong and a new module", function()
    if h.skip_unless_live() then return end
    if not open_stdlib("claude_stdlib_cong") then return end
    h.cursor_at("congs m n p = ?", 1, 14)
    answer(1, '[{"expr": "cong suc p", "import": "Relation.Binary.PropositionalEquality"}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("congs m n p = cong suc p", goal_line("congs m n p ="))
    t.eq("open import Relation.Binary.PropositionalEquality using (_≡_; cong)", h.lines()[5])
    h.cursor_at("comm m n = ?", 1, 11)
    answer(2, '[{"expr": "+-comm m n", "import": ["Data.Nat.Properties"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("comm m n = +-comm m n", goal_line("comm m n ="))
    t.eq("open import Data.Nat.Properties using (+-comm)", h.lines()[6])
end)

t.test("claude: stdlib: the prompt has the lemmas that fit the goal", function()
    if h.skip_unless_live() then return end
    if not open_stdlib("claude_stdlib_search") then return end
    h.cursor_at("map-app f xs ys = ?", 1, 18)
    answer(1, '[{"expr": "map-++ f xs ys", "import": ["Data.List.Properties"]}]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("map-app f xs ys = map-++ f xs ys", goal_line("map-app f xs ys ="))
    t.eq("open import Data.List.Properties using (map-++)", h.lines()[6])
    local prompt = table.concat(vim.fn.readfile(h.ctx.dir .. "/claude-prompt-1"), "\n")
    t.ok(prompt:find("Data.List.Properties: map-++ : ∀ (f : A → B) xs ys → map f (xs ++ ys) ≡ map f xs ++ map f ys", 1, true), prompt)
    -- Claude leaves the module out: the plugin finds it.
    h.messages = {}
    h.cursor_at("symm p = ?", 1, 9)
    answer(2, '["sym p"]')
    vim.cmd("AgdaClaude 1")
    wait_done()
    t.eq("symm p = sym p", goal_line("symm p ="))
    t.eq("open import Relation.Binary.PropositionalEquality using (_≡_; sym)", h.lines()[5])
end)

t.test("claude: the feature is off until it is enabled", function()
    h.open("claude_off", { settings = { claude = { bin = t.root .. "/tests/bin/claude" } } })
    local function maps() return vim.tbl_filter(function(m) return m.lhs:find("k[12]$") end,
                                                 vim.api.nvim_buf_get_keymap(0, "n")) end
    t.eq({}, maps())
    h.messages = {}
    vim.cmd("AgdaClaude 1")
    t.eq(1, #h.messages)
    t.ok(h.messages[1]:find("AgdaClaude is turned off", 1, true), vim.inspect(h.messages))
    -- Nothing was run.
    t.eq(0, vim.fn.filereadable(h.ctx.dir .. "/claude-args.log"))
    h.finish()
    h.open("claude_on", { settings = { claude = { enable = true, bin = t.root .. "/tests/bin/claude" } } })
    t.eq(2, #maps())
end)
