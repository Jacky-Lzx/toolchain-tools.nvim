-- Immutable runtime views keep parser and query versions pinned to one session.
local M = {}
local uv = vim.uv
local util = require("toolchain.parser_util")

local function location(directory, roots)
  return directory .. "/runtime/" .. util.hash(table.concat(roots, "\n"))
end

function M.find(directory, roots)
  local path = location(directory, roots)
  local index = util.json(path .. "/index.json")
  if type(index) == "table" and index.schema == 1 and vim.deep_equal(index.roots, roots) then
    if vim.fn.isdirectory(path .. "/parser") == 1 and vim.fn.isdirectory(path .. "/queries") == 1 then
      return path
    end
  end
end

-- Called only by explicit migration or installation, never by activation.
function M.build(directory, roots)
  local existing = M.find(directory, roots)
  if existing then
    return { directory = existing, languages = #roots, created = false }
  end
  local release = util.lock(directory .. "/locks/parser-runtime.lock")
  local stage
  local ok, result = xpcall(function()
    existing = M.find(directory, roots)
    if existing then
      return { directory = existing, languages = #roots, created = false }
    end
    local destination = location(directory, roots)
    assert(
      not uv.fs_lstat(destination),
      "Invalid parser runtime view; preserve or remove it before rebuilding: " .. destination
    )
    vim.fn.mkdir(directory .. "/runtime", "p")
    stage = assert(uv.fs_mkdtemp(directory .. "/runtime/.build-XXXXXX"))
    vim.fn.mkdir(stage .. "/parser", "p")
    vim.fn.mkdir(stage .. "/queries", "p")
    for _, root in ipairs(roots) do
      assert(vim.fn.isdirectory(root .. "/parser") == 1, "Missing parser artifacts: " .. root)
      for _, category in ipairs({ "parser", "queries" }) do
        if vim.fn.isdirectory(root .. "/" .. category) == 1 then
          for name, kind in vim.fs.dir(root .. "/" .. category) do
            assert(kind == "file" or kind == "directory", "Unsupported parser runtime entry: " .. name)
            local target, source = stage .. "/" .. category .. "/" .. name, root .. "/" .. category .. "/" .. name
            assert(not uv.fs_lstat(target), "Conflicting parser runtime entry: " .. category .. "/" .. name)
            local linked, err = uv.fs_symlink(source, target, {
              dir = kind == "directory",
              junction = kind == "directory" and vim.fn.has("win32") == 1,
            })
            if not linked and kind == "file" then
              linked, err = uv.fs_link(source, target)
            end
            assert(linked, err)
          end
        end
      end
    end
    util.write_json(stage .. "/index.json", { schema = 1, roots = roots })
    assert(uv.fs_rename(stage, destination))
    stage = nil
    return { directory = destination, languages = #roots, created = true }
  end, debug.traceback)
  if stage then
    vim.fn.delete(stage, "rf")
  end
  release()
  assert(ok, result)
  return result
end

return M
