-- lua/agda/agdalib.lua: the libraries of a file.  Needs no Agda.
local t = require("harness")
local h = require("agda_helpers")
local agdalib = require("agda.agdalib")

t.test("library: the fields of an .agda-lib file", function()
    t.eq({ name = "my-lib", depend = { "standard-library", "other", "third" }, include = { "src", "lib" } },
         agdalib.parse({ "name: my-lib  -- the name", "depend: standard-library", "  other",
                             "  third", "include: src lib", "flags:", "  --safe" }))
    t.eq({ depend = {}, include = {} }, agdalib.parse({}))
end)

t.test("library: the roots of a file", function()
    h.with_agda_dir({
        ["agda/libraries"] = "DIR/std\nDIR/mine/mine.agda-lib\n# a comment\n",
        ["agda/defaults"] = "standard-library\n",
        ["std/standard-library.agda-lib"] = "name: standard-library-2.3\ninclude: src",
        ["mine/mine.agda-lib"] = "name: mine\ndepend: standard-library\ninclude: src",
        ["mine/src/A.agda"] = "module A where",
        ["free/B.agda"] = "module B where",
    }, function(dir)
        -- A file in a project: its own sources, and those of its dependencies
        -- (a name without the version is the library of that name).
        t.eq({ dir .. "/mine/src", dir .. "/std/src" }, agdalib.roots(dir .. "/mine/src/A.agda"))
        -- Else the libraries of `defaults`.
        t.eq({ dir .. "/std/src" }, agdalib.roots(dir .. "/free/B.agda"))
    end)
    h.with_agda_dir({}, function(dir)
        t.eq({}, agdalib.roots(dir .. "/B.agda"))
    end)
end)

