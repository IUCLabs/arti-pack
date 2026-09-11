local M = {}

local SOURCE_PATTERN = '^([%w%.%_%-]+)/([%w%.%_%-]+)$'
local EXTENSIONS = { ['zip'] = true, ['tar.gz'] = true }
local SETUP_HINT =
  "set it in require('arti-pack').setup{ registry = 'https://artifacts.example.com/artifactory/github-remote' }"

local function trim(s)
  return (s:gsub('^%s+', ''):gsub('%s+$', ''))
end

-- vim.system hands argv to the OS as C strings, so a NUL truncates the value
-- before curl sees it: the URL fetched would not be the one validated, locked
-- and shown. Lua's %s class does not cover it, so it needs its own check.
local function has_nul(s)
  return s:find('\0', 1, true) ~= nil
end

-- A ref is spliced into the archive URL verbatim, so a character that is
-- significant to a URL makes the fetched path differ from the validated one:
-- "#" truncates at the fragment, "?" starts a query, "%" is decoded by the
-- server ("%2F" reopens the traversal "/" already blocks), and curl expands
-- "[]" and "{}" as globs into other URLs entirely.
local function bad_name(name)
  return name == '' or name == '.' or name == '..' or name:find('[/\\%s#?%%%[%]{}]') ~= nil
end

function M.parse(entry)
  if type(entry) == 'string' then
    entry = { entry }
  end
  if type(entry) ~= 'table' then
    return nil, 'plugin spec must be a string or a table'
  end

  local source = entry[1] or entry.source
  if type(source) ~= 'string' or trim(source) == '' then
    return nil, 'plugin spec is missing an "owner/repo" source'
  end
  source = trim(source)

  local owner, repo = source:match(SOURCE_PATTERN)
  if not owner then
    return nil, string.format('invalid source %q, expected "owner/repo"', source)
  end

  if entry.tag ~= nil and entry.branch ~= nil then
    return nil, string.format('%s sets both a tag and a branch, pick one', source)
  end

  -- A ref is one path segment of the archive URL, so the same rules that keep a
  -- directory name from escaping its parent apply to it.
  local kind = entry.branch ~= nil and 'branch' or 'tag'
  local ref = entry.branch ~= nil and entry.branch or entry.tag
  if type(ref) ~= 'string' or trim(ref) == '' then
    return nil, string.format('%s is missing a tag or a branch', source)
  end
  ref = trim(ref)
  if has_nul(ref) then
    return nil, string.format('%s has a NUL byte in its %s %s', source, kind, vim.inspect(ref))
  end
  if bad_name(ref) then
    return nil, string.format('%s has an invalid %s %q', source, kind, ref)
  end

  local ext = entry.ext or 'zip'
  if not EXTENSIONS[ext] then
    return nil, string.format('%s has an unsupported ext %q', source, tostring(ext))
  end

  local name = entry.as or repo
  if type(name) == 'string' and has_nul(name) then
    return nil, string.format('%s has a NUL byte in its directory name %s', source, vim.inspect(name))
  end
  if type(name) ~= 'string' or bad_name(name) then
    return nil, string.format('%s resolves to an unusable directory name %q', source, tostring(name))
  end

  local url = entry.url
  if url ~= nil then
    if type(url) ~= 'string' then
      return nil, string.format('%s has a non-string url', source)
    end
    url = trim(url)
    if has_nul(url) then
      return nil, string.format('%s has a NUL byte in its url %s', source, vim.inspect(url))
    end
    if url == '' or url:find('%s') then
      return nil, string.format('%s has an invalid url %q', source, entry.url)
    end
  end

  return {
    source = source,
    owner = owner,
    repo = repo,
    name = name,
    tag = kind == 'tag' and ref or nil,
    branch = kind == 'branch' and ref or nil,
    ref = ref,
    ext = ext,
    opt = entry.opt == true,
    url = url,
  }
end

-- There is no default registry: the URL is site-specific, and a wrong one only
-- surfaces as an opaque curl failure. Returns the base trimmed and with trailing
-- slashes stripped so joining it to a path never produces "//".
function M.check_registry(registry)
  if registry == nil then
    return nil, 'registry is not configured; ' .. SETUP_HINT
  end
  local bad = string.format('registry %s is not an http(s) URL; %s', vim.inspect(registry), SETUP_HINT)
  if type(registry) ~= 'string' then
    return nil, bad
  end
  -- Whitespace left inside the URL would be baked into every download.
  local base = trim(registry)
  if has_nul(base) then
    return nil, string.format('registry %s has a NUL byte in it; %s', vim.inspect(registry), SETUP_HINT)
  end
  if not base:match('^https?://[^%s/]') or base:find('%s') then
    return nil, bad
  end
  return (base:gsub('/+$', ''))
end

-- Tag and branch source archives live at the same path shape on every
-- GitHub-alike, so the registry is just the proxy prefix in front of
-- "<owner>/<repo>".
function M.url(spec, registry)
  if spec.url then
    return spec.url
  end
  local base, err = M.check_registry(registry)
  if not base then
    return nil, err
  end
  return table.concat({
    base,
    spec.owner,
    spec.repo,
    'archive',
    'refs',
    spec.branch and 'heads' or 'tags',
    spec.ref .. '.' .. spec.ext,
  }, '/')
end

function M.parse_all(entries)
  local specs, errors, seen = {}, {}, {}
  if entries == nil then
    return specs, errors
  end
  if type(entries) ~= 'table' then
    return specs, { 'plugins must be a list of specs' }
  end

  for i, entry in ipairs(entries) do
    local spec, err = M.parse(entry)
    if not spec then
      table.insert(errors, string.format('plugins[%d]: %s', i, err))
    elseif seen[spec.name] then
      table.insert(errors, string.format('plugins[%d]: duplicate plugin name %q', i, spec.name))
    else
      seen[spec.name] = true
      table.insert(specs, spec)
    end
  end

  return specs, errors
end

return M
