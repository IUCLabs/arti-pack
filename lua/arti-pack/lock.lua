local M = {}
M.__index = M

local function dirname(path)
  return path:match('^(.*)[/\\][^/\\]*$') or '.'
end

function M.new(path)
  return setmetatable({ path = path, entries = {} }, M)
end

function M:load()
  local fd = io.open(self.path, 'r')
  if not fd then
    self.entries = {}
    return self
  end
  local raw = fd:read('*a')
  fd:close()

  local ok, decoded = pcall(vim.json.decode, raw)
  if not ok or type(decoded) ~= 'table' or type(decoded.plugins) ~= 'table' then
    self.entries = {}
    return self
  end

  self.entries = {}
  for name, entry in pairs(decoded.plugins) do
    if type(name) == 'string' and type(entry) == 'table' then
      self.entries[name] = entry
    end
  end
  return self
end

-- Write then rename, so an interrupted save cannot truncate the live lockfile.
function M:save()
  vim.fn.mkdir(dirname(self.path), 'p')
  local payload = { version = 1, plugins = self.entries }
  local tmp = string.format('%s.%d.tmp', self.path, vim.uv and vim.uv.os_getpid() or vim.loop.os_getpid())
  local fd, err = io.open(tmp, 'w')
  if not fd then
    return false, err
  end
  fd:write(vim.json.encode(payload))
  fd:close()

  local ok, rename_err = os.rename(tmp, self.path)
  if not ok then
    os.remove(tmp)
    return false, rename_err
  end
  return true
end

function M:get(name)
  return self.entries[name]
end

function M:set(name, entry)
  self.entries[name] = entry
end

function M:remove(name)
  self.entries[name] = nil
end

function M:names()
  local names = {}
  for name in pairs(self.entries) do
    table.insert(names, name)
  end
  table.sort(names)
  return names
end

-- A plugin is current when the recorded ref and load style both still match the
-- spec; a flipped opt flag has to move the directory, so it counts as changed.
-- For a branch this answers "are we tracking the ref you asked for", not "is the
-- installed content still what that branch points at": a branch moves upstream
-- and nothing on disk can tell us that it has.
function M:is_current(spec)
  local entry = self.entries[spec.name]
  if not entry then
    return false
  end
  if (entry.opt == true) ~= (spec.opt == true) then
    return false
  end
  if spec.branch then
    return entry.branch == spec.branch
  end
  return entry.tag == spec.tag and entry.branch == nil
end

-- The whole update policy, in one place. A tag is immutable, so a matching entry
-- with its directory still on disk needs no work. A branch is mutable, so it is
-- refetched only when asked for: a forced sync, or an update run.
function M:needs_install(spec, opts)
  opts = opts or {}
  if opts.force then
    return true
  end
  if not (self:is_current(spec) and opts.present) then
    return true
  end
  return opts.update == true and spec.branch ~= nil
end

return M
