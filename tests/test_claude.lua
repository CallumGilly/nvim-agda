-- The pure functions of lua/agda/claude.lua.
local t = require("harness")
local claude = require("agda.claude")

-- The expressions of the candidates in an answer.
local function exprs(text)
    return vim.tbl_map(function (c) return c.expr end, claude.candidates(text))
end

t.test("claude: candidates in the answer", function()
    t.eq({ "cong suc (+-zero n)", "refl" },
         exprs('["cong suc (+-zero n)", "refl", "refl"]'))
    t.eq({ "f [x]", "g" }, exprs('Here:\n```json\n["f [x]", "g"]\n```'))
    t.eq({ "a b", "c" }, exprs("- `a b`\n2. c\n\n"))
    -- Answers that fill nothing are no candidates.
    t.eq({ "f ?" }, exprs('["?", " _ ", "(?)", "f ?", ""]'))
    t.eq({}, exprs(""))
    t.eq(6, #exprs('["1","2","3","4","5","6","7","8"]'))
end)

t.test("claude: candidates with imports", function()
    t.eq({ { expr = "+-comm m n", imports = { "Data.Nat.Properties" } },
           { expr = "refl", imports = {} },
           { expr = "sym eq", imports = { "A", "B" } } },
         claude.candidates('[{"expr": "+-comm m n", "import": ["Data.Nat.Properties"]}, "refl", '
                           .. '{"expr": "sym eq", "imports": ["A", " B "]}, {"import": ["X"]}]'))
    -- A module as a string, and the same expression with other imports.
    t.eq({ { expr = "f", imports = { "M" } }, { expr = "f", imports = {} } },
         claude.candidates('[{"expr": "f", "import": "M"}, "f"]'))
    t.ok(claude.fast_prompt({ goal = "g", name = "N.agda", source = "src", hint = "" })
        :find("\"import\"", 1, true), "the prompt explains the imports")
    claude.configure({ imports = false })
    t.ok(not claude.fast_prompt({ goal = "g", name = "N.agda", source = "src", hint = "" })
        :find("\"import\"", 1, true), "or not")
    claude.configure({})
end)

t.test("claude: the library section of the prompts", function()
    local o = { goal = "g", name = "N.agda", source = "src", hint = "", failures = {},
                file = "N.agda", line = 1, col = 1, library = "Data.Nat.Properties: +-comm : Commutative _+_" }
    t.ok(claude.fast_prompt(o):find("Data.Nat.Properties: +-comm : Commutative", 1, true))
    t.ok(claude.agent_prompt(o):find("Data.Nat.Properties: +-comm : Commutative", 1, true))
    o.library = ""
    t.ok(not claude.fast_prompt(o):find("declarations of the libraries", 1, true))
end)

t.test("claude: the source marks the goal and is cut", function()
    local lines = {}
    for i = 1, 100 do lines[i] = "line " .. i end
    lines[50] = "x = ? -- λ"
    local text = claude.source(lines, { line = 50, col = 5 }, { line = 50, col = 6 }, 1e6)
    t.eq("x = ?  {- <<< THIS GOAL -} -- λ", vim.split(text, "\n")[50])
    t.eq(100, #vim.split(text, "\n"))
    local cut = vim.split(claude.source(lines, { line = 50, col = 5 }, { line = 50, col = 6 }, 500), "\n")
    t.ok(#cut < 100 and cut[1] == "line 1" and cut[30] == "line 30", "the start is kept")
    t.ok(vim.tbl_contains(cut, "x = ?  {- <<< THIS GOAL -} -- λ"), "the goal is kept")
    t.ok(not vim.tbl_contains(cut, "line 100"), "the end is cut")
end)

t.test("claude: the command lines", function()
    claude.configure({ models = { "m1" }, extra_args = { "--x" } })
    local fast = claude.argv("fast", "m1")
    t.eq("claude", fast[1])
    t.ok(vim.tbl_contains(fast, "--x"))
    t.ok(not vim.tbl_contains(fast, "--mcp-config"), "no tools in the fast round")
    local agent = claude.argv("agent", "m1")
    local i = vim.fn.index(agent, "--mcp-config")
    t.ok(i >= 0 and agent[i + 2]:find("agda-mcp", 1, true), "the MCP server")
    t.ok(not agent[i + 2]:find("apply-edits", 1, true), "never edits files")
    claude.configure({})
end)


t.test("claude: the settings", function()
    claude.configure({})
    t.eq(false, claude.settings.enable)
    claude.configure({ enable = true, effort = "high", agent_max_turns = 3 })
    t.eq(true, claude.settings.enable)
    local fast = vim.tbl_filter(function(a) return a == "high" end, claude.argv("fast", "m"))
    t.eq(1, #fast)
    local agent = claude.argv("agent", "m")
    t.eq("3", agent[vim.fn.index(agent, "--max-turns") + 2])
    local lines = {}
    for i = 1, 100 do lines[i] = "line " .. i end
    claude.configure({})
    t.eq(100, #vim.split(claude.source(lines, { line = 50, col = 1 }, { line = 50, col = 2 }, claude.settings.max_source_bytes), "\n"))
end)

t.test("claude: candidates without imports go first", function()
    local order = claude.order(claude.candidates('[{"expr": "a", "import": ["M"]}, "b", {"expr": "c", "import": "N"}, "d"]'))
    t.eq({ "b", "d", "a", "c" }, vim.tbl_map(function(c) return c.expr end, order))
end)

t.test("claude: the names that Agda says are not in scope", function()
    t.eq({ "+-comm" }, claude.missing_names(
        "1.1-7: error: [NotInScope]\nNot in scope:\n  +-comm at 1.1-7 (did you mean 'comm'?)\nwhen scope checking +-comm"))
    t.eq({ "a", "b" }, claude.missing_names("Not in scope:\n  a at 1.1-2\n  b at 3.4-5\nwhen scope checking a"))
    t.eq({}, claude.missing_names("Type mismatch"))
end)
