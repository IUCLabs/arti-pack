local fs = require('arti-pack.fs')
local spec_mod = require('arti-pack.spec')

local M = {}

local function result(spec, status, err)
  return { name = spec.name, source = spec.source, tag = spec.tag, status = status, err = err }
end

local function target_dir(ctx, spec)
  return fs.join(ctx.pack_dir, spec.opt and 'opt' or 'start', spec.name)
end

local function stale_dir(ctx, spec)
  return fs.join(ctx.pack_dir, spec.opt and 'start' or 'opt', spec.name)
end

local function shell_error(cmd, out)
  local stderr = (out.stderr or ''):gsub('%s+$', '')
  if stderr == '' then
    stderr = (out.stdout or ''):gsub('%s+$', '')
  end
  if stderr == '' then
    stderr = 'exit code ' .. tostring(out.code)
  end
  return string.format('%s failed: %s', cmd, stderr)
end

local function place(ctx, spec, stage, done)
  local root = fs.archive_root(stage)
  local target = target_dir(ctx, spec)

  fs.mkdirp(vim.fn.fnamemodify(target, ':h'))
  fs.rm_rf(target)
  fs.rm_rf(stale_dir(ctx, spec))

  local ok, err = fs.rename(root, target)
  fs.rm_rf(stage)
  if not ok then
    return done(result(spec, 'failed', 'could not move extracted files into place: ' .. tostring(err)))
  end

  local previous = ctx.lock:get(spec.name)
  ctx.lock:set(spec.name, {
    tag = spec.tag,
    opt = spec.opt,
    source = spec.source,
    ext = spec.ext,
    url = spec.resolved_url,
    installed_at = os.time(),
  })

  done(result(spec, previous and 'updated' or 'installed'))
end

local function extract(ctx, spec, archive, done)
  local stage = fs.join(ctx.pack_dir, '.stage', spec.name)
  fs.rm_rf(stage)
  fs.mkdirp(stage)

  vim.system(fs.extract_cmd(archive, stage, spec.ext), { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        fs.rm_rf(stage)
        -- A corrupt cache entry would fail forever; drop it so the next sync refetches.
        fs.rm_rf(archive)
        return done(result(spec, 'failed', shell_error('extract', out)))
      end
      place(ctx, spec, stage, done)
    end)
  end)
end

local function download(ctx, spec, archive, done)
  local url, err = spec_mod.url(spec, ctx.registry)
  if not url then
    return done(result(spec, 'failed', err))
  end
  spec.resolved_url = url

  if fs.exists(archive) and fs.verify_archive(archive, spec.ext) then
    return extract(ctx, spec, archive, done)
  end

  fs.mkdirp(ctx.cache_dir)
  local tmp = archive .. '.part'
  fs.rm_rf(tmp)

  local cmd = {
    'curl',
    '-fsSL',
    '--retry',
    '2',
    '--max-time',
    tostring(ctx.timeout),
    '-o',
    tmp,
    url,
  }

  vim.system(cmd, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        fs.rm_rf(tmp)
        return done(result(spec, 'failed', string.format('%s: %s', url, shell_error('download', out))))
      end

      local ok, verr = fs.verify_archive(tmp, spec.ext)
      if not ok then
        fs.rm_rf(tmp)
        return done(result(spec, 'failed', string.format('%s: %s', url, verr)))
      end

      fs.rm_rf(archive)
      local renamed, rerr = fs.rename(tmp, archive)
      if not renamed then
        fs.rm_rf(tmp)
        return done(result(spec, 'failed', 'could not store archive: ' .. tostring(rerr)))
      end
      extract(ctx, spec, archive, done)
    end)
  end)
end

function M.install(ctx, spec, done)
  local archive = fs.join(ctx.cache_dir, string.format('%s-%s.%s', spec.name, spec.tag, spec.ext))
  local ok, err = pcall(download, ctx, spec, archive, done)
  if not ok then
    done(result(spec, 'failed', tostring(err)))
  end
end

-- Failures are per plugin: one bad tag must not abandon the rest of the run.
function M.run(ctx, specs, on_done)
  local results, started, finished = {}, 0, 0
  local limit = math.max(1, ctx.concurrency or 4)

  if #specs == 0 then
    return on_done(results)
  end

  local pump
  local function complete(res)
    table.insert(results, res)
    finished = finished + 1
    if finished == #specs then
      table.sort(results, function(a, b)
        return a.name < b.name
      end)
      return on_done(results)
    end
    pump()
  end

  pump = function()
    while started < #specs and (started - finished) < limit do
      started = started + 1
      M.install(ctx, specs[started], complete)
    end
  end

  pump()
end

return M
