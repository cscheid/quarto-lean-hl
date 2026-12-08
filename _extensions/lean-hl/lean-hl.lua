-- lean-hl.lua: highlight ```lean blocks by asking Lean itself (Quarto 2).
--
-- All `lean` code blocks in the document are joined, in order, into one Lean
-- file, so `import`, `open`, `variable` and `notation` in an earlier block
-- apply to later ones, like notebook cells. The file is elaborated once by
-- `quarto-lean-hl` (Lean + SubVerso, see ../../lean), inside the Lake project
-- named by `lean-hl.project`, and the returned spans are split back per block
-- into `data-hl-spans`, which Quarto 2's highlighter leaves alone.
--
-- Metadata (all optional):
--   lean-hl:
--     enabled: true        # false: leave lean blocks alone
--     project: .           # Lake project directory, relative to the document
--     command: ...         # path to a built quarto-lean-hl; default `lake exe quarto-lean-hl`
--     show-errors: false   # true: report Lean's error messages as warnings

local SEP = "\n\n"

local function meta_string(v)
  if v == nil then return nil end
  return pandoc.utils.stringify(v)
end

local function meta_bool(v, default)
  if v == nil then return default end
  if type(v) == "boolean" then return v end
  local s = pandoc.utils.stringify(v)
  return s == "true" or s == "yes"
end

local function is_lean(cb)
  return cb.classes[1] == "lean" and not cb.attributes["data-hl-spans"]
end

-- The Lake project directory, absolute; relative paths are taken from the
-- document's directory.
local function project_dir(cfg)
  local p = meta_string(cfg.project) or "."
  if pandoc.path.is_absolute(p) then return p end
  local input = quarto.doc.input_file
  local base = input and pandoc.path.directory(input) or pandoc.system.get_working_directory()
  return pandoc.path.normalize(pandoc.path.join({ base, p }))
end

function Pandoc(doc)
  local cfg = doc.meta["lean-hl"] or {}
  if not meta_bool(cfg.enabled, true) then return nil end
  local project = project_dir(cfg)
  local command = meta_string(cfg.command)

  -- 1. Collect the lean blocks and their byte offsets in the joined file.
  local parts, offsets, n = {}, {}, 0
  local pos = 0
  doc:walk({
    CodeBlock = function(cb)
      if is_lean(cb) then
        n = n + 1
        offsets[n] = pos
        parts[n] = cb.text
        pos = pos + #cb.text + #SEP
      end
    end,
  })
  if n == 0 then return nil end

  -- 2. Elaborate the joined file once.
  local result
  pandoc.system.with_temporary_directory("lean-hl", function(dir)
    local path = pandoc.path.join({ dir, "Doc.lean" })
    local f = io.open(path, "w")
    f:write(table.concat(parts, SEP))
    f:close()
    local args
    if command then
      args = { "env", command, path }
    else
      args = { "exe", "quarto-lean-hl", path }
    end
    local ok, out = pcall(function()
      return pandoc.system.with_working_directory(project, function()
        return pandoc.pipe("lake", args, "")
      end)
    end)
    if ok then
      result = pandoc.json.decode(out, false)
    else
      quarto.log.warning("lean-hl: running quarto-lean-hl in " .. project
        .. " failed; leaving lean blocks unhighlighted: " .. tostring(out))
    end
  end)
  if not result then return nil end

  if meta_bool(cfg["show-errors"], false) then
    for _, m in ipairs(result.messages or {}) do
      quarto.log.warning("lean: " .. m)
    end
  end

  -- 3. Split spans back per block, relative to each block's start.
  local per = {}
  for i = 1, n do per[i] = {} end
  local b = 1
  for _, sp in ipairs(result.spans) do
    local s, e, cap = sp[1], sp[2], sp[3]
    while b < n and s >= offsets[b + 1] do b = b + 1 end
    local base, len = offsets[b], #parts[b]
    if s >= base and e <= base + len then
      table.insert(per[b], { s - base, e - base, cap })
    end
  end

  -- 4. Write them onto the blocks, in the same order.
  local i = 0
  return doc:walk({
    CodeBlock = function(cb)
      if is_lean(cb) then
        i = i + 1
        -- An empty Lua table would encode as `{}`, not `[]`; skip those.
        if #per[i] > 0 then
          cb.attributes["data-hl-spans"] = pandoc.json.encode(per[i])
          return cb
        end
      end
    end,
  })
end
